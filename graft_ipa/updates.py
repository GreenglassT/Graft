"""Whether the .debs in the tweaks library have newer versions published.

Both halves of this already existed and never met. The Tweaks library reads a
package's version out of the .deb it holds; the Repos browser and Canister both
know the newest version published for a package id. Nothing compared them, so
`ATweak 1.2.14` sat in the library while `1.3.2` was one pane away — and
the whole reason to open this app is that a tweak moved.

**Only from the tweak's own source** (2.3.1 A1). The newest version of a
package id used to be taken across every configured repo and every repository
canister.me indexes, and a SHA-256 only proves a file matches its own row: any
repo publishing the same id at a higher version won, and Update installed it.
Now each library file's source is the one recorded when it was fetched
(`tweak_sources`), else inferred from the file's own SHA-256 (which source
lists exactly these bytes), and only that source's versions count. Two sources,
read per package id:

  - the configured repos' *cached* Packages indexes (`repo_offers`), which cost
    no network and are already on disk from the last `--repo-packages`;
  - canister.me (`canister_offers`), one offer per repository it indexes.

An update is *verified* when its source is known, serves over HTTPS, and
publishes a SHA-256 for that version. Anything else (a source inferred
ambiguously or not at all, `http://`, no hash) is offered only with the
person's confirmation, and says why (`unverified_reason`).

A tweak that neither source knows is a normal outcome, not an error: anything
built from source lives in no index at all. It reports as "no published version
found" and the row simply says nothing.
"""

from __future__ import annotations

import hashlib
import re
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from . import canister, repo, tweak_sources
from .errors import RepoError
from .repo import version_key
from .tweak_sources import Source

#: Why an update isn't verified (`unverified_reason`), in the order checked.
#: Inferred from the file's own hash and not yet confirmed by the person: any
#: index can list any hash, and a public build's is public (re-verify #1).
SOURCE_INFERRED = "source not confirmed yet: {source}"
SOURCE_UNKNOWN = "source unknown: {source}"
#: The recorded canister repository's URI isn't the one recorded (#3).
SOURCE_MOVED = "its source moved from {was} to {now}"
NOT_HTTPS = "{source} doesn't use HTTPS"
NO_CHECKSUM = "{source} lists no checksum for {version}"


@dataclass(frozen=True)
class Download:
    """One build to download: its URL, and the SHA-256 its source published."""

    url: str
    sha256: str | None


@dataclass(frozen=True)
class Offer:
    """What one source publishes for one package."""

    source: Source
    #: Its newest downloadable version, or None.
    version: str | None
    #: That version's builds, best architecture first.
    downloads: tuple[Download, ...] = ()
    #: Every SHA-256 it lists for the package, any version, lowercased: what a
    #: library file's own hash is matched against to infer its source.
    hashes: frozenset[str] = frozenset()
    #: A repo's cached index within `CACHE_MAX_AGE`. A stale one can still say
    #: where a file came from, never what's newest.
    fresh: bool = True
    #: A canister repository its rows name that canister.me no longer has (a
    #: delisted repository's 404): no address and nothing to download, and
    #: never an answer, but its rows' `hashes` still say which files came
    #: from it (2.4 F1). Only the file whose source it is answers from it
    #: (`resolve`), so it doesn't spoil the package's other repositories.
    gone: bool = False


@dataclass(frozen=True)
class Availability:
    """The newest version published by one tweak's source, and how to get it."""

    version: str
    #: Where it comes from (`tweak_sources.Source`).
    origin: Source
    #: Exactly the builds whose version was compared, with their hashes: the
    #: download takes these and never resolves the package afresh, so the
    #: file fetched is the build that was compared, from the source that was
    #: shown.
    downloads: tuple[Download, ...] = ()
    verified: bool = False
    #: Why it isn't verified, for the person (`SOURCE_UNKNOWN`, `NOT_HTTPS`,
    #: `NO_CHECKSUM`); None when it is.
    unverified_reason: str | None = None

    @property
    def source(self) -> str:
        """Shown to the person, so it names a place they could go and look."""
        return self.origin.label


