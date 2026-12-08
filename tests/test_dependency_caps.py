"""The pymobiledevice3 range is enforced, not only declared (re-check #41).

`>=11.61,<11.62` is the range the suite has run against (11.61.*: the Apple
TV's PIN step copies a private 11.61 method, 2.6; Open with JIT, 2.5, needs
11.57 or later, and 10.4.0 was the floor before either);
12 is a major version nobody has. Nothing read the specifier: dropping the
cap, or a re-lock that pinned 12.x into the bundle, stayed green, and the
bundle installs its lock with --no-deps, so pip never compares the two.
pytest needs `packaging`, so it is always here.
"""

from __future__ import annotations

import re
import tomllib
from pathlib import Path

from packaging.requirements import Requirement
from packaging.version import Version

REPO = Path(__file__).resolve().parent.parent


def _declared() -> Requirement:
    deps = tomllib.loads((REPO / "pyproject.toml").read_text())["project"]["dependencies"]
    (req,) = [Requirement(d) for d in deps if Requirement(d).name == "pymobiledevice3"]
    return req


def test_the_declared_range_has_its_floor_and_its_cap() -> None:
    spec = _declared().specifier
    # 11.61: the Apple TV's RemotePairing and userspace-tunnel calls as shipped,
    # and only 11.61.*: the PIN step copies one of its private methods (2.6).
    # It's above 11.57, the userspace tunnel by default and debugserver over
    # it (Open with JIT, 2.5).
    assert Version("11.61.0") in spec and Version("11.61.9") in spec
    assert Version("11.60.9") not in spec
    assert Version("11.62.0") not in spec, "the 11.61.* cap is gone (the PIN step's copy)"
    assert Version("12.0.0") not in spec, "the <12 cap is gone"


def test_the_apple_tv_calls_exist_in_the_installed_release() -> None:
    """What `graft_ipa.appletv` and `graft_ipa.rsd_tunnel` call, in the
    release this suite runs against: the reason for the 11.61 floor. The
    PIN exchange overrides one private step of pymobiledevice3's pairing
    (`_request_pair_consent`) and calls the private helpers around it, so a
    release that renames them fails here rather than at the TV."""
    import inspect

    from pymobiledevice3 import bonjour
    from pymobiledevice3.remote import tunnel_service
    from pymobiledevice3.remote.userspace_tunnel import TunnelProvider, UserspaceRsdTunnel

    assert "provider_factory" in inspect.signature(UserspaceRsdTunnel).parameters
    assert {"aopen", "aclose"} <= set(dir(UserspaceRsdTunnel))
    assert TunnelProvider._fields[:2] == ("service", "lockdown")
    assert callable(bonjour.browse_remotepairing_manual_pairing)
    assert callable(bonjour.iter_browse_remotepairing)
    assert callable(tunnel_service.validate_auth_tag)
    assert tunnel_service.PEER_ALT_IRK_KEY == "peer_alt_irk"
    service = tunnel_service.RemotePairingManualPairingService
    assert issubclass(service, tunnel_service.RemotePairingTunnelService)
    for name in ("open_stream", "connect", "close", "pair_record_path", "remote_identifier",
                 "_request_pair_consent", "_send_pairing_data", "_receive_plain_response",
                 "_receive_pairing_data", "_decode_bytes_if_needed", "decode_tlv",
                 "remote_device_model", "_validate_pairing"):
        assert hasattr(service, name), name
    assert "connect_timeout" in inspect.signature(tunnel_service.RemotePairingTunnelService).parameters


def test_the_jit_engine_s_pymobiledevice3_calls_exist() -> None:
    """Every pymobiledevice3 name `graft_ipa/jit/` reaches, on the version
    installed (inside the declared range)."""
    import inspect

    from pymobiledevice3 import usbmux
    from pymobiledevice3.exceptions import MissingManifestError  # noqa: F401
    from pymobiledevice3.remote.remote_service_discovery import RemoteServiceDiscoveryService
    from pymobiledevice3.remote.tunnel_service import CoreDeviceTunnelProxy
    from pymobiledevice3.remote.userspace_tunnel import TunnelProvider, UserspaceRsdTunnel
    from pymobiledevice3.restore.tss import TSS_CONTROLLER_ACTION_URL, TSSRequest  # noqa: F401
    from pymobiledevice3.services.cryptexd import (
        DDI_CRYPTEX_IDENTIFIER,  # noqa: F401
        CryptexdService,
        load_cryptex1_assets,  # noqa: F401
        require_ddi_cryptex_support,  # noqa: F401
    )
    from pymobiledevice3.services.dvt.instruments.device_info import DeviceInfo
    from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider  # noqa: F401
    from pymobiledevice3.services.dvt.instruments.process_control import ProcessControl
    from pymobiledevice3.services.mobile_image_mounter import (
        PersonalizedImageMounter,
        remove_personalized_ddi,  # noqa: F401
        select_build_identity,  # noqa: F401
    )

    assert "provider_factory" in inspect.signature(UserspaceRsdTunnel).parameters
    assert {"aopen", "aclose"} <= set(dir(UserspaceRsdTunnel))
    assert TunnelProvider._fields == ("service", "lockdown")
    assert callable(CoreDeviceTunnelProxy.create)
    assert {"start_suspended", "kill_existing"} <= set(inspect.signature(ProcessControl.launch).parameters)
    assert callable(DeviceInfo.proclist)
    assert callable(RemoteServiceDiscoveryService.start_lockdown_developer_service)
    for name in ("is_image_mounted", "raise_if_cannot_mount", "query_personalization_manifest",
                 "query_personalization_identifiers", "query_nonce", "lookup_image", "upload_image",
                 "mount_image"):
        assert callable(getattr(PersonalizedImageMounter, name)), name
    for name in ("copy_installed", "uninstall", "read_personalization_identifiers", "cryptex_nonce",
                 "install"):
        assert callable(getattr(CryptexdService, name)), name
    assert hasattr(CryptexdService, "__aenter__") and callable(ProcessControl.kill)
    assert callable(TSSRequest.tags) and callable(TSSRequest.add_cryptex1_tags)
    assert callable(TSSRequest.apply_restore_request_rules)
    assert callable(usbmux.list_devices)


