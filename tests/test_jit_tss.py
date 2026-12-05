"""Apple's approval (TSS) with a limit that holds (release review B2): the
request Graft builds is pymobiledevice3's own, the post is Graft's, a post
that never returns ends at TSS_SECONDS with the loop still running, and
Apple's answers are told apart. No network: `tss._post` is a stand-in."""

from __future__ import annotations

import asyncio
import plistlib
import threading
import time

import pytest

from graft_ipa.jit import tss

MANIFEST = {"BuildIdentities": [{
    "ApBoardID": "0x0C", "ApChipID": "0x8130",
    "Manifest": {
        "LoadableTrustCache": {"Info": {}, "Trusted": True, "Digest": b"d1"},
        "PersonalizedDMG": {"Info": {"Path": "Image.dmg"}, "Trusted": True, "Digest": b"d2"},
        "Untrusted": {"Info": {}, "Trusted": False},
        "NoDigest": {"Info": {}, "Trusted": True},
    },
}]}
IDENTIFIERS = {"BoardId": 12, "ChipID": 0x8130, "Ap,SomeKey": 7}


def ok(answer: dict) -> bytes:
    return b"STATUS=0&MESSAGE=SUCCESS&REQUEST_STRING=" + plistlib.dumps(answer)


def test_graft_builds_the_request_pymobiledevice3_would_post(monkeypatch) -> None:
    from pymobiledevice3.restore import tss as upstream
    from pymobiledevice3.services.mobile_image_mounter import request_personalization_manifest

    posted: dict = {}

    async def capture(self):
        posted.update(self.tags())
        return upstream.TSSResponse({"ApImg4Ticket": b"t"})

    monkeypatch.setattr(upstream.TSSRequest, "send_receive", capture)
    asyncio.run(request_personalization_manifest(MANIFEST, IDENTIFIERS, 42, b"nonce"))
    ours = tss.personalized_request(MANIFEST, IDENTIFIERS, 42, b"nonce")
    posted.pop("@UUID"), ours.pop("@UUID")
    assert ours == posted


def test_an_approval_comes_back_as_its_answer(monkeypatch) -> None:
    monkeypatch.setattr(tss, "_post", lambda body, stop: ok({"ApImg4Ticket": b"ticket"}))
    assert asyncio.run(tss.send({"x": 1})) == {"ApImg4Ticket": b"ticket"}


@pytest.mark.parametrize("content, error", [
    (b"STATUS=94&MESSAGE=This device isn't eligible", tss.Refused),
    (b"<html>Sign in to the network</html>", tss.Unexpected),  # a sign-in page answering
    (b"STATUS=0&MESSAGE=SUCCESS", tss.Unexpected),            # no REQUEST_STRING
])
def test_what_apple_said_is_told_apart(monkeypatch, content, error) -> None:
    monkeypatch.setattr(tss, "_post", lambda body, stop: content)
    with pytest.raises(error):
        asyncio.run(tss.send({}))


def test_no_network_is_unreachable(monkeypatch) -> None:
    import requests

    def offline(body, stop):
        raise requests.ConnectionError("no route to host")

    monkeypatch.setattr(tss, "_post", offline)
    with pytest.raises(tss.Unreachable):
        asyncio.run(tss.send({}))


def test_a_post_that_never_returns_ends_at_the_limit_with_the_loop_running(monkeypatch) -> None:
    never = threading.Event()
    monkeypatch.setattr(tss, "_post", lambda body, stop: never.wait(60) and b"")
    monkeypatch.setattr(tss, "TSS_SECONDS", 0.2)
    ticks: list[float] = []

    async def go():
        async def heartbeat():  # the loop keeps turning while the post hangs
            while True:
                ticks.append(time.monotonic())
                await asyncio.sleep(0.02)

        beat = asyncio.ensure_future(heartbeat())
        started = time.monotonic()
        with pytest.raises(tss.Unreachable):
            await tss.send({})
        beat.cancel()
        return time.monotonic() - started

    run_started = time.monotonic()
    try:
        elapsed = asyncio.run(go())
        whole_run = time.monotonic() - run_started  # an executor thread would be joined here
    finally:
        never.set()
    assert elapsed < 1.0 and len(ticks) >= 5 and whole_run < 1.0


