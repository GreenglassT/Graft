"""Open with JIT (2.5): a debugger from the Mac that opens an app on a
USB-connected iPhone or iPad, answers its requests for JIT memory, and lets
go, over pymobiledevice3's no-root userspace tunnel.

Nothing here is imported at the CLI's module scope (tests/test_lazy_imports.py).
`diagnose`, `rsp`, `protocol` and `livecontainer` import no pymobiledevice3;
`link`, `ddi`, `readiness` and `session` import it inside their functions.
The protocol is built from the public, MPL-2.0 integration guide the spec
names (§5.5); no AGPL code is copied.
"""
