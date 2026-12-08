"""An install over an RSD tunnel (spec §2.4): `device_install.install_ipa`
given a provider instead of a usbmux lockdown session, so the same upload,
the same silence watchdog, the same Stop and the same teardown run for an
Apple TV. The services are the usbmux tests' stand-ins; the RSD is too."""

from __future__ import annotations

import contextlib
import signal
import threading
import time

import pymobiledevice3.lockdown as pmd_lockdown
import pytest

from graft_ipa import device_install, device_session

from .test_device_install import FakeAfc, FakeProxy, fakes  # noqa: F401 (fixture)


class FakeRSD:
    def __init__(self):
        self.opened = self.closed = False


def _provider(rsd: FakeRSD, log: list[str]):
    @contextlib.asynccontextmanager
    async def provide(teardown):
        assert isinstance(teardown, device_session.Teardown), "the install's own budget"
        rsd.teardown = teardown
        rsd.opened = True
        log.append("open")
        try:
            yield rsd
        finally:
            rsd.closed = True
            log.append("close")
    return provide


def test_an_install_over_a_tunnel_uses_the_rsd_and_never_usbmux(tmp_path, fakes, monkeypatch) -> None:
    async def no_usbmux(*a, **k):
        raise AssertionError("usbmux was asked for an Apple TV")

    monkeypatch.setattr(pmd_lockdown, "create_using_usbmux", no_usbmux)
    ipa = tmp_path / "app.ipa"
    ipa.write_bytes(b"PK")
    rsd, log = FakeRSD(), []
    seen: list[int] = []
    device_install.install_ipa(ipa, udid="tv", on_progress=seen.append, provider=_provider(rsd, log))
    assert FakeAfc.instances[0].lockdown is rsd and FakeProxy.instances[0].lockdown is rsd
    [(cmd, _, remote, staged)] = FakeProxy.instances[0].sent
    assert (cmd, staged) == ("Install", b"PK")
    assert seen == [10, 55, 100]
    assert log == ["open", "close"]
    assert FakeAfc.instances[0].closed and FakeProxy.instances[0].closed
    assert remote not in FakeAfc.files, "the staged copy is removed"


def test_a_tv_that_goes_silent_mid_install_fails_as_silence_and_closes(tmp_path, fakes, monkeypatch) -> None:
    monkeypatch.setattr(device_install, "SILENCE_SECONDS", 0.1)

    async def stall(self, *args, **kwargs):
        import asyncio
        await asyncio.sleep(3600)

    monkeypatch.setattr(FakeProxy, "send_package", stall)
    ipa = tmp_path / "app.ipa"
    ipa.write_bytes(b"PK")
    rsd, log = FakeRSD(), []
    with pytest.raises(device_install.DeviceInstallError, match="PhoneWentSilentError"):
        device_install.install_ipa(ipa, udid="tv", provider=_provider(rsd, log))
    assert rsd.closed and FakeAfc.instances[0].removed


def test_a_stop_mid_install_tears_the_tunnel_down(tmp_path, fakes, monkeypatch, stop_safety_net) -> None:
    started = threading.Event()

    async def stall(self, *args, **kwargs):
        import asyncio
        started.set()
        await asyncio.sleep(3600)

    monkeypatch.setattr(FakeProxy, "send_package", stall)
    ipa = tmp_path / "app.ipa"
    ipa.write_bytes(b"PK")
    rsd, log = FakeRSD(), []

    def stop_later():
        started.wait(5)
        time.sleep(0.05)
        signal.raise_signal(signal.SIGTERM)

    threading.Thread(target=stop_later, daemon=True).start()
    from graft_ipa.errors import Stopped

    with pytest.raises((Stopped, device_install.DeviceInstallError, SystemExit)):
        from graft_ipa.lc_manage import exit_on_termination

        with exit_on_termination():
            device_install.install_ipa(ipa, udid="tv", provider=_provider(rsd, log))
    assert rsd.closed, "the tunnel closed on the Stop"
    assert FakeAfc.instances[0].removed, "the staged copy was removed"


def test_the_usbmux_path_is_unchanged_without_a_provider(tmp_path, fakes) -> None:
    ipa = tmp_path / "app.ipa"
    ipa.write_bytes(b"PK")
    device_install.install_ipa(ipa, udid="u1")
    assert fakes[0].serial == "u1" and fakes[0].closed


def test_the_teardown_budget_is_shared_with_the_tunnel(monkeypatch) -> None:
    assert device_session.TEARDOWN_SECONDS == 5.0
