from __future__ import annotations

from pathlib import Path

import pytest

from graft_ipa.trash import move_to_trash


def test_moves_the_file_into_the_trash_dir(tmp_path: Path) -> None:
    trash = tmp_path / "Trash"
    trash.mkdir()
    victim = tmp_path / "some-tweak.deb"
    victim.write_bytes(b"payload")

    dest = move_to_trash(victim, trash_dir=trash)

    assert dest == trash / "some-tweak.deb"
    assert dest.read_bytes() == b"payload"
    assert not victim.exists()


def test_uniquifies_on_collision_finder_style(tmp_path: Path) -> None:
    trash = tmp_path / "Trash"
    trash.mkdir()
    (trash / "some-tweak.deb").write_bytes(b"older")
    victim = tmp_path / "some-tweak.deb"
    victim.write_bytes(b"newer")

    dest = move_to_trash(victim, trash_dir=trash)

    assert dest == trash / "some-tweak 2.deb"
    assert dest.read_bytes() == b"newer"
    assert (trash / "some-tweak.deb").read_bytes() == b"older", "must not clobber the existing file"


def test_uniquifier_keeps_counting_past_two(tmp_path: Path) -> None:
    trash = tmp_path / "Trash"
    trash.mkdir()
    (trash / "some-tweak.deb").write_bytes(b"a")
    (trash / "some-tweak 2.deb").write_bytes(b"b")
    (trash / "some-tweak 3.deb").write_bytes(b"c")
    victim = tmp_path / "some-tweak.deb"
    victim.write_bytes(b"d")

    assert move_to_trash(victim, trash_dir=trash) == trash / "some-tweak 4.deb"


def test_handles_a_name_with_no_extension(tmp_path: Path) -> None:
    trash = tmp_path / "Trash"
    trash.mkdir()
    (trash / "README").write_bytes(b"old")
    victim = tmp_path / "README"
    victim.write_bytes(b"new")

    assert move_to_trash(victim, trash_dir=trash) == trash / "README 2"


def test_creates_the_trash_dir_when_absent(tmp_path: Path) -> None:
    trash = tmp_path / "Trash"  # deliberately not created
    victim = tmp_path / "some-tweak.deb"
    victim.write_bytes(b"payload")

    dest = move_to_trash(victim, trash_dir=trash)

    assert dest.exists()
    assert trash.is_dir()


def test_missing_source_raises(tmp_path: Path) -> None:
    trash = tmp_path / "Trash"
    trash.mkdir()
    with pytest.raises(FileNotFoundError):
        move_to_trash(tmp_path / "nope.deb", trash_dir=trash)


