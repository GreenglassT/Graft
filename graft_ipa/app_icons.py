"""The icons chosen in Edit App: Graft's own PNG copy of each, in
`<data dir>/icons/`, so a build keeps working after the original is moved or
deleted (the owner's decision 4, spec §8).

A copy is named `<app>-<first 8 hex of its SHA-256>.png` and written 0600
through `data_dirs.private_write`. config.yaml names only that file
(`cyan.icon`); `path_of` is the one way from the name to the file, and
refuses a name that could point anywhere else.

Pillow is imported only to read an image. Graft.app's Python has it
(`bundle/requirements.lock`); a pipx install may not, and `--icon` then says
so. cyan's own `-k` needs it too (spec §2).
"""

from __future__ import annotations

import hashlib
import io
import re
import time
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from . import data_dirs
from .errors import NOT_LET_READ, ConfigError, not_let_read_hint

DIRNAME = "icons"
MIN_PIXELS = 180
MAX_PIXELS = 4096
MAX_BYTES = 20 * 1024 * 1024
TRANSPARENT_WARNING = "Transparent parts show black on the Home Screen."
NOT_AN_IMAGE = "Graft can use a PNG or JPEG."

#: How long a copy no app names is kept before `sweep` takes it: a build
#: that loaded config.yaml before the icon changed still passes the old copy
#: to cyan, and must find it.
SWEEP_GRACE = 24 * 60 * 60

_NAME = re.compile(r"[A-Za-z0-9_-][A-Za-z0-9._-]*\.png")


def icons_dir() -> Path:
    return data_dirs.data_dir() / DIRNAME


def is_icon_name(name: str) -> bool:
    return bool(_NAME.fullmatch(name)) and ".." not in name


def path_of(name: str) -> Path:
    if not is_icon_name(name):
        raise ConfigError(f"{name!r} isn't the name of an icon file Graft wrote")
    return icons_dir() / name


@dataclass(frozen=True)
class StoredIcon:
    name: str
    path: Path
    #: Some of it isn't opaque: the warning `TRANSPARENT_WARNING`.
    transparent: bool


def store(source: Path, app: str) -> StoredIcon:
    """Check `source` (square, a PNG or JPEG, 180 to 4096 px, under 20 MB)
    and write Graft's PNG copy of it. Nothing is written for a refusal."""
    image = _open(_read(source))
    png, transparent = _as_png(image)
    name = f"{_safe(app)}-{hashlib.sha256(png).hexdigest()[:8]}.png"
    folder = icons_dir()
    folder.mkdir(parents=True, exist_ok=True)
    folder.chmod(0o700)
    data_dirs.private_write(png, folder / name)
    # Chosen again: no longer let go of, whoever did (`release`).
    (folder / (name + RELEASED)).unlink(missing_ok=True)
    return StoredIcon(name=name, path=folder / name, transparent=transparent)


#: The marker beside a copy an app stopped naming (`release`).
RELEASED = ".released"


def release(name: str | None) -> None:
    """Mark the copy `name` as let go of, now: a save gave its app another
    icon or none, or the app was removed. `sweep` deletes it only through this
    marker, a grace after it, so a build that loaded the config earlier keeps
    its copy, and a copy no config let go of (another config's: the folder is
    shared) is never swept."""
    if not name or not is_icon_name(name) or not (icons_dir() / name).is_file():
        return
    data_dirs.private_write(b"", icons_dir() / (name + RELEASED))


def sweep(referenced: Iterable[str | None], *, grace: float = SWEEP_GRACE,
          now: float | None = None) -> None:
    """Delete the copies let go of (`release`) more than `grace` seconds ago
    that no app in `referenced` names now. A released copy that is named
    again only loses its marker. Names compare without case, as APFS does,
    and two apps whose names map alike (`_safe`) can share one copy."""
    folder = icons_dir()
    if not folder.is_dir():
        return
    keep = {name.casefold() for name in referenced if name}
    cutoff = (time.time() if now is None else now) - grace
    for marker in folder.iterdir():
        if not marker.name.endswith(RELEASED):
            continue
        name = marker.name[: -len(RELEASED)]
        if not is_icon_name(name):
            continue
        try:
            if name.casefold() in keep:
                marker.unlink()
                continue
            if marker.stat().st_mtime >= cutoff:
                continue
            copy = folder / name
            if copy.is_file() and not copy.is_symlink():
                copy.unlink()
            marker.unlink()
        except OSError:
            pass


def _safe(app: str) -> str:
    return re.sub(r"[^A-Za-z0-9_-]", "_", app) or "app"


def _read(source: Path) -> bytes:
    shown = str(source)
    try:
        if not source.is_file():
            raise ConfigError(f"{shown} isn't a file")
        if source.stat().st_size > MAX_BYTES:
            raise ConfigError("That image is too large: Graft takes one under 20 MB.")
        return source.read_bytes()
    except OSError as e:
        if e.errno in NOT_LET_READ:
            raise ConfigError(f"couldn't read {shown}", hint=not_let_read_hint(shown, e.errno)) from None
        raise ConfigError(f"couldn't read {shown}: {e.strerror or e}") from None


def _open(data: bytes) -> Any:
    try:
        from PIL import Image
    except ImportError:
        raise ConfigError(
            "Graft can't read images here: this graft's Python has no Pillow",
            hint="Graft.app's own graft can; or install Pillow where this graft runs",
        ) from None
    try:
        image = Image.open(io.BytesIO(data))
        fmt, (width, height) = image.format, image.size
    except Image.DecompressionBombError:
        raise ConfigError(_too_large()) from None
    except Exception:  # not an image Pillow knows, or a truncated header
        raise ConfigError(NOT_AN_IMAGE) from None
    if fmt not in ("PNG", "JPEG"):
        raise ConfigError(NOT_AN_IMAGE)
    if width != height:
        raise ConfigError(f"That image isn't square ({width} × {height}).")
    if width < MIN_PIXELS:
        raise ConfigError(
            f"That image is too small: it needs at least {MIN_PIXELS} by {MIN_PIXELS} pixels.")
    if width > MAX_PIXELS:
        raise ConfigError(_too_large())
    return image


def _too_large() -> str:
    return f"That image is too large: it can be at most {MAX_PIXELS} by {MAX_PIXELS} pixels."


def _as_png(image: Any) -> tuple[bytes, bool]:
    from PIL import ImageOps

    try:
        image.load()
    except Exception:  # a truncated body
        raise ConfigError(NOT_AN_IMAGE) from None
    # A camera's "turn me" (EXIF orientation) applied to the pixels: cyan
    # and iOS read pixels, not EXIF. A square stays square.
    try:
        image = ImageOps.exif_transpose(image)
    except Exception:  # EXIF Pillow can't read: the pixels as they are
        pass
    has_alpha = image.mode in ("RGBA", "LA", "PA") or "transparency" in image.info
    converted = image.convert("RGBA" if has_alpha else "RGB")
    transparent = has_alpha and converted.getchannel("A").getextrema()[0] < 255
    out = io.BytesIO()
    converted.save(out, "PNG")
    return out.getvalue(), transparent
