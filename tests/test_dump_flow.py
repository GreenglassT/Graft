"""One dump, start to end: the lock, which backend opens, and the fallback.

Every attempt costs a real dump, a minute or more on the phone, so the tests
that matter here are about *which* backend comes next, not about dumping:
`result.dump_and_stage` is a stub whose failures are scripted.
"""

from __future__ import annotations

from types import SimpleNamespace

import pytest

from graft_ipa import decrypt_ready
from graft_ipa.dump import backends, flow, result
from graft_ipa.dump.backends import bagbak
from graft_ipa.dump.base import (
    BAGBAK,
    FRIDA,
    AppWillNotRunError,
    BackendStatus,
    DecryptError,
    DumpInProgressError,
    Narration,
    StillEncryptedError,
)


def still(extensions_only: bool, n: int = 1) -> StillEncryptedError:
    return StillEncryptedError(
        "still encrypted",
        paths=[f"Payload/X.app/PlugIns/E{i}.appex/E{i}" for i in range(n)],
        extensions_only=extensions_only,
    )


def nxt(error, backend, tried=(), candidates=(FRIDA, BAGBAK)):
    return flow.next_backend(error, backend, set(tried), list(candidates))


class Said:
    """A console that keeps what it was told."""

    def __init__(self) -> None:
        self.lines: list[str] = []

    def print(self, text: str) -> None:
        self.lines.append(text)

    def __contains__(self, needle: str) -> bool:
        return any(needle in line for line in self.lines)


@pytest.fixture(autouse=True)
def no_real_phone(monkeypatch):
    """Keep the readiness check off real hardware.

    With no backend pinned, the flow asks `decrypt_ready.check` which tool to
    start with, and that asks frida on the actual USB device. Answering as the
    check does when it cannot reach a device (by failing) is the branch these
    tests exercise; the tests of the check's answer patch `check` themselves.
    """
    def unreachable(*_a, **_k):
        raise DecryptError("tests do not talk to a phone")

    monkeypatch.setattr(decrypt_ready, "check", unreachable)


@pytest.fixture(autouse=True)
def both_backends(monkeypatch):
    monkeypatch.setattr(backends, "available", lambda: [FRIDA, BAGBAK])


class TestWhichBackendComesNext:

    def test_extensions_left_encrypted_end_it(self):
        """Not because nothing is done about them: the dump that found them
        already dropped them and staged the rest. Asking for another attempt
        cost a whole extra dump."""
        assert nxt(still(extensions_only=True, n=5), BAGBAK) is None

    def test_an_encrypted_main_binary_switches_tools(self):
        """Not a structural limit: the dump came back incomplete, and the other
        tool has a real chance."""
        found = nxt(still(extensions_only=False), FRIDA)
        assert found is not None
        backend, why = found
        assert backend == BAGBAK
        assert "main binary" in why

    def test_a_failed_dump_switches_tools(self):
        """A failure no rule knows says nothing about the app, only about the
        tool that hit it, so the other one is worth exactly one attempt."""
        found = nxt(DecryptError("something nobody has seen"), BAGBAK)
        assert found is not None and found[0] == FRIDA

    def test_the_other_tool_is_not_tried_twice(self):
        assert nxt(DecryptError("timed out"), BAGBAK, tried=(BAGBAK, FRIDA)) is None

    def test_only_a_candidate_is_proposed(self):
        """The candidates are the readiness check's usable backends, or the one
        `--decrypt-backend` named."""
        assert nxt(still(extensions_only=False), FRIDA, candidates=[FRIDA]) is None
        assert nxt(DecryptError("timed out"), BAGBAK, candidates=[BAGBAK]) is None

    def test_an_app_that_will_not_run_ends_it(self):
        """Nothing can dump an app that will not stay running, so the flow has
        to stop rather than launch the crashing app again with the other tool,
        which it did, in front of the user, for another minute."""
        assert nxt(AppWillNotRunError("com.x started and then exited"), FRIDA) is None

    def test_a_slow_app_is_not_treated_as_a_dead_one(self):
        """It is running; the other backend may still get it on screen."""
        assert nxt(DecryptError("com.x launched but never reached the foreground"), FRIDA)

    @pytest.mark.parametrize("failure", ["device-locked", "app-not-installed", "launch-refused"])
    def test_a_failure_on_the_phone_ends_it(self, failure):
        """The table's DEVICE scope: no backend gets past a locked phone or a
        missing app, so the other one would only meet the same wall."""
        assert nxt(DecryptError("x", failure=failure), BAGBAK) is None

    def test_a_rejected_login_ends_it_when_the_other_logs_in_too(self, monkeypatch):
        """The table's SSH scope: bagbak 4.x logs in with the same password."""
        rejected = DecryptError("rejected", failure="ssh-login-rejected")
        monkeypatch.setattr(bagbak, "pulls_over_ssh", lambda *_a: True)
        assert nxt(rejected, FRIDA) is None
        monkeypatch.setattr(bagbak, "pulls_over_ssh", lambda *_a: False)
        assert nxt(rejected, FRIDA)[0] == BAGBAK


    def test_nothing_entered_falls_back_only_to_a_backend_that_doesn_t_log_in(self, monkeypatch):
        """No password and no key: bagbak 4.x would send its own default, so it
        isn't tried; bagbak 5.x, over frida's own transport, is."""
        nothing = DecryptError("no root password", failure="ssh-no-credential")
        monkeypatch.setattr(bagbak, "pulls_over_ssh", lambda *_a: True)
        assert flow.next_backend(nothing, FRIDA, {FRIDA}, [FRIDA, BAGBAK]) is None
        monkeypatch.setattr(bagbak, "pulls_over_ssh", lambda *_a: False)
        assert flow.next_backend(nothing, FRIDA, {FRIDA}, [FRIDA, BAGBAK])[0] == BAGBAK
    def test_a_failure_of_the_tool_s_own_falls_back(self):
        found = nxt(DecryptError("x", failure="extension-reaped"), BAGBAK)
        assert found is not None and found[0] == FRIDA

    def test_the_reason_names_what_failed(self):
        _, why = nxt(DecryptError("bagbak timed out dumping com.x", failure="bagbak-timeout"), BAGBAK)
        assert why == "bagbak timed out dumping com.x — trying frida-ios-dump"


