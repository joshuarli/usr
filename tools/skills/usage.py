#!/usr/bin/env python3
"""Measure skill use, tool use, and approval stalls from local harness sessions.

usage.py loads [--days N] [--include-children] [--json]  per-skill sessions that loaded or invoked each skill
usage.py stalls [--days N] [--json]         approval nudges and stops after run-until-done authority
usage.py tools NAME... [--days N] [--json]  CLI invocations and flags per named tool

Load and stall reports count parent sessions; loads --include-children adds subagent
and lane sessions. The window uses event timestamps when present. Tool counts include
child activity and read only command strings from tool calls, including cmd/command
literals and $`...` templates inside REPL and Codex exec scripts.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sqlite3
import sys
import time
from collections import Counter
from collections.abc import Iterator
from contextlib import closing
from itertools import chain
from dataclasses import asdict, dataclass, field
from datetime import datetime, timezone
from typing import Any
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SKILL_ROOTS = (REPO / "dotfiles/base/.agents/skills", REPO / ".agents/skills")
SKILL_READ = re.compile(r"skills/([a-z0-9-]+)/SKILL\.md")
SLASH = re.compile(r"<command-name>/([a-z0-9:-]+)</command-name>")
MENTION = re.compile(r"(?:^|\s)@([a-z0-9-]+)(?![\w./-])")
DOLLAR = re.compile(r"(?:^|\s)\$([a-z0-9-]+)\b")
AUTHORITY = re.compile(r"(?i)\b(?:don'?t|do not|never) stop\b|\bkeep going until\b|\buntil (?:the )?(?:campaign|it|everything) is (?:done|complete)|\bi'?m going to sleep\b|\byou have (?:full )?(?:autonomy|decision power)\b|\bbe unattended\b")
CONTEXT_RESET = re.compile(r"\s*This session is being continued from a previous conversation")
NUDGE = re.compile(r"(?i)^\s*(?:continue|keep going|go(?: on| ahead)?|proceed|yes|yep|do it|carry on|all approved,? proceed|please (?:continue|don'?t stop)(?: lol)?|don'?t stop)\b[\s.!]*$")
REPL_SKILL = re.compile(r"""\bSkill\(\s*\{\s*["']?skill["']?\s*:\s*["'`]([^"'`]+)["'`]""")
SCRIPT_COMMAND = re.compile(r'\b(?:cmd|command)\s*:\s*("(?:[^"\\]|\\.)*"|`(?:[^`\\]|\\.)*`)|\$\s*\(?\s*(`(?:[^`\\]|\\.)*`)')
ESCAPES = {"n": "\n", "t": "\t", "r": "\r"}
CODEX_TOOL_CALLS = frozenset({"function_call", "custom_tool_call", "local_shell_call"})


@dataclass
class Session:
    harness: str
    path: Path
    loads: set[str] = field(default_factory=set)
    invoked: set[str] = field(default_factory=set)
    turns: list[tuple[str, str]] = field(default_factory=list)
    commands: list[str] = field(default_factory=list)
    prior_authority: bool = False
    active: bool = False


@dataclass
class CodexTurn:
    id: str
    user_index: int | None = None
    worked: bool = False


def skill_modes() -> dict[str, str]:
    modes = {}
    for root in SKILL_ROOTS:
        for skill in sorted(root.glob("*/SKILL.md")):
            front = skill.read_text().split("\n---", 1)[0]
            modes[skill.parent.name] = "explicit" if "\ndisable-model-invocation: true" in front else "auto"
    return modes


def recent(paths: Iterator[Path], cutoff: float) -> Iterator[Path]:
    for path in paths:
        try:
            if path.stat().st_mtime >= cutoff: yield path
        except OSError:
            continue


def records(path: Path) -> Iterator[dict[str, Any]]:
    with path.open(errors="replace") as handle:
        for line in handle:
            try: record = json.loads(line)
            except json.JSONDecodeError: continue
            if isinstance(record, dict): yield record


def in_window(timestamp: object, cutoff: float) -> bool:
    if not isinstance(timestamp, str):
        return True
    try:
        instant = datetime.fromisoformat(timestamp.removesuffix("Z") + "+00:00" if timestamp.endswith("Z") else timestamp)
    except ValueError:
        return True
    if instant.tzinfo is None:
        instant = instant.replace(tzinfo=timezone.utc)
    return instant.timestamp() >= cutoff


def text_of(content: object) -> str:
    if isinstance(content, str): return content
    if isinstance(content, list): return "\n".join(str(c.get("text", "")) for c in content if isinstance(c, dict) and c.get("type") in ("text", "input_text", "output_text"))
    return ""


def js_string(literal: str) -> str:
    if literal[0] == '"':
        try: decoded = json.loads(literal)
        except json.JSONDecodeError: decoded = None
        if isinstance(decoded, str): return decoded
    return re.sub(r"\\(.)", lambda m: ESCAPES.get(m[1], m[1]), literal[1:-1])


def script_commands(script: str) -> list[str]:
    return [js_string(match[1] or match[2]) for match in SCRIPT_COMMAND.finditer(script)]


def claude_tool_use(session: Session, block: dict[str, Any]) -> None:
    tool_input = block.get("input")
    if not isinstance(tool_input, dict): tool_input = {}
    if block.get("name") == "Skill":
        session.loads.add(str(tool_input.get("skill", "")))
    command = tool_input.get("command")
    if isinstance(command, str): session.commands.append(command)
    code = tool_input.get("code")
    if block.get("name") == "REPL" and isinstance(code, str):
        session.loads.update(REPL_SKILL.findall(code))
        session.commands.extend(script_commands(code))


def claude_sessions(home: Path, cutoff: float, include_children: bool = False) -> Iterator[Session]:
    projects = home / ".claude/projects"
    paths = chain(projects.glob("*/*.jsonl"), projects.glob("*/*/subagents/*.jsonl")) if include_children else projects.glob("*/*.jsonl")
    for path in recent(paths, cutoff):
        session = Session("claude", path)
        for record in records(path):
            message = record.get("message") or {}
            content = message.get("content")
            kind = record.get("type")
            if kind not in ("assistant", "user"):
                continue
            recent_event = in_window(record.get("timestamp"), cutoff)
            if kind == "assistant" and isinstance(content, list) and recent_event:
                session.active = True
                for c in content:
                    if not isinstance(c, dict) or c.get("type") != "tool_use": continue
                    claude_tool_use(session, c)
                if text := text_of(content).strip(): session.turns.append(("assistant", text))
            elif kind == "user" and record.get("toolUseResult") is None:
                text = text_of(content)
                if recent_event:
                    session.invoked |= set(SLASH.findall(text))
                    session.active |= bool(SLASH.search(text))
                if text and not record.get("isMeta") and (not text.startswith("<") or "<command-name>/yea" in text):
                    record_turn(session, "user", text, recent_event)
        if session.active:
            yield session


def command_strings(payload: dict[str, Any]) -> list[str]:
    """Pull shell commands out of the command-shaped Codex tool-call payloads."""
    found: list[str] = []
    arguments = payload.get("arguments")
    if isinstance(arguments, str):
        try: arguments = json.loads(arguments)
        except json.JSONDecodeError: arguments = None
    if isinstance(arguments, dict):
        for key in ("cmd", "command"):
            value = arguments.get(key)
            if isinstance(value, str): found.append(value)
            elif isinstance(value, list): found.extend(x for x in value if isinstance(x, str))
    raw = payload.get("input")
    if isinstance(raw, str):
        found.extend(script_commands(raw))
    return found


def codex_sessions(home: Path, cutoff: float, include_children: bool = False) -> Iterator[Session]:
    for path in recent((home / ".codex/sessions").glob("**/*.jsonl"), cutoff):
        session = Session("codex", path)
        pending: CodexTurn | None = None
        for record in records(path):
            payload = record.get("payload") or {}
            record_type = record.get("type")
            if record_type == "session_meta":
                if not include_children and (payload.get("parent_thread_id") or payload.get("agent_path")
                                             or "/.work/" in str(payload.get("cwd", ""))):
                    break
                continue
            kind = payload.get("type")
            if kind not in CODEX_TOOL_CALLS and kind != "message" and record_type != "event_msg":
                continue
            recent_event = in_window(record.get("timestamp"), cutoff)
            if record_type == "event_msg" and recent_event:
                pending = codex_turn_event(session, pending, payload)
            elif kind in CODEX_TOOL_CALLS and recent_event:
                session.active = True
                session.loads |= set(SKILL_READ.findall(json.dumps(payload)))
                session.commands.extend(command_strings(payload))
                if pending is not None:
                    pending.worked = True
            elif kind == "message":
                text = text_of(payload.get("content"))
                if payload.get("role") == "user" and text and not text.lstrip().startswith("<") and "AGENTS.md" not in text[:300]:
                    if recent_event:
                        session.invoked |= set(DOLLAR.findall(text))
                        if pending is not None:
                            pending.user_index = len(session.turns)
                    record_turn(session, "user", text, recent_event)
                elif payload.get("role") == "assistant" and text.strip():
                    record_turn(session, "assistant", text, recent_event)
                    if pending is not None:
                        pending.worked = True
        else:
            if session.active:
                yield session


def codex_turn_event(session: Session, pending: CodexTurn | None, payload: dict[str, Any]) -> CodexTurn | None:
    kind = payload.get("type")
    turn_id = payload.get("turn_id")
    if kind in ("task_started", "turn_started"):
        return CodexTurn(turn_id) if isinstance(turn_id, str) else None
    if pending is None or turn_id != pending.id:
        return pending
    if kind == "turn_aborted":
        return None
    if kind not in ("task_complete", "turn_complete"):
        return pending
    index = pending.user_index
    if index is not None and not pending.worked and not payload.get("last_agent_message"):
        _, text = session.turns[index]
        if NUDGE.fullmatch(text):
            session.turns[index] = ("empty_continuation", text)
    return None


def child_cwd(cwd: str) -> bool:
    return "/.work/wt/" in cwd or "/.work/tmp/qualify-" in cwd


def tool_call(session: Session, name: str, arguments: object) -> None:
    if not isinstance(arguments, dict): return
    if name.lower() in ("read", "read_file", "view_file", "bash", "shell", "exec", "execute", "run_command"):
        for key in ("path", "file_path", "Path", "AbsolutePath", "command", "cmd", "CommandLine"):
            value = arguments.get(key)
            if isinstance(value, str): session.loads |= set(SKILL_READ.findall(value))
    if name.lower() == "skill":
        skill = arguments.get("id") or arguments.get("skill") or arguments.get("name")
        if isinstance(skill, str): session.loads.add(skill)
    for key in ("command", "cmd", "CommandLine") if name.lower() in ("bash", "shell", "exec", "execute", "run_command") else ():
        command = arguments.get(key)
        if isinstance(command, str): session.commands.append(command)


def record_turn(session: Session, role: str, text: str, recent_event: bool) -> None:
    if recent_event:
        session.active = True
        session.turns.append((role, text))
    elif role == "user" and AUTHORITY.search(text):
        session.prior_authority = True


def turn(session: Session, role: str, text: str, recent_event: bool) -> None:
    if role not in ("user", "assistant") or not text.strip(): return
    if role == "user" and recent_event:
        session.invoked |= set(DOLLAR.findall(text))
        session.invoked |= set(re.findall(r"(?:^|\s)/([a-z0-9:-]+)\b", text))
        session.invoked |= set(MENTION.findall(text))
    record_turn(session, role, text, recent_event)


def readonly_db(path: Path) -> sqlite3.Connection:
    return sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)


