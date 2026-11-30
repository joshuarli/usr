#!/usr/bin/env python3
"""Refuse to measure on a busy host unless perf-gate-ready says otherwise."""
from __future__ import annotations

import os
import shutil
import subprocess
import sys


def main() -> int:
    gate = shutil.which("perf-gate-ready")
    if gate is not None:
        result = subprocess.run([gate], capture_output=True, text=True)
        if result.returncode != 0:
            sys.stderr.write(result.stdout)
            sys.stderr.write(result.stderr)
            print("img-codec: host is not quiet; perf-gate-ready exited " + str(result.returncode), file=sys.stderr)
            return 1
        return 0
    cpus = os.cpu_count() or 1
    try:
        load = os.getloadavg()[0]
    except OSError:
        return 0
    limit = max(1.0, cpus * 0.5)
    if load > limit:
        print(f"img-codec: host is not quiet; load {load:.2f} exceeds {limit:.2f}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
