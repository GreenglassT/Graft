"""Links in an IPA or a tweak's .deb, refused before cyan unpacks them.

cyan unpacks with `unzip` and `tar`, which restore links, and then copies,
moves and zips through them. Graft allows only a link that points down inside
its own tree, without `..` and without going through another link
(`archive_links`), and checks at every way in and again right before cyan.

Nothing here runs a real cyan, `unzip` or `tar`: cyan is a stand-in that
fails the test if it is ever started on a refused archive.
"""

from __future__ import annotations

import io
import json
import lzma
import plistlib
import shutil
import stat
import subprocess
import tarfile
import zipfile
from io import StringIO
from pathlib import Path
from types import SimpleNamespace

import pytest
from typer.testing import CliRunner

from graft_ipa import archive_links, cyan_runner, deb, preflight, provide_ipa, tools, tweak_sources
from graft_ipa import cli as cli_mod
from graft_ipa.archive_links import Link, refused_link
from graft_ipa.build_log import BuildLog
from graft_ipa.config import add_app, default_config_path, load_config, write_default_config
from graft_ipa.errors import IPAValidationError
from graft_ipa.ipa_inspect import extract_ipa
from graft_ipa.json_output import JsonEmitter
from graft_ipa.tweak_sources import TweakFileError
from tests.appstore_fakes import macho
from tests.tool_fakes import fake_path

from .test_deb_control import _ar, _ar_header, _control_tar

APP = "com.example.app"
LINK_MODE = (stat.S_IFLNK | 0o777) << 16

#: The chain the reviewer found: each link alone normalizes inside the app,
#: and once `sub/y` really is the app, the six `..` climb six levels above it.
CHAIN = {
    "Payload/X.app/sub/y": "..",
    "Payload/X.app/esc": "sub/y/sub/y/sub/y/../../../../../..",
}


def _ipa(path: Path, links: dict[str, str] | None = None, *, create_system: int = 3) -> Path:
    """An IPA of `APP` 1.0 whose main binary is decrypted, with `links` as
    link entries (name: target)."""
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("Payload/X.app/Info.plist", plistlib.dumps({
            "CFBundleIdentifier": APP, "CFBundleShortVersionString": "1.0",
            "CFBundleExecutable": "X",
        }))
        zf.writestr("Payload/X.app/X", macho(0))
        zf.writestr("Payload/X.app/Frameworks/Y.framework/Versions/A/Y", macho(0))
        for name, target in (links or {}).items():
            info = zipfile.ZipInfo(name)
            info.create_system = create_system
            info.external_attr = LINK_MODE
            zf.writestr(info, target)
    return path


def _said(result) -> str:
    """What the CLI printed, its lines unwrapped."""
    return " ".join(result.output.split())


# --- The rule ---------------------------------------------------------------------


REFUSED_IPAS = {
    "an absolute target": {"Payload/X.app/Frameworks": "/Users"},
    "climbing out of the app": {"Payload/X.app/esc": "../../../../Users"},
    "a `..` that stays inside": {"Payload/X.app/a/b/x": "../c"},
    "its own folder": {"Payload/X.app/a/x": "."},
    "the reviewer's chain": CHAIN,
    "through another link": {"Payload/X.app/a": "b", "Payload/X.app/esc": "a/c"},
    "pointing at another link": {"Payload/X.app/a": "b", "Payload/X.app/esc": "a"},
    "through another link, by another case": {"Payload/X.app/Sub": "b", "Payload/X.app/esc": "sub/c"},
    "a link in a linked folder": {"Payload/X.app/a": "b", "Payload/X.app/a/x": "c"},
    "outside any app": {"Payload/x": "X.app/Frameworks"},
    "the app itself": {"Payload/X.app": "Frameworks"},
    "a `..` in its own name": {"Payload/X.app/a/../x": "c"},
    "a target too long to be one": {"Payload/X.app/esc": "a/" * 3000},
}


@pytest.mark.parametrize("links", REFUSED_IPAS.values(), ids=REFUSED_IPAS.keys())
def test_an_ipa_with_a_link_that_could_lead_out_is_refused(tmp_path: Path, links):
    ipa = _ipa(tmp_path / "bad.ipa", links)
    with pytest.raises(IPAValidationError) as e:
        archive_links.refuse_ipa(ipa)
    assert e.value.exit_code == 14
    # A `..` in a name is refused for the name's form before the link rule
    # reads it (`refuse_ipa_shape`); refused either way.
    assert e.value.message.startswith((
        "This IPA contains a link that points outside the app (",
        "This IPA has a name Graft takes only in its plain form (",
    ))
    assert e.value.message.endswith("), so Graft won't use it.")


ALLOWED_IPAS = {
    "no link": {},
    "a framework's link, pointing down": {
        "Payload/X.app/Frameworks/Y.framework/Y": "Versions/A/Y",
        "Payload/X.app/Frameworks/Y.framework/Versions/Current": "A",
    },
    "down, with `./`": {"Payload/X.app/esc": "./Frameworks/Y.framework"},
}


@pytest.mark.parametrize("links", ALLOWED_IPAS.values(), ids=ALLOWED_IPAS.keys())
def test_a_link_pointing_down_inside_the_app_is_allowed(tmp_path: Path, links):
    archive_links.refuse_ipa(_ipa(tmp_path / "ok.ipa", links))


def test_the_refusal_names_the_entry(tmp_path: Path):
    ipa = _ipa(tmp_path / "bad.ipa", {"Payload/X.app/esc": "/Users"})
    with pytest.raises(IPAValidationError) as e:
        archive_links.refuse_ipa(ipa)
    assert e.value.message == (
        "This IPA contains a link that points outside the app (Payload/X.app/esc), "
        "so Graft won't use it."
    )
    assert "points down inside its app" in (e.value.hint or "")