def opencode_sessions(home: Path, cutoff: float, include_children: bool = False) -> Iterator[Session]:
    path = home / ".local/share/opencode/opencode.db"
    if not path.is_file(): return
    with closing(readonly_db(path)) as db:
        for sid, cwd, parent in db.execute("select id,directory,parent_id from session_v2 where time_updated >= ?", (int(cutoff * 1000),)):
            if not include_children and (parent or child_cwd(cwd)): continue
            session = Session("opencode", path.parent / sid)
            for mid, role, created, raw in db.execute(
                "select id,type,time_created,data from session_message where session_id=? order by seq", (sid,)
            ):
                recent_event = created is None or created >= cutoff * 1000
                data = json.loads(raw)
                if role == "user": turn(session, role, data.get("text", ""), recent_event)
                if role != "assistant" or not recent_event: continue
                session.active = True
                parts = [json.loads(row[0]) for row in db.execute("select data from session_part where message_id=? order by ordinal", (mid,))]
                parts.extend(data.get("content", []))
                for part in parts:
                    if part.get("type") == "text": turn(session, "assistant", part.get("text", ""), recent_event)
                    if part.get("type") == "tool": tool_call(session, part.get("name", ""), part.get("state", {}).get("input"))
            if session.active:
                yield session


def devin_sessions(home: Path, cutoff: float, include_children: bool = False) -> Iterator[Session]:
    path = home / ".local/share/devin/cli/sessions.db"
    if not path.is_file(): return
    with closing(readonly_db(path)) as db:
        for sid, cwd, head in db.execute("select id,working_directory,main_chain_id from sessions where last_activity_at >= ?", (int(cutoff),)):
            if not include_children and child_cwd(cwd): continue
            session = Session("devin", path.parent / sid)
            query = (
                "select created_at,chat_message from message_nodes where session_id=? order by node_id"
                if include_children else """
                with recursive chain(node_id,parent_node_id,created_at,chat_message) as (
                    select node_id,parent_node_id,created_at,chat_message from message_nodes
                    where session_id=? and node_id=?
                    union all
                    select n.node_id,n.parent_node_id,n.created_at,n.chat_message from message_nodes n
                    join chain c on n.node_id=c.parent_node_id where n.session_id=?
                ) select created_at,chat_message from chain order by node_id
                """
            )
            params = (sid,) if include_children else (sid, head, sid)
            for created, raw in db.execute(query, params):
                recent_event = created is None or created >= cutoff
                message = json.loads(raw)
                role = message.get("role")
                if role in ("user", "assistant"): turn(session, role, text_of(message.get("content")), recent_event)
                if role == "assistant" and recent_event:
                    session.active = True
                    for call in message.get("tool_calls") or []: tool_call(session, call.get("name", ""), call.get("arguments"))
            if session.active:
                yield session


