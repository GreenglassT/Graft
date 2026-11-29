"""The bagbak backend: its argv, its majors, where it runs, and its failures.

The dump itself needs a jailbroken device with frida-server, so what a test
pins is the argv (the interface bagbak actually has), the environment it gets,
and that a failure is named from the table (`diagnose`, tested rule by rule in
test_dump_diagnose.py) rather than surfacing as a Node traceback.
"""

from __future__ import annotations

from pathlib import Path

import pytest

from graft_ipa.dump import pull
from graft_ipa.dump.backends import bagbak
from graft_ipa.dump.base import DecryptError


def test_the_argv_matches_bagbaks_real_interface(tmp_path: Path):
    """`bagbak -D <udid> -o <dir> <bundle> <mode>`, as bagbak 5.1.2's --help has
    it. -D pins the device (two phones on the wire), and -o is a directory
    because a filename tripped an internal assertion in main mode.

    `major` is explicit: without it this asked the *installed* bagbak, so the
    assertion silently described whichever version happened to be on the
    machine. A test that documents 5.x's interface has to say 5.
    """
    cmd = bagbak.build_command("com.x", tmp_path, udid="UDID-1", major=5)
    assert cmd == ["bagbak", "-D", "UDID-1", "-o", str(tmp_path), "com.x", "main"]


def test_five_is_asked_for_the_main_app_alone():
    """`all` decrypts every extension too, and on a real iPhone (iOS 16.3.1,
    frida-server 17) every one died as it started, ending the dump with
    nothing. `main` writes the main app's binaries only, and Graft copies the
    rest of the app (`pull`). (5.x only: 4.x has no mode positional.)"""
    cmd = bagbak.build_command("com.x", Path("/tmp/d"), udid=None, major=5)
    assert cmd[-1] == "main"


def test_the_udid_is_omitted_when_none(tmp_path: Path):
    cmd = bagbak.build_command("com.x", tmp_path / "a.ipa", udid=None)
    assert "-D" not in cmd


def test_a_missing_bagbak_is_caught_before_running(monkeypatch, tmp_path: Path):
    monkeypatch.setattr(bagbak, "installed", lambda: None)
    with pytest.raises(DecryptError) as e:
        bagbak.run("com.x", tmp_path / "a.ipa", udid=None)
    assert "not found" in str(e.value)


def test_dry_run_reports_the_command_without_running(monkeypatch, tmp_path: Path):
    monkeypatch.setattr(bagbak, "installed", lambda: "/usr/local/bin/bagbak")
    result = bagbak.run("com.x", tmp_path / "a.ipa", udid="U", dry_run=True)
    assert "bagbak" in result.stdout and "com.x" in result.stdout


