"""Asking Apple to approve the developer disk image for one device (TSS),
with a time limit that holds (release review B2).

The request is built from pymobiledevice3's public pieces (`TSSRequest`,
`select_build_identity`, `add_cryptex1_tags`) and posted by Graft, with
requests' own timeout, on a daemon thread (`threads.in_daemon_thread`).
`personalized_request` follows pymobiledevice3's
`request_personalization_manifest` (11.59 to 11.61) minus its post;
`tests/test_jit_tss.py` checks the two build the same request, so a change
upstream fails there first. Apple receives the device's ECID, a nonce,
board, chip and security-domain ids, and the device's other `Ap,*`
personalization identifiers (product type, OS version and similar); never
the UDID.

The post is plain HTTP, as Apple's server is, so it never follows a
redirect: a network's sign-in page answering with a 307 would have the
request, ECID included, sent on. The answer is read in chunks, refused past
`MAX_ANSWER` (Apple's is a few kilobytes), and the reading stops at the
next chunk once nobody waits for it, after the limit or a Stop (release
review).
"""

from __future__ import annotations

import plistlib
import threading
from typing import Any

from . import threads

CONNECT_SECONDS, READ_SECONDS = 10.0, 30.0
#: The whole request, however its connect and reads add up.
TSS_SECONDS = 30.0
#: The most of an answer read: Apple's is a few kilobytes.
MAX_ANSWER = 1024 * 1024
_CHUNK = 1 << 14
_HEADERS = {
    "Cache-Control": "no-cache",
    "Content-type": 'text/xml; charset="utf-8"',
    "User-Agent": "InetURL/1.0",
    "Expect": "100-continue",
}


class Unreachable(Exception):
    """No answer: offline, or no answer in time."""


class Refused(Exception):
    """Apple answered and said no (its MESSAGE)."""


class Unexpected(Exception):
    """An answer that isn't Apple's: no MESSAGE=, as a network's sign-in page sends."""


def personalized_request(build_manifest: dict[str, Any], identifiers: dict[str, Any], ecid: int,
                         nonce: bytes) -> dict[str, Any]:
    """The request for a personalized image: NoSuchBuildIdentityError when
    the manifest doesn't list the device."""
    from pymobiledevice3.restore.tss import TSSRequest
    from pymobiledevice3.services.mobile_image_mounter import select_build_identity

    request = TSSRequest()
    request.update({k: v for k, v in identifiers.items() if k.startswith("Ap,")})
    manifest = select_build_identity(build_manifest, identifiers)["Manifest"]
    parameters = {"ApProductionMode": True, "ApSecurityDomain": 1, "ApSecurityMode": True,
                  "ApSupportsImg4": True}
    request.update({
        "@ApImg4Ticket": True, "@BBTicket": True,
        "ApBoardID": identifiers["BoardId"], "ApChipID": identifiers["ChipID"], "ApECID": ecid,
        "ApNonce": nonce, "ApProductionMode": True, "ApSecurityDomain": 1, "ApSecurityMode": True,
        "SepNonce": b"\x00" * 20, "UID_MODE": False,
    })
    rules = manifest["LoadableTrustCache"]["Info"].get("RestoreRequestRules")
    for key, entry in manifest.items():
        if entry.get("Info") is None or not entry.get("Trusted", False):
            continue
        tss_entry = {k: v for k, v in entry.items() if k != "Info"}
        if rules:
            tss_entry = request.apply_restore_request_rules(tss_entry, parameters, rules)
        if entry.get("Digest") is None:
            tss_entry["Digest"] = b""
        request.update({key: tss_entry})
    return request.tags()


def cryptex_request(assets: Any, identifiers: dict[str, Any], nonce: bytes) -> dict[str, Any]:
    """The request for the iOS 27 cryptex (`CryptexdService.auto_install_ddi`'s, minus its post)."""
    from pymobiledevice3.restore.tss import TSSRequest

    request = TSSRequest()
    request.add_cryptex1_tags(assets.build_identity, identifiers, nonce)
    return request.tags()


def _post(body: bytes, stop: threading.Event) -> bytes:
    """Apple's answer to `body`: never a redirect followed, at most
    `MAX_ANSWER` bytes, and read no further once `stop` is set."""
    import requests
    from pymobiledevice3.restore.tss import TSS_CONTROLLER_ACTION_URL

    got = bytearray()
    with requests.post(TSS_CONTROLLER_ACTION_URL, headers=_HEADERS, data=body, stream=True,
                       allow_redirects=False, timeout=(CONNECT_SECONDS, READ_SECONDS)) as response:
        if response.is_redirect:
            raise Unexpected(f"a redirect ({response.status_code}), not Apple's answer")
        for chunk in response.iter_content(_CHUNK):
            if stop.is_set():
                raise Unreachable("nobody is waiting for the answer any more")
            got += chunk
            if len(got) > MAX_ANSWER:
                raise Unexpected(f"an answer over {MAX_ANSWER} bytes")
    return bytes(got)


def parse(content: bytes) -> dict[str, Any]:
    if b"MESSAGE=" not in content:
        raise Unexpected("no MESSAGE= in the answer")
    message = content.split(b"MESSAGE=", 1)[1].split(b"&", 1)[0].decode("utf-8", "replace")
    if message != "SUCCESS":
        raise Refused(message)
    try:
        answer = plistlib.loads(content.split(b"REQUEST_STRING=", 1)[1])
    except (IndexError, plistlib.InvalidFileException, ValueError) as e:
        raise Unexpected(f"an answer with no readable request string: {e}") from e
    if not isinstance(answer, dict):
        raise Unexpected("an answer that isn't a dictionary")
    return answer


async def send(request: dict[str, Any]) -> dict[str, Any]:
    """Post `request`, and Apple's answer. A cancel returns at once."""
    import asyncio

    body = plistlib.dumps(request)
    stop = threading.Event()
    try:
        content = await asyncio.wait_for(
            threads.in_daemon_thread(lambda: _post(body, stop), name="graft-tss"), TSS_SECONDS)
    except TimeoutError:
        raise Unreachable(f"no answer in {TSS_SECONDS:.0f} s") from None
    except OSError as e:  # requests' errors are IOError's
        raise Unreachable(f"{type(e).__name__}: {e}") from e
    finally:
        stop.set()  # after the limit or a Stop, the thread reads no further
    return parse(content)
