"""What a build unpacks, checked before it does (the re-review of the intake
fixes, 2026-12-01).

The provide path no longer inflates anything, but a build unpacks the whole
IPA twice: stage 2.5's `extract_ipa` (Python's `zipfile`, which writes each
member's declared size) and cyan's `unzip` (which writes whatever a member's
stream inflates to, then says "bad CRC": a 10 KB zip declaring a 10-byte file
wrote 10 MB, measured 2026-12-01). So, before either:

- every member must unpack to exactly the size it declares, so what unzip
  writes is what the declared sizes say (`zip_members.first_overlong`);
- the declared sizes together must fit the volume it's unpacked on, less
  `zip_members.UNPACK_MARGIN` (`zip_members.refuse_unpacking`).
"""

from __future__ import annotations

import shutil
import struct
import subprocess
import zipfile
import zlib
from pathlib import Path
from unittest.mock import patch

import pytest

from graft_ipa import archive_links, ipa_inspect, zip_members
from graft_ipa.errors import IPAValidationError


def _member(name: str, data: bytes, *, method: int = 8, declared: int | None = None,
            crc_of: bytes | None = None) -> tuple[bytes, int, int, int, int, bytes]:
    """(name, method, crc, compressed size, declared size, stored bytes)."""
    if method == 8:
        packer = zlib.compressobj(9, zlib.DEFLATED, -15)
        stored = packer.compress(data) + packer.flush()
    else:
        stored = data
    size = len(data) if declared is None else declared
    crc = zlib.crc32(data if crc_of is None else crc_of)
    return name.encode(), method, crc, len(stored), size, stored


def _raw_zip(path: Path, members: list[tuple[bytes, int, int, int, int, bytes]]) -> Path:
    """A zip written byte by byte, so a member can declare what it isn't."""
    body, central = b"", b""
    for name, method, crc, csize, usize, stored in members:
        offset = len(body)
        body += struct.pack("<4s5H3L2H", b"PK\x03\x04", 20, 0, method, 0, 0, crc, csize, usize,
                            len(name), 0) + name + stored
        central += struct.pack("<4s6H3L5H2L", b"PK\x01\x02", 20, 20, 0, method, 0, 0, crc, csize,
                               usize, len(name), 0, 0, 0, 0, 0, offset) + name
    end = struct.pack("<4s4H2LH", b"PK\x05\x06", 0, 0, len(members), len(members), len(central),
                      len(body), 0)
    path.write_bytes(body + central + end)
    return path


PLIST = b"<?xml version='1.0'?><plist version='1.0'><dict><key>CFBundleIdentifier</key>" \
        b"<string>com.example.app</string><key>CFBundleExecutable</key><string>App</string></dict></plist>"


def _app(path: Path, *extra) -> Path:
    return _raw_zip(path, [
        _member("Payload/App.app/Info.plist", PLIST),
        _member("Payload/App.app/App", b"\xcf\xfa\xed\xfe" + b"\0" * 4096),
        _member("Payload/App.app/empty", b"", method=0),
        _member("Payload/App.app/zeros", b"\0" * (3 * 1024 * 1024)),  # many output chunks
        _member("Payload/App.app/stored", b"plain text" * 100, method=0),
        *extra,
    ])


# --- every member unpacks to what it declares --------------------------------------


def test_a_plain_ipa_unpacks_to_what_it_declares(tmp_path: Path) -> None:
    ipa = _app(tmp_path / "x.ipa")
    with ipa.open("rb") as raw, ipa_inspect.open_bounded(ipa) as zf:
        assert zip_members.first_overlong(zf, raw) is None
    archive_links.refuse_ipa_unpacking(ipa, tmp_path)


def test_a_deflated_member_that_inflates_past_its_declared_size_is_refused(tmp_path: Path) -> None:
    """The probe's file, inside an app: 10 bytes declared, 10 MB in the stream."""
    big = b"\0" * (10 * 1024 * 1024)
    ipa = _app(tmp_path / "x.ipa", _member("Payload/App.app/bomb", big, declared=10, crc_of=big[:10]))
    with ipa.open("rb") as raw, ipa_inspect.open_bounded(ipa) as zf:
        found = zip_members.first_overlong(zf, raw)
        assert found is not None and found.filename == "Payload/App.app/bomb"
        assert len(zf.read("Payload/App.app/bomb")) == 10, "premise: zipfile reads only what's declared"
    with pytest.raises(IPAValidationError) as caught:
        archive_links.refuse_ipa_unpacking(ipa, tmp_path)
    assert "unpacks to more than it says (Payload/App.app/bomb)" in caught.value.message


