#!/usr/bin/env python3
"""Read one local coding-agent session into a normalized, evidence-preserving record.

session-inspect inspect AGENT ID [--json]
session-inspect handoff AGENT ID [--output PATH]

The inspector is read-only. It verifies the exact session ID, returns ordered
events, workspace, lineage and the extent it actually read, and names every
field the source does not provide. The handoff renders a small Markdown draft
from that record; it never resumes the source agent or copies the transcript.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sqlite3
import sys
from contextlib import closing
from pathlib import Path
from collections.abc import Callable, Iterable, Mapping
from typing import Any

SCHEMA = 1
FOOTER = """Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""
EXAMPLES = """Examples:
  session-inspect inspect claude 1b2d3a7c-d195-4365-991a-90369661fb28
  session-inspect inspect codex 01a20eb5-e359-7483-93bc-e566a01039cc --json
  session-inspect handoff pi 01a2148f-e088-72f4-9741-9a034070601c --output ~/handoff.md"""
SESSION_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
HARNESSES = ("claude", "codex", "pi", "opencode", "devin", "antigravity")
TEXT_LIMIT = 20000
TOOL_LIMIT = 4000
HANDOFF_EVENTS = 40


class SessionError(Exception):
    def __init__(self, kind: str, message: str) -> None:
        super().__init__(message)
        self.kind = kind


def session_id(value: str) -> str:
    if not SESSION_ID.fullmatch(value) or ".." in value:
        raise SessionError("invalid", "invalid session ID: " + value)
    return value


def home_from(value: str | None) -> Path:
    if value is not None:
        return Path(value).expanduser()
    return Path.home()


def text_of(content: object) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts = [text_of(part) for part in content]
        return "\n".join(part for part in parts if part)
    if isinstance(content, Mapping):
        for key in ("text", "content", "message"):
            value = content.get(key)
            if isinstance(value, str):
                return value
    return ""


def cap(value: str, limit: int = TEXT_LIMIT) -> tuple[str, bool]:
    if len(value) <= limit:
        return value, False
    return value[:limit] + "\n[truncated]", True


def tool_value(value: object) -> str:
    if isinstance(value, str):
        try:
            decoded = json.loads(value)
        except json.JSONDecodeError:
            return cap(value, TOOL_LIMIT)[0]
        value = decoded
    try:
        rendered = json.dumps(value, ensure_ascii=True, sort_keys=True)
    except (TypeError, ValueError):
        rendered = str(value)
    return cap(rendered, TOOL_LIMIT)[0]


def event(role: str, kind: str, text: str = "", **fields: object) -> dict[str, Any]:
    value: dict[str, Any] = {"role": role, "kind": kind}
    body, truncated = cap(text)
    if body:
        value["text"] = body
    if truncated:
        value["truncated"] = True
    for key in ("timestamp", "tool", "call_id", "parent_id", "agent_id", "status", "origin"):
        item = fields.get(key)
        if isinstance(item, str) and item:
            value[key] = item
    return value


def read_jsonl(path: Path) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    try:
        raw = path.read_bytes()
    except OSError as error:
        raise SessionError("io", f"cannot read {path}: {error}") from error
    lines = raw.splitlines()
    records: list[dict[str, Any]] = []
    malformed = 0
    last_content = max((number for number, line in enumerate(lines) if line.strip()), default=-1)
    last_malformed = False
    for number, line in enumerate(lines):
        if not line.strip():
            continue
        try:
            value = json.loads(line)
        except (UnicodeDecodeError, json.JSONDecodeError):
            malformed += 1
            last_malformed = number == last_content
            continue
        if isinstance(value, dict):
            records.append(value)
        else:
            malformed += 1
            last_malformed = number == last_content
    extent: dict[str, Any] = {"kind": "jsonl", "bytes": len(raw), "lines": len(lines),
                              "records": len(records), "malformed_lines": malformed}
    if malformed:
        extent["trailing_incomplete"] = last_malformed
    return records, extent


def first_record(path: Path) -> dict[str, Any] | None:
    try:
        with path.open("rb") as stream:
            line = stream.readline(65536)
        value = json.loads(line)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return None
    return value if isinstance(value, dict) else None


def read_json(path: Path) -> Any:
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as error:
        raise SessionError("io", f"cannot read {path}: {error}") from error
    except UnicodeError as error:
        raise SessionError("malformed", f"{path} is not UTF-8: {error}") from error
    try:
        return json.loads(text)
    except json.JSONDecodeError as error:
        raise SessionError("malformed", f"invalid JSON in {path}: {error}") from error