def test_a_link_is_a_link_whatever_system_the_zip_says_made_it(tmp_path: Path):
    """`unzip` makes links only for some systems; Graft counts them all."""
    ipa = _ipa(tmp_path / "bad.ipa", {"Payload/X.app/esc": "/Users"}, create_system=0)
    with pytest.raises(IPAValidationError):
        archive_links.refuse_ipa(ipa)


def test_a_link_whose_target_cant_be_read_is_refused(tmp_path: Path):
    """Its local header names another file: Python won't read it, and what
    `unzip` would make of it is a guess."""
    ipa = _ipa(tmp_path / "bad.ipa", {"Payload/X.app/l": "Frameworks"})
    data = ipa.read_bytes()
    ipa.write_bytes(data.replace(b"Payload/X.app/l", b"Payload/X.app/m", 1))
    with pytest.raises(IPAValidationError, match=r"\(Payload/X.app/l\)"):
        archive_links.refuse_ipa(ipa)


def test_an_ipa_that_isnt_a_zip_is_refused_and_a_missing_one_is_left_to_the_caller(tmp_path: Path):
    junk = tmp_path / "junk.ipa"
    junk.write_bytes(b"<html>not found</html>")
    with pytest.raises(IPAValidationError, match="couldn't be read to check its links"):
        archive_links.refuse_ipa(junk)
    archive_links.refuse_ipa(tmp_path / "missing.ipa")  # cyan says it's missing


def test_a_hard_link_is_held_to_the_rule_from_the_archives_root():
    home = lambda parts: True  # noqa: E731
    assert refused_link([Link("a/b", "./usr/lib/x", hard=True)], home=home) is None
    for target in ("/etc/passwd", "../x", "usr/../../x", ""):
        assert refused_link([Link("a/b", target, hard=True)], home=home) is not None
    through = [Link("usr", "opt"), Link("a/b", "usr/lib/x", hard=True)]
    assert refused_link(through, home=home) == through[1]


# --- An IPA's ways in -------------------------------------------------------------


def test_validate_ipa_refuses_it(tmp_path: Path):
    with pytest.raises(IPAValidationError, match="points outside the app"):
        provide_ipa.validate_ipa(_ipa(tmp_path / "bad.ipa", CHAIN), APP)


def test_provide_ipa_refuses_it_with_exit_14_and_stages_nothing(temp_config_env: Path, tmp_path: Path):
    ipa = _ipa(tmp_path / "bad.ipa", {"Payload/X.app/Frameworks": "/Users"})
    result = CliRunner().invoke(cli_mod.app, [
        "--config", str(temp_config_env), "--provide-ipa", str(ipa), "--app", "example",
    ])
    assert result.exit_code == 14, result.output
    assert "This IPA contains a link that points outside the app (Payload/X.app/Frameworks)" in _said(result)
    assert not list(load_config(temp_config_env).cache_dir.glob("*.ipa"))


def test_staging_refuses_it_and_leaves_nothing_behind(tmp_path: Path):
    """`stage` is how a drop, an App Store get and a dump all reach the cache."""
    cache = tmp_path / "cache"
    cache.mkdir()
    with pytest.raises(IPAValidationError, match="points outside the app"):
        provide_ipa.stage(_ipa(tmp_path / "bad.ipa", CHAIN), cache / f"{APP}_1.0.ipa")
    assert list(cache.iterdir()) == []


def test_an_app_store_get_refuses_it(tmp_path: Path):
    """A get stages through `provide`, as a drop does."""
    with pytest.raises(IPAValidationError, match="points outside the app"):
        provide_ipa.provide(cache_dir=tmp_path / "cache", expected_bundle_id=APP,
                            source_path=_ipa(tmp_path / "bad.ipa", CHAIN))
    assert not list((tmp_path / "cache").glob("*.ipa"))


def test_a_dump_refuses_it(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    from graft_ipa.dump import result
    from graft_ipa.dump.backends import frida_ios_dump
    from graft_ipa.dump.base import FRIDA, DecryptResult

    monkeypatch.setattr(frida_ios_dump, "run", lambda bundle_id, out_dir, **_: DecryptResult(
        ipa_path=_ipa(Path(out_dir).parent / "dumped.ipa", CHAIN), bundle_id=bundle_id, stdout=""))
    with pytest.raises(IPAValidationError, match="points outside the app"):
        result.dump_and_stage(tmp_path / "cache", APP, udid="U", backend=FRIDA)
    assert not list((tmp_path / "cache").glob("*.ipa"))


def test_extract_ipa_refuses_it_before_extracting_anything(tmp_path: Path):
    """The build's decryption check and a dump's unpack: what reads the tree
    afterwards follows its links."""
    out = tmp_path / "out"
    with pytest.raises(IPAValidationError, match="points outside the app"):
        extract_ipa(_ipa(tmp_path / "bad.ipa", CHAIN), out)
    assert not any(out.iterdir())


def test_extract_ipa_still_restores_a_link_that_points_down(tmp_path: Path):
    out = tmp_path / "out"
    extract_ipa(_ipa(tmp_path / "ok.ipa", ALLOWED_IPAS["a framework's link, pointing down"]), out)
    link = out / "Payload/X.app/Frameworks/Y.framework/Y"
    assert link.is_symlink() and str(link.readlink()) == "Versions/A/Y"


# --- A .deb -----------------------------------------------------------------------

CONTROL = "Package: com.example.atweak\nVersion: 1.0\n"
SYM, HARD = tarfile.SYMTYPE, tarfile.LNKTYPE


def _data_tar(entries, *, mode: str = "w:gz", **kw) -> bytes:
    """A data tar: a name for a file, or (name, SYM or HARD, target) for a link."""
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode=mode, format=tarfile.GNU_FORMAT, **kw) as tar:
        tar.addfile(_dir("./"))
        for entry in entries:
            if isinstance(entry, str):
                info = tarfile.TarInfo(entry)
                info.size = 1
                tar.addfile(info, io.BytesIO(b"x"))
            else:
                name, kind, target = entry
                info = tarfile.TarInfo(name)
                info.type, info.linkname = kind, target
                tar.addfile(info)
    return buf.getvalue()