def test_defaults_to_the_users_trash(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("HOME", str(tmp_path))
    victim = tmp_path / "some-tweak.deb"
    victim.write_bytes(b"payload")
    assert move_to_trash(victim) == tmp_path / ".Trash" / "some-tweak.deb"


# --- the item's own volume, and no partial left behind (2.4.2) -----------------


def test_an_item_on_another_volume_goes_to_that_volumes_trash(tmp_path: Path) -> None:
    """Finder's rule: `<volume>/.Trashes/<uid>`. Moving it into ~/.Trash
    copied it onto the boot disk, which could fill it."""
    import os

    from graft_ipa import trash

    base = tmp_path.resolve()
    home = base / "home"
    volume = base / "Volumes" / "Big"
    item = volume / "cache" / "ipas" / "a.ipa"
    devices = {home: 1, base: 1, base / "Volumes": 1}

    def dev(path: Path) -> int:
        path = Path(path)
        return devices.get(path, 2 if path.is_relative_to(volume) else 1)

    assert trash.trash_dir_for(item, home=home, dev=dev) == volume / ".Trashes" / str(os.getuid())


def test_an_item_on_the_home_volume_goes_to_the_home_trash(tmp_path: Path) -> None:
    from graft_ipa import trash

    home = tmp_path / "home"
    assert trash.trash_dir_for(tmp_path / "x" / "a.ipa", home=home, dev=lambda _p: 1) == home / ".Trash"


def test_a_volume_trash_that_cant_be_made_falls_back_to_the_home_trash(tmp_path: Path, monkeypatch) -> None:
    from graft_ipa import trash

    victim = tmp_path / "a.ipa"
    victim.write_bytes(b"x")
    home_trash = tmp_path / "home" / ".Trash"
    unwritable = tmp_path / "ro"
    unwritable.mkdir()
    unwritable.chmod(0o500)
    try:
        monkeypatch.setattr(trash, "trash_dir_for", lambda path: unwritable / ".Trashes" / "501")
        monkeypatch.setattr(trash, "default_trash_dir", lambda: home_trash)

        dest = trash.move_to_trash(victim)
    finally:
        unwritable.chmod(0o700)

    assert dest == home_trash / "a.ipa"


def test_a_copy_that_runs_out_of_space_leaves_no_partial(tmp_path: Path, monkeypatch) -> None:
    """Across volumes the move is a copy then a delete. One that fails part
    way (ENOSPC) left a truncated file in the Trash; the original stays,
    whole, and the partial goes."""
    import errno
    import os
    import shutil


    victim = tmp_path / "a.ipa"
    victim.write_bytes(b"payload" * 100)
    destination = tmp_path / "Trash"

    def cross_device(src, dst):
        raise OSError(errno.EXDEV, "Cross-device link")

    def fills_up(src, dst, **_):
        Path(dst).write_bytes(b"pay")
        raise OSError(errno.ENOSPC, "No space left on device")

    monkeypatch.setattr(os, "rename", cross_device)
    monkeypatch.setattr(shutil, "copy2", fills_up)

    with pytest.raises(OSError) as raised:
        move_to_trash(victim, trash_dir=destination)

    assert raised.value.errno == errno.ENOSPC
    assert list(destination.iterdir()) == [], "a truncated copy was left in the Trash"
    assert victim.read_bytes() == b"payload" * 100


def test_a_folder_copy_that_fails_leaves_no_partial(tmp_path: Path, monkeypatch) -> None:
    import errno
    import os
    import shutil

    victim = tmp_path / "built"
    victim.mkdir()
    (victim / "a.ipa").write_bytes(b"x")
    destination = tmp_path / "Trash"

    def cross_device(src, dst):
        raise OSError(errno.EXDEV, "Cross-device link")

    def fills_up(src, dst, **_):
        Path(dst).mkdir(parents=True)
        (Path(dst) / "a.ipa").write_bytes(b"")
        raise OSError(errno.ENOSPC, "No space left on device")

    monkeypatch.setattr(os, "rename", cross_device)
    monkeypatch.setattr(shutil, "copytree", fills_up)

    with pytest.raises(OSError):
        move_to_trash(victim, trash_dir=destination)

    assert list(destination.iterdir()) == []
    assert (victim / "a.ipa").read_bytes() == b"x"


def test_a_cross_volume_move_that_works_removes_the_original(tmp_path: Path, monkeypatch) -> None:
    import errno
    import os

    victim = tmp_path / "a.ipa"
    victim.write_bytes(b"payload")

    def cross_device(src, dst):
        raise OSError(errno.EXDEV, "Cross-device link")

    monkeypatch.setattr(os, "rename", cross_device)

    dest = move_to_trash(victim, trash_dir=tmp_path / "Trash")

    assert dest.read_bytes() == b"payload"
    assert not victim.exists()


def test_without_a_trash_dir_the_items_own_volumes_trash_is_used(tmp_path: Path, monkeypatch) -> None:
    from graft_ipa import trash

    victim = tmp_path / "a.ipa"
    victim.write_bytes(b"x")
    volume_trash = tmp_path / ".Trashes" / "501"
    seen: list[Path] = []
    monkeypatch.setattr(trash, "trash_dir_for", lambda path: seen.append(path) or volume_trash)
    monkeypatch.setattr(trash, "default_trash_dir", lambda: pytest.fail("used the home Trash"))

    assert trash.move_to_trash(victim) == volume_trash / "a.ipa"
    assert seen == [victim]


# --- behind a symlinked folder, and on a network volume (2.4.2 review) ----------


def test_an_item_behind_a_symlinked_folder_goes_to_its_volumes_trash(tmp_path: Path) -> None:
    """`built -> /Volumes/Ext/graft-built`: the walk up was on the path as
    written, with a device read that follows links, so the "volume root"
    was the link itself and items went to a hidden `built/.Trashes/<uid>`,
    never freed. The volume is the one the folder really is on."""
    import os

    from graft_ipa import trash

    base = tmp_path.resolve()
    home = base / "home"
    home.mkdir()
    ext = base / "Ext"
    (ext / "graft-built").mkdir(parents=True)
    (base / "cache").mkdir()
    built = base / "cache" / "built"
    built.symlink_to(ext / "graft-built")
    item = built / "a.ipa"
    item.write_bytes(b"x")

    def dev(path: Path) -> int:
        # os.stat's answer: links followed.
        return 2 if Path(os.path.realpath(path)).is_relative_to(ext) else 1

    assert trash.trash_dir_for(item, home=home, dev=dev) == ext / ".Trashes" / str(os.getuid())


def test_a_symlinked_item_itself_moves_as_a_link(tmp_path: Path) -> None:
    """What's trashed is the link, not what it points at."""
    target = tmp_path / "real.ipa"
    target.write_bytes(b"x")
    link = tmp_path / "a.ipa"
    link.symlink_to(target)

    dest = move_to_trash(link, trash_dir=tmp_path / "Trash")

    assert dest.is_symlink() and target.read_bytes() == b"x"


def test_an_item_on_a_network_volume_goes_to_the_home_trash(tmp_path: Path) -> None:
    """Finder keeps no Trash on a network volume (SMB, NFS, AFP, WebDAV)."""
    from graft_ipa import trash

    base = tmp_path.resolve()
    home = base / "home"
    share = base / "share"

    def dev(path: Path) -> int:
        return 2 if Path(path).is_relative_to(share) else 1

    seen: list[Path] = []

    def network(root: Path) -> bool:
        seen.append(root)
        return True

    got = trash.trash_dir_for(share / "ipas" / "a.ipa", home=home, dev=dev, is_network=network)
    assert got == home / ".Trash"
    assert seen == [share]


def test_the_network_check_reads_the_filesystem_type(tmp_path: Path) -> None:
    from graft_ipa import trash

    assert trash.is_network_filesystem(tmp_path) is False, "a local volume"
    assert trash.NETWORK_FILESYSTEMS >= {"smbfs", "nfs", "afpfs", "webdav"}