def one(paths: Iterable[Path], harness: str, identifier: str) -> Path:
    try:
        found = sorted({path.absolute() for path in paths if path.is_file()})
    except (OSError, RuntimeError) as error:
        raise SessionError("io", f"cannot resolve {harness} session paths: {error}") from error
    if not found:
        raise SessionError("not_found", f"no {harness} session {identifier} was found")
    if len(found) > 1:
        raise SessionError("ambiguous", f"{harness} session {identifier} matches {len(found)} files: " +
                           ", ".join(str(path) for path in found))
    return found[0]


def finish(harness: str, identifier: str, path: Path, workspace: str | None, lineage: Mapping[str, Any],
           events: list[dict[str, Any]], extent: Mapping[str, Any], unknowns: list[str]) -> dict[str, Any]:
    unknowns = list(unknowns)
    if workspace is None:
        unknowns.append("workspace not recorded")
    if not events:
        unknowns.append("no conversation events recognized")
    if not any(event.get("timestamp") for event in events):
        unknowns.append("timestamps not recorded")
    unknowns.append("token and cost usage not extracted")
    indexed = [{"index": index, **item} for index, item in enumerate(events)]
    return {
        "schema": SCHEMA,
        "harness": harness,
        "session": {"id": identifier, "workspace": workspace, "transcript": str(path), "extent": dict(extent)},
        "lineage": dict(lineage),
        "events": indexed,
        "unknowns": list(dict.fromkeys(unknowns)),
    }


def claude_events(records: Iterable[Mapping[str, Any]]) -> list[dict[str, Any]]:
    events: list[dict[str, Any]] = []
    for record in records:
        kind = record.get("type")
        timestamp = record.get("timestamp") if isinstance(record.get("timestamp"), str) else None
        if kind == "summary":
            events.append(event("system", "summary", str(record.get("summary") or ""), timestamp=timestamp))
            continue
        if kind == "system":
            events.append(event("system", "system", text_of(record.get("content")), timestamp=timestamp))
            continue
        if kind not in ("user", "assistant"):
            continue
        message = record.get("message")
        if not isinstance(message, Mapping):
            continue
        role = message.get("role") if isinstance(message.get("role"), str) else kind
        # Claude Code Mode records each call a REPL script makes as a virtual message pair.
        origin = "script" if record.get("isVirtual") is True else None
        content = message.get("content")
        if isinstance(content, str):
            events.append(event(role, "message", content, timestamp=timestamp))
            continue
        if not isinstance(content, list):
            continue
        for block in content:
            if not isinstance(block, Mapping):
                continue
            block_type = block.get("type")
            if block_type in ("text", "input_text", "output_text"):
                events.append(event(role, "message", text_of(block), timestamp=timestamp))
            elif block_type == "tool_use":
                name = block.get("name") if isinstance(block.get("name"), str) else "unknown"
                call_id = block.get("id") if isinstance(block.get("id"), str) else None
                events.append(event(role, "tool_call", tool_value(block.get("input")), timestamp=timestamp,
                                    tool=name, call_id=call_id, origin=origin))
            elif block_type == "tool_result":
                call_id = block.get("tool_use_id") if isinstance(block.get("tool_use_id"), str) else None
                events.append(event("tool", "tool_result", text_of(block.get("content")), timestamp=timestamp,
                                    status=block.get("is_error") and "error" or "reported", call_id=call_id,
                                    origin=origin))
    return events


def claude_record(root: Path, identifier: str) -> dict[str, Any]:
    project = Path(os.environ.get("CLAUDE_CONFIG_DIR", root / ".claude")) / "projects"
    paths = list(project.glob(f"*/{identifier}.jsonl")) + list(project.glob(f"*/*/subagents/{identifier}.jsonl"))
    path = one(paths, "claude", identifier)
    records, extent = read_jsonl(path)
    first = next((record for record in records if isinstance(record.get("sessionId"), str)), {})
    actual = first.get("sessionId") if isinstance(first.get("sessionId"), str) else None
    is_child = path.parent.name == "subagents"
    stem = path.stem
    if is_child:
        if stem != identifier:
            raise SessionError("not_found", f"claude subagent {identifier} does not match {stem}")
        if actual is None:
            raise SessionError("malformed", f"claude subagent {path} has no parent sessionId")
    elif actual != identifier:
        raise SessionError("not_found", f"claude transcript {path} records {actual}, not {identifier}")
    workspace = next((record.get("cwd") for record in records if isinstance(record.get("cwd"), str)), None)
    agent_id = next((record.get("agentId") for record in records if isinstance(record.get("agentId"), str)), None)
    lineage = {"parent_id": actual if is_child else None, "relation": "subagent" if is_child else "root",
               "agent_id": agent_id if is_child else None}
    unknowns = [] if is_child else ["parent session not recorded"]
    return finish("claude", identifier, path, workspace, lineage, claude_events(records), extent, unknowns)


