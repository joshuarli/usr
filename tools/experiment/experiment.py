#!/usr/bin/env python3
"""Run reproducible candidate-versus-accepted experiments with durable evidence."""
from __future__ import annotations

import argparse
import contextlib
import fcntl
import hashlib
import json
import math
import os
import random
import re
import secrets
import shlex
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Generator

SCHEMA = 1
FOOTER = """Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""
EXAMPLES = """Examples:
  experiment init experiments/workload.json
  experiment run --definition experiments/workload.json --hypothesis "remove a second parse"
  experiment baseline --definition experiments/workload.json --revision HEAD
  experiment status --definition experiments/workload.json --json
  experiment context --definition experiments/workload.json
  experiment report --definition experiments/workload.json"""
ID = re.compile(r"^[a-z0-9][a-z0-9._-]{0,63}$")
BOOTSTRAP = 1000
TIME_UNITS = {"ns": 1_000_000.0, "us": 1_000.0, "µs": 1_000.0, "ms": 1.0, "s": 0.001}
STOP_GRACE_SECONDS = 5.0


class ExperimentError(Exception):
    pass


class Interrupted(Exception):
    def __init__(self, message: str, stdout: str = "", stderr: str = "", leaked: bool = False,
                 pgid: int | None = None) -> None:
        super().__init__(message)
        self.stdout = stdout
        self.stderr = stderr
        self.leaked = leaked
        self.pgid = pgid


class Invalid(Exception):
    pass


class SignalInterrupt(BaseException):
    def __init__(self, signum: int) -> None:
        self.signum = signum


def now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def canonical(value: Any) -> str:
    return json.dumps(value, ensure_ascii=True, sort_keys=True, separators=(",", ":"))


def digest(value: Any) -> str:
    return hashlib.sha256(canonical(value).encode()).hexdigest()


def write_private(path: Path, data: str | bytes) -> None:
    payload = data.encode() if isinstance(data, str) else data
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    temporary = path.with_name("." + path.name + "." + secrets.token_hex(8))
    descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(descriptor, "wb") as stream:
            stream.write(payload)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
        directory = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        if temporary.exists():
            temporary.unlink()


def write_json(path: Path, value: Any) -> None:
    write_private(path, json.dumps(value, indent=2, ensure_ascii=True) + "\n")


def git(root: Path, *args: str, input: bytes | None = None, env: dict[str, str] | None = None) -> str:
    merged = {**os.environ, **(env or {})}
    result = subprocess.run(["git", "-C", str(root), *args], input=input, capture_output=True, env=merged)
    if result.returncode != 0:
        raise ExperimentError(os.fsdecode(result.stderr).strip() or "git " + " ".join(args) + " failed")
    return os.fsdecode(result.stdout).strip()


def git_raw(root: Path, *args: str, env: dict[str, str] | None = None) -> bytes:
    merged = {**os.environ, **(env or {})}
    result = subprocess.run(["git", "-C", str(root), *args], capture_output=True, env=merged)
    if result.returncode != 0:
        raise ExperimentError(os.fsdecode(result.stderr).strip() or "git " + " ".join(args) + " failed")
    return result.stdout


def git_optional(root: Path, *args: str) -> str | None:
    merged = {**os.environ}
    result = subprocess.run(["git", "-C", str(root), *args], capture_output=True, env=merged)
    if result.returncode != 0:
        return None
    return os.fsdecode(result.stdout).strip()


def is_ancestor(root: Path, ancestor: str, descendant: str) -> bool:
    result = subprocess.run(["git", "-C", str(root), "merge-base", "--is-ancestor", ancestor, descendant],
                            capture_output=True)
    if result.returncode not in (0, 1):
        raise ExperimentError(os.fsdecode(result.stderr).strip() or "git merge-base --is-ancestor failed")
    return result.returncode == 0


def repo_root(cwd: Path) -> Path:
    try:
        return Path(git(cwd, "rev-parse", "--show-toplevel")).resolve(strict=True)
    except (OSError, ExperimentError) as error:
        raise ExperimentError(f"not a Git repository: {cwd}: {error}") from error


def git_common_dir(root: Path) -> Path:
    return Path(git(root, "rev-parse", "--path-format=absolute", "--git-common-dir")).resolve(strict=True)


def resolved_head(root: Path) -> str:
    return git(root, "rev-parse", "HEAD")


def definition_path(value: str | None) -> Path:
    return Path(value or "experiment.json").resolve()


def stored_definition(root: Path, source: Path) -> str:
    resolved = source.resolve()
    try:
        return resolved.relative_to(root.resolve()).as_posix()
    except ValueError:
        return os.fspath(resolved)


def definition_file(root: Path, source: Path) -> str | None:
    try:
        relative = source.resolve().relative_to(root.resolve()).as_posix()
    except ValueError:
        return None
    return relative if contract_path(relative) else None


def ensure_definition_matches(root: Path, revision: str, source: Path) -> None:
    relative = definition_file(root, source)
    if relative is None:
        return
    if git_optional(root, "rev-parse", "--verify", revision + ":" + relative) is None:
        raise ExperimentError("experiment definition is not committed at the accepted revision; commit it and run experiment baseline --revision HEAD")
    if git_raw(root, "show", revision + ":" + relative) != source.read_bytes():
        raise ExperimentError("the experiment definition differs from the accepted revision; commit it and run experiment baseline --revision HEAD")


def load_definition(path: Path) -> dict[str, Any]:
    try:
        value = json.loads(path.read_text())
    except (OSError, ValueError) as error:
        raise ExperimentError(f"cannot read experiment definition {path}: {error}") from error
    validate_definition(value)
    return normalize_definition(value)


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ExperimentError(message)


def finite(value: Any) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def contract_path(value: str) -> bool:
    path = Path(value)
    parts = path.parts
    return (bool(value) and not path.is_absolute() and ".." not in parts and ".git" not in parts
            and parts[0] != ".work")


def validate_definition(value: Any) -> None:
    require(isinstance(value, dict), "experiment definition must be an object")
    require(value.get("schema") == SCHEMA, f"experiment schema must be {SCHEMA}")
    require(isinstance(value.get("id"), str) and ID.fullmatch(value["id"]) is not None, "invalid experiment id")
    require(isinstance(value.get("objective"), str) and value["objective"].strip(), "objective is required")
    require("state_dir" not in value, "state_dir is no longer used; state lives in the Git common directory")
    metric = value.get("metric")
    require(isinstance(metric, dict), "metric is required")
    require(isinstance(metric.get("name"), str) and metric["name"].strip(), "metric.name is required")
    require(metric.get("direction") in ("min", "max"), "metric.direction must be min or max")
    require(isinstance(metric.get("unit"), str) and metric["unit"].strip(), "metric.unit is required")
    require(metric.get("kind", "exact") in ("wall_time", "exact"), "metric.kind must be wall_time or exact")
    require(metric.get("source") in ("reported", "runner"), "metric.source must be reported or runner")
    if metric["source"] == "runner":
        require(metric.get("kind", "exact") == "wall_time", "a runner metric must have kind wall_time")
        require(metric.get("unit") in TIME_UNITS, "a runner metric unit must be one of " + ", ".join(TIME_UNITS))
    samples = value.get("samples", 5)
    require(isinstance(samples, int) and not isinstance(samples, bool) and 1 <= samples <= 100, "samples must be 1..100")
    if metric.get("kind", "exact") == "wall_time":
        require(samples >= 3, "wall_time experiments need at least 3 samples")
    improvement = value.get("improvement", {})
    require(isinstance(improvement, dict), "improvement must be an object")
    relative = improvement.get("relative", 0)
    absolute = improvement.get("absolute", 0)
    require(finite(relative) and relative >= 0, "improvement.relative must be non-negative")
    require(finite(absolute) and absolute >= 0, "improvement.absolute must be non-negative")
    require(relative > 0 or absolute > 0, "improvement.relative or improvement.absolute must be positive")
    equivalence = value.get("equivalence", {})
    require(isinstance(equivalence, dict), "equivalence must be an object")
    require(finite(equivalence.get("relative", 0)) and equivalence.get("relative", 0) >= 0, "equivalence.relative must be non-negative")
    require(finite(equivalence.get("absolute", 0)) and equivalence.get("absolute", 0) >= 0, "equivalence.absolute must be non-negative")
    evaluate = value.get("evaluate")
    require(isinstance(evaluate, dict), "evaluate is required")
    command = evaluate.get("command")
    require(isinstance(command, list) and command and all(isinstance(part, str) and part for part in command),
            "evaluate.command must be a non-empty string array")
    cwd = evaluate.get("cwd", ".")
    require(isinstance(cwd, str) and cwd and not Path(cwd).is_absolute() and ".." not in Path(cwd).parts,
            "evaluate.cwd must be a relative path inside the worktree")
    timeout = evaluate.get("timeout_seconds", 600)
    require(finite(timeout) and 1 <= timeout <= 86_400, "evaluate.timeout_seconds must be 1..86400")
    prepare = evaluate.get("prepare")
    require(prepare is None or (isinstance(prepare, list) and prepare and all(isinstance(part, str) and part for part in prepare)),
            "evaluate.prepare must be null or a non-empty string array")
    environment = evaluate.get("env", {})
    require(isinstance(environment, dict) and all(isinstance(key, str) and isinstance(item, str)
                                                  for key, item in environment.items()),
            "evaluate.env must be an object of strings")
    constraints = value.get("constraints", [])
    require(isinstance(constraints, list), "constraints must be an array")
    names = set()
    for constraint in constraints:
        require(isinstance(constraint, dict) and isinstance(constraint.get("name"), str) and constraint["name"].strip(),
                "each constraint needs a name")
        require(constraint["name"] not in names, "duplicate constraint: " + constraint["name"])
        names.add(constraint["name"])
        bounds = [key for key in ("min", "max", "equals") if key in constraint]
        require(len(bounds) == 1, "constraint " + constraint["name"] + " needs exactly one of min, max, equals")
        require(finite(constraint[bounds[0]]), "constraint " + constraint["name"] + " must be numeric")
    cases = value.get("cases", {})
    require(isinstance(cases, dict), "cases must be an object")
    expected = cases.get("expected")
    require(expected is None or (isinstance(expected, list) and all(isinstance(item, str) for item in expected)),
            "cases.expected must be a string array")
    contract = value.get("contract")
    require(isinstance(contract, dict), "contract is required")
    paths = contract.get("paths")
    require(isinstance(paths, list) and paths and all(isinstance(item, str) and contract_path(item) for item in paths),
            "contract.paths must be a non-empty array of relative paths inside the repository, outside .git and .work")
    require(len(set(paths)) == len(paths), "contract.paths must not repeat a path")
    ordered = sorted(paths)
    for index, item in enumerate(ordered):
        for other in ordered[index + 1:]:
            if Path(other).is_relative_to(Path(item)):
                raise ExperimentError("contract.paths must not nest: " + item + " contains " + other)


def normalize_definition(value: dict[str, Any]) -> dict[str, Any]:
    metric = value["metric"]
    metric.setdefault("kind", "exact")
    value.setdefault("samples", 5)
    value.setdefault("improvement", {})
    value["improvement"].setdefault("relative", 0)
    value["improvement"].setdefault("absolute", 0)
    value.setdefault("equivalence", {})
    value["equivalence"].setdefault("relative", 0)
    value["equivalence"].setdefault("absolute", 0)
    evaluate = value["evaluate"]
    evaluate.setdefault("cwd", ".")
    evaluate.setdefault("timeout_seconds", 600)
    evaluate.setdefault("env", {})
    evaluate.setdefault("prepare", None)
    value.setdefault("constraints", [])
    value.setdefault("cases", {})
    value["contract"]["paths"] = sorted(value["contract"]["paths"])
    return value


def experiment_state_dir(root: Path, definition: dict[str, Any]) -> Path:
    return git_common_dir(root) / "usr-experiment" / str(definition["id"])


def state_path(state_dir: Path) -> Path:
    return state_dir / "state.json"


def next_attempt(root: Path, experiment: str) -> int:
    prefix = "refs/experiments/" + experiment + "/"
    output = git(root, "for-each-ref", "--format=%(refname)", prefix)
    attempts = []
    for ref in output.splitlines():
        suffix = ref[len(prefix):] if ref.startswith(prefix) else ""
        if suffix.isdigit():
            attempts.append(int(suffix))
    return max(attempts, default=0) + 1


def lock(path: Path, wait: bool = False):
    @contextlib.contextmanager
    def held() -> Generator[None, None, None]:
        path.parent.mkdir(parents=True, exist_ok=True)
        descriptor = os.open(path, os.O_CREAT | os.O_RDWR, 0o600)
        try:
            flags = fcntl.LOCK_EX if wait else fcntl.LOCK_EX | fcntl.LOCK_NB
            try:
                fcntl.flock(descriptor, flags)
            except BlockingIOError as error:
                raise ExperimentError("another experiment operation holds " + str(path)) from error
            yield
        finally:
            fcntl.flock(descriptor, fcntl.LOCK_UN)
            os.close(descriptor)
    return held()


def measurement_lock() -> Path:
    override = os.environ.get("USR_EXPERIMENT_MEASURE_LOCK")
    if override:
        return Path(override).resolve()
    return Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "usr-experiment/measure.lock"


def parse_tree(output: bytes) -> list[dict[str, str]]:
    entries = []
    for record in output.split(b"\0"):
        if not record:
            continue
        metadata, name = record.split(b"\t", 1)
        mode, kind, object_id = metadata.decode().split(" ", 2)
        entries.append({"mode": mode, "type": kind, "object": object_id, "path": os.fsdecode(name)})
    return entries


def contract_for_revision(root: Path, revision: str, definition: dict[str, Any]) -> dict[str, Any]:
    manifest = []
    contents: dict[str, tuple[str, bytes]] = {}
    for relative in definition["contract"]["paths"]:
        entries = parse_tree(git_raw(root, "--literal-pathspecs", "ls-tree", "-r", "-z", "--full-tree", revision, "--", relative))
        entries = [entry for entry in entries
                   if entry["path"] == relative or Path(entry["path"]).is_relative_to(Path(relative))]
        if not entries:
            raise ExperimentError("contract path " + relative + " is missing at revision " + revision)
        for entry in entries:
            if entry["type"] == "blob":
                content = git_raw(root, "cat-file", "blob", entry["object"])
            elif entry["type"] == "commit":
                content = ("commit:" + entry["object"]).encode()
            else:
                raise ExperimentError("unsupported contract entry " + entry["path"] + " at " + revision)
            manifest.append({"path": entry["path"], "mode": entry["mode"],
                             "sha256": hashlib.sha256(content).hexdigest()})
            contents[entry["path"]] = (entry["mode"], content)
    manifest.sort(key=lambda item: item["path"])
    value = {"definition": definition, "inputs": manifest}
    return {"revision": revision, "digest": digest(value), "manifest": manifest, "contents": contents}


def changed_contract_paths(accepted: list[dict[str, Any]], candidate: list[dict[str, Any]]) -> list[str]:
    left = {entry["path"]: (entry["mode"], entry["sha256"]) for entry in accepted}
    right = {entry["path"]: (entry["mode"], entry["sha256"]) for entry in candidate}
    return sorted(path for path in set(left) | set(right) if left.get(path) != right.get(path))


def safe_target(worktree: Path, relative: str) -> Path:
    parts = Path(relative).parts
    current = worktree
    for part in parts[:-1]:
        current = current / part
        if current.is_symlink():
            raise ExperimentError("contract path ancestor is a symlink: " + relative)
        if current.exists() and not current.is_dir():
            raise ExperimentError("contract path ancestor is not a directory: " + relative)
    return worktree / relative


def remove_path(target: Path) -> None:
    if target.is_symlink() or target.is_file():
        target.unlink()
    elif target.is_dir():
        shutil.rmtree(target)


def materialize_contract(worktree: Path, definition: dict[str, Any], contract: dict[str, Any]) -> None:
    for relative in definition["contract"]["paths"]:
        remove_path(safe_target(worktree, relative))
    for entry in contract["manifest"]:
        target = safe_target(worktree, entry["path"])
        mode, content = contract["contents"][entry["path"]]
        if mode == "160000":
            raise ExperimentError("contract path cannot be a submodule: " + entry["path"])
        target.parent.mkdir(parents=True, exist_ok=True)
        if mode == "120000":
            os.symlink(os.fsdecode(content), target)
        else:
            with target.open("wb") as stream:
                stream.write(content)
            os.chmod(target, 0o755 if mode == "100755" else 0o644)


def accepted_ref(experiment: str) -> str:
    return "refs/experiments/" + experiment + "/accepted"


def initialize(root: Path, definition: dict[str, Any], source: Path) -> dict[str, Any]:
    state_dir = experiment_state_dir(root, definition)
    state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(state_dir, 0o700)
    path = state_path(state_dir)
    ref_name = accepted_ref(definition["id"])
    head = resolved_head(root)
    ref_value = git_optional(root, "rev-parse", "--verify", ref_name)
    if path.exists():
        state = load_state(state_dir)
        require(state.get("experiment") == definition["id"], "state directory belongs to another experiment")
        accepted = state["accepted"]
        if ref_value is None:
            require(git_optional(root, "cat-file", "-e", accepted["revision"] + "^{commit}") is not None,
                    "accepted revision " + accepted["revision"] + " is missing")
            git(root, "update-ref", "--stdin", input=f"create {ref_name} {accepted['revision']}\n".encode())
            ref_value = accepted["revision"]
        require(ref_value == accepted["revision"],
                "experiment state and accepted ref disagree; inspect " + str(state_dir) + " before continuing")
        contract_for_revision(root, ref_value, definition)
        return state
    if ref_value is None:
        contract_for_revision(root, head, definition)
        git(root, "update-ref", "--stdin", input=f"create {ref_name} {head}\n".encode())
        accepted_revision = head
    else:
        contract_for_revision(root, ref_value, definition)
        accepted_revision = ref_value
    contract = contract_for_revision(root, accepted_revision, definition)
    state = {
        "schema": SCHEMA,
        "experiment": definition["id"],
        "objective": definition["objective"],
        "definition": stored_definition(root, source),
        "contract_digest": contract["digest"],
        "accepted": {"revision": accepted_revision, "ref": ref_name},
        "created_at": now(),
        "updated_at": now(),
        "next_attempt": next_attempt(root, definition["id"]),
        "attempts": [],
        "contract_changes": [],
        "pending": None,
        "worktrees": [],
        "leaked_pgids": [],
    }
    write_json(path, state)
    return state


def load_state(state_dir: Path) -> dict[str, Any]:
    path = state_path(state_dir)
    if not path.is_file():
        raise ExperimentError("experiment is not initialized; run experiment init")
    try:
        value = json.loads(path.read_text())
    except (OSError, ValueError) as error:
        raise ExperimentError(f"cannot read {path}: {error}") from error
    require(isinstance(value, dict) and value.get("schema") == SCHEMA, "unsupported experiment state")
    value.setdefault("worktrees", [])
    value.setdefault("leaked_pgids", [])
    return value


def save_state(state_dir: Path, state: dict[str, Any]) -> None:
    state["updated_at"] = now()
    write_json(state_path(state_dir), state)


def ensure_runtime_dir(state_dir: Path) -> Path:
    runtime = state_dir / "wt"
    if runtime.is_symlink():
        raise ExperimentError("refusing to use a symlinked experiment worktree root " + str(runtime))
    runtime.mkdir(parents=True, exist_ok=True, mode=0o700)
    if runtime.is_symlink() or not runtime.is_dir():
        raise ExperimentError("experiment worktree root is not a directory: " + str(runtime))
    return runtime


def cleanup_worktrees(root: Path, state: dict[str, Any], state_dir: Path) -> None:
    runtime = state_dir / "wt"
    if runtime.is_symlink():
        raise ExperimentError("refusing to clean a symlinked experiment worktree root " + str(runtime))
    if runtime.exists() and not runtime.is_dir():
        raise ExperimentError("experiment worktree root is not a directory: " + str(runtime))
    recorded = list(state.get("worktrees", []))
    if recorded and not runtime.is_dir():
        raise ExperimentError("experiment worktrees are recorded but their root is missing: " + str(runtime))
    boundary = runtime.resolve(strict=True) if runtime.exists() else None
    for value in recorded:
        path = Path(value)
        if path.parent != runtime:
            raise ExperimentError("refusing to remove an unowned experiment worktree " + str(path))
        if path.is_symlink():
            raise ExperimentError("refusing to remove a symlinked experiment worktree " + str(path))
        if path.exists():
            if boundary is None or not path.resolve(strict=True).is_relative_to(boundary):
                raise ExperimentError("refusing to remove an experiment worktree outside " + str(runtime))
        with contextlib.suppress(ExperimentError):
            git(root, "worktree", "unlock", str(path))
        with contextlib.suppress(ExperimentError):
            git(root, "worktree", "remove", "--force", str(path))
        with contextlib.suppress(OSError):
            if path.exists():
                shutil.rmtree(path)
    state["worktrees"] = []
    git(root, "worktree", "prune")
    save_state(state_dir, state)


def register_worktree(state: dict[str, Any], state_dir: Path, path: Path) -> None:
    state.setdefault("worktrees", []).append(os.fspath(path))
    save_state(state_dir, state)


def stale_basis_error(root: Path, experiment: str, basis: str, accepted: str) -> str:
    changed = git_raw(root, "diff", "--name-only", "-z", "--no-renames", basis + "..." + accepted)
    paths = [os.fsdecode(path) for path in changed.split(b"\0") if path]
    shown = ", ".join(paths[:5])
    if len(paths) > 5:
        shown += ", ... (" + str(len(paths)) + " paths)"
    missing = "; accepted changed " + shown + " since that basis" if paths else ""
    return ("candidate is based on HEAD " + basis + ", which does not contain the accepted revision " + accepted +
            missing + ". Check out " + accepted_ref(experiment) + " and rebuild the candidate on it, or re-point "
            "the experiment with experiment baseline --revision REV")


def candidate_snapshot(root: Path, state_dir: Path, experiment: str, accepted: str, attempt: int, hypothesis: str) -> dict[str, Any]:
    head = resolved_head(root)
    index = state_dir / "tmp" / ("index-" + secrets.token_hex(8))
    index.parent.mkdir(parents=True, exist_ok=True)
    env = {"GIT_INDEX_FILE": os.fspath(index)}
    try:
        git(root, "read-tree", head, env=env)
        git(root, "add", "-A", env=env)
        tree = git(root, "write-tree", env=env)
    finally:
        with contextlib.suppress(OSError):
            index.unlink()
    accepted_tree = git(root, "rev-parse", accepted + "^{tree}")
    require(tree != accepted_tree, "candidate is identical to the accepted revision")
    based_on_accepted = is_ancestor(root, accepted, head)
    parent = accepted if based_on_accepted else head
    message = f"experiment {attempt}: {hypothesis.strip()[:200]}"
    commit = git(root, "-c", "user.name=usr-experiment", "-c", "user.email=experiment@usr.invalid",
                "commit-tree", tree, "-p", parent, "-m", message)
    ref = "refs/experiments/" + experiment + "/" + str(attempt)
    git(root, "update-ref", "--stdin", input=f"create {ref} {commit}\n".encode())
    patch = state_dir / "candidates" / f"{attempt:04d}.patch"
    patch.parent.mkdir(parents=True, exist_ok=True)
    require(not patch.exists(), "candidate patch already exists: " + str(patch))
    write_private(patch, git_raw(root, "diff", "--binary", parent, commit))
    if not based_on_accepted:
        raise ExperimentError(stale_basis_error(root, experiment, head, accepted))
    return {"commit": commit, "ref": ref, "patch": os.fspath(patch), "head": head, "tree": tree}


def parse_report(stdout: str) -> dict[str, Any]:
    for line in reversed(stdout.splitlines()):
        stripped = line.strip()
        if not stripped.startswith("{"):
            continue
        try:
            value = json.loads(stripped)
        except ValueError:
            continue
        if isinstance(value, dict) and isinstance(value.get("metrics"), dict):
            return value
    raise Invalid("evaluation output has no JSON object with metrics")


USAGE_FIELDS = {"wall_ms", "tokens", "cost", "provenance", "native"}
TOKEN_FIELDS = ("input_tokens", "output_tokens", "reasoning_tokens", "cache_read_tokens",
                "cache_write_tokens", "total_tokens")
PROVENANCE = {"reported", "estimated", "mixed", "unknown"}


def normalized_usage(value: object) -> dict[str, Any] | None:
    if value is None:
        return None
    if not isinstance(value, dict) or set(value) - USAGE_FIELDS:
        raise Invalid("usage must be a normalized usage object or null")
    wall = value.get("wall_ms")
    if wall is not None and (not isinstance(wall, (int, float)) or isinstance(wall, bool) or
                             not math.isfinite(wall) or wall < 0):
        raise Invalid("usage.wall_ms must be a non-negative number or null")
    tokens = value.get("tokens")
    if tokens is not None:
        if not isinstance(tokens, dict) or set(tokens) - set(TOKEN_FIELDS):
            raise Invalid("usage.tokens must be a token object or null")
        for name, count in tokens.items():
            if count is not None and (not isinstance(count, (int, float)) or isinstance(count, bool) or
                                      not math.isfinite(count) or count < 0):
                raise Invalid("usage.tokens." + str(name) + " must be a non-negative number or null")
        tokens = {name: tokens.get(name) for name in TOKEN_FIELDS}
    cost = value.get("cost")
    if cost is not None:
        if not isinstance(cost, dict) or set(cost) != {"usd", "kind"}:
            raise Invalid("usage.cost must contain usd and kind")
        usd = cost.get("usd")
        if (not isinstance(usd, (int, float)) or isinstance(usd, bool) or not math.isfinite(usd) or usd < 0 or
                cost.get("kind") not in ("reported", "estimated")):
            raise Invalid("usage.cost is invalid")
    provenance = value.get("provenance")
    if not isinstance(provenance, str) or provenance not in PROVENANCE:
        raise Invalid("usage.provenance is invalid")
    return {"wall_ms": wall, "tokens": tokens, "cost": cost, "provenance": provenance,
            "native": value.get("native")}


def measurement(report: dict[str, Any], definition: dict[str, Any], wall_ms: float) -> dict[str, Any]:
    values = report.get("metrics")
    if not isinstance(values, dict):
        raise Invalid("metrics must be an object")
    clean: dict[str, float] = {}
    for name, value in values.items():
        if not isinstance(name, str) or not finite(value):
            raise Invalid("metric " + str(name) + " is not a finite number")
        clean[name] = float(value)
    metric = definition["metric"]
    primary = metric["name"]
    if metric["source"] == "runner":
        clean[primary] = wall_ms * TIME_UNITS[metric["unit"]]
        source = "runner"
    else:
        if primary not in clean:
            raise Invalid("evaluation output is missing the required primary metric " + primary)
        source = "reported"
    cases = report.get("cases")
    cases_contract = definition.get("cases", {})
    if not isinstance(cases_contract, dict):
        raise Invalid("cases must be an object")
    expected = cases_contract.get("expected")
    if expected is not None:
        if not isinstance(expected, list) or not all(isinstance(item, str) for item in expected):
            raise Invalid("cases.expected must be a string array")
        if not isinstance(cases, list) or not all(isinstance(item, str) for item in cases):
            raise Invalid("evaluation must report cases")
        if sorted([str(item) for item in cases]) != sorted([str(item) for item in expected]):
            raise Invalid("evaluation cases differ from the fixed contract")
    return {"metrics": clean, "cases": cases, "outputs": report.get("outputs"),
            "wall_ms": wall_ms, "metric_source": source, "usage": normalized_usage(report.get("usage"))}


def group_exists(pgid: int) -> bool:
    if pgid <= 0:
        return False
    try:
        os.killpg(pgid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def stop_owned(process: subprocess.Popen[str]) -> tuple[str, str, bool]:
    pgid = process.pid
    leaked = False
    if process.poll() is None and group_exists(pgid):
        with contextlib.suppress(ProcessLookupError, PermissionError):
            os.killpg(pgid, signal.SIGTERM)
    with contextlib.suppress(subprocess.TimeoutExpired):
        process.wait(timeout=STOP_GRACE_SECONDS)
    if group_exists(pgid):
        try:
            os.killpg(pgid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        except PermissionError:
            leaked = True
        deadline = time.monotonic() + STOP_GRACE_SECONDS
        while group_exists(pgid) and time.monotonic() < deadline:
            time.sleep(0.05)
        if group_exists(pgid):
            leaked = True
    try:
        stdout, stderr = process.communicate(timeout=STOP_GRACE_SECONDS)
    except subprocess.TimeoutExpired:
        if process.stdout is not None:
            process.stdout.close()
        if process.stderr is not None:
            process.stderr.close()
        with contextlib.suppress(OSError):
            process.kill()
        with contextlib.suppress(subprocess.TimeoutExpired):
            process.wait(timeout=STOP_GRACE_SECONDS)
        stdout, stderr = "", ""
        leaked = True
    return stdout, stderr, leaked


def run_owned(command: list[str], cwd: Path, env: dict[str, str], timeout: float, label: str) -> tuple[int, str, str]:
    process = subprocess.Popen(command, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                               text=True, start_new_session=True)
    try:
        stdout, stderr = process.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        stdout, stderr, leaked = stop_owned(process)
        raise Interrupted(label + " timed out", stdout, stderr, leaked=leaked,
                          pgid=process.pid if leaked else None) from None
    except BaseException:
        stop_owned(process)
        raise
    returncode = process.returncode
    if returncode is None:
        stop_owned(process)
        raise Interrupted(label + " did not report an exit status", stdout, stderr)
    if group_exists(process.pid):
        _, _, leaked = stop_owned(process)
        raise Interrupted(label + " left background processes; terminated them", stdout, stderr, leaked=leaked,
                          pgid=process.pid if leaked else None) from None
    return int(returncode), stdout, stderr


def execute_once(worktree: Path, definition: dict[str, Any], env: dict[str, str]) -> dict[str, Any]:
    evaluate = definition["evaluate"]
    command = evaluate["command"]
    cwd = worktree / evaluate["cwd"]
    timeout = evaluate["timeout_seconds"]
    started = time.monotonic_ns()
    try:
        returncode, stdout, stderr = run_owned(command, cwd, env, timeout, "evaluation")
    except OSError as error:
        raise Interrupted("evaluation could not start in " + str(cwd) + ": " + str(error)) from error
    wall_ms = (time.monotonic_ns() - started) / 1_000_000
    if returncode != 0:
        raise Interrupted("evaluation exited " + str(returncode), stdout, stderr)
    return measurement(parse_report(stdout), definition, wall_ms) | {"stdout": stdout, "stderr": stderr}


def prepare(worktree: Path, definition: dict[str, Any], env: dict[str, str], run_dir: Path, side: str) -> None:
    command = definition["evaluate"].get("prepare")
    if not command:
        return
    cwd = worktree / definition["evaluate"]["cwd"]
    try:
        returncode, stdout, stderr = run_owned(command, cwd, env, definition["evaluate"]["timeout_seconds"],
                                               side + " preparation")
    except Interrupted as error:
        write_private(run_dir / f"{side}-prepare.stdout", error.stdout)
        write_private(run_dir / f"{side}-prepare.stderr", error.stderr)
        raise
    except OSError as error:
        raise Interrupted(side + " preparation could not start: " + str(error)) from error
    write_private(run_dir / f"{side}-prepare.stdout", stdout)
    write_private(run_dir / f"{side}-prepare.stderr", stderr)
    if returncode != 0:
        raise Interrupted(side + " preparation exited " + str(returncode), stdout, stderr)


def check_constraints(values: list[dict[str, Any]], definition: dict[str, Any], side: str) -> list[dict[str, Any]]:
    violations = []
    for constraint in definition.get("constraints", []):
        name = str(constraint["name"])
        samples = [sample["metrics"].get(name) for sample in values]
        if any(sample is None for sample in samples):
            raise Invalid("constraint " + name + " is missing from " + side + " samples")
        numeric = [float(sample) for sample in samples if sample is not None]
        if "max" in constraint:
            limit = float(constraint["max"])
            if max(numeric) > limit:
                violations.append({"name": name, "side": side, "reason": "max", "limit": limit, "observed": max(numeric)})
        if "min" in constraint:
            limit = float(constraint["min"])
            if min(numeric) < limit:
                violations.append({"name": name, "side": side, "reason": "min", "limit": limit, "observed": min(numeric)})
        if "equals" in constraint:
            limit = float(constraint["equals"])
            if any(sample != limit for sample in numeric):
                violations.append({"name": name, "side": side, "reason": "equals", "limit": limit, "observed": numeric})
    return violations


def median(values: list[float]) -> float:
    ordered = sorted(values)
    middle = len(ordered) // 2
    return ordered[middle] if len(ordered) % 2 else (ordered[middle - 1] + ordered[middle]) / 2


def difference_interval(accepted: list[float], candidate: list[float], seed: int) -> tuple[float, float]:
    generator = random.Random(seed)
    differences = []
    for _ in range(BOOTSTRAP):
        left = [generator.choice(accepted) for _ in accepted]
        right = [generator.choice(candidate) for _ in candidate]
        differences.append(median(right) - median(left))
    differences.sort()
    return differences[int(0.05 * (len(differences) - 1))], differences[int(0.95 * (len(differences) - 1))]


def decide(definition: dict[str, Any], accepted: list[dict[str, Any]], candidate: list[dict[str, Any]],
           run_id: str) -> tuple[str, dict[str, Any], list[dict[str, Any]], str | None]:
    accepted_violations = check_constraints(accepted, definition, "accepted")
    if accepted_violations:
        return "invalid", {}, accepted_violations, "accepted implementation violates the experiment constraints"
    candidate_violations = check_constraints(candidate, definition, "candidate")
    if candidate_violations:
        return "worse", {}, candidate_violations, "candidate violates an experiment constraint"
    metric = definition["metric"]
    name = metric["name"]
    left = [sample["metrics"][name] for sample in accepted]
    right = [sample["metrics"][name] for sample in candidate]
    left_median, right_median = median(left), median(right)
    delta = right_median - left_median
    improvement = -delta if metric["direction"] == "min" else delta
    if metric["kind"] == "wall_time":
        low, high = difference_interval(left, right, int(digest(run_id)[:16], 16))
        improvement_low = -high if metric["direction"] == "min" else low
        improvement_high = -low if metric["direction"] == "min" else high
    else:
        improvement_low = improvement_high = improvement
    improvement_rule = definition.get("improvement", {})
    threshold = max(abs(left_median) * improvement_rule.get("relative", 0), improvement_rule.get("absolute", 0))
    equivalence = definition.get("equivalence", {})
    equivalent_within = max(abs(left_median) * equivalence.get("relative", 0), equivalence.get("absolute", 0))
    if improvement >= threshold and improvement_low > 0:
        result = "better"
    elif improvement <= -threshold and improvement_high < 0:
        result = "worse"
    elif equivalent_within > 0 and improvement_low >= -equivalent_within and improvement_high <= equivalent_within:
        result = "equivalent"
    else:
        result = "inconclusive"
    detail = {
        "name": name, "unit": metric["unit"], "direction": metric["direction"], "kind": metric["kind"],
        "source": metric["source"], "accepted_median": left_median, "candidate_median": right_median,
        "change": delta, "relative_change": delta / abs(left_median) if left_median else None,
        "improvement": improvement, "threshold": threshold,
        "improvement_interval": [improvement_low, improvement_high],
        "equivalent_within": equivalent_within,
    }
    return result, detail, [], None


def execute(definition: dict[str, Any], root: Path, state_dir: Path, state: dict[str, Any], accepted: dict[str, Any],
            contract: dict[str, Any], run_dir: Path, samples: int
            ) -> tuple[str, dict[str, Any], list[dict[str, Any]], str | None, dict[str, Any]]:
    empty = {"accepted": [], "candidate": []}
    try:
        candidate_contract = contract_for_revision(root, accepted["candidate"], definition)
    except ExperimentError as error:
        return "invalid", {}, [], "candidate changes frozen evaluation inputs: " + str(error), empty
    changed = changed_contract_paths(contract["manifest"], candidate_contract["manifest"])
    if changed:
        return "invalid", {}, [], "candidate changes frozen evaluation inputs: " + ", ".join(changed), empty
    runtime = ensure_runtime_dir(state_dir)
    accepted_worktree = runtime / (run_dir.name + "-accepted")
    candidate_worktree = runtime / (run_dir.name + "-candidate")
    leaked_pgids: list[int] = []
    try:
        for path, revision in ((accepted_worktree, accepted["revision"]), (candidate_worktree, accepted["candidate"])):
            register_worktree(state, state_dir, path)
            git(root, "worktree", "add", "--detach", str(path), revision)
        try:
            materialize_contract(accepted_worktree, definition, contract)
            materialize_contract(candidate_worktree, definition, contract)
        except ExperimentError as error:
            return "invalid", {}, [], "cannot materialize the frozen contract: " + str(error), empty
        environment = {**os.environ, **{key: os.fspath(value) for key, value in definition["evaluate"].get("env", {}).items()}}
        try:
            prepare(accepted_worktree, definition, environment, run_dir, "accepted")
            prepare(candidate_worktree, definition, environment, run_dir, "candidate")
        except Interrupted as error:
            message = str(error)
            if error.leaked:
                if error.pgid:
                    leaked_pgids.append(error.pgid)
                message += "; the owned process group could not be confirmed stopped"
            return "interrupted", {}, [], message, empty
        accepted_samples: list[dict[str, Any]] = []
        candidate_samples: list[dict[str, Any]] = []
        for index in range(samples):
            sides = [("accepted", accepted_worktree, accepted_samples), ("candidate", candidate_worktree, candidate_samples)]
            if index % 2:
                sides.reverse()
            for side, worktree, collected in sides:
                try:
                    sample = execute_once(worktree, definition, environment)
                except Interrupted as error:
                    message = str(error)
                    if error.leaked:
                        if error.pgid:
                            leaked_pgids.append(error.pgid)
                        message += "; the owned process group could not be confirmed stopped"
                    write_private(run_dir / f"{side}-{index}.stdout", error.stdout)
                    write_private(run_dir / f"{side}-{index}.stderr", error.stderr)
                    return "interrupted", {}, [], message, {"accepted": accepted_samples, "candidate": candidate_samples}
                except Invalid as error:
                    return "invalid", {}, [], str(error), {"accepted": accepted_samples, "candidate": candidate_samples}
                write_private(run_dir / f"{side}-{index}.stdout", sample["stdout"])
                write_private(run_dir / f"{side}-{index}.stderr", sample["stderr"])
                collected.append(sample)
        try:
            result, detail, violations, error = decide(definition, accepted_samples, candidate_samples, run_dir.name)
        except Invalid as error:
            return "invalid", {}, [], str(error), {"accepted": accepted_samples, "candidate": candidate_samples}
        return result, detail, violations, error, {"accepted": accepted_samples, "candidate": candidate_samples}
    finally:
        if leaked_pgids:
            state["leaked_pgids"] = sorted(set(leaked_pgids))
            save_state(state_dir, state)
        else:
            cleanup_worktrees(root, state, state_dir)


def usage_samples(samples: dict[str, Any]) -> dict[str, list[Any]]:
    return {side: [sample.get("usage") for sample in values] for side, values in samples.items()}


def result_record(definition: dict[str, Any], state: dict[str, Any], contract_digest: str, run_id: str, attempt: int,
                  hypothesis: str, accepted_before: str, snapshot: dict[str, Any] | None, result: str,
                  metric: dict[str, Any], violations: list[dict[str, Any]], error: str | None,
                  samples: dict[str, Any], run_dir: Path) -> dict[str, Any]:
    return {
        "schema": SCHEMA, "experiment": definition["id"], "run": run_id, "attempt": attempt,
        "hypothesis": hypothesis, "contract_digest": contract_digest,
        "result": result, "accepted_before": accepted_before, "accepted_after": accepted_before,
        "candidate": snapshot, "metric": metric, "constraint_violations": violations,
        "error": error,
        "samples": {side: [{key: value for key, value in sample.items() if key not in ("stdout", "stderr")}
                           for sample in values] for side, values in samples.items()},
        "usage": usage_samples(samples),
        "evidence": os.fspath(run_dir), "created_at": now(),
    }


def advance_accepted(root: Path, state: dict[str, Any], expected: str, candidate: str) -> None:
    ref = state["accepted"]["ref"]
    current = git(root, "rev-parse", ref)
    if current == candidate:
        state["accepted"]["revision"] = candidate
        return
    require(current == expected, "accepted ref changed during the run (expected " + expected + ", found " + current + ")")
    git(root, "update-ref", ref, candidate, expected)
    state["accepted"]["revision"] = candidate


def finalize_result(root: Path, state: dict[str, Any], result: dict[str, Any]) -> None:
    if result["result"] != "better":
        return
    candidate = result.get("candidate")
    if not candidate:
        result["result"] = "invalid"
        result["error"] = "acceptance conflict: no candidate commit to accept"
        return
    try:
        advance_accepted(root, state, result["accepted_before"], candidate["commit"])
        result["accepted_after"] = candidate["commit"]
    except ExperimentError as error:
        result["result"] = "invalid"
        result["accepted_after"] = result["accepted_before"]
        result["error"] = "acceptance conflict: " + str(error)


def record_attempt(state: dict[str, Any], result: dict[str, Any]) -> None:
    candidate = result.get("candidate") or {}
    entry = {
        "attempt": result["attempt"], "run": result["run"], "hypothesis": result["hypothesis"],
        "result": result["result"], "candidate_ref": candidate.get("ref"),
        "candidate_commit": candidate.get("commit"), "patch": candidate.get("patch"),
        "metric": result["metric"], "constraint_violations": result["constraint_violations"],
        "usage": result["usage"], "error": result["error"], "at": result["created_at"],
    }
    for index, attempt in enumerate(state["attempts"]):
        if attempt["attempt"] == result["attempt"]:
            state["attempts"][index] = entry
            return
    state["attempts"].append(entry)


def recover_pending_candidate(root: Path, state: dict[str, Any], state_dir: Path, pending: dict[str, Any]) -> dict[str, Any] | None:
    ref = "refs/experiments/" + state["experiment"] + "/" + str(pending["attempt"])
    commit = git_optional(root, "rev-parse", "--verify", ref)
    if commit is None:
        return None
    patch = state_dir / "candidates" / f"{pending['attempt']:04d}.patch"
    if not patch.exists():
        write_private(patch, git_raw(root, "diff", "--binary", commit + "^", commit))
    tree = git(root, "rev-parse", commit + "^{tree}")
    return {"commit": commit, "ref": ref, "patch": os.fspath(patch), "head": None, "tree": tree}


def reconcile(root: Path, definition: dict[str, Any], state: dict[str, Any], state_dir: Path) -> None:
    pending = state.get("pending")
    if not pending:
        return
    run_dir = state_dir / "runs" / pending["run"]
    result_path = run_dir / "result.json"
    if result_path.is_file():
        result = json.loads(result_path.read_text())
        if not result.get("candidate"):
            result["candidate"] = recover_pending_candidate(root, state, state_dir, pending)
        had_attempt = any(attempt["attempt"] == result["attempt"] for attempt in state["attempts"])
        finalize_result(root, state, result)
        record_attempt(state, result)
        if had_attempt:
            result["recovered"] = "attempt was already recorded"
        write_json(result_path, result)
    else:
        snapshot = pending.get("candidate") or recover_pending_candidate(root, state, state_dir, pending)
        error = "operation did not finish; candidate is retained" if snapshot else \
            "operation did not finish before a candidate was published"
        result = result_record(definition, state, pending.get("contract_digest", state.get("contract_digest")),
                               pending["run"], pending["attempt"], pending["hypothesis"],
                               pending["accepted_before"], snapshot, "interrupted", {}, [], error, {}, run_dir)
        write_json(result_path, result)
        record_attempt(state, result)
    state["pending"] = None
    save_state(state_dir, state)


def run(root: Path, definition: dict[str, Any], definition_source: Path, hypothesis: str) -> dict[str, Any]:
    require(bool(hypothesis.strip()), "hypothesis is required")
    state_dir = experiment_state_dir(root, definition)
    state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    with lock(state_dir / "operation.lock"):
        if state_path(state_dir).exists():
            ensure_definition_matches(root, load_state(state_dir)["accepted"]["revision"], definition_source)
        state = initialize(root, definition, definition_source)
        reconcile(root, definition, state, state_dir)
        ensure_definition_matches(root, state["accepted"]["revision"], definition_source)
        with lock(measurement_lock()):
            alive = [pgid for pgid in state.get("leaked_pgids", []) if group_exists(pgid)]
            require(not alive, "a previous evaluation process group is still running (pgid " +
                    ", ".join(str(pgid) for pgid in alive) + "); stop it before continuing")
            if state.get("leaked_pgids"):
                state["leaked_pgids"] = []
                save_state(state_dir, state)
            cleanup_worktrees(root, state, state_dir)
            accepted = state["accepted"]
            ref_revision = git(root, "rev-parse", accepted["ref"])
            require(ref_revision == accepted["revision"],
                    "accepted ref moved outside the experiment; inspect before continuing")
            contract = contract_for_revision(root, accepted["revision"], definition)
            current_contract = contract["digest"]
            attempt = state["next_attempt"]
            run_id = "run_" + time.strftime("%Y%m%dT%H%M%SZ", time.gmtime()) + "_" + secrets.token_hex(4)
            run_dir = state_dir / "runs" / run_id
            run_dir.mkdir(parents=True, exist_ok=False)
            if current_contract != state.get("contract_digest"):
                state.setdefault("contract_changes", []).append({
                    "at": now(), "from": state.get("contract_digest"), "to": current_contract, "run": run_id,
                })
                state["contract_digest"] = current_contract
            state["pending"] = {
                "run": run_id, "attempt": attempt, "hypothesis": hypothesis,
                "accepted_before": accepted["revision"], "candidate": None,
                "contract_digest": current_contract, "started_at": now(), "stage": "snapshot",
            }
            state["next_attempt"] = attempt + 1
            save_state(state_dir, state)
            try:
                snapshot = candidate_snapshot(root, state_dir, state["experiment"], accepted["revision"], attempt, hypothesis)
            except ExperimentError as error:
                snapshot = recover_pending_candidate(root, state, state_dir, state["pending"])
                record = result_record(definition, state, current_contract, run_id, attempt, hypothesis,
                                       accepted["revision"], snapshot, "invalid", {}, [], str(error), {}, run_dir)
                write_json(run_dir / "result.json", record)
                record_attempt(state, record)
                state["pending"] = None
                save_state(state_dir, state)
                return record
            state["pending"]["candidate"] = snapshot
            state["pending"]["stage"] = "evaluate"
            save_state(state_dir, state)
            result, metric, violations, error, samples = execute(
                definition, root, state_dir, state, {"revision": accepted["revision"], "candidate": snapshot["commit"]},
                contract, run_dir, definition.get("samples", 5))
            record = result_record(definition, state, current_contract, run_id, attempt, hypothesis, accepted["revision"],
                                   snapshot, result, metric, violations, error, samples, run_dir)
            write_json(run_dir / "result.json", record)
            finalize_result(root, state, record)
            write_json(run_dir / "result.json", record)
            record_attempt(state, record)
            state["pending"] = None
            save_state(state_dir, state)
            return record


def summary(state: dict[str, Any]) -> dict[str, Any]:
    attempts = state.get("attempts", [])
    return {
        "schema": SCHEMA, "experiment": state["experiment"], "objective": state["objective"],
        "definition": state.get("definition"), "accepted": state["accepted"],
        "contract_digest": state.get("contract_digest"),
        "next_attempt": state.get("next_attempt"), "pending": state.get("pending"),
        "worktrees": state.get("worktrees", []), "leaked_pgids": state.get("leaked_pgids", []),
        "contract_changes": state.get("contract_changes", []),
        "attempts": attempts,
        "results": {kind: sum(1 for attempt in attempts if attempt["result"] == kind)
                    for kind in ("better", "worse", "equivalent", "inconclusive", "invalid", "interrupted")},
    }


def context_text(state: dict[str, Any]) -> str:
    definition = shlex.quote(str(state.get("definition", "experiment.json")))
    lines = [
        "# Experiment " + state["experiment"],
        "", state["objective"], "",
        "- Definition: `" + str(state.get("definition", "experiment.json")) + "`",
        "- Accepted revision: `" + state["accepted"]["revision"] + "`",
        "- Accepted ref: `" + state["accepted"]["ref"] + "`",
        "- Contract digest: `" + state.get("contract_digest", "unknown") + "`",
        "- Attempts: " + str(len(state.get("attempts", []))),
    ]
    if state.get("pending"):
        pending = state["pending"]
        lines += ["", "## Pending operation", "",
                  "- Run " + pending["run"] + " attempt " + str(pending["attempt"]) + " started at " + pending["started_at"],
                  "- If it has no result, the next `experiment run` records it as interrupted and keeps its candidate."]
    if state.get("attempts"):
        lines += ["", "## Recent attempts", ""]
        for attempt in state["attempts"][-8:]:
            metric = attempt.get("metric") or {}
            detail = ""
            if metric:
                detail = f"; {metric['name']} {metric['accepted_median']:.6g} -> {metric['candidate_median']:.6g} {metric['unit']}"
            error = "; " + attempt["error"] if attempt.get("error") else ""
            lines.append(f"- {attempt['attempt']}: {attempt['result']} — {attempt['hypothesis']}{detail}{error}")
            lines.append("  candidate `" + (attempt.get("candidate_commit") or "none") + "`, patch `" +
                         (attempt.get("patch") or "none") + "`")
    lines += ["", "## Continue", "",
              "- A candidate is the working tree on top of the checkout's `HEAD`, which must be the accepted revision "
              "or descend from it.",
              "- Move the checkout onto the accepted revision before editing, and again after every better result; "
              "Git refuses if an uncommitted edit conflicts with it:",
              "  `git add -A && git checkout --detach " + state["accepted"]["ref"] + "`",
              "- Edit the working tree, then run `experiment run --definition " + definition + " --hypothesis \"...\"`.",
              "- Inspect the accepted implementation in a separate worktree:",
              "  `git worktree add --detach .work/accepted-ref " + state["accepted"]["ref"] + "`",
              "- Rejected candidates remain reachable through their refs and patches.",
              "- A deliberate evaluator or corpus change uses `experiment baseline --definition " + definition +
              " --revision <revision>` before the next candidate."]
    return "\n".join(lines) + "\n"


def template(path: Path) -> dict[str, Any]:
    return {
        "schema": SCHEMA,
        "id": path.stem.lower().replace("_", "-"),
        "objective": "Describe the outcome this experiment must improve",
        "metric": {"name": "wall_ms", "unit": "ms", "direction": "min", "kind": "wall_time", "source": "runner"},
        "improvement": {"relative": 0.05},
        "equivalence": {"relative": 0.01},
        "samples": 5,
        "evaluate": {"command": ["python3", "-I", "experiment_eval.py"], "cwd": ".", "timeout_seconds": 600},
        "constraints": [],
        "cases": {"expected": []},
        "contract": {"paths": ["experiment_eval.py"]},
    }


def report_markdown(state: dict[str, Any]) -> str:
    lines = ["# Experiment report: " + state["experiment"], "", state["objective"], "",
             "- Definition: `" + str(state.get("definition", "experiment.json")) + "`",
             "- Accepted revision: `" + state["accepted"]["revision"] + "`",
             "- Contract digest: `" + str(state.get("contract_digest", "unknown")) + "`", ""]
    if not state.get("attempts"):
        lines.append("No attempts recorded.")
    for attempt in state.get("attempts", []):
        metric = attempt.get("metric") or {}
        lines.append("## Attempt " + str(attempt["attempt"]) + ": " + attempt["result"])
        lines.append("")
        lines.append(attempt["hypothesis"])
        if metric:
            lines.append("")
            lines.append(f"- {metric['name']}: {metric['accepted_median']:.6g} -> {metric['candidate_median']:.6g} {metric['unit']}")
            lines.append(f"- improvement interval: {metric['improvement_interval'][0]:.6g} .. {metric['improvement_interval'][1]:.6g}")
            lines.append(f"- threshold: {metric['threshold']:.6g}")
        if attempt.get("constraint_violations"):
            lines.append("- constraint violations: `" + canonical(attempt["constraint_violations"]) + "`")
        if attempt.get("error"):
            lines.append("- error: " + attempt["error"])
        lines.append("- candidate: `" + (attempt.get("candidate_commit") or "none") + "`")
        lines.append("")
    return "\n".join(lines).rstrip() + "\n"


def find_definition(value: str | None, cwd: Path) -> tuple[Path, dict[str, Any], Path]:
    path = definition_path(value)
    if not path.is_file() and value is None:
        candidate = cwd / "experiment.json"
        if candidate.is_file():
            path = candidate
    definition = load_definition(path)
    root = repo_root(cwd)
    return path, definition, root


def command_init(options: argparse.Namespace) -> int:
    path = definition_path(options.path)
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        value = template(path)
        value["id"] = options.id or value["id"]
        validate_definition(value)
        value = normalize_definition(value)
        path.write_text(json.dumps(value, indent=2, ensure_ascii=True) + "\n")
        print("Created " + str(path))
        print("Write the evaluator named by contract.paths, commit it with the definition, then run:")
        print("  experiment init " + shlex.quote(os.fspath(path)))
        return 0
    value = load_definition(path)
    root = repo_root(Path.cwd())
    state_dir = experiment_state_dir(root, value)
    state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    with lock(state_dir / "operation.lock"):
        initialize(root, value, path)
    print("Using " + str(path) + " and initialized " + str(state_dir))
    return 0


def command_run(options: argparse.Namespace) -> int:
    path, definition, root = find_definition(options.definition, Path.cwd())
    result = run(root, definition, path, options.hypothesis)
    candidate = result.get("candidate") or {}
    print(json.dumps(result, indent=None if options.json else 2) if options.json else
          json.dumps({"run": result["run"], "attempt": result["attempt"], "result": result["result"],
                      "accepted_after": result["accepted_after"], "candidate": candidate.get("ref"),
                      "metric": result["metric"], "constraints": result["constraint_violations"],
                      "error": result["error"], "evidence": result["evidence"]}, indent=2))
    return 0 if result["result"] in ("better", "worse", "equivalent", "inconclusive") else 1


def command_baseline(options: argparse.Namespace) -> int:
    path, definition, root = find_definition(options.definition, Path.cwd())
    state_dir = experiment_state_dir(root, definition)
    with lock(state_dir / "operation.lock"):
        revision = git(root, "rev-parse", "--verify", options.revision + "^{commit}")
        ensure_definition_matches(root, revision, path)
        contract = contract_for_revision(root, revision, definition)
        state = load_state(state_dir)
        reconcile(root, definition, state, state_dir)
        require(not state.get("pending"), "a pending operation must be reconciled before baselining")
        ref = state["accepted"]["ref"]
        current = git(root, "rev-parse", ref)
        if current != revision:
            git(root, "update-ref", ref, revision, current)
        state["accepted"]["revision"] = revision
        if contract["digest"] != state.get("contract_digest"):
            state.setdefault("contract_changes", []).append({
                "at": now(), "from": state.get("contract_digest"), "to": contract["digest"],
                "run": None, "reason": "baseline",
            })
            state["contract_digest"] = contract["digest"]
        save_state(state_dir, state)
    print("Experiment " + definition["id"] + " baseline is " + revision + " with contract " + contract["digest"])
    return 0


def command_status(options: argparse.Namespace) -> int:
    path, definition, root = find_definition(options.definition, Path.cwd())
    state = load_state(experiment_state_dir(root, definition))
    value = summary(state)
    print(json.dumps(value, indent=None if options.json else 2) if options.json else
          "\n".join([f"experiment {value['experiment']}", f"accepted {value['accepted']['revision']}",
                     f"attempts {len(value['attempts'])}",
                     "pending " + (value["pending"]["run"] if value["pending"] else "none")]))
    return 0


def command_context(options: argparse.Namespace) -> int:
    path, definition, root = find_definition(options.definition, Path.cwd())
    print(context_text(load_state(experiment_state_dir(root, definition))), end="")
    return 0


def command_report(options: argparse.Namespace) -> int:
    path, definition, root = find_definition(options.definition, Path.cwd())
    state = load_state(experiment_state_dir(root, definition))
    print(json.dumps(summary(state), indent=2) if options.json else report_markdown(state), end="" if not options.json else "\n")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="experiment", description="Run candidate-versus-accepted experiments with durable evidence.",
                                     epilog=EXAMPLES + "\n\nCtrl-C stops after the current evaluation; a second signal forces exit. Durable state is retained.\n\n" + FOOTER,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--version", action="version", version="experiment 1 (source tree)\n\n" + FOOTER)
    sub = parser.add_subparsers(dest="command", required=True)
    init = sub.add_parser("init", help="create an experiment definition and establish its accepted revision",
                          description="Accept an existing definition or write a template, then pin the experiment-owned accepted ref to HEAD when the contract is committed.",
                          epilog="experiment init experiments/workload.json")
    init.add_argument("path", nargs="?", default="experiment.json", help="definition path (default: experiment.json)")
    init.add_argument("--id", help="experiment id for a new template (default: definition file stem)")
    run_parser = sub.add_parser("run", help="snapshot the candidate, measure both sides, and record the decision",
                                description="Snapshot the working tree on top of HEAD, which must be the accepted revision or descend from it, alternate accepted and candidate measurements, validate the frozen contract and record the decision.",
                                epilog="experiment run --definition experiments/workload.json --hypothesis 'remove a second parse' --json")
    run_parser.add_argument("--hypothesis", required=True, help="one-line hypothesis for this attempt")
    run_parser.add_argument("--definition", help="definition path (default: experiment.json)")
    run_parser.add_argument("--json", action="store_true", help="print the full result as JSON")
    baseline = sub.add_parser("baseline", help="deliberately move the accepted revision to a committed contract",
                              description="Verify the contract at a revision and move the experiment-owned accepted ref to it with an expected-old check.",
                              epilog="experiment baseline --definition experiments/workload.json --revision HEAD")
    baseline.add_argument("--definition", help="definition path (default: experiment.json)")
    baseline.add_argument("--revision", default="HEAD", help="committed revision to establish as the baseline (default: HEAD)")
    status = sub.add_parser("status", help="show accepted revision, attempts and pending operation",
                            description="Read the durable experiment state without changing it.",
                            epilog="experiment status --definition experiments/workload.json --json")
    status.add_argument("--definition", help="definition path (default: experiment.json)")
    status.add_argument("--json", action="store_true", help="print JSON")
    context = sub.add_parser("context", help="print a factual continuation brief",
                             description="Print the objective, accepted revision, recent attempts, retained candidates and next command.",
                             epilog="experiment context --definition experiments/workload.json")
    context.add_argument("--definition", help="definition path (default: experiment.json)")
    report = sub.add_parser("report", help="print the experiment report",
                            description="Render the recorded attempts and decisions.",
                            epilog="experiment report --definition experiments/workload.json --json")
    report.add_argument("--definition", help="definition path (default: experiment.json)")
    report.add_argument("--json", action="store_true", help="print JSON")
    return parser


def arguments() -> argparse.Namespace:
    return build_parser().parse_args()


def main() -> int:
    if len(sys.argv) == 1:
        build_parser().print_help()
        return 0
    options = arguments()
    try:
        if options.command == "init":
            return command_init(options)
        if options.command == "run":
            return command_run(options)
        if options.command == "baseline":
            return command_baseline(options)
        if options.command == "status":
            return command_status(options)
        if options.command == "context":
            return command_context(options)
        return command_report(options)
    except ExperimentError as error:
        print("experiment: " + str(error), file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        print("experiment: interrupted; durable state is retained", file=sys.stderr)
        return 130


def interrupt(signum: int, frame: object) -> None:
    del frame
    signal.signal(signum, signal.SIG_DFL)
    raise SignalInterrupt(signum)


if __name__ == "__main__":
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
        signal.signal(sig, interrupt)
    try:
        raise SystemExit(main())
    except SignalInterrupt as error:
        print("experiment: interrupted; durable state is retained", file=sys.stderr)
        signal.signal(error.signum, signal.SIG_DFL)
        os.kill(os.getpid(), error.signum)
