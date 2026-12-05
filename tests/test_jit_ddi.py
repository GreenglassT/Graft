"""Apple's developer disk image (phone test T2): pinned to a commit and a
SHA-256 per file, kept in Graft's data folder, checked every time it's used,
and downloaded only when a file is missing or bad. No network: the fetch is
a stand-in (the real one is `ddi._fetch`)."""

from __future__ import annotations

import hashlib
import re
from pathlib import Path

import pytest

from graft_ipa.jit import ddi, diagnose


@pytest.fixture
def data_home(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path / "data"))
    return tmp_path / "data" / "graft" / "ddi"


def _set(*contents: bytes) -> tuple[ddi.DdiSet, dict[str, bytes]]:
    """A small image set whose pins match `contents`, and the bytes by URL."""
    files = tuple(ddi.DdiFile(f"part{i}", len(c), hashlib.sha256(c).hexdigest())
                  for i, c in enumerate(contents))
    small = ddi.DdiSet("personalized", "TEST1", "Xcode_iOS_DDI_Personalized", files)
    return small, {ddi.url(small, f): c for f, c in zip(files, contents, strict=True)}


class Fetch:
    def __init__(self, served: dict[str, bytes]) -> None:
        self.served, self.asked = served, []

    def __call__(self, address: str, limit: int, on_bytes) -> bytes:
        self.asked.append(address)
        data = self.served[address]
        on_bytes(len(data))
        return data


def test_the_pins_are_a_commit_and_a_sha256_per_file() -> None:
    assert re.fullmatch(r"[0-9a-f]{40}", ddi.REF)
    for kind in (ddi.PERSONALIZED, ddi.CRYPTEX):
        assert kind.build == "27B52"
        for f in kind.files:
            assert re.fullmatch(r"[0-9a-f]{64}", f.sha256) and f.size > 0
            assert ddi.url(kind, f).startswith(
                f"https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/{ddi.REF}/PersonalizedImages/")
            assert "/main/" not in ddi.url(kind, f)
    assert [f.name for f in ddi.PERSONALIZED.files] == ["Image.dmg", "BuildManifest.plist",
                                                        "Image.dmg.trustcache"]
    assert 17_000_000 < ddi.PERSONALIZED.total < 19_000_000  # "about 18 MB"


@pytest.mark.parametrize("ios, kind, persists", [
    ("26.1", ddi.PERSONALIZED, "until-restart"),
    ("17.4", ddi.PERSONALIZED, "until-restart"),
    ("27.0", ddi.CRYPTEX, "until-removed"),
    ("27.1.2", ddi.CRYPTEX, "until-removed"),
    (None, ddi.PERSONALIZED, "until-restart"),
])
def test_which_image_and_how_long_it_stays(ios, kind, persists) -> None:
    assert ddi.set_for(ios) is kind and ddi.persists(ios) == persists


def test_missing_files_are_downloaded_into_the_data_folder_and_checked(data_home: Path) -> None:
    small, served = _set(b"image bytes", b"manifest bytes")
    fetch, said = Fetch(served), []
    where = ddi.local_files(small, fetch=fetch, progress=lambda *a: said.append(a))
    assert where == data_home / "TEST1" / "personalized"
    assert (where / "part0").read_bytes() == b"image bytes"
    assert (where / "part0").stat().st_mode & 0o777 == 0o600
    assert said[0] == ("download", 0, len(b"image bytes") + len(b"manifest bytes"))
    assert said[-1][1] == said[-1][2]


def test_a_cached_copy_is_used_offline(data_home: Path) -> None:
    small, served = _set(b"image bytes")
    ddi.local_files(small, fetch=Fetch(served))

    def offline(*_a):
        raise AssertionError("the image was downloaded again")

    said = []
    ddi.local_files(small, fetch=offline, progress=lambda *a: said.append(a))
    assert said == []  # no download phase at all


def test_a_cached_file_that_went_bad_is_fetched_again(data_home: Path) -> None:
    small, served = _set(b"image bytes")
    where = ddi.local_files(small, fetch=Fetch(served))
    (where / "part0").write_bytes(b"image bytez")
    fetch = Fetch(served)
    ddi.local_files(small, fetch=fetch)
    assert len(fetch.asked) == 1 and (where / "part0").read_bytes() == b"image bytes"


def test_a_download_that_isn_t_the_pinned_file_is_refused_and_not_kept(data_home: Path) -> None:
    small, served = _set(b"image bytes")
    served = {k: b"other bytes" for k in served}
    with pytest.raises(diagnose.JitError) as raised:
        ddi.local_files(small, fetch=Fetch(served))
    assert raised.value.failure == "ddi-checksum"
    assert not (data_home / "TEST1" / "personalized" / "part0").exists()


def test_a_short_download_is_a_failed_download_not_a_wrong_file(data_home: Path) -> None:
    small, served = _set(b"image bytes")
    served = {k: b"image" for k in served}
    with pytest.raises(diagnose.JitError) as raised:
        ddi.local_files(small, fetch=Fetch(served))
    assert raised.value.failure == "ddi-download-failed"  # not ddi-checksum: the file isn't wrong, it's short


def test_a_stop_stops_the_download_at_its_next_chunk(data_home: Path) -> None:
    import threading

    small, served = _set(b"image bytes")
    cancel = threading.Event()
    cancel.set()
    with pytest.raises(ddi.DownloadCancelled):
        ddi.local_files(small, fetch=Fetch(served), cancel=cancel)
    assert not (data_home / "TEST1" / "personalized" / "part0").exists()


def test_the_whole_download_has_a_deadline(data_home: Path) -> None:
    small, served = _set(b"image bytes")
    with pytest.raises(diagnose.JitError) as raised:
        ddi.local_files(small, fetch=Fetch(served), deadline=100.0, clock=lambda: 500.0)
    assert raised.value.failure == "ddi-download-failed"


def test_a_download_that_fails_says_this_mac_must_be_online(data_home: Path) -> None:
    small, _ = _set(b"image bytes")

    def down(*_a):
        raise ConnectionError("no route to host")

    with pytest.raises(diagnose.JitError) as raised:
        ddi.local_files(small, fetch=down)
    assert raised.value.failure == "ddi-download-failed" and "online" in raised.value.hint


def test_the_real_fetch_stops_past_the_pinned_size(monkeypatch) -> None:
    import requests

    class Response:
        def __enter__(self):
            return self

        def __exit__(self, *a):
            return None

        def raise_for_status(self):
            return None

        def iter_content(self, _n):
            yield b"x" * 600
            yield b"x" * 600

    seen = {}

    def get(address, **kwargs):
        seen.update(kwargs, address=address)
        return Response()

    monkeypatch.setattr(requests, "get", get)
    with pytest.raises(ValueError):
        ddi._fetch("https://example.invalid/Image.dmg", 1000, lambda _n: None)
    assert seen["timeout"] == (ddi.CONNECT_SECONDS, ddi.READ_SECONDS) and seen["stream"] is True
    assert seen["headers"]["User-Agent"].startswith("graft/")