def codex_record(root: Path, identifier: str) -> dict[str, Any]:
    base = Path(os.environ.get("CODEX_HOME", root / ".codex"))
    candidates = list(base.glob(f"sessions/**/*{identifier}*.jsonl")) + list(base.glob(f"archived_sessions/**/*{identifier}*.jsonl"))
    matches = []
    for path in candidates:
        first = first_record(path)
        meta = first.get("payload") if first and first.get("type") == "session_meta" else None
        if isinstance(meta, Mapping) and identifier in (meta.get("id"), meta.get("session_id")):
            matches.append(path)
    if not matches:
        for path in list(base.glob("sessions/**/rollout-*.jsonl")) + list(base.glob("archived_sessions/**/rollout-*.jsonl")):
            first = first_record(path)
            meta = first.get("payload") if first and first.get("type") == "session_meta" else None
            if isinstance(meta, Mapping) and identifier in (meta.get("id"), meta.get("session_id")):
                matches.append(path)
    path = one(matches, "codex", identifier)
    records, extent = read_jsonl(path)
    meta = next((record.get("payload") for record in records
                 if record.get("type") == "session_meta" and isinstance(record.get("payload"), Mapping)), {})
    meta = meta if isinstance(meta, Mapping) else {}
    workspace = meta.get("cwd") if isinstance(meta.get("cwd"), str) else None
    parent = meta.get("parent_thread_id") if isinstance(meta.get("parent_thread_id"), str) else None
    events: list[dict[str, Any]] = []
    for record in records:
        payload = record.get("payload")
        if record.get("type") not in ("response_item", "event_msg") or not isinstance(payload, Mapping):
            continue
        timestamp = payload.get("timestamp") if isinstance(payload.get("timestamp"), str) else None
        kind = payload.get("type")
        if kind == "message":
            role = payload.get("role") if isinstance(payload.get("role"), str) else "assistant"
            events.append(event(role, "message", text_of(payload.get("content")), timestamp=timestamp))
        elif kind in ("function_call", "custom_tool_call", "local_shell_call"):
            name = payload.get("name") if isinstance(payload.get("name"), str) else "unknown"
            call_id = payload.get("call_id") if isinstance(payload.get("call_id"), str) else payload.get("id")
            raw = payload.get("arguments", payload.get("input", payload.get("action")))
            events.append(event("assistant", "tool_call", tool_value(raw), timestamp=timestamp,
                                tool=name, call_id=call_id if isinstance(call_id, str) else None))
        elif kind in ("function_call_output", "custom_tool_call_output", "local_shell_call_output"):
            call_id = payload.get("call_id") if isinstance(payload.get("call_id"), str) else None
            output = payload.get("output", payload.get("content"))
            events.append(event("tool", "tool_result", text_of(output), timestamp=timestamp, call_id=call_id,
                                status="reported"))
        elif kind == "compacted":
            events.append(event("system", "summary", text_of(payload.get("message")), timestamp=timestamp))
    lineage = {"parent_id": parent, "relation": "child" if parent else "root", "agent_id": None}
    return finish("codex", identifier, path, workspace, lineage, events, extent,
                  [] if parent else ["parent session not recorded"])