class TestThePlan:
    """The readiness check's usable backends, best first, are the plan: the
    first opens the dump, the second is the only fallback."""

    def _check(self, monkeypatch, usable, summary="Ready", backends_found=()):
        monkeypatch.setattr(decrypt_ready, "check", lambda *_a, **_k: SimpleNamespace(
            usable_backends=list(usable), summary=summary, backends=list(backends_found),
            frida_server_major=None))

    def test_the_check_s_answer_is_the_plan(self, monkeypatch):
        self._check(monkeypatch, [FRIDA, BAGBAK])
        assert flow.plan(None) == [FRIDA, BAGBAK]
        self._check(monkeypatch, [BAGBAK])
        assert flow.plan(None) == [BAGBAK], "a backend the check ruled out must not run"

    def test_nothing_usable_is_said_before_a_dump_starts(self, monkeypatch):
        """When the check knows: each backend's verdict is certain."""
        self._check(monkeypatch, [], summary="No SSH server answered on the device.",
                    backends_found=[BackendStatus(FRIDA, False, "not set up"),
                                    BackendStatus(BAGBAK, False, "not installed")])
        with pytest.raises(DecryptError) as e:
            flow.plan(None)
        assert e.value.hint == "No SSH server answered on the device."

    def test_a_backend_the_check_couldn_t_rule_out_is_still_tried(self, monkeypatch):
        self._check(monkeypatch, [], backends_found=[
            BackendStatus(FRIDA, False, "it pulls the app over SSH"),
            BackendStatus(BAGBAK, False, "pulls over SSH, which Graft couldn't reach", certain=False),
        ])
        assert flow.plan(None) == [BAGBAK]

    def test_a_check_that_cannot_run_does_not_stop_the_dump(self, monkeypatch):
        def boom(*_a, **_k):
            raise RuntimeError("frida-server is not reachable")

        monkeypatch.setattr(decrypt_ready, "check", boom)
        monkeypatch.setattr(backends, "available", lambda: [BAGBAK])
        assert flow.plan(None) == [BAGBAK]
        monkeypatch.setattr(backends, "available", list)
        # So the error is the honest "set up a backend" rather than silence.
        assert flow.plan(None) == [FRIDA]


