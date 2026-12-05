"""Record content identities only for objects claimed by a successful sync install."""

from __future__ import annotations

import hashlib
import fcntl
from collections.abc import Mapping
from contextlib import contextmanager
import json
import os
from pathlib import Path
import stat
import tempfile
import threading
from typing import Literal

KINDS = ("F", "D", "E", "K", "S")
OwnedKind = Literal["D", "F"]
RECORD = "sync/dl-owned"


def location(env: Mapping[str, str], home: Path) -> Path:
    """The home's one ownership record: `DL_OWNED_FILE`, else `sync/dl-owned` in the XDG state directory."""
    custom = env.get("DL_OWNED_FILE")
    if custom:
        return Path(custom)
    return Path(env.get("XDG_STATE_HOME") or home / ".local/state") / RECORD


def link_location(env: Mapping[str, str], home: Path, target: Path) -> Path:
    """The record for links into `target`: the home's record, or one inside an alternate target, which never writes the home's state."""
    if env.get("DL_OWNED_FILE") or target.resolve() == home.resolve():
        return location(env, home)
    return target / ".local/state" / RECORD

_lock_mutex = threading.Lock()
_lock_entries: dict[str, list] = {}
_thread_lock = threading.Lock()


@contextmanager
def claims_lock():
    """In-process exclusion for records/manifest writes.

    The flock lease is shared across threads of one run, so writer threads
    must serialize their actual file mutations with this lock. The flock
    still excludes other processes.
    """
    with _thread_lock:
        yield


@contextmanager
def ownership_lock(ownership: Path):
    """Cross-process writer lease for the legacy paths and verified manifest.

    Threads in one process share a single flock, reference counted until the
    last holder exits, so parallel tasks in one sync run do not block each
    other. A separate process still blocks until every holder in this process
    has exited. Never unlink this lock file: unlinking can split the lease
    into separate inodes and allow concurrent writers.
    """
    key = str(ownership)
    with _lock_mutex:
        entry = _lock_entries.get(key)
        if entry is None:
            ownership.parent.mkdir(parents=True, exist_ok=True)
            lockfile = Path(str(ownership) + ".lock")
            fd = os.open(lockfile, os.O_RDWR | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0), 0o600)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX)
            except BaseException:
                os.close(fd)
                raise
            entry = [fd, 0]
            _lock_entries[key] = entry
        entry[1] += 1
    try:
        yield
    finally:
        with _lock_mutex:
            entry[1] -= 1
            if entry[1] == 0:
                fd = entry[0]
                del _lock_entries[key]
                fcntl.flock(fd, fcntl.LOCK_UN)
                os.close(fd)


def records(path: Path) -> set[tuple[str, Path]]:
    if not path.is_file():
        return set()
    result: set[tuple[str, Path]] = set()
    for line in path.read_text().splitlines():
        kind, tab, raw = line.partition("\t")
        if tab and kind in KINDS and raw:
            result.add((kind, Path(raw)))
    return result


def merge_claims(ownership: Path, claimed: set[tuple[str, Path]],
                 removed: set[Path] | None = None) -> None:
    """Persist one installer's claims; the caller must hold ownership_lock.

    Leaf installers write claims to a per-task file rather than appending to
    the shared records file, so parallel installs cannot interleave or lose
    records. Removed paths are a superseded install (for example a previous
    Node.js release directory) whose records must not survive the merge.
    """
    claimed = {(kind, path) for kind, path in claimed if kind in KINDS}
    removed = set(removed or ())
    lines = ownership.read_text().splitlines() if ownership.is_file() else []
    existing: set[tuple[str, Path]] = set()
    kept: list[str] = []
    changed = False
    for line in lines:
        kind, tab, raw = line.partition("\t")
        if tab and kind in KINDS and raw:
            existing.add((kind, Path(raw)))
            if Path(raw) in removed:
                changed = True
                continue
        kept.append(line)
    additions = sorted(claimed - existing, key=lambda item: (item[0], str(item[1])))
    for kind, path in additions:
        kept.append(f"{kind}\t{path}")
    if additions:
        changed = True
    if not changed:
        return
    ownership.parent.mkdir(parents=True, exist_ok=True)
    mode = stat.S_IMODE(ownership.stat().st_mode) if ownership.exists() else 0o644
    fd, tmp = tempfile.mkstemp(prefix=".dl-owned-", dir=ownership.parent)
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "w") as stream:
            stream.write("".join(line + "\n" for line in kept))
        os.replace(tmp, ownership)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def manifest_path(ownership: Path) -> Path:
    return Path(str(ownership) + ".verified.json")


def journal_path(ownership: Path) -> Path:
    return Path(str(ownership) + ".pending-links")