def _dir(name: str) -> tarfile.TarInfo:
    info = tarfile.TarInfo(name)
    info.type = tarfile.DIRTYPE
    return info


def _deb_bytes(data: bytes, *, member: str = "data.tar.gz", binary: bytes = b"2.0\n") -> bytes:
    return _ar([
        ("debian-binary", binary),
        ("control.tar.gz", _control_tar(CONTROL)),
        (member, data),
    ])


def _deb(path: Path, entries=(), **kw) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(_deb_bytes(_data_tar(entries), **kw))
    return path


REFUSED_DEBS = {
    "an absolute symlink": [("./Library/x", SYM, "/Users")],
    "a symlink climbing out": [("./Library/x", SYM, "../../..")],
    "an absolute hard link": [("./Library/x", HARD, "/etc/hosts")],
    "a hard link climbing out": [("./Library/x", HARD, "../outside")],
    "a symlink to its own folder": [("./Library/x", SYM, "./")],
    "the reviewer's chain": [("./sub/y", SYM, ".."), ("./x", SYM, "sub/y/sub/y/../../../..")],
    "a symlink through another": [("./a", SYM, "b"), ("./c", SYM, "a/x")],
    "a hard link through a symlink": [("./a", SYM, "b"), ("./c", HARD, "./a/x")],
}


@pytest.mark.parametrize("entries", REFUSED_DEBS.values(), ids=REFUSED_DEBS.keys())
def test_a_deb_with_a_link_that_could_lead_out_is_refused(tmp_path: Path, entries):
    refusal = archive_links.deb_refusal(_deb(tmp_path / "bad.deb", entries))
    assert refusal is not None and refusal.entry is not None


def test_a_deb_whose_links_point_down_inside_it_is_allowed(tmp_path: Path):
    entries = [
        "./Library/X.bundle/A/X",
        ("./Library/X.bundle/Current", SYM, "A"),
        "./usr/lib/a.dylib",
        ("./usr/lib/b.dylib", HARD, "./usr/lib/a.dylib"),
    ]
    assert archive_links.deb_refusal(_deb(tmp_path / "ok.deb", entries)) is None


@pytest.mark.parametrize("compress", ["xz", "bz2", "zst", "lzma", "none"])
def test_every_data_compression_a_deb_uses_is_read(tmp_path: Path, compress):
    def data(entries):
        plain = _data_tar(entries, mode="w")
        if compress == "zst":
            zstd = deb._zstd()
            if zstd is None:
                pytest.skip("no zstd module in this Python")
            return zstd.compress(plain)
        if compress == "lzma":
            return lzma.compress(plain, format=lzma.FORMAT_ALONE)
        return _data_tar(entries, mode={"xz": "w:xz", "bz2": "w:bz2", "none": "w"}[compress])

    member = f"data.tar.{compress}" if compress != "none" else "data.tar"
    good = tmp_path / "ok.deb"
    good.write_bytes(_deb_bytes(data(["./a.dylib", ("./b", SYM, "a.dylib")]), member=member))
    assert archive_links.deb_refusal(good) is None
    bad = tmp_path / "bad.deb"
    bad.write_bytes(_deb_bytes(data([("./b", SYM, "/Users")]), member=member))
    assert archive_links.deb_refusal(bad) == archive_links.Refusal("./b")


def test_a_data_member_named_the_bsd_or_the_gnu_long_way_is_read(tmp_path: Path):
    data = _data_tar([("./b", SYM, "/Users")])
    name = b"data.tar.gz"
    bsd = b"!<arch>\n" + _ar_header(f"#1/{len(name)}", len(name) + len(data)) + name + data
    path = tmp_path / "bsd.deb"
    path.write_bytes(bsd)
    assert archive_links.deb_refusal(path) == archive_links.Refusal("./b")

    table = b"data.tar.gz/\n"
    gnu = _ar([("//", table), ("/0", data)])
    path.write_bytes(gnu)
    assert archive_links.deb_refusal(path) == archive_links.Refusal("./b")


def _patched(tar: bytes, offset: int, value: bytes) -> bytes:
    """`tar`, an uncompressed tar, with `value` written at `offset` of its
    first non-directory header, and that header's checksum made right."""
    block = 512  # the "./" directory comes first
    data = bytearray(tar)
    data[block + offset:block + offset + len(value)] = value
    data[block + 148:block + 156] = b" " * 8
    data[block + 148:block + 155] = b"%06o\0" % sum(data[block:block + 512])
    return bytes(data)


def _unclear_cases() -> dict[str, bytes]:
    plain = _data_tar(["./a.dylib"], mode="w")
    with_symlink = _data_tar([("./b", SYM, "a")], mode="w")
    zipped = io.BytesIO()
    with zipfile.ZipFile(zipped, "w") as zf:
        zf.writestr("x.dylib", b"x")
    global_pax = io.BytesIO()
    with tarfile.open(fileobj=global_pax, mode="w", format=tarfile.PAX_FORMAT,
                      pax_headers={"linkpath": "a"}) as tar:
        info = tarfile.TarInfo("./b")
        info.type, info.linkname = SYM, "/Users"
        tar.addfile(info)
    v7 = bytearray(plain)
    v7[257:265] = b"\0" * 8
    v7[148:156] = b" " * 8
    v7[148:155] = b"%06o\0" % sum(v7[:512])
    return {
        "not an ar archive": b"<html>not found</html>",
        "a data member that is a zip": _deb_bytes(zipped.getvalue(), member="data.zip"),
        "a data member that is an mtree": _deb_bytes(
            b"#mtree\n./x.dylib type=file contents=/etc/hosts\n", member="data.tar"),
        "a data member that isn't ustar or GNU": _deb_bytes(bytes(v7), member="data.tar"),
        "a size Python and tar read differently": _deb_bytes(
            _patched(plain, 124, b"00000000_01\0"), member="data.tar"),
        "a symlink with data": _deb_bytes(_patched(with_symlink, 124, b"00000001000\0"), member="data.tar"),
        "more after the end": _deb_bytes(plain + b"\x01" * 512, member="data.tar"),
        "a global header naming every link's target": _deb_bytes(global_pax.getvalue(), member="data.tar"),
        "a uuencoded file for tar to read instead": _deb_bytes(
            _data_tar(["./a.dylib"]), binary=b"2.0\nbegin 644 x.tar\n"),
        "a tar for tar to read instead": _deb_bytes(
            _data_tar(["./a.dylib"]), binary=b"2.0\n" + b" " * 185 + b"ustar  \0" + b" " * 3),
        "a compression Python can't read": _deb_bytes(b"\x04\x22\x4d\x18" + plain, member="data.tar.lz4"),
    }