class TestTheWholeFlow:
    """`flow.dump` drives `result.dump_and_stage`; here that is a stub whose
    failures are scripted, so a fallback costs no phone time."""

    def _drive(self, monkeypatch, outcomes) -> list[tuple[str, bool]]:
        seen: list[tuple[str, bool]] = []

        def fake(cache_dir, bundle_id, **kw):
            seen.append((kw["backend"], kw["strip"]))
            outcome = outcomes[len(seen) - 1]
            if outcome is not None:
                raise outcome

        monkeypatch.setattr(result, "dump_and_stage", fake)
        return seen

    def test_the_common_path_is_one_call(self, monkeypatch, tmp_path):
        seen = self._drive(monkeypatch, [None])
        flow.dump(tmp_path, "com.x", udid=None)
        assert seen == [(FRIDA, True)]

    def test_a_wrong_tool_is_swapped_without_asking(self, monkeypatch, tmp_path):
        """Attach came back with the main binary encrypted, so the tool that
        launches the app itself gets a turn, and the user is told why rather
        than watching a second dump start for no stated reason."""
        seen = self._drive(monkeypatch, [still(extensions_only=False), None])
        said = Said()
        flow.dump(tmp_path, "com.x", udid=None, talk=Narration(console=said))
        assert seen == [(FRIDA, True), (BAGBAK, True)]
        assert "main binary" in said

    def test_undumpable_extensions_cost_only_one_dump(self, monkeypatch, tmp_path):
        seen = self._drive(monkeypatch, [still(extensions_only=True, n=5)])
        with pytest.raises(StillEncryptedError):
            flow.dump(tmp_path, "com.x", udid=None)
        assert len(seen) == 1

    def test_it_stops_rather_than_looping(self, monkeypatch, tmp_path):
        seen = self._drive(monkeypatch, [still(extensions_only=False)] * 2)
        with pytest.raises(DecryptError):
            flow.dump(tmp_path, "com.x", udid=None)
        assert len(seen) == 2

    def test_asking_to_strip_is_distinguishable_from_defaulting_to_it(self, monkeypatch, tmp_path):
        """The tri-state's whole point: both states drop cosmetic extensions,
        but only an explicit ask may drop one the app *is*. Without this,
        `strip_forced=strip is True` mutated to `strip is not False` left every
        suite green while making the default dump force-strip essentials."""
        forced: list[bool] = []
        monkeypatch.setattr(result, "dump_and_stage",
                            lambda *_a, **kw: forced.append(kw["strip_forced"]))
        for policy in (None, True, False):
            flow.dump(tmp_path, "com.x", udid=None, strip=policy)
        assert forced == [False, True, False], (
            "only a user who typed --strip-encrypted-extensions may drop an "
            "extension the app cannot work without"
        )

    def test_forbidding_the_strip_is_honored(self, monkeypatch, tmp_path):
        """For the user who would rather have nothing than a partial app."""
        seen = self._drive(monkeypatch, [None])
        flow.dump(tmp_path, "com.x", udid=None, strip=False)
        assert seen == [(FRIDA, False)]

    def test_the_original_failure_is_what_surfaces(self, monkeypatch, tmp_path):
        """When the flow stops, the user needs the error that describes the
        app, not a generic "gave up" that throws away the hint."""
        seen = self._drive(monkeypatch, [still(extensions_only=True), None])
        with pytest.raises(StillEncryptedError):
            flow.dump(tmp_path, "com.x", udid=None, strip=False)
        assert len(seen) == 1

    def test_an_app_that_will_not_run_costs_one_dump(self, monkeypatch, tmp_path):
        seen = self._drive(monkeypatch, [AppWillNotRunError("com.x started and then exited")])
        with pytest.raises(AppWillNotRunError):
            flow.dump(tmp_path, "com.x", udid=None)
        assert len(seen) == 1

    def test_a_forced_backend_runs_alone(self, monkeypatch, tmp_path):
        seen = self._drive(monkeypatch, [DecryptError("boom")])
        with pytest.raises(DecryptError, match="boom"):
            flow.dump(tmp_path, "com.x", udid=None, backend=BAGBAK)
        assert seen == [(BAGBAK, True)]