def settle(env: Mapping[str, str], home: Path) -> None:
    """Fold the record earlier syncs kept under `$HOME/.local/state` into the home's record, then adopt a pre-sync `make/dl-owned`.

    `DL_OWNED_FILE` names its own record and is never settled.
    """
    if env.get("DL_OWNED_FILE"):
        return
    record, previous, legacy = _locations(env, home)
    folding = _folding(record, previous)
    if not folding and not _adoptable(record, legacy):
        return
    with ownership_lock(record):
        if folding:
            with ownership_lock(previous):
                _fold(record, previous)
        if _adoptable(record, legacy):
            _refuse_symlinked_legacy(legacy)
            os.rename(legacy, record)


def migration(env: Mapping[str, str], home: Path) -> str | None:
    """What `settle` would change, without changing anything: the record the next mutating run folds or adopts, if any.

    Raises what `settle` would raise for state it refuses.
    """
    if env.get("DL_OWNED_FILE"):
        return None
    record, previous, legacy = _locations(env, home)
    if _folding(record, previous):
        _compare(record, previous)
        return f"{previous} is not folded into {record}; run apply to migrate"
    if _adoptable(record, legacy):
        _refuse_symlinked_legacy(legacy)
        return f"{legacy} is not adopted as {record}; run apply to migrate"
    return None


def _locations(env: Mapping[str, str], home: Path) -> tuple[Path, Path, Path]:
    record = location(env, home)
    return record, home / ".local/state" / RECORD, record.parent.parent / "make/dl-owned"


def _folding(record: Path, previous: Path) -> bool:
    return _present(previous) and previous.parent.resolve() != record.parent.resolve()


def _refuse_symlinked_legacy(legacy: Path) -> None:
    if legacy.is_symlink():
        raise ValueError(f"symlinked legacy ownership record: {legacy}")


def _present(ownership: Path) -> bool:
    return any(os.path.lexists(path) for path in (ownership, manifest_path(ownership), journal_path(ownership)))


def _adoptable(record: Path, legacy: Path) -> bool:
    return not os.path.lexists(record) and legacy.is_file()


def _fold(record: Path, previous: Path) -> None:
    """Merge `previous`'s records, proofs and pending links into `record`, then remove them; the caller holds both leases.

    Each part is published to `record` before its source is removed, so a run killed between any two writes leaves
    a state the next run folds again to the same result. Proofs or pending links that disagree for one path are
    refused before any write.
    """
    old_proofs, proofs, old_pending, pending = _compare(record, previous)
    if manifest_path(previous).exists():
        merged = proofs | old_proofs
        if merged != proofs or not manifest_path(record).exists():
            payload = json.dumps({"schema": 1, "entries": merged}, sort_keys=True) + "\n"
            _publish(manifest_path(record), payload.encode(), 0o600)
        manifest_path(previous).unlink()
    if journal_path(previous).exists():
        if old_pending:
            journal_path(record).mkdir(mode=0o700, exist_ok=True)
        for name, payload in old_pending.items():
            if name not in pending:
                _publish(journal_path(record) / name, payload, 0o600)
            (journal_path(previous) / name).unlink()
        journal_path(previous).rmdir()
    if previous.exists():
        lines = _lines(record)
        known = set(lines)
        added = []
        for line in _lines(previous):
            if line not in known:
                known.add(line)
                added.append(line)
        if added or not record.exists():
            mode = stat.S_IMODE((record if record.exists() else previous).stat().st_mode)
            _publish(record, b"".join(line + b"\n" for line in lines + added), mode)
        previous.unlink()


def _compare(record: Path, previous: Path) -> tuple[dict[str, dict[str, str]], dict[str, dict[str, str]], dict[str, bytes], dict[str, bytes]]:
    """Both records' proofs and pending links, refusing symlinked or misshapen state and any that disagree."""
    for source, dest, directory in ((previous, record, False), (manifest_path(previous), manifest_path(record), False),
                                    (journal_path(previous), journal_path(record), True)):
        for path in (source, dest):
            if path.is_symlink():
                raise ValueError(f"refusing symlinked ownership state: {path}")
            if path.exists() and not (path.is_dir() if directory else path.is_file()):
                raise ValueError(f"invalid ownership state: {path}")
    old_proofs, proofs = read_manifest(previous), read_manifest(record)
    old_pending, pending = _pending(journal_path(previous)), _pending(journal_path(record))
    disputed = [key for key in sorted(old_proofs) if key in proofs and proofs[key] != old_proofs[key]]
    disputed += [str(journal_path(previous) / name) for name in old_pending if name in pending and pending[name] != old_pending[name]]
    if disputed:
        raise RuntimeError(f"ownership records conflict: {previous} and {record} disagree on {', '.join(disputed)}; "
                           "reconcile them by hand or set DL_OWNED_FILE to one record")
    return old_proofs, proofs, old_pending, pending