def pi_sessions(home: Path, cutoff: float, include_children: bool = False) -> Iterator[Session]:
    for path in recent((home / ".pi/agent/sessions").glob("*/*.jsonl"), cutoff):
        session = Session("pi", path); child = False
        for record in records(path):
            if record.get("type") == "session": child = child_cwd(record.get("cwd", "")) or bool(record.get("parentSession"))
            message = record.get("message") or {}
            role = message.get("role")
            if role not in ("user", "assistant"):
                continue
            recent_event = in_window(record.get("timestamp"), cutoff)
            content = message.get("content")
            turn(session, role, text_of(content), recent_event)
            if role == "assistant" and isinstance(content, list) and recent_event:
                session.active = True
                for part in content:
                    if part.get("type") == "toolCall": tool_call(session, part.get("name", ""), part.get("arguments"))
        if session.active and (not child or include_children):
            yield session


def registry_child(path: Path) -> str | None:
    try: record = json.loads(path.read_text())
    except (OSError, ValueError): return None
    child = record.get("conversationId") if isinstance(record, dict) else None
    return child if isinstance(child, str) else None


def antigravity_sessions(home: Path, cutoff: float, include_children: bool = False) -> Iterator[Session]:
    brain = home / ".gemini/antigravity-cli/brain"
    children = {registry_child(path) for path in brain.glob("*/.system_generated/subagents/*.json")}
    for path in recent(brain.glob("*/.system_generated/logs/transcript_full.jsonl"), cutoff):
        session = Session("antigravity", path)
        steps = list(records(path))
        child = path.parents[2].name in children or bool(steps) and steps[0].get("type") != "USER_INPUT"
        if child and not include_children: continue
        for step in steps:
            recent_event = in_window(step.get("created_at"), cutoff)
            if step.get("type") == "USER_INPUT": turn(session, "user", step.get("content") or "", recent_event)
            elif step.get("source") == "MODEL" and step.get("type") == "PLANNER_RESPONSE" and recent_event:
                session.active = True
                turn(session, "assistant", step.get("content") or "", recent_event)
                for call in step.get("tool_calls") or []: tool_call(session, call.get("name", "").strip(), call.get("args"))
        if session.active:
            yield session