class TestOneDumpPerDevice:
    """A dump puts its app on the screen, and a phone has one screen.

    Tested for real before it was written: two overlapping dumps left the first
    hung waiting for an attach that could no longer work (the second app had
    taken the foreground), and the second fell through to bagbak and timed out.
    """

    def test_a_second_dump_is_refused_while_one_holds_the_device(self, tmp_path):
        lock = tmp_path / "locks" / "UDID.lock"
        with flow.device_dump_lock(lock, "UDID"):
            with pytest.raises(DumpInProgressError) as e:
                with flow.device_dump_lock(lock, "UDID"):
                    pass
        assert "already running" in str(e.value)

    def test_the_device_is_released_afterwards(self, tmp_path):
        lock = tmp_path / "locks" / "UDID.lock"
        with flow.device_dump_lock(lock, "UDID"):
            pass
        with flow.device_dump_lock(lock, "UDID"):
            pass  # no exception: the first one let go

    def test_a_failed_dump_does_not_keep_the_device(self, tmp_path):
        """Otherwise one crash means nothing dumps until someone finds a file."""
        lock = tmp_path / "locks" / "UDID.lock"
        with pytest.raises(RuntimeError):
            with flow.device_dump_lock(lock, "UDID"):
                raise RuntimeError("dump blew up")
        with flow.device_dump_lock(lock, "UDID"):
            pass

    def test_two_devices_do_not_block_each_other(self, tmp_path):
        """The constraint is one screen per phone, not one dump per machine."""
        with flow.device_dump_lock(tmp_path / "a.lock", "A"):
            with flow.device_dump_lock(tmp_path / "b.lock", "B"):
                pass

    def test_the_refusal_names_the_device(self, tmp_path):
        lock = tmp_path / "UDID-13.lock"
        with flow.device_dump_lock(lock, "UDID-13"):
            with pytest.raises(DumpInProgressError) as e:
                with flow.device_dump_lock(lock, "UDID-13"):
                    pass
        assert "UDID-13" in str(e.value)

    def test_the_flow_holds_the_lock_for_the_dump(self, monkeypatch, tmp_path):
        """Under the resolved device's name, inside the cache."""
        def while_dumping(*_a, **_k):
            with pytest.raises(DumpInProgressError):
                with flow.device_dump_lock(tmp_path / ".locks" / "UDID-9.lock", "UDID-9"):
                    pass

        monkeypatch.setattr(result, "dump_and_stage", while_dumping)
        flow.dump(tmp_path, "com.x", udid="UDID-9", backend=FRIDA)


class TestNamesThatCouldEscapeOrPassForAnOption:
    """The device id names the lock file (`<cache>/.locks/<udid>.lock`) and is
    the value of `-D`/`-u`; the bundle id is a positional argument to bagbak,
    dump.py and the frida probe. Refused before either is used."""

    @pytest.mark.parametrize("udid", ["../../escaped", "a/b", "-x", "..", "a\\b"])
    def test_a_device_id_that_is_not_a_name_is_refused_before_the_lock(
        self, monkeypatch, tmp_path, udid
    ):
        def must_not_dump(*_a, **_k):
            raise AssertionError("nothing may run for this device id")

        monkeypatch.setattr(result, "dump_and_stage", must_not_dump)
        with pytest.raises(DecryptError) as e:
            flow.dump(tmp_path / "cache", "com.x", udid=udid, backend=FRIDA)
        assert e.value.failure == "unsafe-name" and "device id" in e.value.message
        assert not [p for p in tmp_path.rglob("*") if p.is_file()], "a lock file was made"

    def test_a_bundle_id_that_would_pass_for_an_option_never_reaches_a_backend(
        self, monkeypatch, tmp_path
    ):
        def must_not_run(*_a, **_k):
            raise AssertionError("the backend must not be asked")

        monkeypatch.setattr(backends.get(FRIDA), "run", must_not_run)
        with pytest.raises(DecryptError) as e:
            flow.dump(tmp_path / "cache", "-x", udid="UDID-1", backend=FRIDA)
        assert e.value.failure == "unsafe-name"


