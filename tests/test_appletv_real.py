"""The real Apple TV, opt-in only (spec §8): with the owner watching, a
reconnect to an already paired TV with no pairing, its facts, then
installing and removing a small built test app.

Skipped unless GRAFT_REAL_APPLETV=1. Needs, from the person running it:

- GRAFT_REAL_APPLETV_UDID: the paired TV's UDID (`graft --devices`);
- GRAFT_REAL_APPLETV_HOME: the HOME whose Graft data folder holds the
  pairing (the suite runs every test under a temporary HOME);
- GRAFT_REAL_APPLETV_IPA (optional): a signed test IPA whose bundle id is
  GRAFT_REAL_APPLETV_BUNDLE_ID, installed and then removed.

The work runs in a child Python started with -I, so the suite's device guard
(which refuses every Bonjour browse and RemotePairing connection in this
process and its ordinary children) doesn't stand in its way: this file is
the one place a test reaches a device, and only when asked to.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

pytestmark = pytest.mark.skipif(
    os.environ.get("GRAFT_REAL_APPLETV") != "1",
    reason="real Apple TV test: opt-in with GRAFT_REAL_APPLETV=1, with the owner watching",
)

REPO = Path(__file__).resolve().parent.parent

_PROBE = """
import asyncio, json, sys
from pathlib import Path
from graft_ipa import data_dirs, device_session
from graft_ipa.appletv import locate
udid = sys.argv[1]
facts = device_session.run(locate.probe(udid, state_dir=data_dirs.state_dir()))
print(json.dumps({"udid": facts.udid, "os_version": facts.os_version,
                  "developer_mode": facts.developer_mode, "model": facts.model}))
"""

_INSTALL_AND_REMOVE = """
import asyncio, json, sys
from pathlib import Path
from graft_ipa import data_dirs, device_install, device_session
from graft_ipa.appletv import locate
udid, ipa, bundle_id = sys.argv[1], Path(sys.argv[2]), sys.argv[3]
state = data_dirs.state_dir()
device_install.install_ipa(ipa, udid=udid, on_trust_prompt=None,
                           provider=lambda td: locate.session(udid, state_dir=state, teardown=td))

async def remove():
    from pymobiledevice3.services.installation_proxy import InstallationProxyService
    async with locate.session(udid, state_dir=state) as rsd:
        proxy = InstallationProxyService(lockdown=rsd)
        installed = bundle_id in await proxy.get_apps(application_type="User")
        await proxy.uninstall(bundle_id)
        gone = bundle_id not in await proxy.get_apps(application_type="User")
        await proxy.close()
        return installed, gone

installed, gone = device_session.run(remove())
print(json.dumps({"installed": installed, "removed": gone}))
"""


def _child(code: str, *args: str) -> dict:
    env = {
        "HOME": os.environ["GRAFT_REAL_APPLETV_HOME"],
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "PYTHONPATH": str(REPO),
    }
    done = subprocess.run([sys.executable, "-I", "-c", f"import sys; sys.path.insert(0, {str(REPO)!r})\n" + code,
                           *args], capture_output=True, text=True, env=env, timeout=300)
    assert done.returncode == 0, done.stderr
    return json.loads(done.stdout.strip().splitlines()[-1])


def test_a_paired_tv_is_reached_without_pairing_and_says_its_facts() -> None:
    udid = os.environ["GRAFT_REAL_APPLETV_UDID"]
    facts = _child(_PROBE, udid)
    assert facts["udid"].casefold() == udid.casefold()
    assert facts["os_version"]


@pytest.mark.skipif(not os.environ.get("GRAFT_REAL_APPLETV_IPA"), reason="no test IPA given")
def test_a_built_test_app_installs_and_is_removed() -> None:
    result = _child(_INSTALL_AND_REMOVE, os.environ["GRAFT_REAL_APPLETV_UDID"],
                    os.environ["GRAFT_REAL_APPLETV_IPA"], os.environ["GRAFT_REAL_APPLETV_BUNDLE_ID"])
    assert result == {"installed": True, "removed": True}