def sessions(home: Path, days: float, include_children: bool = False) -> list[Session]:
    cutoff = time.time() - days * 86400
    return [*claude_sessions(home, cutoff, include_children), *codex_sessions(home, cutoff, include_children), *opencode_sessions(home, cutoff, include_children), *devin_sessions(home, cutoff, include_children), *pi_sessions(home, cutoff, include_children), *antigravity_sessions(home, cutoff, include_children)]


def loads_report(all_sessions: list[Session], modes: dict[str, str]) -> dict[str, Any]:
    harnesses = sorted({"claude", "codex"} | {s.harness for s in all_sessions})
    counts = {h: Counter() for h in harnesses}
    totals = Counter(s.harness for s in all_sessions)
    for s in all_sessions:
        for skill in (s.loads | s.invoked) & modes.keys(): counts[s.harness][skill] += 1
    rows: list[dict[str, Any]] = [{"skill": k, "mode": m, **{h: counts[h][k] for h in harnesses}} for k, m in modes.items()]
    rows.sort(key=lambda r: (r["mode"], -sum(r[h] for h in harnesses), r["skill"]))
    return {"sessions": dict(totals), "skills": rows}


def invocations(command: str, name: str) -> list[str]:
    """Segments that invoke NAME directly or run the repository's sync script."""
    segments: list[str] = []
    for part in re.split(r"[;&|\n]|\$\(", command):
        tokens = part.strip().split()
        while tokens and re.match(r"^[A-Za-z_]\w*=", tokens[0]): tokens.pop(0)
        if name == "sync" and tokens[:2] in (["sh", "sync"], ["sh", "./sync"]):
            tokens = tokens[1:]
        if tokens and tokens[0] in (name, "./" + name):
            segments.append(" ".join(tokens))
    return segments


