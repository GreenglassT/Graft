"""Only a development certificate signs for a device (`cert_kind`): a
Developer ID or distribution one is refused for what it is, at setup
(`account_setup.read_identity`, in test_account_setup.py) and at build, where
the identity is copied for zsign or LiveContainer (`p12.write_reencrypted`)."""

from __future__ import annotations

from pathlib import Path

import pytest

from graft_ipa import cert_kind, p12
from graft_ipa.errors import SigningError
from tests.signing_fixtures import PASSWORD, make_identity

DEVELOPER_ID = "Developer ID Application: Example (ABCDE12345)"
DISTRIBUTION = "Apple Distribution: Example (ABCDE12345)"


@pytest.mark.parametrize("development", [True, False, None])
def test_developer_id_is_refused_whatever_the_profile(development) -> None:
    why = cert_kind.refusal(DEVELOPER_ID, development_profile=development)
    assert why is not None and "Developer ID" in why and "Apple Development" in why


def test_a_distribution_certificate_is_refused_only_with_a_development_profile() -> None:
    assert "distribution" in (cert_kind.refusal(DISTRIBUTION, development_profile=True) or "")
    assert cert_kind.refusal(DISTRIBUTION, development_profile=False) is None, "Ad Hoc, Enterprise"
    assert cert_kind.refusal(DISTRIBUTION, development_profile=None) is None, "no profile in hand"
    assert cert_kind.refusal("iPhone Distribution: Example (ABCDE12345)", development_profile=True) is not None


@pytest.mark.parametrize("name", ["Apple Development: Example (ABCDE12345)",
                                  "iPhone Developer: Example (ABCDE12345)", None, ""])
def test_a_development_certificate_or_none_to_tell_by_passes(name: str | None) -> None:
    assert cert_kind.refusal(name, development_profile=True) is None


def test_a_build_refuses_a_developer_id_certificate_before_zsign(tmp_path: Path) -> None:
    ident = make_identity(tmp_path, common_name=DEVELOPER_ID)
    with pytest.raises(SigningError) as exc:
        p12.write_reencrypted(ident.p12, PASSWORD, tmp_path / "copy.p12", "one-time")
    assert "Developer ID" in exc.value.message and "Keychain Access" in (exc.value.hint or "")
    assert not (tmp_path / "copy.p12").exists()


def test_a_build_with_a_development_profile_refuses_a_distribution_certificate(tmp_path: Path) -> None:
    ident = make_identity(tmp_path, common_name=DISTRIBUTION)
    with pytest.raises(SigningError, match="distribution"):
        p12.write_reencrypted(ident.p12, PASSWORD, tmp_path / "copy.p12", "x", development_profile=True)


@pytest.mark.parametrize("development", [False, None], ids=["ad-hoc-or-enterprise", "no-profile"])
def test_a_build_with_another_profile_copies_a_distribution_certificate(tmp_path: Path, development) -> None:
    ident = make_identity(tmp_path, common_name=DISTRIBUTION)
    p12.write_reencrypted(ident.p12, PASSWORD, tmp_path / "copy.p12", "x", development_profile=development)
    assert (tmp_path / "copy.p12").is_file()


def test_a_build_copies_a_development_certificate(tmp_path: Path) -> None:
    ident = make_identity(tmp_path)
    p12.write_reencrypted(ident.p12, PASSWORD, tmp_path / "copy.p12", "one-time", development_profile=True)
    assert (tmp_path / "copy.p12").is_file()