def test_the_bundle_pins_a_version_inside_it() -> None:
    lock = (REPO / "bundle" / "requirements.lock").read_text()
    (pinned,) = re.findall(r"^pymobiledevice3==(\S+)", lock, re.MULTILINE)
    assert Version(pinned) in _declared().specifier, f"the bundle pins {pinned}"


#: Every public method of `HouseArrestService` (and so of `AfcService` and
#: `LockdownService`, which it extends) in pymobiledevice3 10.4.0, the
#: declared floor before 2.5, read off the 10.4.0 sources. No `fseek` or `ftell`: those
#: came later (11.58.0 has both), so a call to one failed with AttributeError
#: on a floor install (combined fix check #5).
FLOOR_AFC_API = frozenset({
    "aclose", "close", "connect", "create", "dirlist", "exists", "fclose", "fopen", "fread", "fwrite",
    "get_device_info", "get_file_contents", "isdir", "link", "listdir", "lock", "makedirs", "os_stat",
    "pull", "push", "rename", "resolve_path", "rm", "rm_single", "send_command", "service",
    "set_file_contents", "shell", "stat", "wait_exists", "walk",
})
#: Methods graft uses only behind `getattr(ha, name, None)`, with a fallback
#: for a floor install.
OPTIONAL_AFC_API = frozenset({"fseek"})
#: What graft calls its AFC and HouseArrest services.
_AFC_NAMES = frozenset({"ha", "afc"})


def _afc_uses() -> tuple[set[str], set[str]]:
    """(methods called on an AFC service, names looked up with getattr) in graft_ipa."""
    import ast

    called, looked_up = set(), set()
    for py in (REPO / "graft_ipa").rglob("*.py"):
        for node in ast.walk(ast.parse(py.read_text())):
            if not isinstance(node, ast.Call):
                continue
            f = node.func
            if isinstance(f, ast.Attribute) and isinstance(f.value, ast.Name) and f.value.id in _AFC_NAMES:
                called.add(f.attr)
            if (isinstance(f, ast.Name) and f.id == "getattr" and len(node.args) >= 2
                    and isinstance(node.args[0], ast.Name) and node.args[0].id in _AFC_NAMES
                    and isinstance(node.args[1], ast.Constant)):
                assert len(node.args) == 3, "an optional method needs a default, for the floor"
                looked_up.add(node.args[1].value)
    return called, looked_up


def test_every_afc_call_graft_makes_exists_at_the_declared_floor() -> None:
    """The AFC calls installs make exist at 10.4.0 (`FLOOR_AFC_API` is read
    off its sources), and so at the declared floor, now 11.61: a call to a
    method 10.4.0 lacks still sits behind a getattr fallback."""
    assert Version("11.61.0") in _declared().specifier and Version("11.60.9") not in _declared().specifier
    called, looked_up = _afc_uses()
    assert "fopen" in called and "fread" in called, "premise: the scan sees the tail read"
    assert called - FLOOR_AFC_API == set(), "not in pymobiledevice3 10.4.0: raise the floor, or fall back"
    assert looked_up <= OPTIONAL_AFC_API | FLOOR_AFC_API, looked_up


def test_the_recorded_floor_api_is_still_there_in_the_installed_release() -> None:
    """The list above is not invented: every method on it exists in the
    pymobiledevice3 this suite runs against (10.4.0 or 11.x)."""
    from pymobiledevice3.services.house_arrest import HouseArrestService

    assert {m for m in FLOOR_AFC_API if not hasattr(HouseArrestService, m)} == set()
