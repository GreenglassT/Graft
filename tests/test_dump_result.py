"""What a backend produced: checked for cryptid 0, trimmed, staged for a build.

`dump_and_stage` driven with a stand-in backend (frida-ios-dump's `run`), so
the checks that decide what reaches the cache are exercised end to end
without a phone.
"""

from __future__ import annotations

import pathlib
import plistlib
import typing
from types import SimpleNamespace

import pytest

from graft_ipa import ipa_inspect
from graft_ipa.dump import backends, result
from graft_ipa.dump.backends import frida_ios_dump
from graft_ipa.dump.base import BAGBAK, FRIDA, DecryptResult, StillEncryptedError


class TestStillEncryptedHint:
    """What the user is told when a dump comes back partly encrypted.

    Measured on a real phone: frida-ios-dump against a smart-home app returned
    36 binaries with exactly 11 still encrypted, and all 11 were
    `PlugIns/*.appex`. That is structural (`dump.js` decrypts modules loaded
    into the host app's process, and an extension runs in its own), so the old
    single hint ("force-quit it and retry") was advice that could never work,
    printed under the wrong backend's name.
    """

    def _hint(self, paths, backend, stripped_attempted=False):
        return result.still_encrypted_hint(paths, backend, stripped_attempted=stripped_attempted)

    # A fixture, never mutated; the annotation says so and quiets RUF012.
    APPEX: typing.ClassVar[list[str]] = [
        "Payload/Example.app/PlugIns/Widget.appex/Widget",
        "Payload/Example.app/PlugIns/Share.appex/Share",
    ]

    def test_frida_with_only_extensions_left_points_at_the_refusal(self):
        """Reachable only when the dump was told to keep them (dropping them is
        what it does otherwise), so the advice is to take that back, not to
        switch to bagbak, which may be unable to dump them either."""
        hint = self._hint(self.APPEX, FRIDA)
        assert "--keep-encrypted-extensions" in hint
        assert "own processes" in hint and "retrying will not change" in hint

    def test_bagbak_with_only_extensions_left_says_the_same(self):
        """Same advice, different reason: bagbak *can* dump extensions, so the
        explanation names the case where it can't."""
        hint = self._hint(self.APPEX, BAGBAK)
        assert "--keep-encrypted-extensions" in hint
        assert "MinimumOSVersion" in hint

    def test_after_stripping_it_stops_blaming_extensions(self):
        """Extensions were removed and something is still encrypted, so the
        leftovers are the app's own binaries: a failed dump."""
        hint = self._hint(["Payload/x.app/x"], FRIDA, stripped_attempted=True)
        assert "--strip-encrypted-extensions" not in hint
        assert "outside any app extension" in hint

    def test_frida_never_tells_the_user_to_retry_an_unwinnable_dump(self):
        """Every attempt returns the identical result, and force-quitting is
        worse still: with no live pid frida-ios-dump spawns instead of
        attaching."""
        assert "force-quit" not in self._hint(self.APPEX, FRIDA)

    def test_bagbak_keeps_the_retry_advice_for_non_extension_leftovers(self):
        """bagbak's version of this genuinely is a race (iOS reaping a
        short-lived extension mid-attach), so retrying is the right move."""
        hint = self._hint(["Payload/x.app/x"], BAGBAK)
        assert "retry" in hint
        assert "bagbak" in hint

    def test_the_hint_never_names_the_backend_that_did_not_run(self):
        """The original hint said "bagbak" whatever had run."""
        assert "bagbak" not in self._hint(
            ["Payload/x.app/Frameworks/Core.framework/Core"], FRIDA
        ).replace("--decrypt-backend bagbak", "").replace("`bagbak`", "")

    def test_a_non_extension_failure_under_frida_is_not_blamed_on_extensions(self):
        hint = self._hint(["Payload/x.app/Frameworks/Core.framework/Core"], FRIDA)
        assert "extensions run in their own" not in hint


