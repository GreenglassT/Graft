"""Which backends suit which frida-server major: the one table that decides.

The phone's frida-server major is read (`frida_client.server_major`), and each
backend's own `status` checks itself against this table, so a backend the
table rules out is simply unusable, with a reason. Everything else (the
summary, the recommendation, the opening backend, the fallback) reads that.
`order_for` also ranks the usable ones (`backends.ordered`).

**Provisional, every row**, until a dump on a jailbroken iPhone or iPad confirms it. 16
is today's setup written down: frida-ios-dump at its last frida-16 commit,
then bagbak 4.x. 17 is what the tools say of themselves: bagbak 5.x bundles
frida 17, and the pinned frida-ios-dump speaks only 16. A major the table
doesn't know, or one that couldn't be read, keeps today's order, so a frida 16
phone dumps exactly as it did before the table existed.
"""

from __future__ import annotations

import re
import shlex
from dataclasses import dataclass

from .. import tools
from .base import BAGBAK, FRIDA

#: The bagbak that speaks frida 16, in every hint that names it.
BAGBAK_4_INSTALL = "npm install -g bagbak@4.0.3"

#: frida-server major -> the backends that can dump against it, best first,
#: and what each needs on this Mac for it: a name, and the command when there
#: is one (`{pip}` is frida-ios-dump's virtualenv's). PROVISIONAL, every row:
#: see the module docstring.
BACKENDS_BY_FRIDA_MAJOR: dict[int, dict[str, tuple[str, str | None]]] = {
    16: {
        FRIDA: ("frida 16 in frida-ios-dump's virtualenv", "{pip} install 'frida==16.*'"),
        BAGBAK: ("bagbak 4.x", BAGBAK_4_INSTALL),
    },
    17: {
        BAGBAK: ("bagbak 5.x", None),
    },
}

#: For a major the table doesn't know, or one that couldn't be read: today's.
DEFAULT_ORDER: tuple[str, ...] = (FRIDA, BAGBAK)

#: The (frida-server major, backend) pairs seen to dump an app on a real
#: device. One, so far: frida-ios-dump against frida-server 16.6.6 (a rootless
#: iPhone on iOS 16.3.1, 2026-11-28). On that device bagbak 4.0.3 against 16
#: timed out after the download every time, and bagbak 5.1.2 against
#: frida-server 17 handed back the installed binary, its decryption untaken.
#: The other rows stay usable, as tools the table says can dump, but unproven.
PROVEN: frozenset[tuple[int, str]] = frozenset({(16, FRIDA)})

#: The setup that has dumped on a real device, for every hint that names it.
#: build.frida.re serves only the newest frida-server (17), so 16.6.6 comes
#: from frida's own GitHub release, and is held so the package manager doesn't
#: move it.
PROVEN_SETUP = (
    "frida-server 16.6.6 on the device with frida-ios-dump on this Mac: from "
    "https://github.com/frida/frida/releases/tag/16.6.6, "
    "frida_16.6.6_iphoneos-arm64.deb (iphoneos-arm on a rootful jailbreak), "
    "installed on the device as root with `apt-mark unhold re.frida.server; "
    "dpkg -i frida_16.6.6_iphoneos-arm64.deb; apt-mark hold re.frida.server`"
)

#: The frida-server that has dumped on a real device (`PROVEN`).
PROVEN_SERVER = "16.6.6"

#: Where frida's own release of the proven frida-server lives. build.frida.re
#: serves only the newest (17), so 16.6.6 comes from here.
FRIDA_SERVER_RELEASE = f"https://github.com/frida/frida/releases/download/{PROVEN_SERVER}"


@dataclass(frozen=True)
class FridaServerDeb:
    filename: str
    #: Pinned: GitHub publishes no checksum index for these.
    sha256: str
    #: Whether this deb has been installed and dumped with on a real device.
    tested: bool
    #: Where its launch daemon's plist lands.
    plist: str


#: rootless: verified on a rootless iPhone (its frida-server and agent are byte
#: for byte the ones that dumped there). rootful: the same frida-server binary,
#: never installed on a rootful device.
FRIDA_SERVER_DEBS = {
    "rootless": FridaServerDeb(
        "frida_16.6.6_iphoneos-arm64.deb",
        "2049b5a22f41997f253481788de0fc61d222de95b65383f1b321af9fb4b30a70",
        True, "/var/jb/Library/LaunchDaemons/re.frida.server.plist"),
    "rootful": FridaServerDeb(
        "frida_16.6.6_iphoneos-arm.deb",
        "e0a58b8b050c895ddb76b09131917e7ecce9cbfa735e79370588952e308e8536",
        False, "/Library/LaunchDaemons/re.frida.server.plist"),
}


