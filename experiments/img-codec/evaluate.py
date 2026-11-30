#!/usr/bin/env python3
"""Measure the frozen img corpus and report per-image fidelity and size."""
from __future__ import annotations

import hashlib
import json
import math
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CONFIG = json.loads((HERE / "config.json").read_text())
MANIFEST = json.loads((HERE / "corpus" / "manifest.json").read_text())


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def fail(message: str) -> int:
    print("img-codec: " + message, file=sys.stderr)
    return 2


def verify_corpus() -> dict[str, str]:
    sources = {entry["file"]: entry for entry in MANIFEST["sources"]}
    hashes: dict[str, str] = {}
    for name in CONFIG["cases"]:
        filename = name + ".png"
        if filename not in sources:
            raise ValueError("corpus manifest has no entry for " + filename)
        path = HERE / "corpus" / filename
        if not path.is_file():
            raise ValueError("corpus file is missing: " + str(path))
        actual = digest(path)
        if actual != sources[filename]["sha256"]:
            raise ValueError("corpus digest changed for " + filename)
        hashes[name] = actual
    return hashes


def image_version(img: str) -> str:
    result = subprocess.run([img, "--version"], capture_output=True, text=True)
    if result.returncode != 0:
        raise ValueError("img --version exited " + str(result.returncode) + ": " + result.stderr.strip())
    line = next((line.strip() for line in result.stdout.splitlines() if line.strip()), "")
    expected = "img " + CONFIG["img_version"]
    if line != expected:
        raise ValueError("expected " + expected + ", found " + (line or "no version output"))
    return line


def score_image(img: str, source: Path, output: Path) -> dict[str, Any]:
    result = subprocess.run([img, "compare", str(source), str(output), "--json"], capture_output=True, text=True)
    if result.returncode != 0:
        raise ValueError(result.stderr.strip() or "img compare exited " + str(result.returncode))
    value = json.loads(result.stdout)["results"][0]
    score = value.get("score")
    if not isinstance(score, (int, float)) or isinstance(score, bool) or not math.isfinite(score):
        raise ValueError("img compare reported no finite score")
    return {"output_bytes": output.stat().st_size, "score": float(score),
            "format": value.get("format"), "sha256": digest(output)}


def evaluate() -> int:
    img = shutil.which("img")
    if img is None:
        return fail("img is not on PATH")
    try:
        corpus_hashes = verify_corpus()
        version = image_version(img)
    except (OSError, ValueError, KeyError) as error:
        return fail(str(error))
    binary_hash = digest(Path(img).resolve())
    output_dir = Path(tempfile.mkdtemp(prefix="img-codec-"))
    started = time.perf_counter()
    try:
        try:
            pipeline = subprocess.run(
                [sys.executable, "-I", str(HERE / "pipeline.py"), str(HERE / "corpus"), str(output_dir)],
                cwd=ROOT, capture_output=True, text=True)
            returncode = pipeline.returncode
            stdout = pipeline.stdout
            stderr = pipeline.stderr
            pipeline_error = None if returncode == 0 else "pipeline exited " + str(returncode)
        except OSError as error:
            returncode = None
            stdout = stderr = ""
            pipeline_error = "pipeline could not start: " + str(error)
        pipeline_ms = (time.perf_counter() - started) * 1000
        images = {}
        missing = []
        failures = []
        for name in CONFIG["cases"]:
            source = HERE / "corpus" / (name + ".png")
            output = output_dir / (name + CONFIG["output_suffix"])
            if not output.is_file():
                missing.append(name)
                continue
            try:
                images[name] = score_image(img, source, output)
            except (OSError, ValueError, KeyError) as error:
                failures.append({"name": name, "error": str(error)})
        cases = sorted(images)
        metrics = {"pipeline_ms": round(pipeline_ms, 3)}
        if images:
            metrics["total_bytes"] = sum(int(item["output_bytes"]) for item in images.values())
            if len(images) == len(CONFIG["cases"]):
                metrics["min_score"] = min(float(item["score"]) for item in images.values())
        try:
            load = list(os.getloadavg())
        except OSError:
            load = None
        report = {
            "metrics": metrics,
            "cases": cases,
            "outputs": {
                "img_version": version,
                "img_sha256": binary_hash,
                "config": CONFIG,
                "corpus": corpus_hashes,
                "images": images,
                "missing": missing,
                "failures": failures,
                "pipeline_returncode": returncode,
                "pipeline_error": pipeline_error,
                "pipeline_stdout": stdout[-4000:],
                "pipeline_stderr": stderr[-4000:],
                "host": os.uname().nodename,
                "cpus": os.cpu_count(),
                "load": load,
            },
        }
        print(json.dumps(report))
        return 0
    finally:
        shutil.rmtree(output_dir, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(evaluate())