def _app_with_one_extension(out_dir: pathlib.Path, bundle_id: str, point: str, name: str):
    root = pathlib.Path(out_dir) / "extracted"
    app = root / "Payload/X.app"
    (app / f"PlugIns/{name}.appex").mkdir(parents=True)
    (app / "X").write_bytes(b"\xcf\xfa\xed\xfe" + b"\x00" * 64)
    (app / f"PlugIns/{name}.appex/{name}").write_bytes(b"\xcf\xfa\xed\xfe" + b"\x00" * 64)
    with (app / "Info.plist").open("wb") as fh:
        plistlib.dump({
            "CFBundleIdentifier": bundle_id, "CFBundleExecutable": "X",
            "CFBundleShortVersionString": "1.0",
        }, fh)
    with (app / f"PlugIns/{name}.appex/Info.plist").open("wb") as fh:
        plistlib.dump({"NSExtension": {"NSExtensionPointIdentifier": point}}, fh)
    ipa = pathlib.Path(out_dir) / "made.ipa"
    ipa_inspect.repack_ipa(root, ipa)
    return DecryptResult(ipa_path=ipa, bundle_id=bundle_id, stdout="")


def _only_extensions_encrypted(monkeypatch):
    """Only the extension comes back encrypted; the app's own binary is fine.
    Real `otool` would say the same about a real dump; this spares the test a
    genuine FairPlay binary."""
    def fake_verify(extract_dir):
        return [
            SimpleNamespace(
                binary=b,
                cryptids=[1] if ".appex/" in str(b) else [0],
                is_decrypted=".appex/" not in str(b),
            )
            for b in ipa_inspect.list_macho_in_extract(extract_dir)
        ]

    monkeypatch.setattr(result, "verify_decrypted", fake_verify)


class TestTheEssentialExtensionRefusal:
    """The headline guard of the sweep, end to end.

    `extension_importance` was unit-tested in isolation and nothing asserted
    that a dump *acts* on it: the gap that let a 0.1 MB content blocker be
    staged and called decrypted.
    """

    point = "com.apple.networkextension.packet-tunnel"

    @pytest.fixture
    def dumped(self, monkeypatch):
        monkeypatch.setattr(
            frida_ios_dump, "run",
            lambda bundle_id, out_dir, **_kw: _app_with_one_extension(
                out_dir, bundle_id, self.point, "Tunnel"),
        )
        _only_extensions_encrypted(monkeypatch)

    def test_an_essential_extension_refuses_rather_than_staging_a_shell(self, dumped, tmp_path):
        with pytest.raises(StillEncryptedError) as e:
            result.dump_and_stage(
                tmp_path / "cache", "com.example.vpn", udid="U", backend=FRIDA,
                strip=True, strip_forced=False,
            )
        assert "losing what it is for" in str(e.value)
        assert not list((tmp_path / "cache").glob("*.ipa")), "a shell was staged anyway"

    def test_the_same_dump_succeeds_when_the_user_forces_it(self, dumped, tmp_path):
        result.dump_and_stage(
            tmp_path / "cache2", "com.example.vpn", udid="U", backend=FRIDA,
            strip=True, strip_forced=True,
        )
        staged = list((tmp_path / "cache2").glob("*.ipa"))
        assert staged, "forcing must still work"
        note = ipa_inspect.stripped_note(staged[0])
        assert note is not None
        assert note.removed == ["Payload/X.app/PlugIns/Tunnel.appex"]
        assert note.importance == {"Payload/X.app/PlugIns/Tunnel.appex": "essential"}
        # `lost` names only the capabilities with a name worth saying, and a
        # packet tunnel isn't one of them, so this is `[]` even though what was
        # removed is the whole reason the app exists. An empty `lost` beside an
        # "essential" importance is the one path that makes that gap visible.
        assert note.lost == []

    def test_a_complete_re_dump_clears_the_partial_dump_note(self, monkeypatch, dumped, tmp_path):
        """Staging replaces the IPA but not the note beside it, so a complete
        re-dump of the same version inherited the previous run's sidecar and
        every later build warned about extensions that were sitting right there.
        """
        cache = tmp_path / "cache3"
        result.dump_and_stage(cache, "com.example.vpn", udid="U", backend=FRIDA,
                              strip=True, strip_forced=True)
        staged = next(cache.glob("*.ipa"))
        assert ipa_inspect.stripped_extensions(staged), "the partial dump left no note"

        # Now the same version dumps complete: nothing is left encrypted.
        monkeypatch.setattr(result, "verify_decrypted", lambda d: [
            SimpleNamespace(binary=b, cryptids=[0], is_decrypted=True)
            for b in ipa_inspect.list_macho_in_extract(d)
        ])
        result.dump_and_stage(cache, "com.example.vpn", udid="U", backend=FRIDA,
                              strip=True, strip_forced=True)
        assert ipa_inspect.stripped_extensions(staged) == [], (
            "a complete dump still carries the previous run's note"
        )