UNCLEAR = _unclear_cases()


@pytest.mark.parametrize("blob", UNCLEAR.values(), ids=UNCLEAR.keys())
def test_a_deb_that_cant_be_read_as_tar_will_read_it_is_refused(tmp_path: Path, blob: bytes):
    path = tmp_path / "x.deb"
    path.write_bytes(blob)
    assert archive_links.deb_refusal(path) == archive_links.Refusal(None)


def test_the_unclear_cases_are_each_readable_without_their_one_flaw(tmp_path: Path):
    """The control for the table above: the same tars, unflawed, pass."""
    path = tmp_path / "x.deb"
    for data in (_data_tar(["./a.dylib"], mode="w"), _data_tar([("./b", SYM, "a")], mode="w")):
        path.write_bytes(_deb_bytes(data, member="data.tar"))
        assert archive_links.deb_refusal(path) is None


def test_a_deb_without_a_data_member_has_no_links(tmp_path: Path):
    path = tmp_path / "x.deb"
    path.write_bytes(_ar([("debian-binary", b"2.0\n"), ("control.tar.gz", _control_tar(CONTROL))]))
    assert archive_links.deb_refusal(path) is None


# --- A .deb's ways in -------------------------------------------------------------


def test_a_fetch_refuses_it_and_adds_nothing(tmp_path: Path):
    bad = _deb(tmp_path / "dl" / "bad.deb", [("./Library/x", SYM, "/Users")])
    library = tmp_path / "tweaks"
    with pytest.raises(TweakFileError) as e:
        tweak_sources.place(bad, library, package_id="com.example.atweak", version="1.0")
    assert e.value.exit_code == 9
    assert e.value.message == (
        "the download contains a link that points outside the tweak (./Library/x), so it wasn't added"
    )
    assert "nothing in your tweaks library changed" in (e.value.hint or "")
    assert not list(library.glob("*.deb"))


def test_fetch_exits_9_with_the_reason_in_its_end_event(temp_config_env: Path, tmp_path: Path):
    bad = _deb(tmp_path / "dl" / "bad.deb", [("./Library/x", HARD, "../outside")])
    from unittest.mock import patch
    with patch.object(cli_mod.canister, "fetch_deb", return_value=bad):
        result = CliRunner().invoke(cli_mod.app, [
            "--config", str(temp_config_env), "--json", "--fetch", "com.example.atweak",
        ])
    assert result.exit_code == 9, result.output
    end = next(json.loads(line) for line in result.stdout.splitlines()
               if line.startswith("{") and json.loads(line)["type"] == "canister-fetch-end")
    assert end["ok"] is False
    assert "contains a link that points outside the tweak (./Library/x)" in end["error"]
    assert not list(load_config(temp_config_env).tweaks_dir.glob("com.example.atweak*"))


def test_attach_refuses_it_with_exit_9_and_leaves_the_app_as_it_was(temp_config_env: Path):
    cfg = load_config(temp_config_env)
    before = list(cfg.get_app("example").tweaks)
    _deb(cfg.tweaks_dir / "bad.deb", REFUSED_DEBS["the reviewer's chain"])
    result = CliRunner().invoke(cli_mod.app, [
        "--config", str(temp_config_env), "--attach-tweak", "bad.deb", "--app", "example",
    ])
    assert result.exit_code == 9, result.output
    assert "bad.deb contains a link that points outside the tweak (./sub/y), so Graft won't use it" in _said(result)
    assert load_config(temp_config_env).get_app("example").tweaks == before


def test_attach_refuses_a_deb_it_cant_read(temp_config_env: Path):
    cfg = load_config(temp_config_env)
    cfg.tweaks_dir.mkdir(parents=True, exist_ok=True)
    (cfg.tweaks_dir / "odd.deb").write_bytes(b"#mtree\n./x.dylib type=file contents=/etc/hosts\n")
    result = CliRunner().invoke(cli_mod.app, [
        "--config", str(temp_config_env), "--attach-tweak", "odd.deb", "--app", "example",
    ])
    assert result.exit_code == 9, result.output
    assert "Graft couldn't read the files in odd.deb to check them, so it won't use it" in _said(result)


def test_a_bare_dylib_is_attached_unread(temp_config_env: Path):
    """cyan copies a .dylib as it is, and unpacks nothing from it."""
    cfg = load_config(temp_config_env)
    cfg.tweaks_dir.mkdir(parents=True, exist_ok=True)
    (cfg.tweaks_dir / "libexample.dylib").write_bytes(b"\xcf\xfa\xed\xfe")
    result = CliRunner().invoke(cli_mod.app, [
        "--config", str(temp_config_env), "--attach-tweak", "libexample.dylib", "--app", "example",
    ])
    assert result.exit_code == 0, result.output


# --- Right before cyan ------------------------------------------------------------


