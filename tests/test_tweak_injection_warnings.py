"""What cyan would silently do with an app's tweaks is said (`cyan_runner.injection_warnings`).

cyan takes every `.dylib`, `.framework`, `.appex` and `.bundle` out of each
.deb by its file name alone (`tbhutils.extract_deb`), skipping links. So a
.deb with none of the ones that load in the app (a theme, a package of only
dependencies, a tweak whose dylib is a link) built green and did nothing,
and two tweaks bringing the same file name built green with only one of
them in the app. Both are now warnings, at a build and at an attach.
"""

from __future__ import annotations

import io
import json
import tarfile
from pathlib import Path

import pytest

from graft_ipa import cli as cli_mod
from graft_ipa import cyan_runner
from graft_ipa.config import AppConfig, Config, CyanOptions, SigningConfig
from graft_ipa.json_output import JsonEmitter

from .test_deb_control import _ar, _control_tar


def _data(files: list[str], links: dict[str, str] | None = None) -> bytes:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tar:
        for name in files:
            info = tarfile.TarInfo(f"./{name}")
            info.size = 1
            tar.addfile(info, io.BytesIO(b"x"))
        for name, target in (links or {}).items():
            info = tarfile.TarInfo(f"./{name}")
            info.type = tarfile.SYMTYPE
            info.linkname = target
            tar.addfile(info)
    return buf.getvalue()


def _deb(path: Path, name: str, files: list[str], links: dict[str, str] | None = None) -> str:
    control = f"Package: com.example.{name.lower().replace(' ', '')}\nName: {name}\nVersion: 1.0\n"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(_ar([
        ("debian-binary", b"2.0\n"),
        ("control.tar.gz", _control_tar(control)),
        ("data.tar.gz", _data(files, links)),
    ]))
    return path.name


def _cfg(tmp_path: Path, tweaks: list[str]) -> Config:
    return Config(
        path=tmp_path / "config.yaml",
        signing=SigningConfig(cert=tmp_path / "c.p12", cert_password_env="X",
                              profile=tmp_path / "p", team_id="ABCDE12345"),
        cache_dir=tmp_path / "cache", built_dir=tmp_path / "built",
        tweaks_dir=tmp_path / "tweaks", state_dir=tmp_path / "state",
        apps={"example": AppConfig(name="example", bundle_id="com.example.app",
                                   preferred_version="latest", tweaks=tweaks,
                                   cyan=CyanOptions(), delivery="livecontainer")},
    )


DYLIB = "Library/MobileSubstrate/DynamicLibraries/{}.dylib"


def test_a_real_tweak_has_nothing_to_say(tmp_path: Path) -> None:
    t = _deb(tmp_path / "tweaks" / "a.deb", "Alpha", [DYLIB.format("Alpha"),
                                                     "Library/MobileSubstrate/DynamicLibraries/Alpha.plist"])
    f = _deb(tmp_path / "tweaks" / "k.deb", "Kit", ["Library/Frameworks/Kit.framework/Kit",
                                                   "Library/Frameworks/Kit.framework/Info.plist"])
    cfg = _cfg(tmp_path, [t, f])

    assert cyan_runner.injection_warnings(cfg, cfg.get_app("example")) == []


@pytest.mark.parametrize(("files", "links"), [
    (["Library/Themes/Example.theme/Info.plist", "Library/Themes/Example.theme/icon.png"], None),
    ([], None),
    (["Library/MobileSubstrate/DynamicLibraries/Alpha.plist"],
     {DYLIB.format("Alpha"): "/usr/lib/Alpha.dylib"}),
    (["Library/PreferenceBundles/Alpha.bundle/Info.plist"], None),
])
def test_a_deb_with_nothing_to_inject_is_said(tmp_path: Path, files, links) -> None:
    t = _deb(tmp_path / "tweaks" / "theme.deb", "Example Theme", files, links)
    cfg = _cfg(tmp_path, [t])

    (warning,) = cyan_runner.injection_warnings(cfg, cfg.get_app("example"))
    assert warning.startswith("Example Theme has nothing Graft can inject")


def test_an_unreadable_deb_says_nothing(tmp_path: Path) -> None:
    """None from `deb.data_names` is "can't tell", never "nothing"."""
    path = tmp_path / "tweaks" / "odd.deb"
    path.parent.mkdir(parents=True)
    path.write_bytes(b"not an ar archive")
    cfg = _cfg(tmp_path, [path.name])

    assert cyan_runner.injection_warnings(cfg, cfg.get_app("example")) == []


def test_two_tweaks_bringing_the_same_file_name_are_said(tmp_path: Path) -> None:
    a = _deb(tmp_path / "tweaks" / "a.deb", "Alpha", [DYLIB.format("Shared")])
    b = _deb(tmp_path / "tweaks" / "b.deb", "Bravo", ["usr/lib/Shared.dylib", DYLIB.format("Bravo")])
    cfg = _cfg(tmp_path, [a, b])

    assert cyan_runner.injection_warnings(cfg, cfg.get_app("example")) == [
        "Alpha and Bravo both have Shared.dylib: the app gets only one of them."
    ]


def test_a_bare_dylib_and_a_deb_colliding_are_said(tmp_path: Path) -> None:
    a = _deb(tmp_path / "tweaks" / "a.deb", "Alpha", [DYLIB.format("Alpha")])
    bare = tmp_path / "tweaks" / "Alpha.dylib"
    bare.write_bytes(b"\xcf\xfa\xed\xfe")
    cfg = _cfg(tmp_path, [a, bare.name])

    assert cyan_runner.injection_warnings(cfg, cfg.get_app("example")) == [
        "Alpha and Alpha.dylib both have Alpha.dylib: the app gets only one of them."
    ]