@dataclass(frozen=True)
class FridaServerSetup:
    deb: FridaServerDeb
    #: Shell lines for the person to run on this Mac, in order: the download,
    #: then the checksum, the copy and the install as one `&&` chain, the
    #: install as root on the device over SSH. Graft shows them; it doesn't
    #: run them (2.5).
    steps: tuple[str, ...]


def frida_server_setup(jailbreak_type: str | None, udid: str | None) -> FridaServerSetup | None:
    """The steps that put the proven frida-server on this device, or None
    when the jailbreak type isn't known (the deb can't be chosen).

    The device is reached through Graft's own relay, `graft --usbmux-connect
    <udid> 22`, as ssh's ProxyCommand: it pins the device by UDID, opens no
    local port, and needs nothing installed (it was libimobiledevice's
    inetcat). A tunnel on a fixed port (`iproxy … 2222:22`) reaches whatever
    already holds that port, as root, when something does. Nothing is copied
    or installed unless the pinned SHA-256 matched."""
    deb = FRIDA_SERVER_DEBS.get(jailbreak_type or "")
    if deb is None:
        return None
    f = shlex.quote(deb.filename)
    # Quoted twice: the launcher and the UDID for the shell ssh runs the
    # ProxyCommand with, and the whole `-o` value as one word for the
    # person's own shell. `%` doubled: ssh reads `%h`, `%p`… in a
    # ProxyCommand, and `%%` as a `%`.
    relay = (f"{shlex.quote(tools.graft_launcher())} --usbmux-connect "
             f"{shlex.quote(udid or '<udid>')} 22").replace("%", "%%")
    proxy = "-o " + shlex.quote(f"ProxyCommand={relay}")
    # `apt-mark unhold` fails on a frida-server that wasn't installed from a
    # deb, and that mustn't stop the install; dpkg failing stops the hold and
    # the unload. The load runs either way.
    remote = (f"apt-mark unhold re.frida.server; dpkg -i /var/tmp/{f} && "
              f"apt-mark hold re.frida.server && launchctl unload {deb.plist}; "
              f"launchctl load {deb.plist}")
    return FridaServerSetup(deb=deb, steps=(
        f"curl -fLO {FRIDA_SERVER_RELEASE}/{deb.filename}",
        f"echo '{deb.sha256}  {deb.filename}' | shasum -a 256 -c - && "
        f"scp {proxy} {f} root@device:/var/tmp/ && "
        f"ssh {proxy} root@device {shlex.quote(remote)}",
    ))


def proven(frida_major: int | None, backend: str) -> bool:
    """Whether `backend` has dumped against this frida-server major on a real
    device (`PROVEN`); False for a major that couldn't be read."""
    return frida_major is not None and (frida_major, backend) in PROVEN


def major_of(version: str | None) -> int | None:
    """The major of a frida version ("16.7.19" is 16), or None."""
    m = re.match(r"\s*(\d+)(?:\.|\s*$)", version or "")
    return int(m.group(1)) if m else None


def order_for(frida_major: int | None) -> tuple[str, ...]:
    """The backends that can dump against this frida-server major, best first."""
    row = BACKENDS_BY_FRIDA_MAJOR.get(frida_major) if frida_major is not None else None
    return tuple(row) if row else DEFAULT_ORDER


def supports(frida_major: int | None, backend: str) -> bool:
    """Whether `backend` can dump against this frida-server major."""
    return backend in order_for(frida_major)


def needs(
    frida_major: int, *, pip: str = "pip", only: str | None = None, brief: bool = False,
) -> str | None:
    """What this Mac needs to dump against this frida-server major, from the
    table ("frida 16 in frida-ios-dump's virtualenv (`…`) or bagbak 4.x (`…`)"),
    or only `only`'s; `brief` leaves the commands out. None for a major (or a
    backend) the table doesn't have."""
    found = [
        what if brief or not command else f"{what} (`{command.format(pip=pip)}`)"
        for name, (what, command) in BACKENDS_BY_FRIDA_MAJOR.get(frida_major, {}).items()
        if only in (None, name)
    ]
    return " or ".join(found) or None


def each_major(*, besides: int | None = None, pip: str = "pip", only: str | None = None,
               brief: bool = False) -> str:
    """Each known major's needs, for when the phone's major isn't known,
    leaving out `besides`, a major the phone is known not to run."""
    return "; ".join(
        f"for frida-server {major}, {needs(major, pip=pip, only=only, brief=brief)}"
        for major in BACKENDS_BY_FRIDA_MAJOR
        if major != besides and needs(major, only=only)
    )
