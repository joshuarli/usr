"""Start the real interactive Claude CLI in a PTY with Code Mode requested and classify its startup.

No keystroke is ever sent, so no prompt reaches the model and a first-use confirmation (an
account-level choice) is reported, never answered. The session ends with SIGTERM to its process group.
"""

from __future__ import annotations

import os
import pty
import re
import select
import signal
import struct
import subprocess
import time
import fcntl
import termios
from dataclasses import dataclass
from pathlib import Path
from typing import Literal

ANSI = re.compile(rb"\x1b\[[0-9;?<>=]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[@-Z\\-_]")
ON = "Code Mode (experimental) is on"
RESTART = "Code Mode (experimental) will be on after you quit"
UNAVAILABLE_PREFIX = "Code Mode (experimental) isn't available"
DECLINED = "Code Mode (experimental) is off for this session"
CONFIRM = "Yes, turn on Code Mode"


State = Literal["on", "restart", "unavailable", "needs-confirmation", "declined", "no-banner"]


@dataclass(frozen=True)
class Admission:
    state: State
    detail: str
    seconds: float


def text_of(raw: bytes) -> str:
    return ANSI.sub(b"", raw).decode(errors="replace").replace("\r", "")


def squeeze(text: str) -> str:
    """The TUI draws spaces with cursor moves, so compare text with all whitespace removed."""
    return re.sub(r"\s+", "", text)


def classify(screen: str) -> Admission | None:
    flat = squeeze(screen)
    if squeeze(ON) in flat:
        return Admission("on", ON, 0)
    if squeeze(RESTART) in flat:
        return Admission("restart", RESTART, 0)
    unavailable = re.search(re.escape(squeeze(UNAVAILABLE_PREFIX)).replace("'", "['’]") + r"[^⚠❯─]*", flat)
    if unavailable:
        return Admission("unavailable", unavailable.group(0), 0)
    if squeeze(CONFIRM) in flat:
        return Admission("needs-confirmation", "first-use confirmation shown; the owner must answer it", 0)
    if squeeze(DECLINED) in flat:
        return Admission("declined", DECLINED, 0)
    return None


def probe(argv: list[str], cwd: Path, env: dict[str, str], timeout: float = 45) -> tuple[Admission, str]:
    master, slave = pty.openpty()
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 160, 0, 0))
        started = time.monotonic()
        process = subprocess.Popen(argv, cwd=cwd, env=env, stdin=slave, stdout=slave, stderr=slave,
                                   start_new_session=True)
    except BaseException:
        os.close(master)
        raise
    finally:
        os.close(slave)
    raw = bytearray()

    def pump(until: float) -> None:
        """Drain the terminal until the deadline or the child exits; a child blocked on output cannot exit."""
        while time.monotonic() < until and process.poll() is None:
            if not select.select([master], [], [], 0.1)[0]:
                continue
            try:
                chunk = os.read(master, 65536)
            except OSError:
                return  # EIO: the child closed its side of the terminal, so nothing more can arrive.
            raw.extend(chunk)
            if b"\x1b[6n" in chunk:
                os.write(master, b"\x1b[1;1R")

    found: Admission | None = None
    try:
        deadline = started + timeout
        while found is None and time.monotonic() < deadline and process.poll() is None:
            pump(min(deadline, time.monotonic() + 0.5))
            found = classify(text_of(bytes(raw)))
        pump(time.monotonic() + 1.5)
    finally:
        for sig in (signal.SIGTERM, signal.SIGKILL):
            if process.poll() is not None:
                break
            os.killpg(process.pid, sig)
            pump(time.monotonic() + 5)
        os.close(master)
        process.wait()
    elapsed = round(time.monotonic() - started, 2)
    screen = text_of(bytes(raw))
    result = found or Admission("no-banner", "no Code Mode line within the timeout", 0)
    return Admission(result.state, result.detail, elapsed), screen