class TestItNamesItsOwnFailure:
    """A failed run is explained from the table, and says which rule did it,
    so the fallback can read the rule's scope (`flow.next_backend`)."""

    def _fail_with(self, monkeypatch, tmp_path, output, code=1) -> DecryptError:
        monkeypatch.setattr(bagbak, "installed", lambda: "/bin/bagbak")
        monkeypatch.setattr(bagbak, "major", lambda: 5)
        # 5.x's copy of the app comes first; these are failures of bagbak's own.
        monkeypatch.setattr(pull, "locate", lambda _u, _b, _d: pull.Located("/x/X.app", 1))
        monkeypatch.setattr(pull, "copy", lambda *_a: pytest.fail("copied after a failed bagbak"))
        monkeypatch.setattr(bagbak, "run_streaming", lambda *a, **k: (code, output))
        with pytest.raises(DecryptError) as e:
            bagbak.run("com.x", tmp_path / "o", udid="U")
        return e.value

    @pytest.mark.parametrize("output, failure", [
        ("Unable to launch com.x because the device was not, or could not be, unlocked.",
         "device-locked"),
        ("Error: application not found: com.x", "app-not-installed"),
        ("Retry 2/3 for com.x.share-extension...\nUnable to find process with pid 2049",
         "extension-reaped"),
        ("[Error: Timeout was reached]", "bagbak-timeout"),
    ])
    def test_a_known_failure_carries_its_rule(self, monkeypatch, tmp_path, output, failure):
        assert self._fail_with(monkeypatch, tmp_path, output).failure == failure

    def test_the_major_mismatch_names_the_installed_bagbak(self, monkeypatch, tmp_path):
        e = self._fail_with(
            monkeypatch, tmp_path,
            "[Error: Unable to communicate with remote frida-server; please ensure "
            "that major versions match]",
        )
        assert "(bagbak 5.x)" in e.message and bagbak.INSTALL in (e.hint or "")

    def test_an_unrecognized_failure_carries_bagbaks_tail(self, monkeypatch, tmp_path):
        e = self._fail_with(monkeypatch, tmp_path, "line one\nsomething specific went wrong\n", 2)
        assert e.failure is None and "something specific" in (e.hint or "")

    def test_a_zero_exit_with_nothing_written_is_a_failure_too(self, monkeypatch, tmp_path):
        """bagbak has exited 0 having written nothing; the glob is the check."""
        e = self._fail_with(monkeypatch, tmp_path, "done", 0)
        assert e.message == "bagbak finished without dumping com.x"


class TestBagbakMajors:
    """bagbak 4.x and 5.x are different tools wearing one name.

    They take different argv, use different transports, and (the part that
    decides which one you can run at all) need different frida majors *on the
    device*. 5.x bundles frida 17; the phone runs a 16.x frida-server for
    frida-ios-dump's pre-17 agent, so 5.x cannot connect to it ("please ensure
    that major versions match"). Confirmed against a real phone: 5.1.2 failed
    to connect, 4.0.3 connected.
    """

    def test_four_takes_no_mode_positional(self, tmp_path: Path):
        """4.x has no mode at all: it dumps the full bundle by default, which is
        what 5.x calls `all`. Passing "all" would be read as a second bundle id."""
        cmd = bagbak.build_command("com.x", tmp_path, udid="U", major=4)
        assert cmd == ["bagbak", "-D", "U", "-o", str(tmp_path), "--", "com.x"]

    def test_four_ends_its_options_before_the_bundle_id(self, tmp_path: Path):
        """4.0.3 parses with commander 5.1.0, which takes everything after `--`
        as an operand, so a bundle id can never be read as an option."""
        cmd = bagbak.build_command("com.x", tmp_path, udid="U", major=4)
        assert cmd[-2:] == ["--", "com.x"]

    def test_five_keeps_the_mode_positional(self, tmp_path: Path):
        cmd = bagbak.build_command("com.x", tmp_path, udid="U", major=5)
        assert cmd[-2:] == ["com.x", "main"]

    def test_an_unknown_version_is_treated_as_the_newer_argv(self, tmp_path: Path):
        """A bagbak we can't identify is likelier to be newer than 4.x, and the
        5.x argv is the one that degrades legibly (an extra positional) rather
        than silently dumping the wrong thing."""
        cmd = bagbak.build_command("com.x", tmp_path, udid="U", major=None)
        assert cmd[-1] == "main" or bagbak.major() == 4

    def test_only_four_logs_in_itself_but_both_need_ssh(self):
        """4.x logs in with the password in its environment; for 5.x, Graft
        copies the app over SSH, so a dump needs SSH either way."""
        assert bagbak.logs_in_itself(4) is True
        assert bagbak.logs_in_itself(5) is False
        assert bagbak.pulls_over_ssh(4) is True and bagbak.pulls_over_ssh(5) is True

    def test_four_gets_ssh_credentials(self, monkeypatch):
        """4.x pulls the bundle over SSH and reads SSH_USERNAME/SSH_PASSWORD,
        defaulting to **mobile**:alpine, a different user than frida-ios-dump
        defaults to, so leaving it unset silently tries the wrong account."""
        import graft_ipa.keychain as kc

        monkeypatch.delenv("GRAFT_SSH_PASS", raising=False)
        monkeypatch.delenv("GRAFT_SSH_USER", raising=False)
        monkeypatch.setattr(kc, "read_ssh_password", lambda udid: "stored-pw")
        env = bagbak.env("UDID-1", major=4)
        assert env == {"SSH_USERNAME": "root", "SSH_PASSWORD": "stored-pw"}

    def test_five_gets_no_ssh_credentials(self, monkeypatch):
        """5.x dumps over Frida's own transport and ignores them; setting them
        would imply a dependency it doesn't have."""
        assert bagbak.env("UDID-1", major=5) == {}

    def test_the_password_is_shared_with_the_other_backend(self, monkeypatch):
        """One Keychain entry per device, not one per backend: a phone whose
        root password was changed is set up once."""
        import graft_ipa.keychain as kc

        monkeypatch.delenv("GRAFT_SSH_PASS", raising=False)
        seen = []
        monkeypatch.setattr(kc, "read_ssh_password", lambda udid: seen.append(udid) or "pw")
        bagbak.env("UDID-A", major=4)
        assert seen == ["UDID-A"]


