"""Graft's copy of an installed app off the device, for bagbak 5.x (`pull`).

A fake SSH client answers the commands `pull` sends, as a rootless iPhone
would: `grep` for candidate Info.plists, `cat` for each, `du` for the size,
`command -v tar`, and `tar` streaming the app. Every remote command must carry
the rootless PATH, and nothing the device sends may land outside the folder
it is copied into.
"""

from __future__ import annotations

import io
import plistlib
import shlex
import tarfile
from types import SimpleNamespace

import pytest

from graft_ipa.dump import pull, tunnel
from graft_ipa.dump.base import DecryptError

APP = "com.example.app"
C = pull.CONTAINERS


def _tar(files: dict[str, bytes], *, evil: str | None = None) -> bytes:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as t:
        for name, data in files.items():
            info = tarfile.TarInfo(name)
            info.size, info.mode = len(data), 0o755 if name.endswith("/Example") else 0o644
            t.addfile(info, io.BytesIO(data))
        if evil:
            info = tarfile.TarInfo(evil)
            info.size = 4
            t.addfile(info, io.BytesIO(b"evil"))
    return buf.getvalue()


class _Out(io.BytesIO):
    def __init__(self, data: bytes, status: int = 0):
        super().__init__(data)
        self.channel = SimpleNamespace(recv_exit_status=lambda: status)


class FakeDevice:
    """Answers `pull`'s commands; records them."""

    def __init__(self, *, plists: dict[str, dict], tar: bytes = b"", tar_status: int = 0,
                 has_tar: bool = True, size_kb: int = 1000):
        self.plists, self.tar, self.tar_status = plists, tar, tar_status
        self.has_tar, self.size_kb, self.commands = has_tar, size_kb, []

    def exec_command(self, command: str, timeout=None):
        self.commands.append(command)
        assert command.startswith(pull.REMOTE_PATH), command
        body = command[len(pull.REMOTE_PATH):]
        err = _Out(b"")
        if body.startswith("grep "):
            out = "\n".join(self.plists).encode()
        elif body.startswith("cat "):
            path = shlex.split(body)[1]
            out = plistlib.dumps(self.plists[path], fmt=plistlib.FMT_BINARY)
        elif body.startswith("du -sk "):
            out = f"{self.size_kb}\t/x\n".encode()
        elif body == "command -v tar":
            out = b"/var/jb/usr/bin/tar\n" if self.has_tar else b""
        elif body.startswith("tar -cf - "):
            return None, _Out(self.tar, self.tar_status), _Out(b"tar: read error\n")
        else:
            raise AssertionError(f"unexpected command {command!r}")
        return None, _Out(out), err


def _session(monkeypatch, device: FakeDevice | None, *, result=None):
    """`over_ssh` as a session on `device`, or `result` (None: no tunnel;
    "login": the login was refused)."""
    seen: dict = {}

    def over_ssh(udid, work, *, key=None, failed=None):
        seen["key"] = key
        if device is None:
            return failed if result == "login" else None
        return work(device)

    monkeypatch.setattr(tunnel, "over_ssh", over_ssh)
    monkeypatch.setenv("GRAFT_SSH_PASS", "entered-by-the-owner")
    monkeypatch.delenv("GRAFT_SSH_KEY", raising=False)
    return seen


def _installed(**more) -> FakeDevice:
    """Example.app, beside an app whose id has ours as a prefix, and one whose
    plist merely names ours: the search finds all three."""
    ours = f"{C}/AAAA/Example.app/Info.plist"
    return FakeDevice(plists={
        f"{C}/BBBB/Other.app/Info.plist": {"CFBundleIdentifier": APP + "2"},
        f"{C}/CCCC/Mentions.app/Info.plist": {"CFBundleIdentifier": "com.other",
                                              "LSApplicationQueriesSchemes": [APP]},
        ours: {"CFBundleIdentifier": APP},
    }, tar=_tar({"Example.app/Info.plist": b"plist", "Example.app/Example": b"\xcf\xfa\xed\xfe"}), **more)


def test_the_app_is_found_exactly_and_copied(monkeypatch, tmp_path):
    device = _installed()
    _session(monkeypatch, device)
    copied = pull.pull_app("U", APP, tmp_path / "Payload")
    assert copied == tmp_path / "Payload" / "Example.app"
    assert (copied / "Example").read_bytes() == b"\xcf\xfa\xed\xfe"
    assert (copied / "Example").stat().st_mode & 0o111, "the executable stays one"
    (tar_command,) = [c for c in device.commands if "tar -cf" in c]
    assert f"-C {C}/AAAA Example.app" in tar_command


def test_a_path_with_spaces_and_quotes_is_quoted(monkeypatch, tmp_path):
    weird = f"{C}/DDDD/It's An App.app/Info.plist"
    device = FakeDevice(plists={weird: {"CFBundleIdentifier": APP}},
                        tar=_tar({"It's An App.app/Info.plist": b"p"}))
    _session(monkeypatch, device)
    assert pull.pull_app("U", APP, tmp_path).name == "It's An App.app"
    (tar_command,) = [c for c in device.commands if "tar -cf" in c]
    assert "'It'\"'\"'s An App.app'" in tar_command