def test_one_byte_past_is_past(tmp_path: Path) -> None:
    data = b"abcdefghij" * 1000
    ipa = _app(tmp_path / "x.ipa", _member("Payload/App.app/off", data, declared=len(data) - 1,
                                         crc_of=data[:-1]))
    with ipa.open("rb") as raw, ipa_inspect.open_bounded(ipa) as zf:
        assert zip_members.first_overlong(zf, raw).filename == "Payload/App.app/off"


def test_a_stored_member_holding_more_than_it_declares_is_refused(tmp_path: Path) -> None:
    data = b"x" * 5000
    ipa = _app(tmp_path / "x.ipa", _member("Payload/App.app/more", data, method=0, declared=10,
                                         crc_of=data[:10]))
    with ipa.open("rb") as raw, ipa_inspect.open_bounded(ipa) as zf:
        assert zip_members.first_overlong(zf, raw).filename == "Payload/App.app/more"


def test_a_member_whose_stream_ends_early_is_not_overlong(tmp_path: Path) -> None:
    """unzip writes less then, which fills nothing; other checks say it's damaged."""
    data = b"y" * 100
    ipa = _app(tmp_path / "x.ipa", _member("Payload/App.app/short", data, declared=1000))
    with ipa.open("rb") as raw, ipa_inspect.open_bounded(ipa) as zf:
        assert zip_members.first_overlong(zf, raw) is None


# --- the declared sizes fit the volume -------------------------------------------------


def _free(monkeypatch: pytest.MonkeyPatch, free: int) -> None:
    real = shutil.disk_usage
    monkeypatch.setattr(zip_members.shutil, "disk_usage",
                        lambda p: real(p)._replace(free=free))