class TestWhatTheSidecarRecords:
    """A dump that strips must leave behind the words, not just the filenames:
    an extension point that is *major* rather than essential, so the strip
    happens unasked, the IPA stages, and there is a sidecar to read."""

    point = "com.apple.intents-service"

    def test_the_sidecar_names_the_capability_and_the_importance(self, monkeypatch, tmp_path):
        monkeypatch.setattr(
            frida_ios_dump, "run",
            lambda bundle_id, out_dir, **_kw: _app_with_one_extension(
                out_dir, bundle_id, self.point, "Intents"),
        )
        _only_extensions_encrypted(monkeypatch)
        warned: list[str] = []
        from graft_ipa.dump.base import Narration

        result.dump_and_stage(
            tmp_path / "cache", "com.example.books", udid="U", backend=FRIDA,
            strip=True, strip_forced=False, talk=Narration(warn=warned.append),
        )
        staged = list((tmp_path / "cache").glob("*.ipa"))
        assert len(staged) == 1, "the strip should have produced a buildable IPA"
        note = ipa_inspect.stripped_note(staged[0])
        assert note is not None
        assert note.removed == ["Payload/X.app/PlugIns/Intents.appex"]
        # The words, not the filename. This is the whole task.
        assert note.lost == ["Siri and Shortcuts"]
        assert note.importance == {"Payload/X.app/PlugIns/Intents.appex": "major"}
        # And said, through the CLI's own warning, every time.
        assert len(warned) == 1 and "Siri and Shortcuts will not work" in warned[0]


def test_a_dump_of_the_wrong_app_is_refused(monkeypatch, tmp_path):
    """Its own Info.plist decides the staged name, and a mismatch is refused."""
    monkeypatch.setattr(
        frida_ios_dump, "run",
        lambda _bundle_id, out_dir, **_kw: _app_with_one_extension(
            out_dir, "com.example.other", "com.apple.widgetkit-extension", "W"),
    )
    with pytest.raises(result.DecryptError, match=r"dumped com\.example\.other, expected"):
        result.dump_and_stage(tmp_path / "c", "com.example.app", udid="U", backend=FRIDA)