class TestBagbakWorkingDirectory:
    """bagbak runs somewhere it is allowed to write.

    bagbak 4.x creates a `.bagbak` scratch directory in its *current working
    directory*. Inherited, that is the user's project from a shell (where it
    silently litters) and `/` from a Dock-launched GUI, which is not writable.
    The second is fatal and GUI-only: every dump died on
    `ENOENT: mkdir '.bagbak'` before it reached the device.
    """

    def _run_capturing_cwd(self, monkeypatch, tmp_path: Path):
        import graft_ipa.keychain as kc

        monkeypatch.setattr(bagbak, "installed", lambda: "/bin/bagbak")
        monkeypatch.setattr(bagbak, "major", lambda: 4)
        # Stubbed so the suite never reads a real login Keychain.
        monkeypatch.setattr(kc, "read_ssh_password", lambda udid: "pw")
        seen = {}

        def fake_run(cmd, *, cwd=None, env=None, on_line=None):
            seen["cwd"] = cwd
            assert cwd is not None, (
                "bagbak was spawned with no cwd, so it inherits the process's — "
                "which is the user's project from a shell and an unwritable `/` "
                "from a Dock-launched GUI"
            )
            # The caller globs the output dir; give it something to find.
            (Path(cwd) / "app.ipa").write_bytes(b"PK\x03\x04")
            return 0, ""

        monkeypatch.setattr(bagbak, "run_streaming", fake_run)
        out = tmp_path / "dump"
        bagbak.run("com.x", out, udid="U")
        assert "cwd" in seen, "bagbak was never invoked, so nothing was measured"
        return seen["cwd"], out

    def test_it_runs_inside_the_output_directory(self, monkeypatch, tmp_path: Path):
        cwd, out = self._run_capturing_cwd(monkeypatch, tmp_path)
        assert cwd == str(out)

    def test_the_working_directory_exists_before_it_runs(self, monkeypatch, tmp_path: Path):
        """A cwd that doesn't exist yet fails the spawn itself, which would
        trade one ENOENT for another."""
        cwd, _ = self._run_capturing_cwd(monkeypatch, tmp_path)
        assert Path(cwd).is_dir()

    def test_it_is_never_the_process_working_directory(self, monkeypatch, tmp_path: Path):
        """The regression. Inheriting the CWD is what put `.bagbak` in the
        user's repo and made the GUI fail outright."""
        cwd, _ = self._run_capturing_cwd(monkeypatch, tmp_path)
        assert cwd is not None
        assert Path(cwd) != Path.cwd()