def pi_record(root: Path, identifier: str) -> dict[str, Any]:
    base = Path(os.environ.get("PI_CODING_AGENT_SESSION_DIR",
                               Path(os.environ.get("PI_CODING_AGENT_DIR", root / ".pi/agent")) / "sessions"))
    candidates = list(base.glob(f"**/*{identifier}*.jsonl"))
    matches = []
    for path in candidates:
        first = first_record(path) or {}
        if identifier in (first.get("id"), path.stem.rsplit("_", 1)[-1]):
            matches.append(path)
    if not matches:
        for path in base.glob("**/*.jsonl"):
            first = first_record(path) or {}
            if identifier in (first.get("id"), path.stem.rsplit("_", 1)[-1]):
                matches.append(path)
    path = one(matches, "pi", identifier)
    records, extent = read_jsonl(path)
    first = next((record for record in records if record.get("type") == "session"), {})
    workspace = first.get("cwd") if isinstance(first.get("cwd"), str) else None
    parent = first.get("parentSession") if isinstance(first.get("parentSession"), str) else None
    events: list[dict[str, Any]] = []
    for record in records:
        if record.get("type") != "message":
            continue
        message = record.get("message")
        if not isinstance(message, Mapping):
            continue
        role = message.get("role") if isinstance(message.get("role"), str) else "assistant"
        timestamp = record.get("timestamp") if isinstance(record.get("timestamp"), str) else None
        content = message.get("content")
        if isinstance(content, str):
            events.append(event(role, "message", content, timestamp=timestamp))
            continue
        if not isinstance(content, list):
            continue
        for part in content:
            if not isinstance(part, Mapping):
                continue
            kind = part.get("type")
            if kind in ("text", "input_text", "output_text"):
                events.append(event(role, "message", text_of(part), timestamp=timestamp))
            elif kind == "toolCall":
                name = part.get("name") if isinstance(part.get("name"), str) else "unknown"
                call_id = part.get("id") if isinstance(part.get("id"), str) else None
                events.append(event(role, "tool_call", tool_value(part.get("arguments")), timestamp=timestamp,
                                    tool=name, call_id=call_id))
            elif kind == "toolResult":
                call_id = part.get("toolCallId") if isinstance(part.get("toolCallId"), str) else None
                events.append(event("tool", "tool_result", text_of(part.get("content")), timestamp=timestamp,
                                    call_id=call_id, status="error" if part.get("isError") else "reported"))
    lineage = {"parent_id": parent, "relation": "child" if parent else "root", "agent_id": None}
    return finish("pi", identifier, path, workspace, lineage, events, extent,
                  [] if parent else ["parent session not recorded"])


def readonly_db(path: Path) -> sqlite3.Connection:
    try:
        return sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)
    except sqlite3.Error as error:
        raise SessionError("io", f"cannot open {path}: {error}") from error


def opencode_record(root: Path, identifier: str) -> dict[str, Any]:
    data = Path(os.environ.get("XDG_DATA_HOME", root / ".local/share"))
    path = data / "opencode/opencode.db"
    if not path.is_file():
        raise SessionError("not_found", f"opencode database is missing: {path}")
    with closing(readonly_db(path)) as db:
        row = db.execute("select id,directory,parent_id,time_updated from session_v2 where id=?", (identifier,)).fetchone()
        if row is None:
            raise SessionError("not_found", f"no opencode session {identifier} was found")
        session_id_value, workspace, parent, _ = row
        if session_id_value != identifier:
            raise SessionError("not_found", f"opencode session {identifier} does not match the database row")
        messages = db.execute("select id,type,seq,data from session_message where session_id=? order by seq", (identifier,)).fetchall()
        events: list[dict[str, Any]] = []
        for message_id, kind, _seq, raw in messages:
            try:
                payload = json.loads(raw)
            except (TypeError, json.JSONDecodeError):
                continue
            if not isinstance(payload, Mapping):
                continue
            timestamp = payload.get("time", {}).get("created") if isinstance(payload.get("time"), Mapping) else None
            timestamp = timestamp if isinstance(timestamp, str) else None
            if kind == "user":
                events.append(event("user", "message", text_of(payload.get("text") or payload.get("content")), timestamp=timestamp))
                continue
            parts = db.execute("select type,data from session_part where message_id=? order by ordinal", (message_id,)).fetchall()
            if not parts:
                for part in payload.get("content") or []:
                    if isinstance(part, Mapping):
                        parts.append((str(part.get("type", "")), json.dumps(part)))
            for part_type, part_raw in parts:
                try:
                    part = json.loads(part_raw)
                except (TypeError, json.JSONDecodeError):
                    continue
                if not isinstance(part, Mapping):
                    continue
                if part_type == "text":
                    events.append(event("assistant", "message", text_of(part.get("text")), timestamp=timestamp))
                elif part_type == "tool":
                    state = part.get("state")
                    tool_input = state.get("input") if isinstance(state, Mapping) else None
                    name = part.get("name") if isinstance(part.get("name"), str) else "unknown"
                    call_id = part.get("callID") if isinstance(part.get("callID"), str) else None
                    status = state.get("status") if isinstance(state, Mapping) and isinstance(state.get("status"), str) else None
                    events.append(event("assistant", "tool_call", tool_value(tool_input), timestamp=timestamp,
                                        tool=name, call_id=call_id, status=status))
                    output = state.get("output") if isinstance(state, Mapping) else None
                    if output is not None:
                        events.append(event("tool", "tool_result", text_of(output), timestamp=timestamp,
                                            call_id=call_id, status=status or "reported"))
        extent = {"kind": "sqlite", "messages": len(messages)}
        lineage = {"parent_id": parent if isinstance(parent, str) else None,
                   "relation": "child" if isinstance(parent, str) else "root", "agent_id": None}
        return finish("opencode", identifier, path, workspace if isinstance(workspace, str) else None,
                      lineage, events, extent, [] if parent else ["parent session not recorded"])


