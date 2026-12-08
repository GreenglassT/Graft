"""Build the repo's own docs/wiki: no broken links, no scrub hits."""

import html
import os
import re
import subprocess
from pathlib import Path

import pytest
from wikigen.build import build
from wikigen.manifest import load_manifest

from ..toolchain import needs_tools
from .helpers import make_site

REPO = Path(__file__).resolve().parents[2]

#: The places Apple TV pairing was before 2.6 put it in Settings' Apple TV
#: section: the sidebar's link, and the device list it sat under. Besides the
#: three phrases, the button and the sidebar in one sentence either way round,
#: as the wiki's steps had it, Markdown and all. Patterns rather than the
#: phrases, so this file never matches itself.
_SIDEBAR_POINTERS = re.compile(
    r"Add Apple TV(?:…|\.\.\.)\W{0,4} in the sidebar|sidebar['’]s device list|Graft['’]s device list"  # noqa: RUF001
    r"|\bsidebar\b[^.]{0,60}\bAdd Apple TV|\bAdd Apple TV(?:…|\.\.\.)[^.]{0,60}\bsidebar\b",
    re.IGNORECASE,
)


def test_real_docs_build_cleanly(tmp_path):
    site = make_site(tmp_path)
    report = build(repo_root=REPO, out=site, lastmod="2026-12-01", denylist=None)
    assert report.pages >= 1
    for page in load_manifest(REPO / "docs" / "wiki").pages():
        assert (site / page.url_path.lstrip("/") / "index.html").is_file(), page.slug


def test_changelog_page_is_the_whole_changelog(tmp_path):
    """/wiki/changelog/ renders the repo's CHANGELOG.md, every release of it (1.x included),
    and every page's sidebar links it."""
    site = make_site(tmp_path)
    build(repo_root=REPO, out=site, lastmod="2026-12-01", denylist=None)
    pages = {p.slug: p for p in load_manifest(REPO / "docs" / "wiki").pages()}
    assert pages["changelog"].source == (REPO / "CHANGELOG.md").resolve()
    changelog = (REPO / "CHANGELOG.md").read_text(encoding="utf-8")
    releases = re.findall(r"^## (.+)$", changelog, re.MULTILINE)
    assert releases
    out = (site / "wiki/changelog/index.html").read_text(encoding="utf-8")
    for release in releases:
        assert f">{html.escape(release)}</h2>" in out, release
    for index in sorted((site / "wiki").rglob("index.html")):
        assert '<a href="/wiki/changelog/"' in index.read_text(encoding="utf-8"), index


@pytest.mark.skipif(not os.environ.get("GRAFT_SCRUB_DENYLIST"), reason="private scrub list not set")
def test_real_docs_pass_private_scrub(tmp_path):
    report = build(
        repo_root=REPO,
        out=make_site(tmp_path),
        lastmod="2026-12-01",
        denylist=Path(os.environ["GRAFT_SCRUB_DENYLIST"]),
    )
    assert report.private_layer


def _after_2_5(changelog: str) -> str:
    """The CHANGELOG down to its first entry for 2.5 or earlier: those
    entries say what each of those releases did, in its words."""
    for heading in re.finditer(r"^## (\d+)\.(\d+)", changelog, re.MULTILINE):
        if (int(heading[1]), int(heading[2])) <= (2, 5):
            return changelog[:heading.start()]
    return changelog


@needs_tools("git")
def test_nothing_points_at_the_sidebar_to_pair_an_apple_tv():
    """Apple TV pairing is in Settings' Apple TV section (2.6), and every
    pointer names it: no tracked file sends anyone to the sidebar or its
    device list for it, but the design notes (docs/superpowers/) and the
    CHANGELOG's entries for 2.5 and earlier. Line breaks count as spaces, so
    a sentence wrapped in Markdown is still read."""
    listed = subprocess.run(["git", "-C", str(REPO), "ls-files", "-z"], capture_output=True,
                            check=True).stdout.decode()
    paths = [p for p in listed.split("\0") if p]
    assert "AGENTS.md" in paths and "CHANGELOG.md" in paths, "the listing is real"
    hits = []
    for path in paths:
        if path.startswith("docs/superpowers/"):
            continue
        try:
            text = (REPO / path).read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):  # a picture, a link to a folder
            continue
        if path == "CHANGELOG.md":
            text = _after_2_5(text)
        hits += [f"{path}: {m[0]}" for m in _SIDEBAR_POINTERS.finditer(" ".join(text.split()))]
    assert not hits, "\n".join(hits)


def test_the_changelog_cut_keeps_2_6_and_drops_2_5_and_earlier():
    """`_after_2_5`, on the shape of the real headings."""
    text = "# Changelog\n\n## 2.6 (unreleased)\n\nnew\n\n## 2.5.1 (2026-12-05)\n\nold\n\n## 2.5\n\nolder\n"
    assert _after_2_5(text) == "# Changelog\n\n## 2.6 (unreleased)\n\nnew\n\n"
    assert _after_2_5("## 2.10\n\nnew\n") == "## 2.10\n\nnew\n"
