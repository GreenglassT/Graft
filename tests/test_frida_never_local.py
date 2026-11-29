"""Graft asks frida only about a USB device: by its UDID (`get_device(udid)`)
or frida's `get_usb_device`. Never frida's local device, the Mac itself
(2.4's release gate 3): its paths inject into the Mac's own processes, and in
Graft.app they would meet the hardened runtime.

A scan of every Python file under graft_ipa/, frida_probe.py among them,
for each way code can take the local device: `get_local_device` (called,
referenced, or named in a string, as for `getattr`); "local" as a device id;
or a device chosen because its `type` is "local". Enumerating devices is
fine, and so is keeping only the USB ones.
"""

from __future__ import annotations

import ast
from pathlib import Path

import pytest

import graft_ipa

GRAFT_IPA = Path(graft_ipa.__file__).resolve().parent

#: frida's calls that take a device by its id.
BY_ID = {"get_device", "get_device_by_id"}


def _is_local(node: ast.AST) -> bool:
    return isinstance(node, ast.Constant) and node.value == "local"


def _names_local(node: ast.AST) -> bool:
    """"local", alone or among the values of a tuple, list or set."""
    return _is_local(node) or (isinstance(node, (ast.Tuple, ast.List, ast.Set)) and any(map(_is_local, node.elts)))


def _is_type(node: ast.AST) -> bool:
    return isinstance(node, ast.Attribute) and node.attr == "type"


def local_device_uses(source: str, filename: str = "<source>") -> list[str]:
    """`<file>:<line>: <what>` for each place `source` takes frida's local device."""
    found = []
    for node in ast.walk(ast.parse(source, filename)):
        where = f"{filename}:{getattr(node, 'lineno', '?')}"
        if ((isinstance(node, ast.Attribute) and node.attr == "get_local_device")
                or (isinstance(node, ast.Name) and node.id == "get_local_device")
                or (isinstance(node, ast.alias) and node.name == "get_local_device")
                or (isinstance(node, ast.Constant) and node.value == "get_local_device")):
            found.append(f"{where}: get_local_device")
        elif isinstance(node, ast.Call):
            name = node.func.attr if isinstance(node.func, ast.Attribute) else getattr(node.func, "id", None)
            if name in BY_ID and any(_is_local(a) for a in [*node.args, *(k.value for k in node.keywords)]):
                found.append(f'{where}: {name}("local")')
        elif isinstance(node, ast.Compare):
            operands = [node.left, *node.comparators]
            for op, left, right in zip(node.ops, operands, operands[1:], strict=False):
                if isinstance(op, (ast.Eq, ast.Is, ast.In)) and (
                        (_is_type(left) and _names_local(right)) or (_is_type(right) and _names_local(left))):
                    found.append(f'{where}: a device whose type is "local"')
        elif isinstance(node, ast.Match) and _is_type(node.subject):
            if any(_is_local(p.value) for case in node.cases for p in ast.walk(case.pattern)
                   if isinstance(p, ast.MatchValue)):
                found.append(f'{where}: a device whose type is "local"')
    return found


def _sources() -> list[Path]:
    return sorted(p for p in GRAFT_IPA.rglob("*.py") if "__pycache__" not in p.parts)


def test_no_code_under_graft_ipa_takes_frida_s_local_device():
    files = _sources()
    names = {str(p.relative_to(GRAFT_IPA)) for p in files}
    # The scan reads the code that asks frida, or it proves nothing.
    assert {"frida_probe.py", "dump/frida_client.py", "dump/backends/frida_ios_dump.py",
            "dump/launch.py", "decrypt_ready.py"} <= names, sorted(names)
    found = [hit for p in files for hit in local_device_uses(p.read_text(), str(p.relative_to(GRAFT_IPA)))]
    assert found == [], "Graft takes frida's local device:\n" + "\n".join(found)


def test_the_launcher_frida_ios_dump_runs_takes_no_local_device():
    """The launcher dump.py runs under is code in a string, which the scan
    above reads as one constant, so it is parsed and scanned on its own. It
    wraps frida's device manager to hand dump.py the device asked for."""
    from graft_ipa.dump.backends import frida_ios_dump

    launcher = frida_ios_dump.LAUNCHER
    assert "get_device_manager" in launcher, "premise: the launcher chooses the device"
    assert local_device_uses(launcher, "frida_ios_dump.LAUNCHER") == []
    # The scan reads it: the same code taking the local device is found.
    assert len(local_device_uses(launcher + "device = frida.get_local_device()\n")) == 1


@pytest.mark.parametrize("planted", [
    "device = frida.get_local_device()",
    "pick = frida.get_local_device",
    "from frida import get_local_device",
    "device = get_local_device()",
    "device = getattr(frida, 'get_local_device')()",
    "device = frida.get_device('local', timeout=10)",
    "device = frida.get_device(id='local')",
    "device = frida.get_device_manager().get_device_by_id('local')",
    "device = [d for d in frida.enumerate_devices() if d.type == 'local'][0]",
    "device = next(d for d in frida.enumerate_devices() if 'local' == d.type)",
    "device = [d for d in frida.enumerate_devices() if d.type in ('usb', 'local')][0]",
    "device = frida.get_device_matching(lambda d: d.type == 'local')",
    "match d.type:\n    case 'local':\n        device = d",
])
def test_the_scan_finds_each_way_of_taking_the_local_device(planted):
    assert len(local_device_uses(planted)) == 1, planted


@pytest.mark.parametrize("fine", [
    "device = frida.get_usb_device(timeout=10)",
    "device = frida.get_device(udid, timeout=10)",
    "usb = [d for d in frida.enumerate_devices() if d.type == 'usb']",
    "others = [d for d in frida.enumerate_devices() if d.type != 'local']",
    "rows = [{'id': d.id, 'type': d.type} for d in frida.enumerate_devices()]",
    "where = 'local'",
])
def test_the_scan_leaves_usb_devices_and_listing_alone(fine):
    assert local_device_uses(fine) == [], fine