def _pending(directory: Path) -> dict[str, bytes]:
    if not directory.exists():
        return {}
    entries = {}
    for entry in sorted(directory.iterdir()):
        if entry.is_symlink() or not entry.is_file():
            raise ValueError(f"invalid ownership state: {entry}")
        entries[entry.name] = entry.read_bytes()
    return entries


def _lines(path: Path) -> list[bytes]:
    return [line for line in path.read_bytes().split(b"\n") if line] if path.exists() else []


def _publish(path: Path, payload: bytes, mode: int) -> None:
    """Replace `path` durably: a synced temporary sibling, an atomic rename, then a synced directory."""
    fd, temporary = tempfile.mkstemp(prefix=".sync-settle-", dir=path.parent)
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "wb") as stream:
            stream.write(payload)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        if os.path.lexists(temporary):
            os.unlink(temporary)
    directory = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
    try:
        os.fsync(directory)
    finally:
        os.close(directory)


def fingerprint(path: Path, kind: str) -> str | None:
    """Fingerprint content, modes, relative paths and symlink destinations without following links.

    A "S" claim is a file too large to read for identity alone (the sparse
    ctrs guest template): its mode and size identify it, never its content.
    """
    if not path.is_symlink() and not path.exists():
        return None
    if kind == "D" and (not path.is_dir() or path.is_symlink()):
        return None
    if kind in ("F", "K", "S") and path.is_dir() and not path.is_symlink():
        return None
    digest = hashlib.sha256()

    def visit(item: Path, label: str) -> None:
        st = item.lstat()
        mode = stat.S_IMODE(st.st_mode)
        if stat.S_ISLNK(st.st_mode):
            digest.update(f"L {label} {mode:o} {os.readlink(item)}\n".encode())
        elif stat.S_ISREG(st.st_mode):
            digest.update(f"F {label} {mode:o} {st.st_size}\n".encode())
            if kind == "S":
                return
            with item.open("rb") as stream:
                for part in iter(lambda: stream.read(1024 * 1024), b""):
                    digest.update(part)
        elif stat.S_ISDIR(st.st_mode):
            digest.update(f"D {label} {mode:o}\n".encode())
            for child in sorted(item.iterdir(), key=lambda p: p.name):
                visit(child, label + "/" + child.name)
        else:
            raise ValueError(f"unverifiable special file: {item}")

    visit(path, ".")
    return digest.hexdigest()


def read_manifest(ownership: Path) -> dict[str, dict[str, str]]:
    path = manifest_path(ownership)
    if path.is_symlink():
        raise ValueError(f"symlinked ownership manifest: {path}")
    if not path.exists():
        return {}
    value = json.loads(path.read_text())
    if not isinstance(value, dict) or value.get("schema") != 1 or not isinstance(value.get("entries"), dict):
        raise ValueError(f"unrecognized ownership manifest: {path}")
    entries = value["entries"]
    if any(not isinstance(k, str) or not isinstance(v, dict) or
           set(v) != {"kind", "fingerprint"} or
           not isinstance(v["kind"], str) or not isinstance(v["fingerprint"], str)
           for k, v in entries.items()):
        raise ValueError(f"invalid ownership manifest: {path}")
    return entries


def owns(ownership: Path, kind: OwnedKind, path: Path) -> bool:
    """Whether sync recorded `kind` for `path` and, if it proved the object, the object still matches.

    A record without a proof is a path-only record from before the manifest; it still qualifies, so a
    sync-installed object upgrades. A proof that no longer matches means someone changed the object.
    """
    try:
        if (kind, path) not in records(ownership):
            return False
        proof = read_manifest(ownership).get(str(path))
        return proof is None or proof == {"kind": kind, "fingerprint": fingerprint(path, kind)}
    except (OSError, ValueError):
        return False


def capture_new(ownership: Path, before: set[tuple[str, Path]],
                claimed: set[tuple[str, Path]] | None = None) -> None:
    """Never bless legacy path-only records; a leaf installer must report an actual installation."""
    entries = read_manifest(ownership)
    changed = False
    candidates = records(ownership) - before if claimed is None else records(ownership) & claimed
    for kind, path in sorted(candidates, key=lambda x: (x[0], str(x[1]))):
        if kind not in ("F", "D", "K", "S"):
            continue
        identity = fingerprint(path, kind)
        if identity is None:
            continue
        entries[str(path)] = {"kind": kind, "fingerprint": identity}
        changed = True
    if not changed:
        return
    path = manifest_path(ownership)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".sync-owned-", dir=path.parent)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w") as stream:
            json.dump({"schema": 1, "entries": entries}, stream, sort_keys=True)
            stream.write("\n")
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)