class TestNamesThatWouldEscapeTheCache:
    """The staged name is `<bundle_id>_<version>.ipa`, both read from the
    dumped app's own Info.plist (the bundle id also from the request), so a
    `/`, `\\`, NUL or `..` in either would put the IPA somewhere other than
    the cache. Refused with the same rule `--provide-ipa` uses, before
    anything is written, and without a second dump."""

    def _dumps(self, monkeypatch, *, bundle_id: str = "com.example.app", version: str):
        ran: list[str] = []

        def fake_run(requested, out_dir, **_kw):
            ran.append(requested)
            tree = pathlib.Path(out_dir) / "tree"
            app = tree / "Payload" / "X.app"
            app.mkdir(parents=True)
            (app / "X").write_bytes(b"\xcf\xfa\xed\xfe" + b"\x00" * 64)
            with (app / "Info.plist").open("wb") as fh:
                # Binary, which (unlike XML) can carry a NUL.
                plistlib.dump({"CFBundleIdentifier": bundle_id, "CFBundleExecutable": "X",
                               "CFBundleShortVersionString": version}, fh,
                              fmt=plistlib.FMT_BINARY)
            ipa = pathlib.Path(out_dir) / "made.ipa"
            ipa_inspect.repack_ipa(tree, ipa)
            return DecryptResult(ipa_path=ipa, bundle_id=requested, stdout="")

        monkeypatch.setattr(frida_ios_dump, "run", fake_run)
        monkeypatch.setattr(result, "verify_decrypted", lambda _d: [])
        return ran

    def _nothing_written(self, tmp_path: pathlib.Path) -> None:
        assert not [p for p in tmp_path.rglob("*") if p.is_file()], (
            f"something was written: {sorted(tmp_path.rglob('*'))}"
        )

    @pytest.mark.parametrize("version", ["../x", "1/../../escaped", "1\\x", "1\0x"])
    def test_a_version_that_is_not_a_filename_is_refused(self, monkeypatch, tmp_path, version):
        self._dumps(monkeypatch, version=version)
        cache = tmp_path / "work" / "cache"
        with pytest.raises(result.DecryptError) as e:
            result.dump_and_stage(cache, "com.example.app", udid="U", backend=FRIDA)
        assert e.value.failure == "unsafe-name"
        assert "version" in e.value.message
        self._nothing_written(tmp_path)

    def test_a_requested_bundle_id_with_a_slash_never_reaches_a_backend(self, monkeypatch, tmp_path):
        """The backends put it in paths of their own (`<out>/<bundle>.ipa`)."""
        ran = self._dumps(monkeypatch, bundle_id="com.example/app", version="1.0")
        with pytest.raises(result.DecryptError) as e:
            result.dump_and_stage(tmp_path / "cache", "com.example/app", udid="U", backend=FRIDA)
        assert e.value.failure == "unsafe-name" and "bundle id" in e.value.message
        assert ran == []
        self._nothing_written(tmp_path)

    def test_a_dumped_bundle_id_with_a_slash_is_refused(self, monkeypatch, tmp_path):
        self._dumps(monkeypatch, bundle_id="com.example.app/../../escaped", version="1.0")
        with pytest.raises(result.DecryptError) as e:
            result.dump_and_stage(tmp_path / "cache", "com.example.app", udid="U", backend=FRIDA)
        assert e.value.failure == "unsafe-name"
        self._nothing_written(tmp_path)

    def test_the_staged_path_is_checked_again_before_staging(self, monkeypatch, tmp_path):
        """Defense in depth: were the name rule ever loosened, the resolved
        path must still sit directly in the cache."""
        from graft_ipa import provide_ipa

        monkeypatch.setattr(provide_ipa, "_unsafe_in_filename", lambda _v: False)
        self._dumps(monkeypatch, version="1/../../escaped")
        with pytest.raises(result.DecryptError) as e:
            result.dump_and_stage(tmp_path / "work" / "cache", "com.example.app",
                                  udid="U", backend=FRIDA)
        assert e.value.failure == "unsafe-name"
        self._nothing_written(tmp_path)

    def test_the_flow_does_not_dump_it_again_with_the_other_backend(self, monkeypatch, tmp_path):
        """The name is the app's own; the other backend would read the same."""
        from graft_ipa import decrypt_ready
        from graft_ipa.dump import flow

        ran = self._dumps(monkeypatch, version="../x")
        monkeypatch.setattr(backends, "available", lambda: [FRIDA, BAGBAK])
        monkeypatch.setattr(decrypt_ready, "check", lambda *_a, **_k: SimpleNamespace(
            usable_backends=[FRIDA, BAGBAK], summary="Ready"))
        with pytest.raises(result.DecryptError):
            flow.dump(tmp_path / "cache", "com.example.app", udid="U")
        assert len(ran) == 1