def devin_transcript(root: Path, identifier: str) -> Path | None:
    configured = os.environ.get("DEVIN_SESSIONS_DIR")
    directory = Path(configured) if configured else Path(os.environ.get("XDG_DATA_HOME", root / ".local/share")) / "devin/cli"
    for candidate in (directory / "transcripts" / (identifier + ".json"), directory / (identifier + ".json")):
        if candidate.is_file():
            return candidate
    return None


def devin_db(root: Path) -> Path:
    configured = os.environ.get("DEVIN_SESSIONS_DIR")
    directory = Path(configured) if configured else Path(os.environ.get("XDG_DATA_HOME", root / ".local/share")) / "devin/cli"
    return directory / "sessions.db"


def devin_record(root: Path, identifier: str) -> dict[str, Any]:
    transcript = devin_transcript(root, identifier)
    if transcript is not None:
        document = read_json(transcript)
        if not isinstance(document, Mapping) or document.get("session_id") != identifier:
            raise SessionError("not_found", f"devin transcript {transcript} does not record session {identifier}")
        steps = document.get("steps")
        if not isinstance(steps, list):
            raise SessionError("malformed", f"devin transcript {transcript} has no steps")
        events: list[dict[str, Any]] = []
        timestamps = False
        for step in steps:
            if not isinstance(step, Mapping):
                continue
            source = step.get("source") if isinstance(step.get("source"), str) else "system"
            timestamp = step.get("timestamp") if isinstance(step.get("timestamp"), str) else None
            timestamps = timestamps or bool(timestamp)
            message = step.get("message")
            if isinstance(message, str) and message:
                events.append(event(source, "message", message, timestamp=timestamp))
            for call in step.get("tool_calls") or []:
                if not isinstance(call, Mapping):
                    continue
                name = call.get("function_name") or call.get("name") or "unknown"
                call_id = call.get("tool_call_id") or call.get("id")
                events.append(event("assistant", "tool_call", tool_value(call.get("arguments")), timestamp=timestamp,
                                    tool=str(name), call_id=call_id if isinstance(call_id, str) else None))
            observation = step.get("observation")
            if isinstance(observation, Mapping):
                for result in observation.get("results") or []:
                    if not isinstance(result, Mapping):
                        continue
                    call_id = result.get("source_call_id")
                    events.append(event("tool", "tool_result", text_of(result.get("content")), timestamp=timestamp,
                                        call_id=call_id if isinstance(call_id, str) else None, status="reported"))
        workspace = document.get("workspace") or document.get("working_directory")
        parent = document.get("parent_session_id") if isinstance(document.get("parent_session_id"), str) else None
        database = devin_db(root)
        metadata_error = False
        if database.is_file():
            try:
                with closing(readonly_db(database)) as db:
                    row = db.execute("select * from sessions where id=?", (identifier,)).fetchone()
                    if row is not None:
                        columns = [column[0] for column in db.execute("select * from sessions limit 1").description or ()]
                        stored = dict(zip(columns, row))
                        workspace = workspace or stored.get("working_directory")
                        parent = parent or stored.get("parent_id") or stored.get("parent_session_id")
            except sqlite3.Error:
                metadata_error = True
        lineage = {"parent_id": parent if isinstance(parent, str) else None,
                   "relation": "child" if isinstance(parent, str) else "root", "agent_id": None}
        extent = {"kind": "json", "bytes": transcript.stat().st_size, "steps": len(steps)}
        unknowns = ["workspace not recorded in the transcript"] if not isinstance(workspace, str) else []
        if metadata_error:
            unknowns.append("devin session metadata database could not be read")
        if not timestamps:
            unknowns.append("timestamps not recorded")
        return finish("devin", identifier, transcript, workspace if isinstance(workspace, str) else None,
                      lineage, events, extent, unknowns + ([] if isinstance(parent, str) else ["parent session not recorded"]))
    path = devin_db(root)
    if not path.is_file():
        raise SessionError("not_found", f"no devin transcript or database for {identifier}")
    with closing(readonly_db(path)) as db:
        row = db.execute("select * from sessions where id=?", (identifier,)).fetchone()
        if row is None:
            raise SessionError("not_found", f"no devin session {identifier} was found")
        columns = [column[0] for column in db.execute("select * from sessions limit 1").description or ()]
        record = dict(zip(columns, row))
        workspace = record.get("working_directory")
        parent = record.get("parent_id") or record.get("parent_session_id")
        rows: dict[int, str] = {}
        parents: dict[int, int | None] = {}
        for node_id, parent_id, raw in db.execute(
                "select node_id,parent_node_id,chat_message from message_nodes where session_id=? order by node_id", (identifier,)):
            if isinstance(node_id, int) and isinstance(raw, str):
                rows[node_id] = raw
                parents[node_id] = parent_id if isinstance(parent_id, int) else None
        head = record.get("main_chain_id")
        chain: list[int] = []
        if isinstance(head, int):
            current: int | None = head
            seen: set[int] = set()
            while current is not None and current in rows and current not in seen:
                chain.append(current)
                seen.add(current)
                current = parents.get(current)
            chain.reverse()
        selected = [rows[node] for node in chain] if chain else []
        if not selected:
            seen_messages: set[str] = set()
            for node_id in sorted(rows):
                try:
                    payload = json.loads(rows[node_id])
                except (TypeError, json.JSONDecodeError):
                    continue
                if not isinstance(payload, Mapping):
                    continue
                key = payload.get("message_id")
                if isinstance(key, str):
                    if key in seen_messages:
                        continue
                    seen_messages.add(key)
                selected.append(rows[node_id])
        events = []
        for raw in selected:
            try:
                payload = json.loads(raw)
            except (TypeError, json.JSONDecodeError):
                continue
            if not isinstance(payload, Mapping):
                continue
            metadata = payload.get("metadata")
            timestamp = metadata.get("created_at") if isinstance(metadata, Mapping) and isinstance(metadata.get("created_at"), str) else None
            role = payload.get("role") if isinstance(payload.get("role"), str) else "assistant"
            events.append(event(role, "message", text_of(payload.get("content")), timestamp=timestamp))
            for call in payload.get("tool_calls") or []:
                if not isinstance(call, Mapping):
                    continue
                name = call.get("name") if isinstance(call.get("name"), str) else "unknown"
                events.append(event("assistant", "tool_call", tool_value(call.get("arguments")), timestamp=timestamp, tool=name))
        extent: dict[str, Any] = {"kind": "sqlite", "messages": len(selected), "nodes": len(rows)}
        if isinstance(head, int):
            extent["main_chain_id"] = head
        lineage = {"parent_id": parent if isinstance(parent, str) else None,
                   "relation": "child" if isinstance(parent, str) else "root", "agent_id": None}
        return finish("devin", identifier, path, workspace if isinstance(workspace, str) else None,
                      lineage, events, extent, [] if parent else ["parent session not recorded"])