def test_bagbak_runs_without_the_variables_that_change_what_it_prints(monkeypatch, tmp_path):
    """FORCE_COLOR colors its lines (chalk) and DEBUG turns on its debug output
    (lib/utils.js), and the failure table reads that output."""
    import graft_ipa.keychain as kc

    monkeypatch.setenv("FORCE_COLOR", "1")
    monkeypatch.setenv("DEBUG", "1")
    monkeypatch.setattr(bagbak, "installed", lambda: "/bin/bagbak")
    monkeypatch.setattr(bagbak, "major", lambda: 4)
    monkeypatch.setattr(kc, "read_ssh_password", lambda udid: "pw")
    seen: dict = {}

    def fake_run(cmd, *, cwd=None, env=None, on_line=None):
        seen["env"] = env
        (Path(cwd) / "app.ipa").write_bytes(b"PK\x03\x04")
        return 0, ""

    monkeypatch.setattr(bagbak, "run_streaming", fake_run)
    bagbak.run("com.x", tmp_path / "dump", udid="U")
    assert "FORCE_COLOR" not in seen["env"] and "DEBUG" not in seen["env"]
    assert seen["env"]["SSH_PASSWORD"] == "pw"


@pytest.mark.parametrize("version, says", [("16.7.19", "its frida (16.7.19) not matching"),
                                           (None, "its bundled frida not matching")])
# The wording is checked here; its order and the rest, in test_dump_diagnose.
def test_the_timeout_after_download_names_bagbak_s_frida_as_it_is_known(monkeypatch, version, says):
    """With no version read, "its frida (?)" read as a typo."""
    monkeypatch.setattr(bagbak, "bundled_frida_version", lambda: version)
    monkeypatch.setattr(bagbak, "major", lambda: 4)
    e = bagbak.name_failure("com.x", 1, "[info] app bundle downloaded\n"
                            "We are not able to dump such extensions, because they can not run on your device.\n"
                            "[Error: Timeout was reached]")
    assert e.failure == "timeout-after-download" and says in (e.hint or "")


def test_bagbak_4_isn_t_run_with_no_password_entered(monkeypatch):
    """4.x logs in, and with no SSH_PASSWORD it sends its own mobile:alpine.
    Graft never sends a password its owner didn't enter (the owner's decision, 2026-11-28)."""
    from graft_ipa.dump import tunnel

    monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: None)
    with pytest.raises(DecryptError) as e:
        bagbak.env("U", 4, bundle_id="com.x")
    assert e.value.failure == "ssh-no-credential" and "com.x" in e.value.message


def test_bagbak_5_needs_no_password_and_asks_for_none(monkeypatch):
    from graft_ipa.dump import tunnel

    monkeypatch.setattr(tunnel, "resolve_ssh_password",
                        lambda _u: pytest.fail("5.x doesn't log in, so nothing is looked up"))
    assert bagbak.env("U", 5) == {}


