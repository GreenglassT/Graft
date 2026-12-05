"""Graft's own copy of an icon chosen in Edit App (spec §8, the owner's decision 4)."""

from __future__ import annotations

import re
import stat
import sys
import time
from pathlib import Path

import pytest

from graft_ipa import app_icons
from graft_ipa.errors import ConfigError

Image = pytest.importorskip("PIL.Image")


def _image(tmp_path: Path, size=(512, 512), mode="RGB", fmt="PNG", color=(10, 20, 30),
           name="icon.png") -> Path:
    path = tmp_path / name
    Image.new(mode, size, color).save(path, fmt)
    return path


def test_a_square_png_is_kept_as_a_private_png(tmp_path: Path) -> None:
    stored = app_icons.store(_image(tmp_path), "example")
    assert stored.path == app_icons.icons_dir() / stored.name
    assert re.fullmatch(r"example-[0-9a-f]{8}\.png", stored.name)
    assert stat.S_IMODE(stored.path.stat().st_mode) == 0o600
    assert stat.S_IMODE(app_icons.icons_dir().stat().st_mode) == 0o700
    with Image.open(stored.path) as img:
        assert (img.format, img.size) == ("PNG", (512, 512))
    assert stored.transparent is False


def test_a_jpeg_becomes_a_png(tmp_path: Path) -> None:
    stored = app_icons.store(_image(tmp_path, fmt="JPEG", name="icon.jpg"), "example")
    with Image.open(stored.path) as img:
        assert img.format == "PNG"


@pytest.mark.parametrize("fmt", ["PNG", "JPEG"])
def test_a_camera_rotation_is_applied_to_the_copy(tmp_path: Path, fmt: str) -> None:
    """An image whose EXIF says "turn me a quarter clockwise" (orientation
    6) is stored turned: cyan and iOS read pixels, not EXIF."""
    img = Image.new("RGB", (200, 200), (255, 0, 0))
    img.paste((0, 0, 255), (100, 0, 200, 200))  # red on the left, blue on the right
    exif = Image.Exif()
    exif[0x0112] = 6
    path = tmp_path / f"icon.{fmt.lower()}"
    img.save(path, fmt, exif=exif)
    stored = app_icons.store(path, "example")
    with Image.open(stored.path) as out:
        top, bottom = out.getpixel((100, 20)), out.getpixel((100, 180))
        assert 0x0112 not in out.getexif() or out.getexif()[0x0112] == 1
    assert top[0] > 200 and top[2] < 60, top
    assert bottom[2] > 200 and bottom[0] < 60, bottom


def test_the_same_image_is_the_same_name(tmp_path: Path) -> None:
    first = app_icons.store(_image(tmp_path), "example")
    again = app_icons.store(_image(tmp_path, name="copy.png"), "example")
    assert first.name == again.name


@pytest.mark.parametrize("size, message", [
    ((1200, 800), "That image isn't square (1200 × 800)."),
    ((100, 100), "That image is too small: it needs at least 180 by 180 pixels."),
])
def test_a_wrong_size_says_so(tmp_path: Path, size, message: str) -> None:
    with pytest.raises(ConfigError) as exc:
        app_icons.store(_image(tmp_path, size=size), "example")
    assert exc.value.message == message
    assert not app_icons.icons_dir().exists() or not any(app_icons.icons_dir().iterdir())


def test_a_large_image_says_so(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    assert app_icons.MAX_PIXELS == 4096
    monkeypatch.setattr(app_icons, "MAX_PIXELS", 300)
    with pytest.raises(ConfigError) as exc:
        app_icons.store(_image(tmp_path, size=(400, 400)), "example")
    assert exc.value.message == "That image is too large: it can be at most 300 by 300 pixels."


@pytest.mark.parametrize("make", [
    lambda p: _image(p, mode="P", fmt="GIF", color=1, name="icon.gif"),
    lambda p: (p / "icon.png").write_text("not an image") and p / "icon.png",
])
def test_anything_but_png_or_jpeg_is_refused(tmp_path: Path, make) -> None:
    with pytest.raises(ConfigError) as exc:
        app_icons.store(make(tmp_path), "example")
    assert exc.value.message == "Graft can use a PNG or JPEG."


def test_a_file_over_the_limit_is_refused_before_it_is_read(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    assert app_icons.MAX_BYTES == 20 * 1024 * 1024
    monkeypatch.setattr(app_icons, "MAX_BYTES", 100)
    with pytest.raises(ConfigError, match="under 20 MB"):
        app_icons.store(_image(tmp_path), "example")


def test_transparency_is_said(tmp_path: Path) -> None:
    clear = app_icons.store(_image(tmp_path, mode="RGBA", color=(0, 0, 0, 0)), "example")
    opaque = app_icons.store(
        _image(tmp_path, mode="RGBA", color=(1, 2, 3, 255), name="opaque.png"), "example")
    assert (clear.transparent, opaque.transparent) == (True, False)


@pytest.mark.parametrize("name", ["../x.png", "x.jpg", ".x.png", "a/b.png", "x..png"])
def test_a_name_that_could_point_elsewhere_is_refused(name: str) -> None:
    assert not app_icons.is_icon_name(name)
    with pytest.raises(ConfigError):
        app_icons.path_of(name)


def test_the_sweep_takes_only_copies_let_go_of_a_grace_ago_and_named_by_no_app(tmp_path: Path) -> None:
    named = app_icons.store(_image(tmp_path), "example")
    loose = app_icons.store(_image(tmp_path, color=(200, 0, 0)), "gone")
    never = app_icons.store(_image(tmp_path, color=(0, 200, 0)), "elsewhere")
    stranger = app_icons.icons_dir() / "notes.txt"
    stranger.write_text("not Graft's")
    app_icons.release(named.name)
    app_icons.release(loose.name)
    later = time.time() + app_icons.SWEEP_GRACE + 60

    app_icons.sweep([], now=time.time())
    assert loose.path.exists(), "inside the grace"
    app_icons.sweep([named.name.upper(), None], now=later)
    assert named.path.exists(), "named again, whatever its case"
    assert not (app_icons.icons_dir() / (named.name + app_icons.RELEASED)).exists(), "and not released any more"
    assert not loose.path.exists()
    assert never.path.exists(), "no config let it go"
    assert stranger.exists(), "not a name Graft writes"


def test_storing_a_released_copy_again_takes_back_its_release(tmp_path: Path) -> None:
    first = app_icons.store(_image(tmp_path), "example")
    app_icons.release(first.name)
    again = app_icons.store(_image(tmp_path), "example")
    assert again.name == first.name
    app_icons.sweep([], now=time.time() + app_icons.SWEEP_GRACE + 60)
    assert again.path.exists()


def test_without_pillow_it_says_so(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    path = _image(tmp_path)
    monkeypatch.setitem(sys.modules, "PIL", None)
    with pytest.raises(ConfigError) as exc:
        app_icons.store(path, "example")
    assert exc.value.message == "Graft can't read images here: this graft's Python has no Pillow"
