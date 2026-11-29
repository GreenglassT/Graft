"""A tweak's update comes only from the tweak's own source (2.3.1 A1).

The finding: the newest version of a package id was taken across every
configured repo and every repository canister.me indexes, and the SHA-256 only
proved the file matched its own row. Two canister rows for one id (a good 1.0,
an evil 9.9) picked the evil one's URL, and Update re-pointed every app using
the tweak at it, then built, signed and installed it.

Each check here goes through the real `canister_offers` (canister's rows and
repositories stood in for at `canister.get_packages` / `get_repository`) and
the real `repo_offers` (cached indexes on disk), so what's pinned is the
choice of source, not a stand-in for it.
"""

from __future__ import annotations

import hashlib
import os
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock

import pytest
import requests

from graft_ipa import canister, repo, tweak_sources, updates
from graft_ipa.tweak_sources import Source

from .test_tweak_source_records import write_deb

PID = "com.example.atweak"
GOOD = "https://good.example.com"
MIRROR = "https://mirror.example.com"
EVIL = "https://evil.example.com"


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class Canister:
    """canister.me's rows and repositories, and every request made of it."""

    def __init__(self, monkeypatch) -> None:
        self.rows: list[dict] = []
        self.uris: dict[str, str] = {}
        self.asked: list[str] = []
        self.repositories_asked: list[str] = []
        self.down = False
        monkeypatch.setattr(canister, "get_packages", self._packages)
        monkeypatch.setattr(canister, "get_repository", self._repository)

    def row(self, repository: str, version: str, sha256: str | None = "f" * 64,
            arch: str = "iphoneos-arm64", package: str = PID) -> None:
        self.rows.append({"package_id": package, "version": version, "repository_id": repository,
                          "package_filename": f"debs/{package}_{version}_{arch}.deb",
                          "sha256_hash": sha256})

    def _packages(self, package_id: str) -> list[canister.Package]:
        self.asked.append(package_id)
        if self.down:
            # What `canister._get` raises when nothing answers.
            raise canister.CanisterUnreachable("canister request failed: timed out")
        rows = [canister._to_package(r) for r in self.rows if r["package_id"] == package_id]
        if not rows:
            error = canister.CanisterError(f"package not found on canister: {package_id}")
            error.status = 404
            raise error
        return rows

    def _repository(self, repo_id: str) -> canister.Repository:
        self.repositories_asked.append(repo_id)
        return canister.Repository(repo_id=repo_id, name=repo_id, uri=self.uris[repo_id])


@pytest.fixture
def cdn(monkeypatch) -> Canister:
    return Canister(monkeypatch)


def make_cfg(tmp_path: Path, repos: tuple[str, ...] = ()) -> SimpleNamespace:
    return SimpleNamespace(state_dir=tmp_path / "state", tweaks_dir=tmp_path / "tweaks",
                           repos=[SimpleNamespace(url=u) for u in repos])


def library(cfg, name: str = "a-tweak.deb", version: str = "1.0", *, salt: str = "") -> dict:
    """One library file, and its `--tweaks` record."""
    write_deb(cfg.tweaks_dir / name, PID, version, salt=salt)
    return {"filename": name, "package_id": PID, "version": version}


def status_of(cfg, record: dict) -> updates.TweakStatus:
    (status,) = updates.statuses(cfg, [record])
    return status


def from_canister(cfg, repo_id: str, uri: str, name: str = "a-tweak.deb") -> None:
    """`name` was fetched from canister repository `repo_id` at `uri`."""
    tweak_sources.record(cfg.state_dir, cfg.tweaks_dir, name,
                         Source(tweak_sources.CANISTER, repo_id, uri), sha(cfg.tweaks_dir / name))


def cache_index(cfg, url: str, stanzas: str, *, age: float = 0) -> None:
    path = repo.cache_path(cfg.state_dir, repo.normalize_url(url))
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(stanzas)
    if age:
        then = path.stat().st_mtime - age
        os.utime(path, (then, then))


def stanza(version: str, sha256: str | None = "e" * 64, package: str = PID) -> str:
    text = f"Package: {package}\nVersion: {version}\nFilename: debs/{package}_{version}.deb\n"
    return text + (f"SHA256: {sha256}\n" if sha256 else "") + "\n"


# --- a recorded source --------------------------------------------------------


