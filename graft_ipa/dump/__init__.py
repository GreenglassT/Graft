"""Dumping a decrypted app off a jailbroken device: one flow, two backends.

The second half of on-device decryption. `device_apps` names the encrypted
apps; this reads one back after iOS has decrypted its FairPlay pages in
memory, and stages a cryptid-0 IPA where a build, and the app's "Add as
app", find it.

    flow.py          one dump, start to end: the per-device lock, which
                     backend opens, and the one fallback to the other
    result.py        what a backend produced: checked for cryptid 0, trimmed
                     of extensions no tool can decrypt, staged for a build
    backends/        frida-ios-dump and bagbak. Each says whether it can
                     run, runs, and names its own failure
    diagnose.py      every known failure as data: the tool's output, the
                     cause, the fix, and whether the other backend gets past it
    tunnel.py        the usbmux connection to the device's SSH, and the login
    frida_venv.py    which frida-ios-dump runs (Graft.app's own, or a clone
                     with its virtualenv) and with which Python, which
                     Graft's own frida questions run with too
    frida_client.py  those questions: what's running, what's on screen, and
                     which frida-server the device runs
    launch.py        putting the app on screen before frida-ios-dump attaches
    compat.py        which backends suit which frida-server major
    base.py          the names, errors and results the rest share

`graft_ipa.decrypt_ready`, beside this package, is the read-only readiness
check both backends share.

Nothing is imported here, so importing one module doesn't import them all.
"""