@dataclass(frozen=True)
class TweakStatus:
    """One library file, and what is published for the package it contains."""

    filename: str
    package_id: str | None
    installed: str | None
    available: Availability | None
    #: Its newest version isn't known. Distinct from `available is None`,
    #: which means it was asked and nothing is published. Exactly one of three
    #: causes says why (2.4 F1): `lookup_failed`, canister.me couldn't be
    #: asked now; `stale_index`, the index that answers for it is past
    #: `CACHE_MAX_AGE`; `lookup_error`, canister.me answered with something
    #: that can't be used, or its source is a repository canister.me no
    #: longer has.
    unchecked: bool = False
    #: Unchecked because canister.me couldn't be asked for it: the network's
    #: failure, as against a repo index past `CACHE_MAX_AGE`, which leaves a
    #: file unchecked though canister answered (or wasn't asked).
    lookup_failed: bool = False
    #: Unchecked because the index that answers for it is past
    #: `CACHE_MAX_AGE`: its age, which no network failure explains, and which
    #: lasts until `--repo-packages` fetches it again (2.4 F1). Never with
    #: `lookup_failed`.
    stale_index: bool = False
    #: Unchecked because canister.me answered for its package with something
    #: that can't be used (`LookupUnusable`), or its source is a repository
    #: canister.me no longer has (`Offer.gone`): what, for the person.
    #: canister answered, and asking again soon gets the same, so it's never
    #: `lookup_failed` (2.4 F1).
    lookup_error: str | None = None

    @property
    def update_available(self) -> bool:
        """Strictly newer, never merely different.

        `!=` would be wrong in the direction that matters: a library holding a
        *newer* build than the repo has — which is the normal state for anything
        compiled locally, and for a `1.1.8-jailed` sitting beside the repo's
        `1.1.8` — would nag forever to install an older one.
        """
        if self.installed is None or self.available is None:
            return False
        return version_key(self.available.version) > version_key(self.installed)

    @property
    def verified(self) -> bool:
        return self.available is not None and self.available.verified

    @property
    def confirm_key(self) -> str | None:
        """What `--trust-tweak` takes to confirm exactly this update."""
        return confirm_key(self.filename, self.available) if self.available else None


def confirm_key(filename: str, available: Availability) -> str:
    """`<filename>@<sha256>` over everything the person is shown and the
    download takes: the source (kind, id, URL), the version, and each build's
    URL and published hash (re-verify #2). A person's yes (`--trust-tweak`)
    is for this key alone, so an update that moved on since (another
    version, build or source) is refused rather than trusted by name."""
    origin = available.origin
    parts = [filename, origin.kind, origin.id, origin.url, available.version]
    for build in available.downloads:
        parts += [build.url, build.sha256 or ""]
    digest = hashlib.sha256()
    for part in parts:
        data = part.encode("utf-8")
        digest.update(f"{len(data)}:".encode() + data)
    return f"{filename}@{digest.hexdigest()}"


_CONFIRM_KEY = re.compile(r"^(?P<filename>.+)@(?P<digest>[0-9a-f]{64})$")


def confirm_key_file(key: str) -> str | None:
    """The library filename a `confirm_key` is for, or None when `key`
    isn't one."""
    found = _CONFIRM_KEY.match(key)
    return found["filename"] if found else None


#: How old a cached Packages index may be and still be trusted to answer.
#:
#: The cache is refreshed only when the user runs `--repo-packages`, so without
#: a bound a months-old index answers and pins `latest` below the live figure —
#: reporting a tweak as up to date on evidence it knows is stale, which is the
#: one claim this feature must not make. Past the bound a tweak from that repo
#: is unchecked: canister can't answer for it, being another source.
CACHE_MAX_AGE = 24 * 60 * 60