def test_an_app_that_isn_t_installed(monkeypatch, tmp_path):
    device = _installed()
    device.plists.pop(f"{C}/AAAA/Example.app/Info.plist")
    _session(monkeypatch, device)
    with pytest.raises(DecryptError) as e:
        pull.pull_app("U", APP, tmp_path)
    assert e.value.failure == "pull-not-found"


def test_nothing_from_the_device_lands_outside_the_folder(monkeypatch, tmp_path):
    """tarfile's "data" filter: a member climbing out with `..` fails the copy."""
    device = _installed()
    device.tar = _tar({"Example.app/Info.plist": b"p"}, evil="../outside.txt")
    _session(monkeypatch, device)
    with pytest.raises(DecryptError) as e:
        pull.pull_app("U", APP, tmp_path / "in")
    assert e.value.failure == "pull-failed"
    assert not (tmp_path / "outside.txt").exists()


def test_a_tar_that_died_partway_fails_the_copy(monkeypatch, tmp_path):
    """Its archive can be well-formed up to where it stopped; the status decides."""
    _session(monkeypatch, _installed(tar_status=1))
    with pytest.raises(DecryptError) as e:
        pull.pull_app("U", APP, tmp_path)
    assert e.value.failure == "pull-failed" and "tar exited 1" in e.value.message


def test_a_device_without_tar(monkeypatch, tmp_path):
    _session(monkeypatch, _installed(has_tar=False))
    with pytest.raises(DecryptError) as e:
        pull.pull_app("U", APP, tmp_path)
    assert e.value.failure == "pull-no-tar"


def test_no_room_on_this_mac(monkeypatch, tmp_path):
    _session(monkeypatch, _installed(size_kb=10**9))
    with pytest.raises(DecryptError) as e:
        pull.pull_app("U", APP, tmp_path)
    assert e.value.failure == "pull-no-space"


@pytest.mark.parametrize("result, failure", [(None, "pull-unreachable"), ("login", "pull-login-rejected")])
def test_the_login_s_own_failures(monkeypatch, tmp_path, result, failure):
    _session(monkeypatch, None, result=result)
    with pytest.raises(DecryptError) as e:
        pull.pull_app("U", APP, tmp_path)
    assert e.value.failure == failure


def test_nothing_entered_means_nothing_is_tried(monkeypatch, tmp_path):
    """The owner's decision, 2026-11-28: never a password nobody entered."""
    def no_login(*_a, **_k):
        raise AssertionError("a login was tried with nothing entered")

    monkeypatch.setattr(tunnel, "over_ssh", no_login)
    monkeypatch.delenv("GRAFT_SSH_PASS", raising=False)
    monkeypatch.delenv("GRAFT_SSH_KEY", raising=False)
    monkeypatch.setattr("graft_ipa.keychain.read_ssh_password", lambda _u: None)
    with pytest.raises(DecryptError) as e:
        pull.pull_app("U", APP, tmp_path)
    assert e.value.failure == "ssh-no-credential"


def test_the_key_is_used_when_one_is_set(monkeypatch, tmp_path):
    seen = _session(monkeypatch, _installed())
    monkeypatch.setenv("GRAFT_SSH_KEY", "/keys/id_test")
    pull.pull_app("U", APP, tmp_path)
    assert seen["key"] == "/keys/id_test"


@pytest.mark.parametrize("bundle_id", ["com.x; rm -rf /", "-rf", "com.x'y", "com x"])
def test_a_bundle_id_that_couldn_t_be_one_is_refused_before_any_shell(monkeypatch, tmp_path, bundle_id):
    def no_login(*_a, **_k):
        raise AssertionError("it reached the device")

    monkeypatch.setattr(tunnel, "over_ssh", no_login)
    with pytest.raises(DecryptError) as e:
        pull.pull_app("U", bundle_id, tmp_path)
    assert e.value.failure == "unsafe-name"


def test_an_app_installed_twice_is_refused_naming_both(monkeypatch, tmp_path):
    """A leftover of an interrupted reinstall: one copy is stale, and nothing
    on the device says which."""
    device = _installed()
    device.plists[f"{C}/EEEE/Example.app/Info.plist"] = {"CFBundleIdentifier": APP}
    _session(monkeypatch, device)
    with pytest.raises(DecryptError) as e:
        pull.pull_app("U", APP, tmp_path)
    assert e.value.failure == "pull-installed-twice"
    assert f"{C}/AAAA/Example.app" in e.value.message and f"{C}/EEEE/Example.app" in e.value.message
    assert not [c for c in device.commands if "tar -cf" in c], "neither copy was taken"


def test_locating_copies_nothing(monkeypatch, tmp_path):
    """The light half, run before bagbak: found and sized, not copied."""
    device = _installed(size_kb=2048)
    _session(monkeypatch, device)
    found = pull.locate("U", APP, tmp_path)
    assert found == pull.Located(f"{C}/AAAA/Example.app", 2048 * 1024)
    assert not [c for c in device.commands if "tar -cf" in c]
