"""Compare the live pinned bare-tool journey and rollback on disposable homes."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import shlex
import shutil
import subprocess
import sys
import tempfile

from ownership import fingerprint

ROOT = Path(__file__).resolve().parents[2]
TARGETS = {
    ("Darwin", "arm64"): "aarch64-apple-darwin",
    ("Linux", "aarch64"): "aarch64-unknown-linux-musl",
    ("Linux", "x86_64"): "x86_64-unknown-linux-musl",
}


def identity(home: Path, tools: list[str]) -> list[tuple[int, int, int, int]]:
    stamps = []
    for tool in tools:
        launcher = home / ".local/bin" / tool
        state = home / ".local/state/dl" / tool
        stamps.extend(file.lstat() for file in (launcher, launcher.resolve(), state))
    return [(stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns) for stat in stamps]


def journey(runtime: Path, entry: Path, triple: str, seed: Path, tools: list[str]) -> dict[str, object]:
    scratch = ROOT / ".work/tmp"
    scratch.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="fd-journey.", dir=scratch))
    print(f"fd journey: {work}", file=sys.stderr)
    bootstrap, temp = work / "bootstrap", work / "tmp"
    temp.mkdir()
    fixture = work / "python-free"
    (fixture / "tools/sync").mkdir(parents=True)
    (fixture / "bootstrap").mkdir()
    marker = work / "python-attempted"
    (fixture / "bootstrap/buildlib-run").write_text('printf "%s\\n" attempted > "$FD_PYTHON_MARKER"\nexit 99\n')
    oracle = work / "python-sync"
    oracle.write_text(f'#!/bin/sh\ncd {shlex.quote(str(ROOT))}\nexec sh {shlex.quote(str(ROOT / "bootstrap/buildlib-run"))} -- -P -s {shlex.quote(str(ROOT / "tools/sync/main.py"))} "$@"\n')
    for relative in ("sync", "bootstrap/xsh-run", "tools/sync/tools.lock.json", "harnesses.json",
                     *(path.relative_to(ROOT) for path in (ROOT / "tools/sync").glob("*.xsh"))):
        shutil.copyfile(ROOT / relative, fixture / relative)
    runtime_lock = work / "xsh.lock"
    revision = (entry.parent / "runtime.lock").read_text().strip()
    with runtime.open("rb") as stream:
        runtime_digest = hashlib.file_digest(stream, "sha256").hexdigest()
    runtime_lock.write_text(f"{triple} https://example.invalid/xsh {runtime.stat().st_size} {runtime_digest} {revision}\n")
    runtime_cache = work / "runtime"
    for record in (ROOT / "bootstrap/python.lock").read_text().splitlines():
        fields = record.split()
        if fields[0] == "wheel" or fields[:2] == ["python", triple]:
            digest = fields[-1]
            shutil.copytree(seed / digest, bootstrap / digest, symlinks=True)
    lock = json.loads((ROOT / "tools/sync/tools.lock.json").read_text())
    pins = {tool: lock["tools"][tool]["assets"][triple]["sha256"] for tool in tools}
    expected = [{"name": f"tool:{tool}", "state": "applied", "detail": f"{tool} {pin[:12]} is current"}
                for tool, pin in pins.items()]
    receipts: dict[str, list[dict[str, str]]] = {}

    def invoke(lane: str, phase: str, *, xsh: bool = False, partial: str = "") -> None:
        home = work / lane
        home.mkdir(exist_ok=True)
        env = {"HOME": str(home), "PATH": os.defpath + ":/usr/sbin:/sbin", "TMPDIR": str(temp),
               "BUILDLIB_CACHE": str(bootstrap), "DL_PROFILE": "server", "PYTHONDONTWRITEBYTECODE": "1"}
        if xsh:
            env.update(SYNC_XSH_LOCK=str(runtime_lock), SYNC_XSH_BUILDLIB=str(entry.parent),
                       SYNC_XSH_CACHE=str(runtime_cache), SYNC_XSH_ASSET=str(runtime if partial else work / "no-seed"),
                       BUILDLIB_CACHE=str(work / "forbidden-cache"), FD_PYTHON_MARKER=str(marker))
        output = work / f"{phase}.json"
        names = [partial] if partial else list(reversed(tools))
        with output.open("w") as stream:
            result = subprocess.run(["sh", str(fixture / "sync" if xsh else oracle), "tools", *names,
                                     "--json", "--show-all"], stdout=stream, env=env, timeout=90)
        if result.returncode != int(bool(partial)) or marker.exists() or (work / "forbidden-cache").exists():
            raise ValueError(f"{phase}: status {result.returncode}, receipt {output}")
        tasks = json.loads((work / f"{phase}.json").read_text())["tasks"]
        if not partial and tasks != expected:
            raise ValueError(f"{phase}: unexpected task receipt: {tasks}")
        if partial and (len(tasks) != 1 or tasks[0].get("name") != f"tool:{partial}" or tasks[0].get("state") != "failed"):
            raise ValueError(f"{phase}: missing tool failure: {tasks}")
        receipts[phase] = tasks

    first = tools[0]
    partial = work / "partial/.local/share/buildlib/cache" / first / pins[first]
    partial.mkdir(parents=True)
    invoke("partial", "xsh-partial-cache", xsh=True, partial=first)
    if set(runtime_cache.iterdir()) != {runtime_cache / runtime_digest}:
        raise ValueError("runtime bootstrap did not publish exactly the pinned executable")
    if (work / "partial/.local/bin" / first).is_symlink() or (work / "partial/.local/state/dl" / first).exists():
        raise ValueError("a partial cache was activated")
    invoke("xsh", "xsh-cold", xsh=True)
    x_before = identity(work / "xsh", tools)
    invoke("xsh", "xsh-repeat", xsh=True)
    invoke("python", "python-cold")
    p_before = identity(work / "python", tools)
    invoke("python", "python-repeat")
    if x_before != identity(work / "xsh", tools) or p_before != identity(work / "python", tools):
        raise ValueError("repeat reconciliation changed a launcher, state record, or cached executable")
    invoke("xsh", "rollback")
    if x_before != identity(work / "xsh", tools):
        raise ValueError("Python rollback changed the XSH-created installation")

    binaries: dict[str, dict[str, str]] = {}
    for lane in ("xsh", "python"):
        home = work / lane
        records = home / ".local/state/sync/dl-owned"
        owned = {line.partition("\t")[2] for line in records.read_text().splitlines()}
        manifest = json.loads(records.with_suffix(".verified.json").read_text())
        expected_claims = {}
        for tool, pin in pins.items():
            cache = home / ".local/share/buildlib/cache" / tool / pin
            launcher = home / ".local/bin" / tool
            state = home / ".local/state/dl" / tool
            if launcher.readlink() != cache / tool or state.read_text().strip() != pin:
                raise ValueError(f"{lane}: wrong launcher target or state digest for {tool}")
            for item, kind in ((cache, "D"), (launcher, "F"), (state, "F")):
                expected_claims[str(item)] = {"kind": kind, "fingerprint": fingerprint(item, kind)}
            if set(cache.parent.iterdir()) != {cache}:
                raise ValueError(f"{lane}: cache contains unexpected {tool} entries")
            with launcher.open("rb") as binary:
                digest = hashlib.file_digest(binary, "sha256").hexdigest()
            version = subprocess.check_output([launcher, "--version"], text=True, timeout=5).strip()
            actual = {"asset_sha256": pin, "sha256": digest, "version": version}
            if binaries.setdefault(tool, actual) != actual:
                raise ValueError(f"installed {tool} binaries differ")
        if not expected_claims.keys() <= owned or manifest != {"schema": 1, "entries": expected_claims}:
            raise ValueError(f"{lane}: ownership records differ from the Python oracle")
    return {"target": triple, "runtime_sha256": runtime_digest, "runtime_revision": revision,
            "runtime_cache": "verified preseed followed by warm reuse without a seed", "binaries": binaries,
            "tasks": receipts}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runtime", type=Path)
    parser.add_argument("entry", type=Path)
    parser.add_argument("tools", nargs="*")
    args = parser.parse_args()
    target = TARGETS.get((platform.system(), platform.machine()))
    if target is None:
        parser.error("unsupported host")
    if not args.runtime.is_absolute() or not os.access(args.runtime, os.X_OK):
        parser.error("runtime must be an absolute executable path")
    if not args.entry.is_absolute() or not args.entry.is_file():
        parser.error("entry must be an absolute path to buildlib's install.xsh")
    cache_home = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    seed = Path(os.environ.get("BUILDLIB_CACHE") or cache_home / "laputa-buildlib")
    try:
        receipt = journey(args.runtime, args.entry, target, seed, sorted(set(args.tools or ["ast-grep", "fd", "jaq", "rg"])))
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"fd journey: {error}", file=sys.stderr)
        return 1
    print(json.dumps(receipt, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