def repo_offers(cfg: Any, max_age: float = CACHE_MAX_AGE) -> dict[str, list[Offer]]:
    """Every package the configured repos' caches carry: one `Offer` per repo,
    in config order.

    Reads only what `--repo-packages` already downloaded. A repo that has
    never been fetched contributes nothing rather than being fetched here:
    this runs behind a button the user pressed to check versions, not to sync
    repos, and a silent multi-megabyte download is not what they asked for.
    """
    out: dict[str, list[Offer]] = {}
    for configured in cfg.repos:
        # Normalized, because that is what every *writer* hashes —
        # `_do_add_repo`, `_do_repo_packages` and `_do_repos` all normalize
        # first, and `cache_path` is a SHA-1 of the string it is given.
        try:
            url = repo.normalize_url(configured.url)
        except RepoError:
            continue
        cached = repo.cache_path(cfg.state_dir, url)
        try:
            # A date in the future (a clock set back since, a copied
            # file) is no proof of being recent: stale, as an old one is.
            fresh = 0 <= time.time() - cached.stat().st_mtime <= max_age
            text = cached.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        source = Source(tweak_sources.REPO, url, url)
        by_id: dict[str, list[repo.RepoPackage]] = {}
        for package in repo.iter_packages(text):
            by_id.setdefault(package.package_id, []).append(package)
        for package_id, stanzas in by_id.items():
            hashes = frozenset(p.sha256.lower() for p in stanzas if p.sha256)
            # `filename` guard before `download_url`, which *raises* without
            # one: a virtual or truncated stanza is never "the newest".
            usable = [p for p in stanzas if p.version and p.filename]
            version = max((p.version for p in usable), key=version_key) if usable else None
            downloads = tuple(Download(repo.download_url(url, p), p.sha256)
                              for p in usable if p.version == version)
            out.setdefault(package_id, []).append(
                Offer(source, version, downloads, hashes, fresh=fresh))
    return out


class LookupUnavailable(Exception):
    """The source could not be reached — distinct from "nothing is published".

    Collapsing the two is how a machine with no network reported every tweak as
    up to date: `outdated` was 0 because nothing could be looked up, and the
    pane said so in the same words it uses when it has checked and is sure.

    Only "couldn't check right now": no answer at all, or one that says to try
    again later (`_TRY_LATER`, a 5xx). What was known before still stands.
    """


class LookupUnusable(Exception):
    """canister.me answered for the package, and the answer can't be used: a
    status that isn't "try again later", or a body that isn't its list of
    builds. (A repository its rows name that's gone is no failure of the
    package's: a `gone` offer, which only the file it's the source of
    answers from.) Not `LookupUnavailable` (2.4 F1): asking again soon gets the
    same, so it's no reason to keep an earlier answer, which would then
    stand for as long as canister says it. `reason` says what, for the
    person."""

    def __init__(self, reason: str) -> None:
        super().__init__(reason)
        self.reason = reason


#: `LookupUnusable`'s reasons (`TweakStatus.lookup_error`).
REPOSITORY_GONE = "canister.me no longer has the repository {repository}"
ANSWERED_STATUS = "canister.me answered HTTP {status}"
UNUSABLE_ANSWER = "canister.me's answer for it couldn't be used"

#: The statuses, besides a 5xx, that say to ask again later: a lookup that
#: got one couldn't be made now, as one that got no answer.
_TRY_LATER = frozenset({408, 429})


def _failed(error: Exception) -> Exception:
    """What `error`, from asking canister.me about a package or one of the
    repositories its rows name, means for the check: no answer, or one that
    says to try later, is `LookupUnavailable`; any other answer is
    `LookupUnusable`. A repository's 404 isn't here: it's a `gone` offer. Only what's known to be "not now" is
    `LookupUnavailable`: a mark kept over a definite answer would stand for
    good, and one dropped over a passing failure comes back on the next
    check."""
    if isinstance(error, canister.CanisterUnreachable) or getattr(error, "challenge", False):
        return LookupUnavailable(str(error))
    # A parse error before a socket's: requests' JSONDecodeError (and its
    # InvalidURL family) is an OSError as well as a ValueError, should one get
    # past `canister._get` unwrapped.
    if isinstance(error, ValueError):
        return LookupUnusable(UNUSABLE_ANSWER)
    if isinstance(error, OSError):
        return LookupUnavailable(str(error))
    status = getattr(error, "status", None)
    if isinstance(status, int):
        if status in _TRY_LATER or 500 <= status <= 599:
            return LookupUnavailable(str(error))
        # Only a JSON body is canister.me's own: anything else came from
        # something between it and this Mac.
        if not getattr(error, "json_body", True):
            return LookupUnavailable(str(error))
        return LookupUnusable(ANSWERED_STATUS.format(status=status))
    # A 200 that isn't JSON, holds no rows, or isn't shaped as canister's.
    return LookupUnusable(UNUSABLE_ANSWER)