def test_a_stop_during_a_post_that_never_returns_ends_at_once(monkeypatch) -> None:
    never = threading.Event()
    monkeypatch.setattr(tss, "_post", lambda body, stop: never.wait(60) and b"")

    async def go():
        task = asyncio.ensure_future(tss.send({}))
        await asyncio.sleep(0.05)
        started = time.monotonic()
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        return time.monotonic() - started

    run_started = time.monotonic()
    try:
        assert asyncio.run(go()) < 0.2
        assert time.monotonic() - run_started < 1.0  # the run's end doesn't wait for the post either
    finally:
        never.set()


class Answer:
    """requests' streamed response, as the post reads it: `chunks` (an
    iterable, perhaps endless), each after `pause` seconds."""

    def __init__(self, chunks=(b"x",), *, status: int = 200, pause: float = 0.0) -> None:
        self.chunks, self.status_code, self.pause = chunks, status, pause
        self.is_redirect = status in (301, 302, 303, 307, 308)
        self.read = 0
        self.closed = False

    def __enter__(self):
        return self

    def __exit__(self, *_a):
        self.closed = True

    def iter_content(self, _size):
        for chunk in self.chunks:
            if self.pause:
                time.sleep(self.pause)
            self.read += 1
            yield chunk


def _serve(monkeypatch, answer: Answer) -> dict:
    import requests

    seen: dict = {}

    def post(url, **kwargs):
        seen.update(kwargs, url=url)
        return answer

    monkeypatch.setattr(requests, "post", post)
    return seen


def test_the_real_post_has_its_own_timeout_and_never_follows_a_redirect(monkeypatch) -> None:
    seen = _serve(monkeypatch, Answer([b"x", b"y"]))
    assert tss._post(b"body", threading.Event()) == b"xy"
    assert seen["timeout"] == (tss.CONNECT_SECONDS, tss.READ_SECONDS)
    assert seen["url"] == "http://gs.apple.com/TSS/controller?action=2" and seen["data"] == b"body"
    # Plain HTTP: a captive portal's 307 would carry the request, ECID and all, on.
    assert seen["allow_redirects"] is False and seen["stream"] is True


@pytest.mark.parametrize("status", [301, 302, 307, 308])
def test_a_redirect_is_not_apple_s_answer(monkeypatch, status) -> None:
    """Whatever its body says: here, an answer that would parse as Apple's."""
    _serve(monkeypatch, Answer([ok({"ApImg4Ticket": b"not apple's"})], status=status))
    with pytest.raises(tss.Unexpected):
        asyncio.run(tss.send({}))


def test_an_answer_past_a_megabyte_is_refused_as_it_s_read(monkeypatch) -> None:
    def big():  # 4 MiB: bounded, so a post with no cap still ends
        for _ in range(64):
            yield b"x" * 65536

    answer = Answer(big())
    _serve(monkeypatch, answer)
    with pytest.raises(tss.Unexpected):
        asyncio.run(tss.send({}))
    assert answer.read <= tss.MAX_ANSWER // 65536 + 1 and answer.closed


@pytest.mark.parametrize("how", ["limit", "stop"])
def test_the_reading_thread_stops_after_the_limit_or_a_stop(monkeypatch, how) -> None:
    """The thread isn't joined (`threads.in_daemon_thread`), but it no longer
    reads on once nobody waits for it."""
    def endless():
        while True:
            yield b"x"

    answer = Answer(endless(), pause=0.01)
    _serve(monkeypatch, answer)
    monkeypatch.setattr(tss, "TSS_SECONDS", 0.1 if how == "limit" else 30.0)

    async def go():
        task = asyncio.ensure_future(tss.send({}))
        if how == "stop":
            await asyncio.sleep(0.1)
            task.cancel()
        with pytest.raises((tss.Unreachable, asyncio.CancelledError)):
            await task

    asyncio.run(go())
    time.sleep(0.05)
    after = answer.read
    time.sleep(0.2)
    assert answer.read <= after + 1 and answer.read > 0