def test_one_deb_with_the_name_twice_isnt_a_collision(tmp_path: Path) -> None:
    a = _deb(tmp_path / "tweaks" / "a.deb", "Alpha",
             [DYLIB.format("Alpha"), "var/jb/" + DYLIB.format("Alpha")])
    cfg = _cfg(tmp_path, [a])

    assert cyan_runner.injection_warnings(cfg, cfg.get_app("example")) == []


def test_nested_bundles_are_skipped_as_cyan_skips_them(tmp_path: Path) -> None:
    """cyan leaves out a `.framework` inside another, so two tweaks sharing
    one there don't collide."""
    a = _deb(tmp_path / "tweaks" / "a.deb", "Alpha",
             [DYLIB.format("Alpha"), "Library/Frameworks/A.framework/Frameworks/Inner.framework/Inner"])
    b = _deb(tmp_path / "tweaks" / "b.deb", "Bravo",
             [DYLIB.format("Bravo"), "Library/Frameworks/B.framework/Frameworks/Inner.framework/Inner"])
    cfg = _cfg(tmp_path, [a, b])

    assert cyan_runner.injection_warnings(cfg, cfg.get_app("example")) == []


def test_attaching_says_it(tmp_path: Path, capsys) -> None:
    """The person hears it as they attach, not only at the next build."""
    cfg_path = tmp_path / "config.yaml"
    _deb(tmp_path / "tweaks" / "theme.deb", "Example Theme", ["Library/Themes/T.theme/Info.plist"])
    import yaml

    cfg_path.write_text(yaml.safe_dump({
        "signing": {"cert": str(tmp_path / "c.p12"), "cert_password_env": "X",
                    "profile": str(tmp_path / "p"), "team_id": "ABCDE12345"},
        "cache_dir": str(tmp_path / "cache"), "built_dir": str(tmp_path / "built"),
        "tweaks_dir": str(tmp_path / "tweaks"),
        "apps": {"example": {"bundle_id": "com.example.app", "delivery": "livecontainer"}},
    }))
    from graft_ipa.config import load_config

    cli_mod._do_attach_tweak(load_config(cfg_path), app_name="example", filename="theme.deb",
                             emitter=JsonEmitter())

    events = [json.loads(line) for line in capsys.readouterr().out.splitlines() if line.startswith("{")]
    warnings = [e["line"] for e in events if e["type"] == "log" and e.get("source") == "warning"]
    assert [w for w in warnings if w.startswith("Example Theme has nothing Graft can inject")]
    assert [e for e in events if e["type"] == "tweak-attached"], "attached all the same"


def test_a_build_says_it_before_cyan_runs(tmp_path: Path, capsys) -> None:
    """In the build's log, so a green build no longer hides it."""
    from unittest.mock import MagicMock, patch

    from graft_ipa.build_log import BuildLog
    from graft_ipa.errors import CyanError, GraftError
    from graft_ipa.ipa_cache import CachedIPA

    from .appstore_fakes import make_ipa

    t = _deb(tmp_path / "tweaks" / "theme.deb", "Example Theme", ["Library/Themes/T.theme/Info.plist"])
    cfg = _cfg(tmp_path, [t])
    ipa = make_ipa(cfg.cache_dir / "com.example.app_1.0.ipa", version="1.0")
    with patch.object(cli_mod, "run_all_checks", return_value=[]), \
         patch.object(cli_mod, "acquire_ipa", MagicMock(return_value=CachedIPA(ipa, "com.example.app", "1.0"))), \
         patch.object(cli_mod, "run_cyan", MagicMock(side_effect=CyanError("cyan reached"))), \
         pytest.raises(GraftError):
        cli_mod._build_one(cfg=cfg, log=BuildLog(tmp_path / "log.sqlite"), app_name="example",
                           dry_run=True, skip_install=True, skip_decrypt_check=True, verbose=False,
                           device=None, emitter=JsonEmitter())

    events = [json.loads(line) for line in capsys.readouterr().out.splitlines() if line.startswith("{")]
    warnings = [e["line"] for e in events if e["type"] == "log" and e.get("source") == "warning"]
    assert any(w.startswith("Example Theme has nothing Graft can inject") for w in warnings)


def test_a_fifo_named_like_a_tweak_doesnt_hang_the_check(tmp_path: Path) -> None:
    """A tweak entry that isn't a regular file is skipped: opened, a FIFO
    blocks until something writes to it, and this ran before the build's own
    refusal of a tweak that isn't a file (`build_command`)."""
    import os
    import threading

    tweaks = tmp_path / "tweaks"
    tweaks.mkdir()
    os.mkfifo(tweaks / "pipe.deb")
    real = _deb(tweaks / "a.deb", "Alpha", [DYLIB.format("Alpha")])
    cfg = _cfg(tmp_path, ["pipe.deb", real])
    out: dict = {}

    worker = threading.Thread(
        target=lambda: out.setdefault("v", cyan_runner.injection_warnings(cfg, cfg.get_app("example"))),
        daemon=True,
    )
    worker.start()
    worker.join(10)
    if worker.is_alive():
        # Let the stuck open return, so the thread ends with the test.
        with open(tweaks / "pipe.deb", "wb"):
            pass
        pytest.fail("the check hung on a FIFO")
    assert out == {"v": []}