class _Cyan:
    """cyan, stood in: copies the IPA through, and records each run."""

    def __init__(self) -> None:
        self.runs: list[list[str]] = []

    def run(self, cmd, **kw):
        self.runs.append(cmd)
        out = Path(cmd[cmd.index("-o") + 1])
        shutil.copyfile(cmd[cmd.index("-i") + 1], out)
        return subprocess.CompletedProcess(args=cmd, returncode=0, stdout="", stderr="")


@pytest.fixture
def cyan(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> _Cyan:
    standin = _Cyan()
    monkeypatch.setattr(tools, "which", fake_path(tmp_path / "path-bin"))
    monkeypatch.setattr(cyan_runner, "subprocess", SimpleNamespace(
        run=standin.run, CompletedProcess=subprocess.CompletedProcess))
    return standin


@pytest.fixture
def built(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, cyan: _Cyan):
    """A free account's app with one tweak, its IPA staged straight into the
    cache as an earlier Graft left it, built without installing, with the
    real `run_cyan` and cyan stood in. Returns (cfg, build); a build's events
    are in `build.events`, whether it raised or not."""
    path = default_config_path()
    write_default_config(path, free_account=True, default_device_udid="UDID1")
    add_app(path, "example", {"bundle_id": APP, "tweaks": ["a-tweak.deb"]})
    cfg = load_config(path)
    cfg.cache_dir.mkdir(parents=True, exist_ok=True)
    monkeypatch.setattr(preflight, "list_connected_devices", lambda: ["UDID1"])

    def build(*, skip_decrypt_check: bool) -> list[dict]:
        out = StringIO()
        try:
            cli_mod._build_one(
                cfg=load_config(path), log=BuildLog(cfg.state_dir / "log.sqlite"),
                app_name="example", dry_run=False, skip_install=True,
                skip_decrypt_check=skip_decrypt_check, verbose=False, device=None,
                emitter=JsonEmitter(stream=out), trash_dir=tmp_path / "Trash",
            )
        finally:
            build.events = [json.loads(line) for line in out.getvalue().splitlines() if line.strip()]
        return build.events

    build.events = []
    return cfg, build


def test_a_good_ipa_and_deb_reach_cyan(built, cyan: _Cyan, tmp_path: Path):
    """The control: what the tests below refuse is all that stops them."""
    cfg, build = built
    _ipa(cfg.cache_dir / f"{APP}_1.0.ipa", ALLOWED_IPAS["a framework's link, pointing down"])
    _deb(cfg.tweaks_dir / "a-tweak.deb", ["./a.dylib", ("./b.dylib", SYM, "a.dylib")])
    events = build(skip_decrypt_check=False)
    assert events[-1]["type"] == "build-end" and events[-1]["ok"] is True
    assert len(cyan.runs) == 1


@pytest.mark.parametrize("skip_decrypt_check", [True, False])
def test_an_ipa_staged_before_this_check_is_refused_at_build(built, cyan: _Cyan, skip_decrypt_check):
    """Without the decryption check, the refusal is `run_cyan`'s own."""
    cfg, build = built
    _ipa(cfg.cache_dir / f"{APP}_1.0.ipa", CHAIN)
    _deb(cfg.tweaks_dir / "a-tweak.deb", ["./a.dylib"])
    with pytest.raises(IPAValidationError, match=r"points outside the app \(Payload/X.app/sub/y\)"):
        build(skip_decrypt_check=skip_decrypt_check)
    assert cyan.runs == [], "cyan ran on a refused IPA"
    end = build.events[-1]
    assert end["type"] == "build-end" and end["ok"] is False
    assert "This IPA contains a link that points outside the app" in end["error"]


def test_a_deb_added_before_this_check_is_refused_at_build(built, cyan: _Cyan):
    cfg, build = built
    _ipa(cfg.cache_dir / f"{APP}_1.0.ipa")
    _deb(cfg.tweaks_dir / "a-tweak.deb", [("./Library/x", SYM, "/Users")])
    with pytest.raises(TweakFileError) as e:
        build(skip_decrypt_check=False)
    assert e.value.message == (
        "a-tweak.deb contains a link that points outside the tweak (./Library/x), so Graft won't use it"
    )
    assert cyan.runs == [], "cyan ran on a refused .deb"
    assert build.events[-1]["ok"] is False and e.value.message in build.events[-1]["error"]


def test_run_cyan_refuses_before_it_starts_cyan(tmp_path: Path, cyan: _Cyan):
    from .test_cyan_runner import make_app, make_cfg

    cfg, app = make_cfg(tmp_path), make_app()  # its a.deb is a good one
    good_ipa = _ipa(tmp_path / "ok.ipa")
    bad_ipa = _ipa(tmp_path / "bad.ipa", {"Payload/X.app/esc": "/Users"})
    _deb(cfg.tweaks_dir / "bad.deb", [("./x", HARD, "/etc/hosts")])

    with pytest.raises(IPAValidationError):
        cyan_runner.run_cyan(cfg, app, bad_ipa, tmp_path / "out.ipa")
    app.tweaks = ["a.deb", "bad.deb"]
    with pytest.raises(TweakFileError, match=r"bad.deb contains a link"):
        cyan_runner.run_cyan(cfg, app, good_ipa, tmp_path / "out.ipa")
    assert cyan.runs == []

    app.tweaks = ["a.deb"]
    cyan_runner.run_cyan(cfg, app, good_ipa, tmp_path / "out.ipa")
    assert len(cyan.runs) == 1


def test_a_dry_run_reads_nothing(tmp_path: Path, cyan: _Cyan):
    """It runs nothing, so there is nothing to refuse yet."""
    from .test_cyan_runner import make_app, make_cfg

    cfg, app = make_cfg(tmp_path), make_app()
    bad_ipa = _ipa(tmp_path / "bad.ipa", {"Payload/X.app/esc": "/Users"})
    cyan_runner.run_cyan(cfg, app, bad_ipa, tmp_path / "out.ipa", dry_run=True)
    assert cyan.runs == []


# --- zstd, on a Python without it ---------------------------------------------------


def _zstd_deb(path: Path, entries=("./a.dylib",)) -> Path:
    """A .deb whose data member is zstd (its control gzip, as `identity`
    reads it everywhere), made while this Python has zstd."""
    zstd = deb._zstd()
    if zstd is None:
        pytest.skip("no zstd module in this Python to make one with")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(_deb_bytes(zstd.compress(_data_tar(list(entries), mode="w")), member="data.tar.zst"))
    return path


def _without_zstd(monkeypatch: pytest.MonkeyPatch) -> None:
    """This Python as a pip or pipx install without backports.zstd: neither
    the standard library's zstd (3.14) nor the backport imports."""
    import sys

    for name in ("compression.zstd", "backports.zstd"):
        parent, _, child = name.rpartition(".")
        monkeypatch.setitem(sys.modules, name, None)
        package = sys.modules.get(parent)
        if package is not None and hasattr(package, child):
            monkeypatch.delattr(package, child)
    assert deb._zstd() is None, "premise: no zstd in this Python"


NO_ZSTD_HINT = "use Graft.app or the graft it installs for Terminal, which read zstd"


def test_a_zstd_deb_on_a_python_without_zstd_is_refused_for_that(tmp_path: Path, monkeypatch):
    """Still refused, since its links can't be read, but for what it is:
    this Python's lack, not a damaged tweak."""
    path = _zstd_deb(tmp_path / "x.deb")
    assert archive_links.deb_refusal(path) is None, "premise: readable with zstd"
    _without_zstd(monkeypatch)

    assert archive_links.deb_refusal(path) == archive_links.Refusal(None, needs_zstd=True)


def test_a_damaged_zstd_member_with_zstd_here_is_one_that_couldnt_be_read(tmp_path: Path):
    _zstd_deb(tmp_path / "unused.deb")  # skips without zstd
    path = tmp_path / "x.deb"
    path.write_bytes(_deb_bytes(b"\x28\xb5\x2f\xfd" + b"\x07not a zstd frame" * 8, member="data.tar.zst"))

    assert archive_links.deb_refusal(path) == archive_links.Refusal(None)


def test_attach_refuses_a_zstd_deb_on_a_python_without_zstd_saying_why(temp_config_env: Path, monkeypatch):
    cfg = load_config(temp_config_env)
    _zstd_deb(cfg.tweaks_dir / "packed.deb")
    _without_zstd(monkeypatch)

    result = CliRunner().invoke(cli_mod.app, [
        "--config", str(temp_config_env), "--attach-tweak", "packed.deb", "--app", "example",
    ])

    assert result.exit_code == 9, result.output
    said = _said(result)
    assert ("packed.deb is compressed with zstd, which this Python can't read, so Graft can't "
            "check its files and won't use it") in said
    assert NO_ZSTD_HINT in said
    assert "couldn't read the files" not in said


def test_attach_still_says_a_damaged_zstd_deb_couldnt_be_read(temp_config_env: Path):
    cfg = load_config(temp_config_env)
    _zstd_deb(cfg.tweaks_dir / "unused.deb")  # skips without zstd
    (cfg.tweaks_dir / "damaged.deb").write_bytes(
        _deb_bytes(b"\x28\xb5\x2f\xfd" + b"\x07not a zstd frame" * 8, member="data.tar.zst"))

    result = CliRunner().invoke(cli_mod.app, [
        "--config", str(temp_config_env), "--attach-tweak", "damaged.deb", "--app", "example",
    ])

    assert result.exit_code == 9, result.output
    assert "Graft couldn't read the files in damaged.deb to check them, so it won't use it" in _said(result)


def test_a_build_refuses_a_zstd_deb_on_a_python_without_zstd_saying_why(built, cyan: _Cyan, monkeypatch):
    cfg, build = built
    _ipa(cfg.cache_dir / f"{APP}_1.0.ipa")
    _zstd_deb(cfg.tweaks_dir / "a-tweak.deb")
    _without_zstd(monkeypatch)

    with pytest.raises(TweakFileError) as e:
        build(skip_decrypt_check=False)

    assert e.value.exit_code == 9
    assert e.value.message == (
        "a-tweak.deb is compressed with zstd, which this Python can't read, so Graft can't "
        "check its files and won't use it"
    )
    assert NO_ZSTD_HINT in (e.value.hint or "")
    assert cyan.runs == [], "cyan ran on a .deb whose links weren't read"
    assert build.events[-1]["ok"] is False and e.value.message in build.events[-1]["error"]


def test_a_fetch_refuses_a_zstd_deb_on_a_python_without_zstd_saying_why(tmp_path: Path, monkeypatch):
    downloaded = _zstd_deb(tmp_path / "dl" / "packed.deb")
    library = tmp_path / "tweaks"
    _without_zstd(monkeypatch)

    with pytest.raises(TweakFileError) as e:
        tweak_sources.place(downloaded, library, package_id="com.example.atweak", version="1.0")

    assert e.value.exit_code == 9
    assert e.value.message == (
        "the download is compressed with zstd, which this Python can't read, so its files "
        "couldn't be checked and it wasn't added"
    )
    assert NO_ZSTD_HINT in (e.value.hint or "")
    assert "nothing in your tweaks library changed" in (e.value.hint or "")
    assert not list(library.glob("*.deb"))



def test_a_fetch_whose_control_member_is_zstd_says_so_on_a_python_without_zstd(
    tmp_path: Path, monkeypatch
):
    """A zstd control member stops the fetch earlier, where its name and
    version are read (`deb.identity`): said as this Python's lack, as a zstd
    data member is, not as a download that isn't a .deb."""
    zstd = deb._zstd()
    if zstd is None:
        pytest.skip("no zstd module in this Python to make one with")
    downloaded = tmp_path / "dl" / "packed.deb"
    downloaded.parent.mkdir(parents=True)
    downloaded.write_bytes(_ar([
        ("debian-binary", b"2.0\n"),
        ("control.tar.zst", zstd.compress(_control_tar(CONTROL, mode="w"))),
        ("data.tar.gz", _data_tar(["./a.dylib"])),
    ]))
    library = tmp_path / "tweaks"
    assert deb.identity(downloaded) is not None, "premise: readable with zstd"
    _without_zstd(monkeypatch)

    with pytest.raises(TweakFileError) as e:
        tweak_sources.place(downloaded, library, package_id="com.example.atweak", version="1.0")

    assert e.value.exit_code == 9
    assert e.value.message == (
        "the download is compressed with zstd, which this Python can't read, so it couldn't be "
        "read and it wasn't added"
    )
    assert NO_ZSTD_HINT in (e.value.hint or "")
    assert "nothing in your tweaks library changed" in (e.value.hint or "")
    assert not list(library.glob("*.deb"))


def test_a_download_that_isnt_a_deb_still_says_so_without_zstd(tmp_path: Path, monkeypatch):
    downloaded = tmp_path / "dl" / "page.deb"
    downloaded.parent.mkdir(parents=True)
    downloaded.write_bytes(b"<html>not found</html>")
    _without_zstd(monkeypatch)

    with pytest.raises(TweakFileError) as e:
        tweak_sources.place(downloaded, tmp_path / "tweaks")

    assert e.value.message == "the download isn't a .deb Graft can read, so it wasn't added"


# --- Members whose reads can't be bounded (`zip_members`) --------------------------

UNBOUNDED = [zipfile.ZIP_BZIP2, zipfile.ZIP_LZMA]
ODD_MEMBERS = {
    "the Info.plist": "Payload/X.app/Info.plist",
    "the main binary": "Payload/X.app/X",
    "a link": "Payload/X.app/Frameworks/Current",
}


def _odd_ipa(path: Path, odd: str, method: int) -> Path:
    """`_ipa`, with the member `odd` compressed by `method` and the rest stored."""
    members = {
        "Payload/X.app/Info.plist": plistlib.dumps({
            "CFBundleIdentifier": APP, "CFBundleShortVersionString": "1.0", "CFBundleExecutable": "X",
        }),
        "Payload/X.app/X": macho(0),
        "Payload/X.app/Frameworks/Current": b"A",
    }
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as zf:
        for name, data in members.items():
            info = zipfile.ZipInfo(name)
            info.compress_type = method if name == odd else zipfile.ZIP_STORED
            if name.endswith("/Current"):
                info.create_system = 3
                info.external_attr = LINK_MODE
            zf.writestr(info, data)
    return path


@pytest.fixture
def nothing_unbounded_inflates(monkeypatch):
    """zipfile's decompressor asked for any method but stored and deflated
    fails the test: a refusal has to come before the first byte is inflated.
    Noted and checked afterwards, not raised: the readers catch every
    exception (an unread link is a refused one), which would hide it."""
    real = zipfile._get_decompressor
    asked: list[int] = []

    def noting(compress_type):
        if compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
            asked.append(compress_type)
        return real(compress_type)

    monkeypatch.setattr(zipfile, "_get_decompressor", noting)
    yield
    assert asked == [], "an unbounded member was read"


@pytest.mark.parametrize("method", UNBOUNDED, ids=["bzip2", "lzma"])
@pytest.mark.parametrize("odd", ODD_MEMBERS.values(), ids=ODD_MEMBERS.keys())
def test_an_ipa_with_a_member_compressed_past_zipfiles_bounds_is_refused_unread(
    tmp_path: Path, odd: str, method: int, nothing_unbounded_inflates
) -> None:
    """Python's zipfile bounds a read only for stored and deflated members:
    a bzip2 or LZMA one is inflated a whole compressed chunk at a time, so
    under a kilobyte can take gigabytes before a short read returns."""
    ipa = _odd_ipa(tmp_path / "odd.ipa", odd, method)
    with pytest.raises(IPAValidationError) as e:
        archive_links.refuse_ipa(ipa)
    assert "compressed in a way Graft doesn't read" in e.value.message
    assert odd in e.value.message
    assert e.value.hint == archive_links.COMPRESSION_HINT
    with pytest.raises(IPAValidationError):
        provide_ipa.validate_ipa(ipa, APP)


@pytest.mark.parametrize("method", UNBOUNDED, ids=["bzip2", "lzma"])
def test_a_links_target_in_such_a_member_is_never_read(tmp_path: Path, method: int,
                                                       nothing_unbounded_inflates) -> None:
    ipa = _odd_ipa(tmp_path / "odd.ipa", ODD_MEMBERS["a link"], method)
    with zipfile.ZipFile(ipa) as zf:
        assert archive_links.ipa_links(zf) == [Link(ODD_MEMBERS["a link"], None)]


def test_stored_and_deflated_members_are_read(tmp_path: Path) -> None:
    for method in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
        ipa = _odd_ipa(tmp_path / f"{method}.ipa", ODD_MEMBERS["a link"], method)
        archive_links.refuse_ipa(ipa)  # `Current -> A` points down: allowed


# --- The rule's cost --------------------------------------------------------------


def test_judging_links_costs_one_step_per_name_in_their_paths(monkeypatch) -> None:
    """Each link's folders, and each step to its target, are looked up once
    each: a name of tens of thousands of folders (a zip entry's name can be
    64 KiB) can't make the check take the square of that."""
    deep = "Payload/X.app/" + "a/" * 20000 + "x"
    links = [Link(deep, "y"), Link("Payload/X.app/b", "c"), Link(deep.replace("/x", "/z"), "w/v")]
    calls = []
    real = archive_links._norm
    monkeypatch.setattr(archive_links, "_norm", lambda part: calls.append(part) or real(part))
    assert refused_link(links, home=archive_links._in_an_app) is None
    steps = sum(len(archive_links._parts(link.name)) * 2 + len(archive_links._parts(link.target)) for link in links)
    assert len(calls) <= 2 * steps, f"{len(calls)} name lookups for {steps} names"



# --- one app, named one way (the security pass on intake, 2026-12-01) -------------

def _zip_of(path: Path, names: list[str]) -> Path:
    """A stored zip of `names`, each a small file (duplicates written twice)."""
    import warnings

    with warnings.catch_warnings():
        warnings.simplefilter("ignore")  # zipfile warns on a duplicate name
        with zipfile.ZipFile(path, "w") as zf:
            for i, name in enumerate(names):
                zf.writestr(name, f"x{i}")
    return path


@pytest.mark.parametrize("names, says", [
    (["Payload/A.app/Info.plist", "Payload/Z.app/Info.plist"], "more than one app"),
    (["Payload/A.app/Info.plist", "payload/a.APP/Info.plist"], "twice"),  # one name, by case
    (["Payload/A.app/Info.plist", "Payload/A.app/Info.plist"], "twice"),
    (["Payload/A.app/App", "Payload/A.app/app"], "twice"),
    (["Payload/A.app/Info.plist", "Payload\\A.app\\Info.plist"], "backslash"),
], ids=["two-apps", "two-apps-by-case", "duplicate-plist", "case-variant-executable", "backslash"])
def test_an_ipa_graft_would_read_one_way_and_cyan_another_is_refused(
    tmp_path: Path, names: list[str], says: str
) -> None:
    """Graft reads the zip with Python, cyan with `unzip` and the first
    `Payload/*.app`: two apps, a name twice, or a backslash that unzip makes
    folders of would let the app checked differ from the app built."""
    path = _zip_of(tmp_path / "x.ipa", names)
    with zipfile.ZipFile(path) as zf, pytest.raises(IPAValidationError) as caught:
        archive_links.refuse_ipa_zip(zf)
    assert says in caught.value.message
    assert isinstance(caught.value, archive_links.IPAShapeRefusal)
    with pytest.raises(IPAValidationError):
        archive_links.refuse_ipa(path)  # what runs before cyan


def test_one_app_with_its_folders_and_files_is_fine(tmp_path: Path) -> None:
    path = _zip_of(tmp_path / "x.ipa", ["Payload/", "Payload/A.app/", "Payload/A.app/Info.plist",
                                        "Payload/A.app/App", "Payload/A.app/Frameworks/F.framework/F",
                                        "iTunesMetadata.plist"])
    with zipfile.ZipFile(path) as zf:
        archive_links.refuse_ipa_zip(zf)



@pytest.mark.parametrize("odd", ["./Payload/Z.app/Info.plist", "/Payload/Z.app/Info.plist",
                                 "Payload//Z.app/Info.plist", "Payload/A.app/../Z.app/Info.plist",
                                 "Payload/./A.app/x"])
def test_a_name_unzip_would_rewrite_is_refused(tmp_path: Path, odd: str) -> None:
    """unzip makes `./`, a leading `/`, `//` and `..` into another path than
    the name says, which could hide a second app from the count. Real IPAs
    name every member plainly."""
    path = _zip_of(tmp_path / "x.ipa", ["Payload/A.app/Info.plist", odd])
    with zipfile.ZipFile(path) as zf, pytest.raises(archive_links.IPAShapeRefusal):
        archive_links.refuse_ipa_zip(zf)


def _without_utf8_flag(path: Path, placeholder: str, raw: bytes) -> Path:
    """`path` with the ASCII name `placeholder` replaced by `raw` (the same
    length) in its local and central headers, its UTF-8 flag left unset."""
    data = path.read_bytes().replace(placeholder.encode(), raw)
    path.write_bytes(data)
    return path


def test_names_are_compared_as_unzip_writes_them(tmp_path: Path) -> None:
    """A name without the UTF-8 flag is raw bytes to macOS's unzip, which the
    file system reads as UTF-8; zipfile decodes it as cp437. A composed
    `é` (flagged) and a decomposed one (unflagged, raw) are one file on the
    Mac, so the first copy wins there while Graft might read the other."""
    path = tmp_path / "x.ipa"
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("Payload/A.app/Info.plist", "x")
        zf.writestr("Payload/A.app/\u00e9", "composed")
        zf.writestr("Payload/A.app/eXX", "decomposed")
    _without_utf8_flag(path, "Payload/A.app/eXX", "Payload/A.app/e\u0301".encode())
    with zipfile.ZipFile(path) as zf:
        assert any(i.flag_bits & 0x800 == 0 and not i.filename.isascii() for i in zf.infolist()), "premise"
        with pytest.raises(archive_links.IPAShapeRefusal, match="twice"):
            archive_links.refuse_ipa_zip(zf)



def test_a_name_twice_as_zipfile_reads_it_is_refused_whatever_unzip_writes(tmp_path: Path) -> None:
    """Graft reads the last copy of a name zipfile sees twice, even when unzip
    would write the two as different files: checked in both forms (the
    automated review of ed5db58c). Two unflagged names whose raw bytes differ
    as UTF-8 but decode to one cp437 name aren't possible, so a cased pair
    zipfile folds stands in: `É` (cp437 0x90) and `é` (0x82)."""
    path = tmp_path / "x.ipa"
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("Payload/A.app/Info.plist", "x")
        zf.writestr("Payload/A.app/aX", "one")
        zf.writestr("Payload/A.app/aY", "two")
    data = path.read_bytes().replace(b"Payload/A.app/aX", b"Payload/A.app/a\x90").replace(
        b"Payload/A.app/aY", b"Payload/A.app/a\x82")
    path.write_bytes(data)
    with zipfile.ZipFile(path) as zf:
        names = [i.filename for i in zf.infolist()]
        assert archive_links._norm(names[1]) == archive_links._norm(names[2]), f"premise: {names}"
        with pytest.raises(archive_links.IPAShapeRefusal, match="twice"):
            archive_links.refuse_ipa_zip(zf)
