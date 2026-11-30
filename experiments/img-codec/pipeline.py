#!/usr/bin/env python3
"""Encode the frozen corpus in one bounded img invocation."""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: pipeline.py CORPUS OUT", file=sys.stderr)
        return 2
    corpus, out = Path(sys.argv[1]), Path(sys.argv[2])
    config = json.loads((Path(__file__).resolve().with_name("config.json")).read_text())
    img = shutil.which("img")
    if img is None:
        print("img-codec: img is not on PATH", file=sys.stderr)
        return 2
    out.mkdir(parents=True, exist_ok=True)
    sources = [str(corpus / (name + ".png")) for name in config["cases"]]
    jobs = min(int(config["max_jobs"]), os.cpu_count() or 1)
    command = [img, "convert", *sources, "--format", config["format"],
               "--score", str(config["score"]), "--effort", config["effort"],
               "--out-dir", str(out), "--jobs", str(jobs), "--quiet"]
    subprocess.run(command, check=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