def _installed_app_with_a_watch_placeholder(out_dir: pathlib.Path, bundle_id: str) -> DecryptResult:
    """An app as iOS keeps it installed when it has a Watch companion: a
    `com.apple.WatchPlaceholder` holding a `WatchApp.app` and its widget,
    each with an Info.plist naming an executable that isn't there. Laid out
    as on a jailbroken iPhone (iOS 16.3.1, 2026-11-28), where 14 of its apps
    had one. An App Store IPA never does; only a dump from a device can."""
    from tests.appstore_fakes import macho

    root = pathlib.Path(out_dir) / "extracted"
    app = root / "Payload/X.app"
    watch = app / "com.apple.WatchPlaceholder/WatchApp.app"
    widget = watch / "PlugIns/WatchAppWidgetExtension.appex"
    for d in (app, widget / "en.lproj", watch / "en.lproj"):
        d.mkdir(parents=True, exist_ok=True)
    (app / "X").write_bytes(macho(0))
    # Executable, as a real dump's is: otherwise the exec-bit fix repacks the
    # archive anyway, and a dump that left the placeholder in it would pass.
    (app / "X").chmod(0o755)
    for path, info in (
        (app, {"CFBundleIdentifier": bundle_id, "CFBundleExecutable": "X",
               "CFBundleShortVersionString": "1.0"}),
        (watch, {"CFBundleIdentifier": f"{bundle_id}.watchkitapp", "CFBundleExecutable": "WatchApp"}),
        (widget, {"CFBundleIdentifier": f"{bundle_id}.watchkitapp.widget",
                  "CFBundleExecutable": "WatchAppWidgetExtension",
                  "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"}}),
    ):
        with (path / "Info.plist").open("wb") as fh:
            plistlib.dump(info, fh)
    for placeholder in (watch, widget):
        (placeholder / "PlaceholderEntitlements.plist").write_bytes(plistlib.dumps({}))
    (watch / "Assets.car").write_bytes(b"car")
    ipa = pathlib.Path(out_dir) / "made.ipa"
    ipa_inspect.repack_ipa(root, ipa)
    return DecryptResult(ipa_path=ipa, bundle_id=bundle_id, stdout="")


def test_a_dump_drops_the_watch_placeholder_ios_keeps_in_an_installed_app(monkeypatch, tmp_path):
    """The placeholder has no binary to decrypt, and a sideloaded build can't
    carry the Watch app anyway, so the dump drops it, says so, and stages
    what's left. It used to end the dump: "…/WatchApp.app names WatchApp as
    its executable, but there is no such file"."""
    import zipfile

    monkeypatch.setattr(
        frida_ios_dump, "run",
        lambda bundle_id, out_dir, **_kw: _installed_app_with_a_watch_placeholder(out_dir, bundle_id),
    )
    said: list[str] = []
    talk = result.Narration()
    monkeypatch.setattr(talk, "decided", said.append)
    cache = tmp_path / "cache"

    result.dump_and_stage(cache, "com.example.app", udid="U", backend=FRIDA, talk=talk)

    (staged,) = cache.glob("*.ipa")
    with zipfile.ZipFile(staged) as z:
        names = z.namelist()
    assert "Payload/X.app/X" in names
    assert not [n for n in names if "WatchPlaceholder" in n]
    assert len(said) == 1 and "Watch" in said[0]


def test_a_dump_without_a_placeholder_says_nothing_of_one(monkeypatch, tmp_path):
    monkeypatch.setattr(
        frida_ios_dump, "run",
        lambda bundle_id, out_dir, **_kw: _app_with_one_extension(
            out_dir, bundle_id, "com.apple.widgetkit-extension", "W"),
    )
    monkeypatch.setattr(result, "verify_decrypted", lambda _d: [])
    said: list[str] = []
    talk = result.Narration()
    monkeypatch.setattr(talk, "decided", said.append)

    result.dump_and_stage(tmp_path / "cache", "com.example.app", udid="U", backend=FRIDA, talk=talk)

    assert said == []


def test_bagbak_handing_back_the_main_binary_encrypted_isn_t_called_a_race():
    """bagbak 5.1.2 on frida-server 17 (a real iPhone, 2026-11-28) returned the
    installed main binary unchanged; "force-quit it and retry" sent its owner
    round the same loop."""
    hint = result.still_encrypted_hint(["Payload/Example.app/Example", "Payload/Example.app/PlugIns/W.appex/W"],
                                       BAGBAK)
    assert "didn't take" in hint and "retrying won't change it" in hint and "force-quit" not in hint
    framework = result.still_encrypted_hint(["Payload/X.app/Frameworks/Core.framework/Core"], BAGBAK)
    assert "didn't take" not in framework