def flags_of(segments: list[str]) -> Counter[str]:
    flags: Counter[str] = Counter()
    for segment in segments:
        for token in segment.split()[1:]:
            if token.startswith("-") and token not in ("-", "--"): flags[token.split("=", 1)[0]] += 1
    return flags


def tools_report(all_sessions: list[Session], names: list[str]) -> dict[str, Any]:
    totals = Counter(s.harness for s in all_sessions)
    rows: list[dict[str, Any]] = []
    for name in names:
        per = Counter(); seen: set[Path] = set(); flags: Counter[str] = Counter()
        for session in all_sessions:
            segments = [seg for command in session.commands for seg in invocations(command, name)]
            if segments:
                per[session.harness] += len(segments)
                seen.add(session.path)
                flags.update(flags_of(segments))
        rows.append({"tool": name, **{h: per[h] for h in sorted({"claude", "codex"} | set(totals))},
                     "calls": sum(per.values()), "sessions": len(seen), "flags": dict(flags.most_common())})
    rows.sort(key=lambda row: -row["calls"])
    return {"sessions": dict(totals), "tools": rows}


@dataclass(frozen=True)
class Stall:
    path: str
    harness: str
    stop: str
    reply: str


def stalls(session: Session) -> tuple[bool, list[Stall], int]:
    """Return whether authority was granted, the stops after it, and approval nudges."""
    granted = session.prior_authority; found: list[Stall] = []; nudges = 0; last = ""
    for role, text in session.turns:
        if role == "assistant": last = text; continue
        if role == "empty_continuation":
            last = ""
            continue
        if CONTEXT_RESET.match(text):
            granted = granted or bool(AUTHORITY.search(text))
            last = ""
            continue
        is_nudge = "<command-name>/yea" in text or bool(NUDGE.match(text))
        nudges += is_nudge
        if granted and last and (is_nudge or AUTHORITY.search(text)):
            found.append(Stall(str(session.path), session.harness, " ".join(last.split())[-400:], " ".join(text.split())[:80]))
        granted = granted or bool(AUTHORITY.search(text))
        last = ""
    return granted, found, nudges