def test_unpacking_needs_the_declared_size_and_the_margin_free(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    ipa = _app(tmp_path / "x.ipa")
    with ipa_inspect.open_bounded(ipa) as zf:
        size = zip_members.unpacked_size(zf)
    assert size == sum(len(d) for d in (PLIST, b"\xcf\xfa\xed\xfe" + b"\0" * 4096, b"",
                                         b"\0" * (3 * 1024 * 1024), b"plain text" * 100))

    _free(monkeypatch, zip_members.UNPACK_MARGIN + size)
    archive_links.refuse_ipa_unpacking(ipa, tmp_path)

    _free(monkeypatch, zip_members.UNPACK_MARGIN + size - 1)
    with pytest.raises(IPAValidationError) as caught:
        archive_links.refuse_ipa_unpacking(ipa, tmp_path)
    said = caught.value.message
    assert said == ("x.ipa unpacks to 3.2 MB, and the disk it unpacks on has 2.0 GB free; "
                    "Graft keeps 2.0 GB spare, so it won't unpack it.")


def test_a_missing_ipa_is_left_to_the_caller(tmp_path: Path) -> None:
    archive_links.refuse_ipa_unpacking(tmp_path / "gone.ipa", tmp_path)


# --- where a build unpacks ----------------------------------------------------------------


def test_extract_ipa_refuses_before_writing_anything(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    ipa = _app(tmp_path / "x.ipa")
    _free(monkeypatch, 1)
    out = tmp_path / "verify"
    with pytest.raises(IPAValidationError, match="unpacks to"):
        ipa_inspect.extract_ipa(ipa, out)
    assert not out.exists() or not any(out.iterdir())


def test_run_cyan_refuses_an_overlong_ipa_before_cyan_runs(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    from graft_ipa import tools
    from graft_ipa.cyan_runner import run_cyan
    from tests.test_cyan_runner import make_app, make_cfg
    from tests.tool_fakes import fake_path

    monkeypatch.setattr(tools, "which", fake_path(tmp_path / "path-bin"))
    big = b"\0" * (1024 * 1024)
    ipa = _app(tmp_path / "in.ipa", _member("Payload/App.app/bomb", big, declared=10, crc_of=big[:10]))
    ran: list[object] = []
    with patch("subprocess.run", side_effect=lambda *a, **k: ran.append(a) or subprocess.CompletedProcess(
            args=a, returncode=0, stdout="", stderr="")), pytest.raises(IPAValidationError, match="more than it says"):
        run_cyan(make_cfg(tmp_path), make_app(), ipa, tmp_path / "work" / "out.ipa")
    assert ran == [], "cyan never ran"
    assert list((tmp_path / "work").iterdir()) == [], "the refused run's scratch folder is gone"


def test_run_cyan_refuses_an_ipa_too_big_for_the_disk(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    from graft_ipa import tools
    from graft_ipa.cyan_runner import run_cyan
    from tests.test_cyan_runner import make_app, make_cfg
    from tests.tool_fakes import fake_path

    monkeypatch.setattr(tools, "which", fake_path(tmp_path / "path-bin"))
    _free(monkeypatch, 1)
    ran: list[object] = []
    with patch("subprocess.run", side_effect=lambda *a, **k: ran.append(a)), \
            pytest.raises(IPAValidationError, match="unpacks to"):
        run_cyan(make_cfg(tmp_path), make_app(), _app(tmp_path / "in.ipa"), tmp_path / "work" / "out.ipa")
    assert ran == []



def test_run_cyan_checks_the_folder_cyan_unpacks_into(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """The re-review's nit 1: the room that matters is where cyan's unzip
    writes, its TMPDIR (a scratch folder beside the output), whatever volume
    that is, an external drive's included."""
    from graft_ipa import tools
    from graft_ipa.cyan_runner import run_cyan
    from tests.test_cyan_runner import make_app, make_cfg
    from tests.tool_fakes import fake_path

    monkeypatch.setattr(tools, "which", fake_path(tmp_path / "path-bin"))
    asked: list[Path] = []
    monkeypatch.setattr(archive_links, "refuse_ipa_unpacking", lambda path, into: asked.append(Path(into)))
    out = tmp_path / "work" / "out.ipa"
    unpacked_in: list[Path] = []

    def fake_run(cmd, **kw):
        unpacked_in.append(Path(kw["env"]["TMPDIR"].rstrip("/")))
        out.write_bytes(b"tweaked")
        return subprocess.CompletedProcess(args=cmd, returncode=0, stdout="", stderr="")

    with patch("subprocess.run", side_effect=fake_run):
        run_cyan(make_cfg(tmp_path), make_app(), _app(tmp_path / "in.ipa"), out)
    assert unpacked_in and asked == unpacked_in, (asked, unpacked_in)


def test_stage_2_5_s_unpacked_copy_is_gone_before_cyan_unpacks(tmp_path: Path) -> None:
    """The re-review's nit 2: never both unpacked copies on disk at once, so
    the declared size, not twice it, is what has to fit."""
    from graft_ipa import cli as cli_mod
    from graft_ipa.cyan_runner import CyanResult
    from tests.appstore_fakes import macho
    from tests.test_cli_build_json import _stub_config

    ipa = tmp_path / "in.ipa"
    with zipfile.ZipFile(ipa, "w") as zf:
        zf.writestr("Payload/App.app/Info.plist", PLIST)
        zf.writestr("Payload/App.app/App", macho(0))
    extracted: list[Path] = []
    real_extract = cli_mod.extract_ipa

    def extract(source, target):
        extracted.append(Path(target))
        return real_extract(source, target)

    seen: dict[str, bool] = {}

    def cyan(cfg, app, src, out, *, dry_run=False):
        seen["verify_still_there"] = any(p.exists() for p in extracted)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_bytes(b"tweaked")
        return CyanResult(output_ipa=out, stdout="", stderr="")

    cfg = _stub_config(tmp_path)
    with patch.object(cli_mod, "run_all_checks", return_value=[]), \
            patch.object(cli_mod, "acquire_ipa") as acquire, \
            patch.object(cli_mod, "extract_ipa", side_effect=extract), \
            patch.object(cli_mod, "run_cyan", side_effect=cyan):
        acquire.return_value.path = ipa
        acquire.return_value.version = "1.0"
        cli_mod._verb_build_apps(
            cfg=cfg, apps=["example"], dry_run=True, skip_install=True, for_playcover=False,
            skip_decrypt_check=False, verbose=False, device=None, json_mode=False,
        )
    assert extracted, "premise: stage 2.5 unpacked the app"
    assert seen == {"verify_still_there": False}