def antigravity_record(root: Path, identifier: str) -> dict[str, Any]:
    brain = Path(os.environ.get("ANTIGRAVITY_HOME", root / ".gemini/antigravity-cli")) / "brain"
    directory = brain / identifier
    if not directory.is_dir():
        raise SessionError("not_found", f"no antigravity session {identifier} was found")
    path = directory / ".system_generated/logs/transcript_full.jsonl"
    if not path.is_file():
        path = directory / ".system_generated/logs/transcript.jsonl"
    if not path.is_file():
        raise SessionError("not_found", f"antigravity session {identifier} has no transcript")
    records, extent = read_jsonl(path)
    events: list[dict[str, Any]] = []
    for record in records:
        timestamp = record.get("created_at") if isinstance(record.get("created_at"), str) else None
        kind = record.get("type")
        if kind == "USER_INPUT":
            events.append(event("user", "message", text_of(record.get("content")), timestamp=timestamp))
        elif kind == "PLANNER_RESPONSE" and record.get("source") == "MODEL":
            content = text_of(record.get("content"))
            if content:
                events.append(event("assistant", "message", content, timestamp=timestamp))
            for call in record.get("tool_calls") or []:
                if not isinstance(call, Mapping):
                    continue
                name = call.get("name") if isinstance(call.get("name"), str) else "unknown"
                events.append(event("assistant", "tool_call", tool_value(call.get("args")), timestamp=timestamp,
                                    tool=str(name).strip()))
        elif kind == "SYSTEM_MESSAGE":
            events.append(event("system", "system", text_of(record.get("content")), timestamp=timestamp))
        elif kind == "TOOL_RESPONSE":
            events.append(event("tool", "tool_result", text_of(record.get("content")), timestamp=timestamp,
                                status="reported"))
    parent = None
    for candidate in brain.glob(f"*/.system_generated/subagents/{identifier}.json"):
        parent = candidate.parents[2].name
        break
    lineage = {"parent_id": parent, "relation": "subagent" if parent else "root", "agent_id": None}
    return finish("antigravity", identifier, path, None, lineage, events, extent,
                  ["workspace not recorded"] + ([] if parent else ["parent session not recorded"]))


