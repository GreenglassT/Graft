"""`devices_seen`: what Graft last saw of each device, in the state folder.

A cache, so every way it can be wrong reads as "not seen": a file Graft
didn't write, a fact of the wrong type, a link planted at its path, a state
folder that can't be written.
"""

from __future__ import annotations

import json
import os
from pathlib import Path

import pytest

from graft_ipa import devices_seen

UDID = "00008030-0000000000000001"
OTHER = "00008030-0000000000000002"


def test_a_fact_round_trips(tmp_path: Path) -> None:
    devices_seen.remember(tmp_path, UDID, developer_mode=False)

    assert devices_seen.seen(tmp_path, UDID) == {"developer_mode": False}
    assert devices_seen.load(tmp_path) == {UDID: {"developer_mode": False}}


def test_nothing_remembered_is_an_empty_answer(tmp_path: Path) -> None:
    assert devices_seen.load(tmp_path) == {}
    assert devices_seen.seen(tmp_path, UDID) == {}
    assert not devices_seen.path(tmp_path).exists()


def test_no_answer_leaves_the_last_one(tmp_path: Path) -> None:
    devices_seen.remember(tmp_path, UDID, developer_mode=True)
    devices_seen.remember(tmp_path, UDID, developer_mode=None)

    assert devices_seen.seen(tmp_path, UDID) == {"developer_mode": True}


def test_devices_are_kept_apart(tmp_path: Path) -> None:
    devices_seen.remember(tmp_path, UDID, developer_mode=True)
    devices_seen.remember(tmp_path, OTHER, developer_mode=False)

    assert devices_seen.load(tmp_path) == {
        UDID: {"developer_mode": True},
        OTHER: {"developer_mode": False},
    }


def test_an_unchanged_fact_writes_nothing(tmp_path: Path) -> None:
    devices_seen.remember(tmp_path, UDID, developer_mode=True)
    file = devices_seen.path(tmp_path)
    old = file.stat().st_mtime_ns - 10**9
    os.utime(file, ns=(old, old))

    devices_seen.remember(tmp_path, UDID, developer_mode=True)

    assert file.stat().st_mtime_ns == old


def test_the_file_is_the_users_alone(tmp_path: Path) -> None:
    devices_seen.remember(tmp_path, UDID, developer_mode=True)

    assert devices_seen.path(tmp_path).stat().st_mode & 0o777 == 0o600


@pytest.mark.parametrize("body", [
    "not json",
    "[]",
    '{"format": 2, "devices": {}}',
    '{"format": 1, "devices": []}',
    '{"format": 1}',
])
def test_a_file_graft_did_not_write_reads_as_nothing(tmp_path: Path, body: str) -> None:
    devices_seen.path(tmp_path).write_text(body)

    assert devices_seen.load(tmp_path) == {}


def test_a_fact_of_the_wrong_type_or_name_is_dropped(tmp_path: Path) -> None:
    devices_seen.path(tmp_path).write_text(json.dumps({"format": 1, "devices": {
        UDID: {"developer_mode": "yes"},
        OTHER: {"developer_mode": False, "unknown": 1},
        "": {"developer_mode": True},
    }}))

    assert devices_seen.load(tmp_path) == {OTHER: {"developer_mode": False}}


def test_a_link_at_the_path_is_neither_read_nor_written_through(tmp_path: Path) -> None:
    target = tmp_path / "elsewhere.json"
    target.write_text(json.dumps({"format": 1, "devices": {UDID: {"developer_mode": True}}}))
    devices_seen.path(tmp_path).symlink_to(target)

    assert devices_seen.load(tmp_path) == {}
    devices_seen.remember(tmp_path, OTHER, developer_mode=False)

    assert json.loads(target.read_text())["devices"] == {UDID: {"developer_mode": True}}
    assert not devices_seen.path(tmp_path).is_symlink()
    assert devices_seen.load(tmp_path) == {OTHER: {"developer_mode": False}}


def test_a_file_too_big_to_be_graft_s_is_nothing(tmp_path: Path) -> None:
    devices_seen.path(tmp_path).write_text(" " * (300 * 1024) + "{}")

    assert devices_seen.load(tmp_path) == {}


def test_an_unknown_fact_is_a_programming_error(tmp_path: Path) -> None:
    with pytest.raises(ValueError, match="color"):
        devices_seen.remember(tmp_path, UDID, color="blue")


def test_a_state_folder_that_cannot_be_written_is_not_an_error(tmp_path: Path) -> None:
    not_a_folder = tmp_path / "file"
    not_a_folder.write_text("x")

    devices_seen.remember(not_a_folder, UDID, developer_mode=True)

    assert devices_seen.load(not_a_folder) == {}


# --- two writers at once (2.3.3 queue) -------------------------------------------


@pytest.mark.parametrize("which", ["remember", "forget_others"])
def test_a_second_writer_waits_for_the_first_and_neither_change_is_lost(
    tmp_path: Path, which: str
) -> None:
    """A read, a change and a write each, as `update_refusals` and
    `playcover_handoff` were: unlocked, the app's `--devices` and
    `--device-info` at once each wrote what it read, and the second dropped
    the first's fact."""
    import fcntl
    import threading
    import time

    devices_seen.remember(tmp_path, UDID, developer_mode=True)
    devices_seen.remember(tmp_path, OTHER, developer_mode=False)
    if which == "remember":
        write = lambda: devices_seen.remember(tmp_path, UDID, name="iPad")  # noqa: E731
        expected = {UDID: {"developer_mode": True, "name": "iPad"}, OTHER: {"developer_mode": False}}
    else:
        write = lambda: devices_seen.forget_others(tmp_path, {UDID})  # noqa: E731
        expected = {UDID: {"developer_mode": True}}
    file = devices_seen.path(tmp_path)
    before = file.read_bytes()
    lock = os.open(tmp_path / f"{devices_seen.FILE}.lock", os.O_RDWR | os.O_CREAT, 0o600)
    fcntl.flock(lock, fcntl.LOCK_EX)
    try:
        writer = threading.Thread(target=write)
        writer.start()
        time.sleep(0.3)
        assert file.read_bytes() == before, "it wrote while another writer held the lock"
    finally:
        fcntl.flock(lock, fcntl.LOCK_UN)
        os.close(lock)
    writer.join(5)

    assert devices_seen.load(tmp_path) == expected


def test_known_udid_maps_a_service_name_to_the_device_remembered_by_its_mac(tmp_path: Path) -> None:
    devices_seen.remember(tmp_path, "0000XXXX-XXXXXXXXXXXXXX01", wifi_mac="02:00:00:00:00:01")
    name = "02:00:00:00:00:01@fe80::ff:fe00:1"

    assert devices_seen.known_udid(tmp_path, name) == "0000XXXX-XXXXXXXXXXXXXX01"
    # No one remembered, a UDID, and a name nothing matches stay as listed.
    assert devices_seen.known_udid(tmp_path, "02:00:00:00:00:09@fe80::1") == "02:00:00:00:00:09@fe80::1"
    assert devices_seen.known_udid(tmp_path, "0000XXXX-XXXXXXXXXXXXXX02") == "0000XXXX-XXXXXXXXXXXXXX02"