class TestStaleTempFolders:
    """A dump's temp folders (`graft-decrypt-*`, and frida-ios-dump's
    `graft-fid-*`) go however it ends but a SIGKILL: the app's Force Stop, a
    force-quit, a crash. What a killed dump left, a decrypted app among it,
    is swept as the next dump starts, once it's an hour old, so a dump that
    is still running is never touched."""

    @staticmethod
    def aged(path, hours: float, *, inside: str = "Payload/Example.app/Example"):
        import os
        import time

        made = path / inside
        made.parent.mkdir(parents=True)
        made.write_text("a decrypted app")
        then = time.time() - hours * 3600
        for p in [made, *made.parents]:
            os.utime(p, (then, then))
            if p == path:
                break
        return path

    def test_stale_folders_of_a_dump_are_swept_and_nothing_else(self, tmp_path):
        import os

        stale = [self.aged(tmp_path / "graft-decrypt-ab12cd34", 3),
                 self.aged(tmp_path / "graft-fid-zz99yy88", 3)]
        fresh = self.aged(tmp_path / "graft-decrypt-now12345", 0.01)  # a dump running now
        others = [self.aged(tmp_path / "somebody-elses-ab12cd34", 3),
                  self.aged(tmp_path / "graft-zsign-ab12cd34", 3),  # not a dump's
                  self.aged(tmp_path / "graft-decrypt-", 3)]  # not a name mkdtemp makes
        a_file = tmp_path / "graft-fid-aaaabbbb"
        a_file.write_text("not a folder")
        os.utime(a_file, (0, 0))

        removed = flow.sweep_stale_temp(tmp_path)

        assert sorted(removed) == sorted(stale)
        assert not any(p.exists() for p in stale)
        assert fresh.exists() and all(p.exists() for p in others) and a_file.exists()

    def test_a_folder_with_anything_changed_inside_it_is_in_use(self, tmp_path):
        """dump.py copies into `Payload/<app>.app/…`, which changes none of
        the folders above it: a long dump's folder looks old from outside."""
        import os
        import time

        busy = self.aged(tmp_path / "graft-fid-busy1234", 3)
        app = busy / "Payload" / "Example.app"
        (app / "Frameworks").mkdir()
        (app / "Frameworks" / "copied-just-now").write_text("x")
        then = time.time() - 3 * 3600
        os.utime(app, (then, then))  # as old as the folders above it

        assert flow.sweep_stale_temp(tmp_path) == []
        assert busy.exists()

    def test_a_link_is_never_followed(self, tmp_path):
        """A link with a dump's name, to a folder elsewhere: neither goes."""
        import os

        elsewhere = self.aged(tmp_path / "elsewhere", 3)
        root = tmp_path / "tmp"
        root.mkdir()
        link = root / "graft-decrypt-link1234"
        link.symlink_to(elsewhere, target_is_directory=True)
        os.utime(link, (0, 0), follow_symlinks=False)

        assert flow.sweep_stale_temp(root) == []
        assert link.is_symlink() and (elsewhere / "Payload" / "Example.app" / "Example").exists()

    def test_it_looks_in_the_user_s_temp_folder(self, tmp_path, monkeypatch):
        """Where `mkdtemp` made them: `tempfile.gettempdir()`, read when the
        sweep runs. The suite points `TEMP_ROOT` elsewhere (conftest)."""
        import tempfile

        assert flow.TEMP_ROOT is not None and flow.TEMP_ROOT != tmp_path
        monkeypatch.setattr(flow, "TEMP_ROOT", None)
        monkeypatch.setattr(tempfile, "tempdir", str(tmp_path))
        stale = self.aged(tmp_path / "graft-decrypt-ab12cd34", 3)

        assert flow.sweep_stale_temp() == [stale]

    def test_a_dump_sweeps_as_it_starts(self, tmp_path, monkeypatch):
        monkeypatch.setattr(flow, "TEMP_ROOT", tmp_path / "tmp")
        stale = self.aged(tmp_path / "tmp" / "graft-fid-ab12cd34", 3)
        seen: list[bool] = []
        monkeypatch.setattr(result, "dump_and_stage", lambda *_a, **_k: seen.append(stale.exists()))

        flow.dump(tmp_path / "cache", "com.x", udid="UDID-1", backend=FRIDA)

        assert seen == [False], "swept before the dump ran"

    def test_the_names_are_the_ones_the_dump_makes(self, tmp_path, monkeypatch):
        """Tied to the code that makes them, so a renamed folder can't slip
        past the sweep."""
        import tempfile

        from graft_ipa.dump.backends import frida_ios_dump

        monkeypatch.setattr(tempfile, "tempdir", str(tmp_path))
        with frida_ios_dump.private_tmp() as tmp:
            assert flow.TEMP_NAME.fullmatch(tmp.name), tmp.name
        made: list[str] = []

        def backend_run(_bundle_id, dump_dir, **_k):
            made.append(dump_dir.parent.name)
            raise DecryptError("stop here")

        monkeypatch.setattr(backends.get(FRIDA), "run", backend_run)
        with pytest.raises(DecryptError):
            result.dump_and_stage(tmp_path / "cache", "com.x", udid="UDID-1", backend=FRIDA)
        assert len(made) == 1 and flow.TEMP_NAME.fullmatch(made[0]), made