READERS: dict[str, Callable[[Path, str], dict[str, Any]]] = {
    "claude": claude_record,
    "codex": codex_record,
    "pi": pi_record,
    "opencode": opencode_record,
    "devin": devin_record,
    "antigravity": antigravity_record,
}


def inspect(agent: str, identifier: str, home: Path | None = None) -> dict[str, Any]:
    if agent not in READERS:
        raise SessionError("invalid", f"{agent} is not a supported session source; choose one of {', '.join(HARNESSES)}")
    return READERS[agent](home or Path.home(), session_id(identifier))


SECRETS = (
    re.compile(r"(?i)\b(bearer\s+)[A-Za-z0-9._~+/=-]+"),
    re.compile(r"\b(?:sk|pk|ghp|gho|ghu|ghs|ghr|xox[abp])[-_][A-Za-z0-9_-]{12,}\b"),
    re.compile(r"\bAKIA[0-9A-Z]{16}\b"),
    re.compile(r"(?i)\b(password|passwd|secret|token|api[_-]?key)\s*[:=]\s*\S+"),
)


def redact(value: str) -> str:
    result = value
    for pattern in SECRETS:
        if pattern.groups:
            result = pattern.sub(lambda match: match.group(1) + "[redacted]", result)
        else:
            result = pattern.sub("[redacted]", result)
    return result


def excerpt(value: str, limit: int = 1600) -> str:
    text = redact(value).strip()
    if len(text) <= limit:
        return text
    return text[:limit] + "\n[truncated]"


def handoff(record: Mapping[str, Any]) -> str:
    session = record["session"]
    events = record["events"]
    users = [event for event in events if event.get("role") == "user" and event.get("kind") == "message"][-3:]
    assistants = [event for event in events if event.get("role") == "assistant" and event.get("kind") == "message"][-3:]
    tools = [event for event in events if event.get("kind") == "tool_call"][-8:]
    results = [event for event in events if event.get("kind") == "tool_result"][-8:]
    lines = [f"# Session handoff: {record['harness']} {session['id']}", "",
             "Generated from a local transcript. Source claims are not verification; reconcile the workspace before acting.",
             "", "## Goal and authority", ""]
    if users:
        for item in users:
            lines.append("- " + excerpt(item.get("text", "")).replace("\n", "\n  "))
    else:
        lines.append("- No user message was recorded.")
    lines += ["", "## Workspace", "",
              f"- Harness: `{record['harness']}`",
              f"- Session: `{session['id']}`",
              f"- Transcript: `{session['transcript']}`",
              f"- Workspace: `{session['workspace']}`" if session.get("workspace") else "- Workspace: unknown",
              f"- Lineage: {record['lineage'].get('relation', 'unknown')}" +
              (f" of `{record['lineage']['parent_id']}`" if record["lineage"].get("parent_id") else ""),
              f"- Extent: {json.dumps(session['extent'], sort_keys=True)}",
              "- Unknowns: " + ("; ".join(record["unknowns"]) if record.get("unknowns") else "none"),
              "", "## Decisions and evidence", ""]
    if assistants:
        lines.append("Source assistant messages, in order:")
        lines.append("")
        for item in assistants:
            lines.append("- " + excerpt(item.get("text", "")).replace("\n", "\n  "))
    else:
        lines.append("- No assistant message was recorded.")
    if tools:
        lines += ["", "Source tool calls, in order:", ""]
        for item in tools:
            where = " (inside a script)" if item.get("origin") == "script" else ""
            lines.append(f"- `{item.get('tool', 'unknown')}`{where}: " + excerpt(item.get("text", "")).replace("\n", "\n  "))
    if results:
        lines += ["", "Source tool results, in order:", ""]
        for item in results:
            status = item.get("status", "reported") + (" (inside a script)" if item.get("origin") == "script" else "")
            lines.append(f"- {status}: " + excerpt(item.get("text", "")).replace("\n", "\n  "))
    lines += ["", "## Verified progress", "",
              "No current-workspace check was run by this export. Verify the claims above with `git status`, the referenced files, and the relevant tests before continuing.",
              "", "## Next action", ""]
    if assistants:
        lines.append(excerpt(assistants[-1].get("text", "")).replace("\n", "\n  "))
    else:
        lines.append("No next action was recorded; recover it from the latest user message.")
    return "\n".join(lines).rstrip() + "\n"