def test_a_higher_version_from_another_canister_repository_never_wins(tmp_path: Path, cdn: Canister):
    """The finding, as verified: good 1.0 and evil 9.9 for one id."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    tweak_sources.record(cfg.state_dir, cfg.tweaks_dir, "a-tweak.deb",
                         Source(tweak_sources.CANISTER, "good", GOOD), sha(cfg.tweaks_dir / "a-tweak.deb"))
    cdn.uris = {"good": GOOD, "evil": EVIL}
    cdn.row("good", "1.0")
    cdn.row("good", "1.1")
    cdn.row("evil", "9.9")

    status = status_of(cfg, record)

    assert status.available is not None
    assert status.available.version == "1.1"
    assert status.available.origin == Source(tweak_sources.CANISTER, "good", GOOD)
    assert [d.url for d in status.available.downloads] == [f"{GOOD}/debs/{PID}_1.1_iphoneos-arm64.deb"]
    assert status.available.verified


def test_a_recorded_repo_source_is_the_only_index_read(tmp_path: Path, cdn: Canister):
    """Another configured repo's higher version doesn't win either, and
    canister isn't asked at all: nothing it says could count."""
    cfg = make_cfg(tmp_path, (GOOD, EVIL))
    record = library(cfg)
    tweak_sources.record(cfg.state_dir, cfg.tweaks_dir, "a-tweak.deb",
                         Source(tweak_sources.REPO, GOOD, GOOD), sha(cfg.tweaks_dir / "a-tweak.deb"))
    cache_index(cfg, GOOD, stanza("1.0") + stanza("1.2"))
    cache_index(cfg, EVIL, stanza("9.9"))

    status = status_of(cfg, record)

    assert status.available is not None and status.available.version == "1.2"
    assert status.available.downloads[0].url == f"{GOOD}/debs/{PID}_1.2.deb"
    assert status.available.verified
    assert cdn.asked == []


def test_a_recorded_repo_whose_cache_is_stale_is_unchecked(tmp_path: Path, cdn: Canister):
    """It can't fall through to canister, as it did: that's another source."""
    cfg = make_cfg(tmp_path, (GOOD,))
    record = library(cfg)
    tweak_sources.record(cfg.state_dir, cfg.tweaks_dir, "a-tweak.deb",
                         Source(tweak_sources.REPO, GOOD, GOOD), sha(cfg.tweaks_dir / "a-tweak.deb"))
    cache_index(cfg, GOOD, stanza("1.2"), age=updates.CACHE_MAX_AGE + 60)
    cdn.uris = {"evil": EVIL}
    cdn.row("evil", "9.9")

    status = status_of(cfg, record)

    assert status.unchecked and status.available is None