class TestLayingBagbak5sBinariesOverTheCopiedApp:
    """`_assemble`: bagbak's zip is a tool's output, and each member must
    replace a regular file the copied app already has."""

    def _app(self, tmp_path: Path) -> Path:
        app = tmp_path / "assembled" / "Payload" / "Example.app"
        (app / "Frameworks" / "Core.framework").mkdir(parents=True)
        (app / "Example").write_bytes(b"encrypted")
        (app / "Example").chmod(0o755)
        (app / "Frameworks" / "Core.framework" / "Core").write_bytes(b"encrypted")
        (app / "Info.plist").write_bytes(b"plist")
        return app

    def _zip(self, tmp_path: Path, members: dict[str, bytes], *, link: str | None = None) -> Path:
        import zipfile

        out = tmp_path / "com.x-1.0-main.zip"
        with zipfile.ZipFile(out, "w") as z:
            for name, data in members.items():
                # As bagbak 5.1.2's agent names them (`zipFiles`): under
                # `binaries/`, unless a test writes the whole name itself.
                z.writestr(name if name.startswith(("/", "../")) else f"binaries/{name}", data)
            if link:
                info = zipfile.ZipInfo(f"binaries/{link}")
                info.external_attr = (0o120777 << 16)
                z.writestr(info, "../../elsewhere")
        return out

    def test_the_decrypted_binaries_replace_the_copied_ones_and_stay_executable(self, tmp_path):
        import zipfile

        app = self._app(tmp_path)
        zipped = self._zip(tmp_path, {"Example": b"decrypted", "Frameworks/Core.framework/Core": b"core",
                                      "Info.plist": b"plist"})
        ipa = bagbak._assemble("com.x", zipped, app, tmp_path / "com.x.ipa")
        with zipfile.ZipFile(ipa) as z:
            assert z.read("Payload/Example.app/Example") == b"decrypted"
            assert z.read("Payload/Example.app/Frameworks/Core.framework/Core") == b"core"
            mode = z.getinfo("Payload/Example.app/Example").external_attr >> 16
        assert mode & 0o111, "the executable stays one"

    @pytest.mark.parametrize("members, link, says", [
        ({"../outside": b"x"}, None, "outside the app"),
        ({"/etc/passwd": b"x"}, None, "outside the app"),
        ({"Example": b"d"}, "Frameworks/Core.framework/Core", "is a link"),
        ({"PlugIns/New.appex/New": b"x"}, None, "the app has no file"),
        ({}, None, "decrypted nothing"),
    ])
    def test_anything_else_is_not_this_app(self, tmp_path, members, link, says):
        app = self._app(tmp_path)
        with pytest.raises(DecryptError) as e:
            bagbak._assemble("com.x", self._zip(tmp_path, members, link=link), app, tmp_path / "o.ipa")
        assert e.value.failure == "overlay-mismatch" and says in e.value.message

    def test_a_link_in_the_copied_app_is_not_written_through(self, tmp_path):
        app = self._app(tmp_path)
        (tmp_path / "victim").write_bytes(b"untouched")
        (app / "Linked").symlink_to(tmp_path / "victim")
        with pytest.raises(DecryptError):
            bagbak._assemble("com.x", self._zip(tmp_path, {"Linked": b"x"}), app, tmp_path / "o.ipa")
        assert (tmp_path / "victim").read_bytes() == b"untouched"


    def test_a_hard_link_in_the_copy_is_not_written_through(self, tmp_path):
        """The "data" filter keeps hard links inside the copy; writing into one
        would change every name sharing its inode."""
        import os

        app = self._app(tmp_path)
        os.link(app / "Example", app / "Twin")
        bagbak._assemble("com.x", self._zip(tmp_path, {"Example": b"decrypted"}), app, tmp_path / "o.ipa")
        assert (app / "Example").read_bytes() == b"decrypted"
        assert (app / "Twin").read_bytes() == b"encrypted"

    def test_a_failed_write_leaves_the_binary_as_it_was(self, tmp_path, monkeypatch):
        app = self._app(tmp_path)

        def broken(_src, _dst, *_a, **_k):
            raise OSError("disk full")

        monkeypatch.setattr(bagbak.shutil, "copyfileobj", broken)
        with pytest.raises(OSError):
            bagbak._assemble("com.x", self._zip(tmp_path, {"Example": b"decrypted"}), app, tmp_path / "o.ipa")
        assert (app / "Example").read_bytes() == b"encrypted"
        assert not list(app.glob(".*.graft-overlay")), "nothing left beside it"


    def test_a_member_outside_bagbak_s_folder_is_refused(self, tmp_path):
        """bagbak's `main` zip holds one folder, `binaries/`; a bare name is a
        different archive from the one this reads."""
        import zipfile

        app = self._app(tmp_path)
        zipped = tmp_path / "bare.zip"
        with zipfile.ZipFile(zipped, "w") as z:
            z.writestr("Example", b"x")
        with pytest.raises(DecryptError) as e:
            bagbak._assemble("com.x", zipped, app, tmp_path / "o.ipa")
        assert e.value.failure == "overlay-mismatch" and "isn't in bagbak's binaries/" in e.value.message