def write_private(path: Path, text: str) -> None:
    path = path.expanduser()
    if path.exists():
        raise SessionError("conflict", f"refusing to overwrite {path}")
    try:
        if not path.parent.exists():
            path.parent.mkdir(parents=True, mode=0o700)
            os.chmod(path.parent, 0o700)
        descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            stream.write(text)
            stream.flush()
            os.fsync(stream.fileno())
    except OSError as error:
        raise SessionError("io", f"cannot write {path}: {error}") from error


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="session-inspect", description="Inspect or export one local coding-agent session.",
                                     epilog=EXAMPLES + "\n\n" + FOOTER, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--version", action="version", version="session-inspect 1 (source tree)\n\n" + FOOTER)
    sub = parser.add_subparsers(dest="command", required=True)
    inspect_command = sub.add_parser("inspect", help="read one session as a normalized record",
                                     description="Verify the exact session ID and print ordered events, workspace, lineage and read extent.",
                                     epilog="session-inspect inspect claude 1b2d3a7c-d195-4365-991a-90369661fb28 --json")
    inspect_command.add_argument("agent", choices=HARNESSES)
    inspect_command.add_argument("session_id")
    inspect_command.add_argument("--home", help="home directory holding the harness state (default: $HOME)")
    inspect_command.add_argument("--json", action="store_true", help="print the full normalized record")
    handoff_command = sub.add_parser("handoff", help="render a private Markdown draft from one session",
                                     description="Render the session record as a short handoff without resuming the source agent.",
                                     epilog="session-inspect handoff pi 01a2148f-e088-72f4-9741-9a034070601c --output ~/handoff.md")
    handoff_command.add_argument("agent", choices=HARNESSES)
    handoff_command.add_argument("session_id")
    handoff_command.add_argument("--home", help="home directory holding the harness state (default: $HOME)")
    handoff_command.add_argument("--output", help="write the draft to a new private file instead of stdout")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    arguments = sys.argv[1:] if argv is None else argv
    if not arguments:
        parser.print_help()
        return 0
    options = parser.parse_args(arguments)
    try:
        record = inspect(options.agent, options.session_id, home_from(options.home))
        if options.command == "inspect":
            if options.json:
                print(json.dumps(record, indent=2))
            else:
                session = record["session"]
                print(f"harness: {record['harness']}")
                print(f"session: {session['id']}")
                print(f"workspace: {session.get('workspace') or 'unknown'}")
                print(f"transcript: {session['transcript']}")
                print(f"events: {len(record['events'])}")
                print(f"lineage: {record['lineage'].get('relation', 'unknown')}")
                print("unknowns: " + ("; ".join(record["unknowns"]) if record["unknowns"] else "none"))
            return 0
        draft = handoff(record)
        if options.output:
            path = Path(options.output).expanduser()
            write_private(path, draft)
            print(str(path))
        else:
            sys.stdout.write(draft)
        return 0
    except SessionError as error:
        print(f"session-inspect: {error}", file=sys.stderr)
        return 2 if error.kind == "invalid" else 1
    except (OSError, RuntimeError, sqlite3.Error) as error:
        print(f"session-inspect: cannot read session state: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