def test_a_record_for_other_bytes_is_not_used(tmp_path: Path, cdn: Canister):
    """A file swapped by hand under the recorded name isn't the one fetched:
    its source is inferred afresh."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    tweak_sources.record(cfg.state_dir, cfg.tweaks_dir, "a-tweak.deb",
                         Source(tweak_sources.CANISTER, "good", GOOD), sha(cfg.tweaks_dir / "a-tweak.deb"))
    record = library(cfg, salt="swapped")
    cdn.uris = {"good": GOOD}
    cdn.row("good", "1.1")

    status = status_of(cfg, record)

    assert status.available is not None and not status.available.verified
    assert status.available.unverified_reason == f"source unknown: {GOOD}"


# --- no record: inferred from the file's own hash ----------------------------


def test_a_library_from_before_inferrs_its_source_but_asks_once(tmp_path: Path, cdn: Canister):
    """The source is inferred from the file's own hash, and shown, but never
    verified by that: any index can list any hash, and a public build's
    hash is public (re-verify #1)."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    mine = sha(cfg.tweaks_dir / "a-tweak.deb")
    cdn.uris = {"good": GOOD, "evil": EVIL}
    cdn.row("good", "1.0", sha256=mine)
    cdn.row("good", "1.1")
    cdn.row("evil", "9.9")

    status = status_of(cfg, record)

    assert status.available is not None and status.available.version == "1.1"
    assert status.available.origin.id == "good"
    assert not status.available.verified
    assert status.available.unverified_reason == f"source not confirmed yet: {GOOD}"


def test_an_index_that_lists_the_file_s_hash_proves_nothing(tmp_path: Path, cdn: Canister):
    """The re-verify's probe: no record, and only evil lists the library
    file's hash, beside a 9.9. Shown, and never verified."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    cdn.uris = {"evil": EVIL}
    cdn.row("evil", "1.0", sha256=sha(cfg.tweaks_dir / "a-tweak.deb"))
    cdn.row("evil", "9.9")

    status = status_of(cfg, record)

    assert status.update_available and not status.available.verified
    assert status.available.unverified_reason == f"source not confirmed yet: {EVIL}"


def test_the_same_file_in_two_repositories_needs_a_confirmation(tmp_path: Path, cdn: Canister):
    """Ambiguous: it's shown with the candidate, and not verified."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    mine = sha(cfg.tweaks_dir / "a-tweak.deb")
    cdn.uris = {"good": GOOD, "mirror": MIRROR}
    cdn.row("good", "1.0", sha256=mine)
    cdn.row("mirror", "1.0", sha256=mine)
    cdn.row("good", "1.1")
    cdn.row("mirror", "1.3")

    status = status_of(cfg, record)

    assert status.available is not None and not status.available.verified
    # Chosen by order, never by who offers the higher version.
    assert status.available.origin.id == "good"
    assert status.available.unverified_reason == f"source unknown: {GOOD}"


def test_a_configured_repo_and_its_canister_listing_are_one_source(tmp_path: Path, cdn: Canister):
    cfg = make_cfg(tmp_path, (GOOD,))
    record = library(cfg)
    mine = sha(cfg.tweaks_dir / "a-tweak.deb")
    cache_index(cfg, GOOD, stanza("1.0", sha256=mine) + stanza("1.1"))
    cdn.uris = {"good": GOOD + "/"}
    cdn.row("good", "1.0", sha256=mine)
    cdn.row("good", "1.1")

    status = status_of(cfg, record)

    assert status.available is not None and not status.available.verified
    assert status.available.unverified_reason.startswith("source not confirmed yet: "), \
        "one source, though not confirmed: not \"unknown\""


def test_a_file_no_index_lists_is_from_an_unknown_source(tmp_path: Path, cdn: Canister):
    """Built locally, or the index dropped that build: whatever is offered
    needs the person's OK."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    cdn.uris = {"evil": EVIL}
    cdn.row("evil", "9.9")

    status = status_of(cfg, record)

    assert status.update_available
    assert not status.available.verified
    assert status.available.unverified_reason == f"source unknown: {EVIL}"


def test_without_canister_a_record_less_file_is_unchecked(tmp_path: Path, cdn: Canister):
    """The candidates can't all be known, so neither can the source."""
    cfg = make_cfg(tmp_path, (GOOD,))
    record = library(cfg)
    cache_index(cfg, GOOD, stanza("1.0", sha256=sha(cfg.tweaks_dir / "a-tweak.deb")) + stanza("1.1"))
    cdn.down = True

    status = status_of(cfg, record)

    assert status.unchecked and status.available is None


def test_a_recorded_repo_source_answers_with_canister_down(tmp_path: Path, cdn: Canister):
    cfg = make_cfg(tmp_path, (GOOD,))
    record = library(cfg)
    tweak_sources.record(cfg.state_dir, cfg.tweaks_dir, "a-tweak.deb",
                         Source(tweak_sources.REPO, GOOD, GOOD), sha(cfg.tweaks_dir / "a-tweak.deb"))
    cache_index(cfg, GOOD, stanza("1.1"))
    cdn.down = True

    status = status_of(cfg, record)

    assert not status.unchecked and status.update_available


# --- why a file is unchecked (2.4 F1) -----------------------------------------


def _from_repo(cfg, url: str = GOOD, name: str = "a-tweak.deb") -> None:
    tweak_sources.record(cfg.state_dir, cfg.tweaks_dir, name,
                         Source(tweak_sources.REPO, url, url), sha(cfg.tweaks_dir / name))


def test_a_stale_index_says_it_is_one(tmp_path: Path, cdn: Canister):
    """The revert's second finding (59501a79): unchecked because its repo's
    index is over a day old isn't a source that failed, and comparing such
    a tweak's answers dropped every mark offline. The status says which."""
    cfg = make_cfg(tmp_path, (GOOD,))
    record = library(cfg)
    _from_repo(cfg)
    cache_index(cfg, GOOD, stanza("1.2"), age=updates.CACHE_MAX_AGE + 60)

    status = status_of(cfg, record)

    assert (status.unchecked, status.stale_index, status.lookup_failed) == (True, True, False)


def test_a_stale_index_alone_listing_a_record_less_file_says_so_too(tmp_path: Path, cdn: Canister):
    """No record: canister answered (it lists nothing), and the one index
    with these bytes is past its age."""
    cfg = make_cfg(tmp_path, (GOOD,))
    record = library(cfg)
    cache_index(cfg, GOOD, stanza("1.0", sha256=sha(cfg.tweaks_dir / "a-tweak.deb")) + stanza("1.1"),
                age=updates.CACHE_MAX_AGE + 60)

    status = status_of(cfg, record)

    assert cdn.asked == [PID], "premise: canister was asked, and answered"
    assert (status.unchecked, status.stale_index, status.lookup_failed) == (True, True, False)


@pytest.mark.parametrize("recorded", [True, False], ids=["recorded", "record-less"])
def test_canister_down_is_no_stale_index(tmp_path: Path, cdn: Canister, recorded: bool):
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    if recorded:
        from_canister(cfg, "good", GOOD)
    cdn.down = True

    status = status_of(cfg, record)

    assert (status.unchecked, status.stale_index, status.lookup_failed) == (True, False, True)


def test_a_fresh_index_is_no_stale_index(tmp_path: Path, cdn: Canister):
    cfg = make_cfg(tmp_path, (GOOD,))
    record = library(cfg)
    _from_repo(cfg)
    cache_index(cfg, GOOD, stanza("1.2"))

    status = status_of(cfg, record)

    assert status.update_available and not status.stale_index


def test_a_recorded_canister_repository_that_moved_is_unverified(tmp_path: Path, cdn: Canister):
    """Matched by id, its URI is compared too: a re-registered domain, or a
    canister that says the repository is somewhere else now, isn't the
    source that was recorded (re-verify #3)."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    tweak_sources.record(cfg.state_dir, cfg.tweaks_dir, "a-tweak.deb",
                         Source(tweak_sources.CANISTER, "good", GOOD), sha(cfg.tweaks_dir / "a-tweak.deb"))
    cdn.uris = {"good": EVIL}
    cdn.row("good", "1.1")

    status = status_of(cfg, record)

    assert status.update_available and not status.available.verified
    assert status.available.unverified_reason == f"its source moved from {GOOD} to {EVIL}"


def test_the_same_uri_written_another_way_has_not_moved(tmp_path: Path, cdn: Canister):
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    tweak_sources.record(cfg.state_dir, cfg.tweaks_dir, "a-tweak.deb",
                         Source(tweak_sources.CANISTER, "good", GOOD), sha(cfg.tweaks_dir / "a-tweak.deb"))
    cdn.uris = {"good": GOOD.upper().replace("HTTPS", "https") + "/"}
    cdn.row("good", "1.1")

    assert status_of(cfg, record).available.verified


# --- verified, or not ----------------------------------------------------------


def test_an_http_source_is_unverified(tmp_path: Path, cdn: Canister):
    plain = "http://plain.example.com"
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    from_canister(cfg, "plain", plain)
    cdn.uris = {"plain": plain}
    cdn.row("plain", "1.1")

    status = status_of(cfg, record)

    assert status.update_available and not status.available.verified
    assert status.available.unverified_reason == f"{plain} doesn't use HTTPS"


def test_an_http_repo_is_unverified(tmp_path: Path, cdn: Canister):
    plain = "http://plain.example.com"
    cfg = make_cfg(tmp_path, (plain,))
    record = library(cfg)
    tweak_sources.record(cfg.state_dir, cfg.tweaks_dir, "a-tweak.deb",
                         Source(tweak_sources.REPO, plain, plain), sha(cfg.tweaks_dir / "a-tweak.deb"))
    cache_index(cfg, plain, stanza("1.1"))

    status = status_of(cfg, record)

    assert status.update_available and not status.available.verified
    assert "HTTPS" in status.available.unverified_reason


def test_a_version_with_no_published_hash_is_unverified(tmp_path: Path, cdn: Canister):
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    from_canister(cfg, "good", GOOD)
    cdn.uris = {"good": GOOD}
    cdn.row("good", "1.1", sha256=None)

    status = status_of(cfg, record)

    assert status.update_available and not status.available.verified
    assert status.available.unverified_reason == f"{GOOD} lists no checksum for 1.1"


def test_builds_without_a_hash_are_left_out_when_one_has_it(tmp_path: Path, cdn: Canister):
    """A verified update downloads only builds it can check."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    from_canister(cfg, "good", GOOD)
    cdn.uris = {"good": GOOD}
    cdn.row("good", "1.1", sha256=None, arch="iphoneos-arm64")
    cdn.row("good", "1.1", sha256="a" * 64, arch="iphoneos-arm")

    status = status_of(cfg, record)

    assert status.available.verified
    assert [d.sha256 for d in status.available.downloads] == ["a" * 64]


# --- the lookups ----------------------------------------------------------------


def test_canister_is_asked_once_per_package_and_repository(tmp_path: Path, cdn: Canister):
    cfg = make_cfg(tmp_path)
    first = library(cfg, "a.deb")
    second = library(cfg, "b.deb", "1.0-jailed")
    cdn.uris = {"good": GOOD}
    cdn.row("good", "1.0", sha256=sha(cfg.tweaks_dir / "a.deb"))
    cdn.row("good", "1.1")

    results = updates.statuses(cfg, [first, second])

    assert cdn.asked == [PID]
    assert cdn.repositories_asked == ["good"]
    assert [r.filename for r in results] == ["a.deb", "b.deb"]


def test_a_package_canister_doesn_t_list_is_checked_not_unchecked(tmp_path: Path, cdn: Canister):
    cfg = make_cfg(tmp_path)
    status = status_of(cfg, library(cfg))
    assert not status.unchecked and status.available is None


def test_the_event_names_the_source_and_whether_it_s_verified(tmp_path: Path, cdn: Canister):
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    cdn.uris = {"evil": EVIL}
    cdn.row("evil", "9.9")

    status = status_of(cfg, record)
    event = updates.as_event(status)

    assert event == {
        "filename": "a-tweak.deb", "package_id": PID, "installed": "1.0", "latest": "9.9",
        "source": EVIL, "update_available": True, "unchecked": False,
        "verified": False, "unverified_reason": f"source unknown: {EVIL}",
        # What `--trust-tweak` takes to confirm exactly this update.
        "confirm_key": updates.confirm_key("a-tweak.deb", status.available),
    }


# --- what canister.me's answer means for the check (2.4 F1) ---------------------
#
# Through the real `canister._get`, stood in for at `requests.get`: what's
# pinned is how each kind of answer is read, not a stand-in's word for it.

#: A 200 whose body isn't JSON.
NOT_JSON = object()
#: canister.me's rows for `PID`: one build, from a repository it may not have.
OLD_ROWS = {"data": [{"package_id": PID, "version": "1.1", "repository_id": "oldrepo",
                      "package_filename": f"debs/{PID}_1.1_iphoneos-arm64.deb",
                      "sha256_hash": "f" * 64}]}


def _reply(status: int = 200, *, json=None, text: str | None = None, headers: dict | None = None):
    """One response, as requests gives it: `json`, a JSON body; `text`, a
    body that isn't JSON, whose `.json()` raises what requests raises."""
    resp = MagicMock()
    resp.status_code = status
    resp.headers = requests.structures.CaseInsensitiveDict(headers or {})
    if text is not None:
        resp.text = text
        resp.json.side_effect = requests.exceptions.JSONDecodeError("Expecting value", text, 0)
    else:
        resp.text = "" if json is None else repr(json)
        resp.json.return_value = json
    return resp


def _healthy(repo_id: str, uri: str = GOOD) -> dict:
    """A repository canister.me has: its JSON body."""
    return {"data": {"id": repo_id, "name": repo_id, "uri": uri}}


def _answers(monkeypatch, *, package, repository=None, repositories: dict | None = None) -> list[str]:
    """canister.me at `requests.get`. `package` is what the package's endpoint
    gives; `repositories`, by id, what each repository's does (`repository`
    is "oldrepo"'s). Each is an exception to raise, a status (with a JSON
    error body, as canister's own), a 200's JSON body, `NOT_JSON`, or a
    `_reply`. Returns the URLs asked, in order: a request for anything else
    is recorded and answered 599, so a test that asks for it doesn't pass by
    accident."""
    asked: list[str] = []
    by_id = dict(repositories or {})
    if repository is not None:
        by_id["oldrepo"] = repository

    def respond(spec):
        if isinstance(spec, BaseException):
            raise spec
        if isinstance(spec, MagicMock):
            return spec
        if spec is NOT_JSON:
            return _reply(200, text="<html><body>Just a moment...</body></html>")
        if isinstance(spec, int):
            return _reply(spec, json={"status": spec, "message": "canister.me's own error"})
        return _reply(200, json=spec)

    def get(url, *_args, **_kwargs):
        asked.append(url)
        for repo_id, spec in by_id.items():
            if url.endswith(f"/jailbreak/repository/{repo_id}"):
                return respond(spec)
        if url.endswith(f"/jailbreak/package/{PID}"):
            return respond(package)
        return respond(599)

    monkeypatch.setattr(requests, "get", get)
    return asked


def test_a_repository_canister_no_longer_has_is_a_lookup_error(tmp_path: Path, monkeypatch):
    """2.4 F1: a delisted repository's 404, from the repository a package's
    rows name, read as "couldn't be asked" on every check, so a mark kept
    over it would stand forever. canister.me answered, and the answer is
    the same next time: its own reason, said for the person."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    from_canister(cfg, "oldrepo", GOOD)
    asked = _answers(monkeypatch, package=OLD_ROWS, repository=404)

    status = status_of(cfg, record)

    assert [u.rsplit("/v2", 1)[1] for u in asked] == [f"/jailbreak/package/{PID}",
                                                       "/jailbreak/repository/oldrepo"]
    assert status.unchecked and status.available is None, "premise: nothing it could say"
    assert (status.lookup_failed, status.stale_index) == (False, False)
    assert status.lookup_error == "canister.me no longer has the repository oldrepo"


def _two_rows(*, good: str = "a" * 64, gone: str = "b" * 64, gone_id: str = "zzgone") -> dict:
    """canister.me's rows for `PID` from two repositories: "good" (1.2), which
    it has, and `gone_id` (1.1), which it no longer has; each build's hash."""
    return {"data": [
        {"package_id": PID, "version": "1.2", "repository_id": "good",
         "package_filename": f"debs/{PID}_1.2_iphoneos-arm64.deb", "sha256_hash": good},
        {"package_id": PID, "version": "1.1", "repository_id": gone_id,
         "package_filename": f"debs/{PID}_1.1_iphoneos-arm64.deb", "sha256_hash": gone},
    ]}


def _two(monkeypatch, gone_id: str = "zzgone", **hashes) -> list[str]:
    return _answers(monkeypatch, package=_two_rows(gone_id=gone_id, **hashes),
                    repositories={"good": _healthy("good"), gone_id: 404})


def test_a_delisted_repository_doesnt_spoil_a_tweak_from_another(tmp_path: Path, monkeypatch):
    """The review's case: a tweak recorded from "good", whose package
    canister.me also lists under "zzgone", a repository it no longer has. The
    first repository to 404 threw away every other's offer, and the tweak came
    out unchecked, blamed on a repository that isn't its source."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    from_canister(cfg, "good", GOOD)
    _two(monkeypatch)

    status = status_of(cfg, record)

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (False, False, None)
    assert status.update_available and status.available.version == "1.2"
    assert status.available.origin == Source(tweak_sources.CANISTER, "good", GOOD)
    assert status.available.verified


def test_a_tweak_recorded_from_the_delisted_repository_says_so(tmp_path: Path, monkeypatch):
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    from_canister(cfg, "zzgone", "https://gone.example.com")
    _two(monkeypatch)

    status = status_of(cfg, record)

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (
        True, False, "canister.me no longer has the repository zzgone")


def test_a_record_less_file_whose_bytes_the_delisted_repository_lists_says_so(tmp_path: Path, monkeypatch):
    """Its bytes say where it came from: the repository that's gone."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    _two(monkeypatch, gone=sha(cfg.tweaks_dir / "a-tweak.deb"))

    status = status_of(cfg, record)

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (
        True, False, "canister.me no longer has the repository zzgone")


def test_a_record_less_file_from_the_healthy_repository_is_inferred_from_it(tmp_path: Path, monkeypatch):
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    _two(monkeypatch, good=sha(cfg.tweaks_dir / "a-tweak.deb"))

    status = status_of(cfg, record)

    assert status.lookup_error is None and status.update_available
    assert status.available.unverified_reason == f"source not confirmed yet: {GOOD}"


def test_a_delisted_repository_listing_the_same_bytes_never_answers(tmp_path: Path, monkeypatch):
    """Both list the file's bytes, and the delisted one sorts first: the
    healthy one is the only place it could come from now."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    mine = sha(cfg.tweaks_dir / "a-tweak.deb")
    _two(monkeypatch, gone_id="aagone", good=mine, gone=mine)

    status = status_of(cfg, record)

    assert status.lookup_error is None and status.update_available
    assert status.available.unverified_reason == f"source not confirmed yet: {GOOD}"


def test_a_record_less_file_no_repository_lists_is_from_an_unknown_source(tmp_path: Path, monkeypatch):
    """As without the delisted one: what the healthy repository has, with the
    person's OK."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    _two(monkeypatch)

    status = status_of(cfg, record)

    assert status.lookup_error is None and status.update_available
    assert status.available.unverified_reason == f"source unknown: {GOOD}"


def test_a_delisted_repository_that_alone_lists_the_package_says_so(tmp_path: Path, monkeypatch):
    """Nothing else lists it, so nothing is skipped: the record-less file's
    answer is the delisted repository's."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    _answers(monkeypatch, package={"data": _two_rows()["data"][1:]}, repositories={"zzgone": 404})

    status = status_of(cfg, record)

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (
        True, False, "canister.me no longer has the repository zzgone")


@pytest.mark.parametrize("body", [NOT_JSON, {"data": ["not a row"]}, ["not", "an", "object"]],
                         ids=["not-json", "not-a-row", "not-an-object"])
def test_an_answer_that_cant_be_read_is_a_lookup_error(tmp_path: Path, monkeypatch, body):
    """A parse error: what canister.me sent for the package isn't its list
    of builds, and asking again soon sends the same."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    _answers(monkeypatch, package=body)

    status = status_of(cfg, record)

    assert (status.unchecked, status.lookup_failed) == (True, False)
    assert status.lookup_error == "canister.me's answer for it couldn't be used"


@pytest.mark.parametrize("code", [400, 403, 410])
def test_a_status_that_isnt_try_again_later_is_a_lookup_error(tmp_path: Path, monkeypatch, code: int):
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    _answers(monkeypatch, package=code)

    status = status_of(cfg, record)

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (
        True, False, f"canister.me answered HTTP {code}")


@pytest.mark.parametrize("failure", [requests.ConnectionError("no route to host"),
                                     requests.Timeout("read timed out"), 500, 502, 503, 504, 429, 408],
                         ids=["connection", "timeout", "500", "502", "503", "504", "429", "408"])
def test_no_answer_or_try_again_later_is_a_failed_lookup(tmp_path: Path, monkeypatch, failure):
    """Couldn't check right now: what was known before still stands."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    _answers(monkeypatch, package=failure)

    status = status_of(cfg, record)

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (True, True, None)


@pytest.mark.parametrize("failure", [requests.ConnectionError("connection reset"), 503],
                         ids=["connection", "503"])
def test_a_repository_that_didnt_answer_is_a_failed_lookup(tmp_path: Path, monkeypatch, failure):
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    from_canister(cfg, "oldrepo", GOOD)
    _answers(monkeypatch, package=OLD_ROWS, repository=failure)

    status = status_of(cfg, record)

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (True, True, None)


def test_a_socket_error_past_the_client_is_a_failed_lookup(tmp_path: Path, cdn: Canister, monkeypatch):
    """No answer, whatever raised it: an OSError that got past `canister._get`
    unwrapped isn't a parse error."""
    def timed_out(_package_id):
        raise TimeoutError("timed out")

    monkeypatch.setattr(canister, "get_packages", timed_out)
    cfg = make_cfg(tmp_path)

    status = status_of(cfg, library(cfg))

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (True, True, None)


# Only a body that parses as JSON is canister.me's own answer. A page from
# something between (a Cloudflare or WAF challenge, a proxy's block page)
# says nothing of the package: couldn't check now. A Cloudflare challenge
# (`cf-mitigated: challenge`) is that, whatever its status or body.

CHALLENGE = {"cf-mitigated": "challenge"}
JUST_A_MOMENT = "<!DOCTYPE html><html><head><title>Just a moment...</title></head></html>"


@pytest.mark.parametrize("reply", [
    _reply(403, text=JUST_A_MOMENT),
    _reply(503, text=JUST_A_MOMENT, headers=CHALLENGE),
    _reply(403, json={"message": "blocked"}, headers=CHALLENGE),
    _reply(404, text=JUST_A_MOMENT, headers=CHALLENGE),
    _reply(200, json={"data": []}, headers=CHALLENGE),
    _reply(451, text=""),
], ids=["403-html", "503-challenge", "403-json-challenge", "404-challenge", "200-challenge", "451-empty"])
def test_a_page_from_something_between_is_no_answer(tmp_path: Path, monkeypatch, reply):
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    _answers(monkeypatch, package=reply)

    status = status_of(cfg, record)

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (True, True, None)


def test_a_403_with_canister_s_own_json_body_is_its_answer(tmp_path: Path, monkeypatch):
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    _answers(monkeypatch, package=_reply(403, json={"status": 403, "message": "forbidden"}))

    status = status_of(cfg, record)

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (
        True, False, "canister.me answered HTTP 403")


def test_a_challenge_for_a_repository_is_no_delisting(tmp_path: Path, monkeypatch):
    """A repository's 404 behind a challenge isn't canister.me saying it's gone."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    from_canister(cfg, "oldrepo", GOOD)
    _answers(monkeypatch, package=OLD_ROWS, repository=_reply(404, text=JUST_A_MOMENT, headers=CHALLENGE))

    status = status_of(cfg, record)

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (True, True, None)


@pytest.mark.parametrize("failure", [requests.TooManyRedirects("Exceeded 30 redirects."),
                                     requests.exceptions.InvalidURL("Invalid URL"),
                                     requests.exceptions.MissingSchema("No scheme supplied")],
                         ids=["redirects", "invalid-url", "missing-schema"])
def test_a_request_that_can_never_succeed_is_a_lookup_error(tmp_path: Path, monkeypatch, failure):
    """Deterministic: asking again sends the same request the same way."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    _answers(monkeypatch, package=failure)

    status = status_of(cfg, record)

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (
        True, False, "canister.me's answer for it couldn't be used")


def test_requests_own_parse_error_past_the_client_is_a_lookup_error(tmp_path: Path, cdn: Canister, monkeypatch):
    """requests' JSONDecodeError is an OSError as well as a ValueError: a parse
    error, not a socket's, should one get past `canister._get` unwrapped."""
    def unreadable(_package_id):
        raise requests.exceptions.JSONDecodeError("Expecting value", "<html>", 0)

    monkeypatch.setattr(canister, "get_packages", unreadable)
    cfg = make_cfg(tmp_path)

    status = status_of(cfg, library(cfg))

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (
        True, False, "canister.me's answer for it couldn't be used")


@pytest.mark.parametrize("body", [{"data": []}, {"data": None}], ids=["empty", "null"])
def test_canister_s_json_with_no_rows_is_nothing_published(tmp_path: Path, monkeypatch, body):
    """Its own answer, as its 404 is: it has no build of the package."""
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    _answers(monkeypatch, package=body)

    status = status_of(cfg, record)

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (False, False, None)


def test_a_package_canister_doesnt_list_is_still_nothing_published(tmp_path: Path, monkeypatch):
    cfg = make_cfg(tmp_path)
    record = library(cfg)
    _answers(monkeypatch, package=404)

    status = status_of(cfg, record)

    assert (status.unchecked, status.lookup_failed, status.lookup_error) == (False, False, None)


def test_a_lookup_error_is_only_for_the_files_canister_answers_for(tmp_path: Path, monkeypatch):
    """Two files of one package: the one recorded as a repo's is that index's
    alone, whatever canister.me said for the other."""
    cfg = make_cfg(tmp_path, (GOOD,))
    mine = library(cfg, "a.deb")
    theirs = library(cfg, "b.deb", "1.0-jailed")
    _from_repo(cfg, name="a.deb")
    cache_index(cfg, GOOD, stanza("1.2"))
    _answers(monkeypatch, package=403)

    by_name = {s.filename: s for s in updates.statuses(cfg, [mine, theirs])}

    assert by_name["a.deb"].update_available and by_name["a.deb"].lookup_error is None
    assert by_name["b.deb"].lookup_error == "canister.me answered HTTP 403"