class _Repositories:
    """canister's repositories, each asked for once per check, across threads."""

    def __init__(self) -> None:
        self._known: dict[str, canister.Repository] = {}
        self._lock = threading.Lock()

    def get(self, repo_id: str) -> canister.Repository:
        with self._lock:
            known = self._known.get(repo_id)
        if known is not None:
            return known
        found = canister.get_repository(repo_id)
        with self._lock:
            return self._known.setdefault(repo_id, found)


def canister_offers(package_id: str, repositories: _Repositories | None = None) -> list[Offer]:
    """What canister.me publishes for `package_id`: one `Offer` per repository
    it indexes, ordered by repository id. None published is `[]`.

    A 404 is an ordinary answer — anything built from source is in no index —
    and returns `[]`. No answer (a timeout, DNS), or one that says to try
    again later (a 503), raises `LookupUnavailable`, because "we could not
    ask" is not "there is nothing";
    any other answer that can't be used (a body that can't be read) raises
    `LookupUnusable` (`_failed`). A repository its rows name that 404s, one
    canister.me no longer has, is a `gone` offer: the package's other
    repositories still answer.
    """
    known = repositories if repositories is not None else _Repositories()
    try:
        rows = canister.get_packages(package_id)
    except canister.CanisterError as e:
        # A 404 by its status alone, whatever its body: how canister.me says
        # it has no such package, the commonest answer there is.
        if getattr(e, "status", None) == 404 and not getattr(e, "challenge", False):
            return []
        raise _failed(e) from e
    except Exception as e:
        raise _failed(e) from e
    by_repository: dict[str, list[canister.Package]] = {}
    for row in rows:
        if row.repository_id:
            by_repository.setdefault(row.repository_id, []).append(row)
    out: list[Offer] = []
    for repo_id in sorted(by_repository):
        mine = by_repository[repo_id]
        hashes = frozenset(r.sha256.lower() for r in mine if r.sha256)
        try:
            repository = known.get(repo_id)
        except canister.CanisterError as e:
            if getattr(e, "status", None) != 404 or getattr(e, "challenge", False):
                raise _failed(e) from e
            out.append(Offer(Source(tweak_sources.CANISTER, repo_id, ""), None, (), hashes, gone=True))
            continue
        except Exception as e:
            raise _failed(e) from e
        usable = [r for r in mine if r.version and r.package_filename]
        version = max((r.version for r in usable), key=version_key) if usable else None
        # Best architecture first, then by URL and hash: builds of one
        # architecture otherwise kept canister's response order, which isn't
        # stable, and the `confirm_key` over them changed with it ("changed
        # since you confirmed it" for an update that hadn't).
        builds = sorted(
            ((canister._arch_rank(r), canister.download_url(r, repository), r.sha256 or "", r)
             for r in usable if r.version == version),
            key=lambda ranked: ranked[:3],
        ) if repository.uri else []
        downloads = tuple(Download(url, r.sha256) for _rank, url, _sha, r in builds)
        out.append(Offer(Source(tweak_sources.CANISTER, repo_id, repository.uri.rstrip("/")),
                         version, downloads, hashes))
    return out


def _availability(offer: Offer, *, doubt: str | None) -> Availability:
    """`doubt`: why the source itself isn't settled (`SOURCE_INFERRED`,
    `SOURCE_UNKNOWN`, `SOURCE_MOVED`), or None when it's the one on record."""
    assert offer.version is not None
    hashed = tuple(d for d in offer.downloads if d.sha256)
    label = offer.source.label
    if doubt is not None:
        reason: str | None = doubt
    elif not offer.source.secure:
        reason = NOT_HTTPS.format(source=label)
    elif not hashed:
        reason = NO_CHECKSUM.format(source=label, version=offer.version)
    else:
        reason = None
    return Availability(offer.version, offer.source, hashed or offer.downloads,
                        verified=reason is None, unverified_reason=reason)


def _candidate_order(offers: list[Offer]) -> list[Offer]:
    """A choice that never depends on who offers the higher version:
    configured repos in config order, then canister by repository id (the
    order each list is in already)."""
    return ([o for o in offers if o.source.kind == tweak_sources.REPO]
            + [o for o in offers if o.source.kind == tweak_sources.CANISTER])


