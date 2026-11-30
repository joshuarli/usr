#!/usr/bin/env python3
"""Encode the frozen corpus one image per process."""
from __future__ import annotations

import json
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
    for name in config["cases"]:
        source = corpus / (name + ".png")
        command = [img, "convert", str(source), "--format", config["format"],
                   "--score", str(config["score"]), "--effort", config["effort"],
                   "--out-dir", str(out), "--jobs", "1", "--quiet"]
        subprocess.run(command, check=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
