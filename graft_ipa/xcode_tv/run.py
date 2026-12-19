"""The one seam for every external command this package runs: a `Runner`.
Tests hand the code a fake with the same `run`; the real one is refused under
the suite (`tests/device_guard.py`)."""

from __future__ import annotations

import subprocess
from pathlib import Path

from ..child_env import child_env


class Runner:
    def run(self, cmd: list[str], *, env: dict[str, str] | None = None, cwd: Path | None = None,
            timeout: float = 600) -> subprocess.CompletedProcess[str]:
        """Run `cmd` (never through a shell), with this process's environment
        less Graft's secrets (`child_env`), `env` added on top, and return
        its result, whatever its exit status. A command that doesn't finish in `timeout` seconds
        raises `subprocess.TimeoutExpired`; a missing program raises OSError.
        Its stdin is /dev/null: run in Terminal, a tool that prompts ends
        rather than waiting on the terminal."""
        return subprocess.run(cmd, env=child_env(env), cwd=cwd, timeout=timeout, stdin=subprocess.DEVNULL,
                              capture_output=True, text=True, check=False)