@dataclass
class _Answer:
    available: Availability | None = None
    unchecked: bool = False
    #: Unchecked by a stale index (`TweakStatus.stale_index`).
    stale: bool = False
    #: Unchecked because its source is a repository canister.me no longer
    #: has (`TweakStatus.lookup_error`).
    error: str | None = None


def _from(offer: Offer | None, *, doubt: str | None = None, unknown: str | None = None) -> _Answer:
    """`offer`'s answer. `unknown`: a reason template formatted with its
    source (`SOURCE_INFERRED`, `SOURCE_UNKNOWN`)."""
    if offer is None or offer.version is None:
        return _Answer()
    if not offer.fresh:
        return _Answer(unchecked=True, stale=True)
    if unknown is not None:
        doubt = unknown.format(source=offer.source.label)
    return _Answer(_availability(offer, doubt=doubt))


def _gone(offer: Offer) -> _Answer:
    """A file whose source is `offer`, a repository canister.me no longer has."""
    return _Answer(unchecked=True, error=REPOSITORY_GONE.format(repository=offer.source.id))


def resolve(file_sha: str | None, recorded: Source | None, from_repos: list[Offer],
            from_canister: list[Offer] | None) -> _Answer:
    """One library file's newest version, from its source alone.

    `recorded`: the source on record for these bytes. `from_canister` is None
    when canister couldn't be asked. Only a recorded source can be verified:
    one inferred from the file's hash is shown, and waits for the person's
    confirmation, after which the update records it."""
    gone = [o for o in from_canister or [] if o.gone]
    live = [o for o in from_canister or [] if not o.gone]
    if recorded is not None:
        if recorded.kind == tweak_sources.CANISTER and from_canister is None:
            return _Answer(unchecked=True)
        if recorded.kind == tweak_sources.CANISTER:
            lost = next((o for o in gone if o.source.id == recorded.id), None)
            if lost is not None:
                return _gone(lost)
        pool = from_repos if recorded.kind == tweak_sources.REPO else live
        offer = next((o for o in pool if o.source.id == recorded.id), None)
        doubt = None
        if offer is not None and offer.source.location != recorded.location:
            # Matched by id, and somewhere else now (a re-registered domain,
            # or canister saying so): not the source on record.
            doubt = SOURCE_MOVED.format(was=recorded.label, now=offer.source.label)
        return _from(offer, doubt=doubt)
    if from_canister is None:
        return _Answer(unchecked=True)
    if gone:
        # Its source, by its bytes, is a repository that's gone, and nothing
        # else lists them; or that's the only place listing the package.
        mine = file_sha.lower() if file_sha else None
        lost = [o for o in gone if mine and mine in o.hashes]
        if lost and not any(mine in o.hashes for o in live + from_repos):
            return _gone(lost[0])
        if not live and not from_repos:
            return _gone(gone[0])
    offers = _candidate_order(from_repos + live)
    matches = [o for o in offers if file_sha and file_sha.lower() in o.hashes]
    locations: dict[str, Offer] = {}
    for offer in matches:
        # One place reached two ways is one source; canister's answer is live.
        held = locations.get(offer.source.location)
        if held is None or (offer.source.kind == tweak_sources.CANISTER
                            and held.source.kind != tweak_sources.CANISTER):
            locations[offer.source.location] = offer
    if len(locations) == 1:
        return _from(next(iter(locations.values())), unknown=SOURCE_INFERRED)
    if matches:
        return _from(matches[0], unknown=SOURCE_UNKNOWN)
    configured = [o for o in offers if o.source.kind == tweak_sources.REPO and o.version and o.fresh]
    if configured:
        return _from(configured[0], unknown=SOURCE_UNKNOWN)
    listed = [o for o in offers if o.source.kind == tweak_sources.CANISTER and o.version]
    if not listed:
        return _Answer()
    newest = max(listed, key=lambda o: version_key(o.version or ""))
    return _from(newest, unknown=SOURCE_UNKNOWN)