def stalls_report(all_sessions: list[Session]) -> dict[str, Any]:
    granted = nudged = 0; stops: list[Stall] = []; per = Counter()
    empty_continuations: Counter[str] = Counter()
    for s in all_sessions:
        g, found, n = stalls(s)
        granted += g; stops += found; nudged += n > 0; per[s.harness] += 1
        empty = sum(role == "empty_continuation" for role, _ in s.turns)
        if empty:
            empty_continuations[s.harness] += empty
    restopped = {s.path for s in stops}
    return {"sessions": dict(per), "sessions_with_nudge": nudged, "authority_granted": granted,
            "restopped_after_authority": len(restopped), "stops": [asdict(s) for s in stops],
            "empty_continuations": dict(empty_continuations)}


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="usage.py", description=__doc__.split("\n\n")[0])
    parser.add_argument("command", choices=("loads", "stalls", "tools"))
    parser.add_argument("names", nargs="*")
    parser.add_argument("--days", type=float, default=14)
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--include-children", action="store_true", help="loads: also count subagent and lane sessions")
    args = parser.parse_args(argv)
    if args.command == "tools" and not args.names: parser.error("tools needs at least one tool name")
    if args.include_children and args.command != "loads": parser.error("--include-children applies to loads only; tools always includes child sessions")
    found = sessions(Path(os.environ.get("HOME", "~")).expanduser(), args.days, args.command == "tools" or args.include_children)
    if args.command == "loads": report = loads_report(found, skill_modes())
    elif args.command == "stalls": report = stalls_report(found)
    else: report = tools_report(found, args.names)
    if args.json: print(json.dumps(report, indent=2)); return 0
    print("sessions:", " ".join(f"{h}={n}" for h, n in sorted(report["sessions"].items())))
    if args.command == "loads":
        harnesses = sorted({"claude", "codex"} | set(report["sessions"]))
        print(f"{'mode':8} " + " ".join(f"{h:>12}" for h in harnesses) + "  skill")
        for r in report["skills"]: print(f"{r['mode']:8} " + " ".join(f"{r[h]:12}" for h in harnesses) + f"  {r['skill']}")
    elif args.command == "stalls":
        print(f"with an approval nudge: {report['sessions_with_nudge']}; granted run-until-done: {report['authority_granted']}; stopped again after it: {report['restopped_after_authority']}")
        print(f"completed Codex turns with only a continuation request: {report['empty_continuations'].get('codex', 0)}")
    else:
        harnesses = sorted({"claude", "codex"} | set(report["sessions"]))
        print(f"{'tool':14} " + " ".join(f"{h:>12}" for h in harnesses) + f" {'calls':>6} {'sessions':>8}  flags")
        for r in report["tools"]:
            flags = " ".join(f"{k}={v}" for k, v in r["flags"].items())
            print(f"{r['tool']:14} " + " ".join(f"{r[h]:12}" for h in harnesses) + f" {r['calls']:6} {r['sessions']:8}  {flags}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
