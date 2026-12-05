"""Two small per-device memories Open with JIT keeps in Graft's state
folder: where Graft put the disk image (`ddi`, which offers Remove), and
which apps asked for JIT on which device (`readiness`, a signal for where
the button goes). Read leniently: a file Graft didn't write reads as empty."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from .. import data_dirs


def read(path: Path) -> dict[str, dict[str, Any]]:
    data = data_dirs.read_small_json(path)
    if not isinstance(data, dict):
        return {}
    return {k: v for k, v in data.items() if isinstance(k, str) and isinstance(v, dict)}


def update(path: Path, udid: str, key: str, value: Any | None) -> None:
    """Set `key` for `udid` (None removes it), under the file's lock."""
    with data_dirs.locked(path):
        data = read(path)
        entry = dict(data.get(udid, {}))
        if value is None:
            entry.pop(key, None)
        else:
            entry[key] = value
        if entry:
            data[udid] = entry
        else:
            data.pop(udid, None)
        data_dirs.private_write((json.dumps(data, indent=1, sort_keys=True) + "\n").encode(), path)