def statuses(cfg: Any, records: list[dict]) -> list[TweakStatus]:
    """Pair each library record with the newest version its own source
    publishes.

    `records` are `--tweaks`' own dicts, so this stays in step with whatever
    that lists — including two files carrying the same `package_id`, which is a
    real state (`1.1.8` and `1.1.8-jailed` side by side). Each file is answered
    for separately; they are different files, either may be the one attached
    to an app, and each has its own source.

    Canister is asked at most once per distinct package id, and only for ids
    with a file whose source isn't a recorded repo, concurrently: serially, a
    network that hangs rather than refusing froze the pane for minutes behind
    a button with no cancel.
    """
    from_repos = repo_offers(cfg)
    files: dict[str, tuple[str | None, Source | None]] = {}
    for record in records:
        if not record.get("package_id"):
            continue
        file_sha = tweak_sources.file_sha256(cfg.tweaks_dir / record["filename"])
        recorded = tweak_sources.recorded_for(cfg.state_dir, record["filename"], file_sha)
        files[record["filename"]] = (file_sha, recorded)
    # Canister can't change the answer for a file recorded as from a repo.
    wanted = list(dict.fromkeys(
        record["package_id"] for record in records
        if record.get("package_id")
        and getattr(files[record["filename"]][1], "kind", None) != tweak_sources.REPO
    ))
    from_canister: dict[str, list[Offer] | None] = {}
    #: Why canister.me's answer for a package can't be used (`LookupUnusable`).
    unusable: dict[str, str] = {}
    if wanted:
        repositories = _Repositories()
        with ThreadPoolExecutor(max_workers=min(8, len(wanted))) as pool:
            futures = {pid: pool.submit(canister_offers, pid, repositories) for pid in wanted}
            for pid, future in futures.items():
                try:
                    from_canister[pid] = future.result()
                except LookupUnavailable:
                    from_canister[pid] = None
                except LookupUnusable as e:
                    # No answer to resolve from either, so unchecked, but
                    # canister answered: `lookup_error`, not `lookup_failed`.
                    from_canister[pid] = None
                    unusable[pid] = e.reason

    out: list[TweakStatus] = []
    for record in records:
        package_id = record.get("package_id") or None
        answer = _Answer()
        failed = False
        error: str | None = None
        if package_id:
            file_sha, recorded = files[record["filename"]]
            asked = from_canister.get(package_id, [])
            answer = resolve(file_sha, recorded, from_repos.get(package_id, []), asked)
            # Only for a file canister answers for: one recorded as a repo's
            # is its index's alone, whoever else shares its package id.
            if asked is None and getattr(recorded, "kind", None) != tweak_sources.REPO:
                error = unusable.get(package_id)
                failed = error is None
            else:
                error = answer.error
        out.append(TweakStatus(
            filename=record["filename"],
            package_id=package_id,
            installed=record.get("version") or None,
            available=answer.available,
            unchecked=answer.unchecked,
            lookup_failed=failed,
            stale_index=answer.stale,
            lookup_error=error,
        ))
    return out


def as_event(status: TweakStatus) -> dict:
    """The `tweak-update` event's payload.

    `filename` is the key the GUI joins on, because that is what identifies a
    row in the library — `package_id` does not, since two files can share one.
    """
    available = status.available
    return {
        "filename": status.filename,
        "package_id": status.package_id,
        "installed": status.installed,
        "latest": available.version if available else None,
        "source": available.source if available else None,
        "update_available": status.update_available,
        # "we could not ask" — never folded into `latest: null`, which means
        # "we asked and nothing is published".
        "unchecked": status.unchecked,
        # Only a verified update runs without the person's confirmation
        # (`--trust-tweak`); `unverified_reason` says why one isn't.
        "verified": available.verified if available else False,
        "unverified_reason": available.unverified_reason if available else None,
        "confirm_key": status.confirm_key,
    }


def download(available: Availability, dest_dir: Path) -> Path:
    """The first of `available.downloads` that is there, into `dest_dir`, each
    checked against its own published hash. A 404 moves on to the next build
    of the same version, from the same source; anything else stops. Never
    another version, and never another source."""
    missing: list[str] = []
    for build in available.downloads:
        try:
            return canister.fetch_deb(build.url, dest_dir, build.sha256)
        except canister.CanisterError as e:
            if getattr(e, "status", None) != 404:
                raise
            missing.append(build.url)
    raise canister.CanisterError(
        f"no downloadable build of {available.version} at {available.source}"
        + "".join(f"{', ' if i else ': '}{url} -> 404" for i, url in enumerate(missing)),
        hint="the repo no longer serves this version — it may have been withdrawn",
    )
