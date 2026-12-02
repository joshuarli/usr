#!/usr/bin/env python3
"""Campaign record and CI evidence helper for optimize-ci campaigns.

Owns one JSON record file and nothing else. Reads GitHub through read-only
API calls or provider data dumps, writes only the record file and the
receipts, evidence, or comparison files it is asked to produce.
"""

from __future__ import annotations

import argparse
import contextlib
import fnmatch
import hashlib
import json
import math
import os
import random
import re
import signal
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from pathlib import Path
from types import FrameType
from typing import NoReturn, NotRequired, TypeAlias, TypedDict, cast

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ghapi


VERSION = "ci-campaign 1.0.0 (jstack git 60416a4613668d256b22e9a0b411f43836dd61b2)"
FOOTER = """Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""


JsonValue: TypeAlias = dict[str, "JsonValue"] | list["JsonValue"] | str | int | float | bool | None
JsonObject: TypeAlias = dict[str, JsonValue]


class RevisionRef(TypedDict):
    revision: str


class BudgetState(TypedDict):
    runs: int
    spent_runs: int


class HistoryEntry(TypedDict):
    base: str
    head: str


class BranchPullRequest(TypedDict, total=False):
    repo: NotRequired[str]
    number: NotRequired[int]
    parent: NotRequired[str]
    merge_revision: NotRequired[str]
    stack_trunk: NotRequired[str]
    stack_registered: NotRequired[bool | None]
    native_chain: NotRequired[bool]


class BranchRecord(TypedDict):
    base: str
    head: str
    frozen: bool
    history: list[HistoryEntry]
    pull_request: NotRequired[BranchPullRequest]


class AcceptedState(TypedDict):
    revision: str
    branch: NotRequired[str | None]
    pr: NotRequired[int | None]


class RunRecord(TypedDict):
    run_id: str
    side: str
    phase: str
    state: str
    observation: str
    evidence: JsonObject
    recorded_at: str
    branch: NotRequired[str | None]
    conclusion: NotRequired[str | None]
    refreshed_at: NotRequired[str]


class ConfirmationRecord(TypedDict):
    policy_digest: str
    metric: str
    kind: str
    registered_at: str
    samples_per_side: int


class LineageRecord(TypedDict):
    status: str
    base: str
    candidate: str
    repo: str | None
    detail: str | None


class DecisionRecord(TypedDict):
    plan: str
    result: str
    decided_at: str
    metric: NotRequired[str]
    kind: NotRequired[str]
    detail: NotRequired[JsonObject]
    problems: NotRequired[list[str]]
    unrecorded_descriptors: NotRequired[list[str]]
    evidence_digest: NotRequired[str]
    policy_digest: NotRequired[str]
    accepted_after: NotRequired[str]


class AttemptRecord(TypedDict):
    attempt: int
    hypothesis: str
    base_revision: str
    candidate_revision: str
    status: str
    lineage: LineageRecord
    runs: list[RunRecord]
    created_at: str
    candidate_patch: NotRequired[str | None]
    treatments: NotRequired[list[str]]
    reason: NotRequired[str | None]
    decision: NotRequired[DecisionRecord]
    confirmation: NotRequired[ConfirmationRecord]


class ExperimentRecord(TypedDict):
    id: str
    hypothesis: str
    mechanism: str
    scenario: str
    budget: BudgetState
    owned_paths: list[str]
    shared_resources: list[str]
    depends_on: list[str]
    competes_with: list[str]
    baseline: RevisionRef
    accepted: AcceptedState
    attempts: list[AttemptRecord]
    branches: dict[str, BranchRecord]
    disposition: str
    contract_digest: NotRequired[str | None]
    owner: NotRequired[str | None]
    stack: NotRequired[JsonObject]
    gate_policy: NotRequired[list[GatePolicyEntry]]


class GatePolicyEntry(TypedDict):
    context: str
    app: str | None


class SourceContribution(TypedDict):
    experiment: str
    accepted_revision: str
    contained: bool | None


class CombinationRecord(TypedDict):
    into: str
    composition_of: list[SourceContribution]
    base: str
    candidate_revision: str
    status: str
    needs_remeasure: bool
    created_at: str
    branch: NotRequired[str | None]
    reason: NotRequired[str | None]
    resolved_at: NotRequired[str]
    confirmed_by: NotRequired[ConfirmedBy]


class ConfirmedBy(TypedDict):
    experiment: str
    attempt: int


class CampaignRecord(TypedDict):
    schema: int
    campaign: str
    objective: str
    created_at: str
    updated_at: str
    experiments: dict[str, ExperimentRecord]
    combinations: list[CombinationRecord]


SCHEMA = 2
EVIDENCE_SCHEMA = 3
BOOTSTRAP = 1000
SHA_RE = re.compile(r"^[0-9a-f]{40}$")
RUN_URL_RE = re.compile(r"/repos/([^/]+/[^/]+)/actions/runs/([0-9]+)$")
TERMINAL_OK = ("success", "skipped", "neutral")
TERMINAL_BAD = ("failure", "cancelled", "timed_out", "canceled")
TERMINAL = TERMINAL_OK + TERMINAL_BAD
DESCRIPTORS = ("selection", "coverage", "balancer", "shards", "cache")
FINAL = ("accepted", "not-selected")
INELIGIBLE = ("rejected-stale", "invalid")
CLOSED = FINAL + INELIGIBLE
RECORDABLE = ("proposed", "measured", "confirming")
SCREENABLE = ("proposed", "measured")
RUN_STATES = ("pending", "complete", "failed", "ineligible")
PHASES = ("screening", "confirmation")
LINEAGE_STATES = ("verified", "unverified", "rejected")


class CampaignError(Exception):
    pass


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def utc_now_us() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="microseconds")


def parse_time(value: str) -> datetime:
    text = value.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        moment = datetime.fromisoformat(text)
    except ValueError as error:
        raise CampaignError("invalid timestamp " + repr(value)) from error
    if moment.tzinfo is None:
        moment = moment.replace(tzinfo=timezone.utc)
    return moment.astimezone(timezone.utc)


def check_json_value(value: object, what: str) -> JsonValue:
    if value is None or isinstance(value, (str, bool, int, float)):
        return value
    if isinstance(value, list):
        return [check_json_value(item, what) for item in value]
    if isinstance(value, dict):
        checked: JsonObject = {}
        for key, item in value.items():
            if not isinstance(key, str):
                raise CampaignError(what + " has a non-string key")
            checked[key] = check_json_value(item, what)
        return checked
    raise CampaignError(what + " is not JSON")


def load_json(path: Path) -> JsonValue:
    try:
        raw: object = json.loads(path.read_text(encoding="utf-8"))
        return check_json_value(raw, "file " + str(path))
    except FileNotFoundError as error:
        raise CampaignError("missing file: " + str(path)) from error
    except (json.JSONDecodeError, UnicodeDecodeError, RecursionError) as error:
        raise CampaignError("invalid JSON in " + str(path) + ": " + str(error)) from error


def write_json(path: Path, value: object) -> None:
    if path.is_symlink():
        raise CampaignError("refusing to replace symlink: " + str(path))
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent,
                                         prefix=path.name + ".tmp-", delete=False) as stream:
            tmp = Path(stream.name)
            stream.write(json.dumps(value, indent=2, sort_keys=True) + "\n")
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(tmp, path)
        dir_fd = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    except BaseException:
        if tmp is not None:
            with contextlib.suppress(OSError):
                tmp.unlink(missing_ok=True)
        raise


def check_record(value: JsonValue, path: Path) -> CampaignRecord:
    top = as_object(value, "record " + str(path))
    schema = top.get("schema")
    if schema == 1:
        raise CampaignError("record " + str(path) + " uses schema 1, which predates receipt-derived "
                            "observation identity; start a new record with init")
    if schema != SCHEMA:
        raise CampaignError("not a ci-campaign record: " + str(path))
    experiments = {}
    for name, item in as_object(top.get("experiments"), "record experiments").items():
        experiments[name] = check_experiment(name, item)
    return {
        "schema": SCHEMA,
        "campaign": as_str(top.get("campaign"), "record.campaign"),
        "objective": as_str(top.get("objective"), "record.objective"),
        "created_at": as_str(top.get("created_at"), "record.created_at"),
        "updated_at": as_str(top.get("updated_at"), "record.updated_at"),
        "experiments": experiments,
        "combinations": [check_combination(item)
                          for item in as_list(top.get("combinations"), "record combinations")],
    }


def load_record(path: Path) -> CampaignRecord:
    return check_record(load_json(path), path)


def save_record(path: Path, value: CampaignRecord) -> None:
    value["updated_at"] = utc_now()
    write_json(path, value)


def valid_sha(value: str) -> bool:
    return bool(SHA_RE.match(value))


def require_sha(value: str, field: str) -> str:
    if not valid_sha(value):
        raise CampaignError(field + " must be a 40-hex SHA, got " + value)
    return value


def get_experiment(record: CampaignRecord, experiment: str) -> ExperimentRecord:
    try:
        return record["experiments"][experiment]
    except KeyError as error:
        raise CampaignError("unknown experiment: " + experiment) from error


def as_object(value: JsonValue, what: str) -> JsonObject:
    if not isinstance(value, dict):
        raise CampaignError(what + " must be an object")
    return value


def as_list(value: JsonValue, what: str) -> list[JsonValue]:
    if not isinstance(value, list):
        raise CampaignError(what + " must be an array")
    return value


def as_str(value: JsonValue, what: str) -> str:
    if not isinstance(value, str):
        raise CampaignError(what + " must be a string")
    return value


def as_int(value: JsonValue, what: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise CampaignError(what + " must be an integer")
    return value


def as_str_list(value: JsonValue, what: str) -> list[str]:
    items = as_list(value, what)
    checked = []
    for position, item in enumerate(items):
        if not isinstance(item, str):
            raise CampaignError(what + " entry " + str(position) + " must be a string")
        checked.append(item)
    return checked


def check_budget(value: JsonValue) -> BudgetState:
    owner = as_object(value, "budget")
    return {"runs": as_int(owner.get("runs"), "budget.runs"),
            "spent_runs": as_int(owner.get("spent_runs"), "budget.spent_runs")}


def as_choice(value: JsonValue, choices: tuple[str, ...], what: str) -> str:
    text = as_str(value, what)
    if text not in choices:
        raise CampaignError(what + " must be one of " + ", ".join(choices) + ", got " + text)
    return text


def check_run(value: JsonValue) -> RunRecord:
    owner = as_object(value, "run")
    run: RunRecord = {
        "run_id": as_str(owner.get("run_id"), "run.run_id"),
        "side": as_choice(owner.get("side"), ("baseline", "candidate"), "run.side"),
        "phase": as_choice(owner.get("phase"), PHASES, "run.phase"),
        "state": as_choice(owner.get("state"), RUN_STATES, "run.state"),
        "observation": as_str(owner.get("observation"), "run.observation"),
        "evidence": as_object(owner.get("evidence"), "run.evidence"),
        "recorded_at": as_str(owner.get("recorded_at"), "run.recorded_at"),
    }
    branch = owner.get("branch")
    if branch is not None:
        run["branch"] = as_str(branch, "run.branch")
    conclusion = owner.get("conclusion")
    if conclusion is not None:
        run["conclusion"] = as_str(conclusion, "run.conclusion")
    refreshed = owner.get("refreshed_at")
    if refreshed is not None:
        run["refreshed_at"] = as_str(refreshed, "run.refreshed_at")
    return run


def check_decision(value: JsonValue) -> DecisionRecord:
    owner = as_object(value, "decision")
    decision: DecisionRecord = {
        "plan": as_str(owner.get("plan"), "decision.plan"),
        "result": as_str(owner.get("result"), "decision.result"),
        "decided_at": as_str(owner.get("decided_at"), "decision.decided_at"),
    }
    for key in ("metric", "kind", "evidence_digest", "policy_digest", "accepted_after"):
        item = owner.get(key)
        if item is None:
            continue
        text = as_str(item, "decision." + key)
        if key == "metric":
            decision["metric"] = text
        elif key == "kind":
            decision["kind"] = text
        elif key == "evidence_digest":
            decision["evidence_digest"] = text
        elif key == "policy_digest":
            decision["policy_digest"] = text
        else:
            decision["accepted_after"] = text
    detail = owner.get("detail")
    if detail is not None:
        decision["detail"] = as_object(detail, "decision.detail")
    problems = owner.get("problems")
    if problems is not None:
        decision["problems"] = as_str_list(problems, "decision.problems")
    unrecorded = owner.get("unrecorded_descriptors")
    if unrecorded is not None:
        decision["unrecorded_descriptors"] = as_str_list(unrecorded, "decision.unrecorded_descriptors")
    return decision


def check_confirmation(value: JsonValue) -> ConfirmationRecord:
    owner = as_object(value, "confirmation")
    return {
        "policy_digest": as_str(owner.get("policy_digest"), "confirmation.policy_digest"),
        "metric": as_str(owner.get("metric"), "confirmation.metric"),
        "kind": as_str(owner.get("kind"), "confirmation.kind"),
        "registered_at": as_str(owner.get("registered_at"), "confirmation.registered_at"),
        "samples_per_side": as_int(owner.get("samples_per_side"), "confirmation.samples_per_side"),
    }


def check_lineage_record(value: JsonValue) -> LineageRecord:
    owner = as_object(value, "lineage")
    return {
        "status": as_choice(owner.get("status"), LINEAGE_STATES, "lineage.status"),
        "base": as_str(owner.get("base"), "lineage.base"),
        "candidate": as_str(owner.get("candidate"), "lineage.candidate"),
        "repo": opt_str_field(owner, "repo"),
        "detail": opt_str_field(owner, "detail"),
    }


def check_attempt(value: JsonValue) -> AttemptRecord:
    owner = as_object(value, "attempt")
    attempt: AttemptRecord = {
        "attempt": as_int(owner.get("attempt"), "attempt.attempt"),
        "hypothesis": as_str(owner.get("hypothesis"), "attempt.hypothesis"),
        "base_revision": as_str(owner.get("base_revision"), "attempt.base_revision"),
        "candidate_revision": as_str(owner.get("candidate_revision"), "attempt.candidate_revision"),
        "status": as_str(owner.get("status"), "attempt.status"),
        "lineage": check_lineage_record(owner.get("lineage")),
        "runs": [check_run(item) for item in as_list(owner.get("runs"), "attempt.runs")],
        "created_at": as_str(owner.get("created_at"), "attempt.created_at"),
    }
    patch = owner.get("candidate_patch")
    if patch is not None:
        attempt["candidate_patch"] = as_str(patch, "attempt.candidate_patch")
    treatments = owner.get("treatments")
    if treatments is not None:
        attempt["treatments"] = as_str_list(treatments, "attempt.treatments")
    reason = owner.get("reason")
    if reason is not None:
        attempt["reason"] = as_str(reason, "attempt.reason")
    decision = owner.get("decision")
    if decision is not None:
        attempt["decision"] = check_decision(decision)
    confirmation = owner.get("confirmation")
    if confirmation is not None:
        attempt["confirmation"] = check_confirmation(confirmation)
    return attempt


def check_branch(value: JsonValue) -> BranchRecord:
    owner = as_object(value, "branch")
    branch: BranchRecord = {
        "base": as_str(owner.get("base"), "branch.base"),
        "head": as_str(owner.get("head"), "branch.head"),
        "frozen": as_bool(owner.get("frozen"), "branch.frozen"),
        "history": [check_history(item) for item in as_list(owner.get("history"), "branch.history")],
    }
    pull = owner.get("pull_request")
    if pull is not None:
        branch["pull_request"] = check_pull_request(pull)
    return branch


def check_history(value: JsonValue) -> HistoryEntry:
    owner = as_object(value, "branch history entry")
    return {"base": as_str(owner.get("base"), "history.base"),
            "head": as_str(owner.get("head"), "history.head")}


def check_pull_request(value: JsonValue) -> BranchPullRequest:
    owner = as_object(value, "branch pull request")
    pull: BranchPullRequest = {}
    repo = owner.get("repo")
    if repo is not None:
        pull["repo"] = as_str(repo, "pull_request.repo")
    parent = owner.get("parent")
    if parent is not None:
        pull["parent"] = as_str(parent, "pull_request.parent")
    merge_revision = owner.get("merge_revision")
    if merge_revision is not None:
        pull["merge_revision"] = as_str(merge_revision, "pull_request.merge_revision")
    stack_trunk = owner.get("stack_trunk")
    if stack_trunk is not None:
        pull["stack_trunk"] = as_str(stack_trunk, "pull_request.stack_trunk")
    number = owner.get("number")
    if number is not None:
        pull["number"] = as_int(number, "pull_request.number")
    registered = owner.get("stack_registered")
    if registered is not None:
        pull["stack_registered"] = as_bool(registered, "pull_request.stack_registered")
    native = owner.get("native_chain")
    if native is not None:
        pull["native_chain"] = as_bool(native, "pull_request.native_chain")
    return pull


def check_experiment(name: str, value: JsonValue) -> ExperimentRecord:
    owner = as_object(value, "experiment " + name)
    experiment: ExperimentRecord = {
        "id": as_str(owner.get("id"), "experiment.id"),
        "hypothesis": as_str(owner.get("hypothesis"), "experiment.hypothesis"),
        "mechanism": as_str(owner.get("mechanism"), "experiment.mechanism"),
        "scenario": as_str(owner.get("scenario"), "experiment.scenario"),
        "budget": check_budget(owner.get("budget")),
        "owned_paths": as_str_list(owner.get("owned_paths"), "experiment.owned_paths"),
        "shared_resources": as_str_list(owner.get("shared_resources"), "experiment.shared_resources"),
        "depends_on": as_str_list(owner.get("depends_on"), "experiment.depends_on"),
        "competes_with": as_str_list(owner.get("competes_with"), "experiment.competes_with"),
        "baseline": {"revision": as_str(as_object(owner.get("baseline"), "experiment.baseline").get("revision"),
                                        "experiment.baseline.revision")},
        "accepted": check_accepted(owner.get("accepted")),
        "attempts": [check_attempt(item) for item in as_list(owner.get("attempts"), "experiment.attempts")],
        "branches": {key: check_branch(item)
                      for key, item in as_object(owner.get("branches"), "experiment.branches").items()},
        "disposition": as_str(owner.get("disposition"), "experiment.disposition"),
    }
    contract = owner.get("contract_digest")
    if contract is not None:
        experiment["contract_digest"] = as_str(contract, "experiment.contract_digest")
    maintainer = owner.get("owner")
    if maintainer is not None:
        experiment["owner"] = as_str(maintainer, "experiment.owner")
    stack = owner.get("stack")
    if stack is not None:
        experiment["stack"] = as_object(stack, "experiment.stack")
    policy = owner.get("gate_policy")
    if policy is not None:
        entries: list[GatePolicyEntry] = []
        for item in as_list(policy, "experiment.gate_policy"):
            gate = as_object(item, "experiment.gate_policy entry")
            app = gate.get("app")
            entries.append({"context": as_str(gate.get("context"), "experiment.gate_policy.context"),
                            "app": None if app is None else as_str(app, "experiment.gate_policy.app")})
        experiment["gate_policy"] = entries
    return experiment


def check_accepted(value: JsonValue) -> AcceptedState:
    owner = as_object(value, "accepted revision")
    accepted: AcceptedState = {"revision": as_str(owner.get("revision"), "accepted.revision")}
    branch = owner.get("branch")
    if branch is not None:
        accepted["branch"] = as_str(branch, "accepted.branch")
    pr = owner.get("pr")
    if pr is not None:
        accepted["pr"] = as_int(pr, "accepted.pr")
    return accepted


def check_combination(value: JsonValue) -> CombinationRecord:
    owner = as_object(value, "combination")
    sources: list[SourceContribution] = []
    for item in as_list(owner.get("composition_of"), "combination.composition_of"):
        source = as_object(item, "combination source")
        contained = source.get("contained")
        entry: SourceContribution = {
            "experiment": as_str(source.get("experiment"), "combination source.experiment"),
            "accepted_revision": as_str(source.get("accepted_revision"),
                                        "combination source.accepted_revision"),
            "contained": as_bool(contained, "combination source.contained") if contained is not None else None,
        }
        sources.append(entry)
    combination: CombinationRecord = {
        "into": as_str(owner.get("into"), "combination.into"),
        "composition_of": sources,
        "base": as_str(owner.get("base"), "combination.base"),
        "candidate_revision": as_str(owner.get("candidate_revision"), "combination.candidate_revision"),
        "status": as_str(owner.get("status"), "combination.status"),
        "needs_remeasure": as_bool(owner.get("needs_remeasure"), "combination.needs_remeasure"),
        "created_at": as_str(owner.get("created_at"), "combination.created_at"),
    }
    branch = owner.get("branch")
    if branch is not None:
        combination["branch"] = as_str(branch, "combination.branch")
    reason = owner.get("reason")
    if reason is not None:
        combination["reason"] = as_str(reason, "combination.reason")
    resolved = owner.get("resolved_at")
    if resolved is not None:
        combination["resolved_at"] = as_str(resolved, "combination.resolved_at")
    confirmed = owner.get("confirmed_by")
    if confirmed is not None:
        confirmed_owner = as_object(confirmed, "combination.confirmed_by")
        combination["confirmed_by"] = {
            "experiment": as_str(confirmed_owner.get("experiment"), "confirmed_by.experiment"),
            "attempt": as_int(confirmed_owner.get("attempt"), "confirmed_by.attempt"),
        }
    return combination


def as_bool(value: JsonValue, what: str) -> bool:
    if not isinstance(value, bool):
        raise CampaignError(what + " must be a boolean")
    return value


def strip_volatile(value: JsonValue) -> JsonValue:
    if isinstance(value, dict):
        return {key: strip_volatile(item) for key, item in value.items() if key != "collected_at"}
    if isinstance(value, list):
        return [strip_volatile(item) for item in value]
    return value


def evidence_digest(evidence: JsonObject) -> str:
    return json_digest(strip_volatile(evidence))


def run_git(repo: str, *args: str) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True, timeout=60, check=False)
    except subprocess.TimeoutExpired as error:
        raise CampaignError("git " + args[0] + " in " + repo + " timed out after 60s") from error


def git_describe(repo: str, revision: str) -> str:
    result = run_git(repo, "rev-parse", "--verify", "--end-of-options", revision + "^{commit}")
    if result.returncode != 0:
        raise CampaignError("git cannot resolve " + revision + " in " + repo)
    return result.stdout.strip()


def git_is_ancestor(repo: str, base: str, candidate: str) -> bool:
    result = run_git(repo, "merge-base", "--is-ancestor", "--end-of-options", base, candidate)
    if result.returncode not in (0, 1):
        raise CampaignError("git merge-base failed in " + repo + ": " + result.stderr.strip())
    return result.returncode == 0


def verify_lineage(repo: str | None, base: str, candidate: str) -> LineageRecord:
    lineage: LineageRecord = {"status": "unverified", "base": base, "candidate": candidate,
                              "repo": repo, "detail": None}
    if repo is None:
        lineage["detail"] = "proposed without --repo; ancestry was not checked"
        return lineage
    try:
        git_describe(repo, base)
        git_describe(repo, candidate)
    except CampaignError as error:
        lineage["detail"] = "lineage could not be checked: " + str(error)
        return lineage
    if not git_is_ancestor(repo, base, candidate):
        lineage["status"] = "rejected"
        lineage["detail"] = "candidate " + candidate + " is not a descendant of base " + base + " in " + repo
        return lineage
    lineage["status"] = "verified"
    return lineage


def lineage_problems(attempt: AttemptRecord) -> list[str]:
    lineage = attempt["lineage"]
    if lineage["status"] != "verified":
        detail = lineage["detail"]
        return ["lineage is " + lineage["status"] + (": " + detail if detail is not None else "")
                + "; propose the candidate with --repo"]
    if lineage["base"] != attempt["base_revision"] or lineage["candidate"] != attempt["candidate_revision"]:
        return ["verified lineage names " + lineage["base"] + ".." + lineage["candidate"]
                + ", not this attempt's revisions"]
    return []


def binding_problems(entry: ExperimentRecord, attempt: AttemptRecord, side: str,
                     evidence: EvidenceRecord, label: str) -> list[str]:
    problems: list[str] = []
    if side not in ("baseline", "candidate"):
        return ["side must be baseline or candidate, got " + str(side)]
    expected = attempt["base_revision"] if side == "baseline" else attempt["candidate_revision"]
    if evidence["head"] != expected:
        problems.append(label + " identifies " + evidence["head"]
                        + " which cannot certify " + side + " revision " + expected)
    if evidence["scenario"] != entry["scenario"]:
        problems.append(label + " scenario " + evidence["scenario"]
                        + " does not match experiment scenario " + entry["scenario"])
    contract = entry.get("contract_digest")
    if contract is None or contract == "":
        problems.append("experiment has no contract digest registered")
    elif evidence["contract_digest"] != contract:
        problems.append(label + " contract " + str(evidence["contract_digest"])
                        + " does not match experiment contract " + contract)
    pinned = entry.get("gate_policy")
    if pinned is not None and gate_policy(evidence) != pinned:
        problems.append(label + " requires gates " + describe_gate_policy(gate_policy(evidence))
                        + " but the experiment contract requires " + describe_gate_policy(pinned)
                        + "; a different finish line needs a new experiment and contract")
    return problems


def gate_policy(evidence: EvidenceRecord) -> list[GatePolicyEntry]:
    entries: list[GatePolicyEntry] = [{"context": gate["context"], "app": gate["required_app"]}
                                      for gate in evidence["gates"].values()]
    return sorted(entries, key=lambda item: (item["context"], item["app"] or ""))


def describe_gate_policy(policy: list[GatePolicyEntry]) -> str:
    return "[" + ", ".join(item["context"] + " (" + (item["app"] or "any app") + ")" for item in policy) + "]"


def freshness_problems(attempt: AttemptRecord, phase: str, evidence: EvidenceRecord, label: str) -> list[str]:
    confirmation = attempt.get("confirmation")
    if phase != "confirmation" or confirmation is None:
        return []
    created = evidence["provider"]["created_at"]
    if parse_time(created) <= parse_time(confirmation["registered_at"]):
        return [label + " executed at " + created + ", before confirmation was registered at "
                + confirmation["registered_at"] + "; confirmation counts only executions dispatched after registration"]
    return []


def run_state(evidence: EvidenceRecord) -> str:
    if evidence["failed"]:
        return "failed"
    if evidence["unobserved"]:
        return "pending"
    return "complete"


def describe_policy(plan: str, options: argparse.Namespace) -> JsonObject:
    return {
        "plan": plan,
        "metric": options.metric,
        "kind": options.kind,
        "direction": options.direction,
        "improvement_rel": options.improvement_rel,
        "improvement_abs": options.improvement_abs,
        "equivalence_rel": options.equivalence_rel,
    }


def confirmation_policy(options: argparse.Namespace, samples_per_side: int) -> JsonObject:
    policy = describe_policy("confirmation", options)
    policy["samples_per_side"] = samples_per_side
    return policy


def policy_digest(policy: JsonObject) -> str:
    return hashlib.sha256(json.dumps(policy, sort_keys=True).encode()).hexdigest()


def median(values: list[float]) -> float:
    ordered = sorted(values)
    middle = len(ordered) // 2
    if len(ordered) % 2:
        return ordered[middle]
    return (ordered[middle - 1] + ordered[middle]) / 2


def difference_interval(
    accepted: list[float], candidate: list[float], seed: int
) -> tuple[float, float]:
    generator = random.Random(seed)
    differences: list[float] = []
    for _ in range(BOOTSTRAP):
        left = [generator.choice(accepted) for _ in accepted]
        right = [generator.choice(candidate) for _ in candidate]
        differences.append(median(right) - median(left))
    differences.sort()
    return differences[int(0.05 * (len(differences) - 1))], differences[int(0.95 * (len(differences) - 1))]


def decide_samples(
    baseline: list[float],
    candidate: list[float],
    direction: str,
    threshold: float,
    equivalent_within: float,
    seed: int,
    kind: str,
) -> tuple[str, JsonObject]:
    base_median = median(baseline)
    cand_median = median(candidate)
    delta = cand_median - base_median
    improvement = -delta if direction == "min" else delta
    if kind == "wall_time":
        low, high = difference_interval(baseline, candidate, seed)
        improvement_low, improvement_high = (-high, -low) if direction == "min" else (low, high)
    else:
        improvement_low = improvement_high = improvement
    detail: JsonObject = {
        "baseline_median": base_median,
        "candidate_median": cand_median,
        "improvement": improvement,
        "threshold": threshold,
        "improvement_interval": [improvement_low, improvement_high],
        "equivalent_within": equivalent_within,
    }
    if improvement >= threshold and improvement_low >= threshold:
        return "better", detail
    if improvement <= -threshold and improvement_high <= -threshold:
        return "worse", detail
    if (
        equivalent_within > 0
        and improvement_low >= -equivalent_within
        and improvement_high <= equivalent_within
    ):
        return "equivalent", detail
    return "inconclusive", detail


def command_init(options: argparse.Namespace) -> int:
    path = Path(options.record)
    if path.exists() and not options.force:
        raise CampaignError("record exists: " + str(path) + " (use --force to replace)")
    write_json(
        path,
        {
            "schema": SCHEMA,
            "campaign": options.campaign,
            "objective": options.objective,
            "created_at": utc_now(),
            "updated_at": utc_now(),
            "experiments": {},
            "combinations": [],
        },
    )
    print(str(path))
    return 0


def command_add_experiment(options: argparse.Namespace) -> int:
    path = Path(options.record)
    record = load_record(path)
    if options.id in record["experiments"]:
        raise CampaignError("experiment exists: " + options.id)
    baseline = require_sha(options.baseline, "--baseline")
    depends = [item for item in options.depends_on.split(",") if item] if options.depends_on else []
    competes = [item for item in options.competes_with.split(",") if item] if options.competes_with else []
    for name in depends + competes:
        if name not in record["experiments"]:
            raise CampaignError("unknown related experiment: " + name)
    record["experiments"][options.id] = {
        "id": options.id,
        "hypothesis": options.hypothesis,
        "mechanism": options.mechanism,
        "scenario": options.scenario,
        "contract_digest": options.contract_digest,
        "owner": options.owner,
        "budget": {"runs": options.budget_runs, "spent_runs": 0},
        "owned_paths": options.owned_paths.split(",") if options.owned_paths else [],
        "shared_resources": options.shared_resources.split(",") if options.shared_resources else [],
        "depends_on": depends,
        "competes_with": competes,
        "baseline": {"revision": baseline},
        "accepted": {"revision": baseline, "branch": None, "pr": None},
        "attempts": [],
        "branches": {},
        "stack": {},
        "disposition": "open",
    }
    save_record(path, record)
    print(options.id)
    return 0


def open_attempts_on_branch(entry: ExperimentRecord, branch: str) -> list[int]:
    return [item["attempt"] for item in entry["attempts"]
            if item["status"] not in CLOSED
            and any(run.get("branch") == branch for run in item["runs"])]


def command_set_branch(options: argparse.Namespace) -> int:
    path = Path(options.record)
    record = load_record(path)
    entry = get_experiment(record, options.experiment)
    base = require_sha(options.base, "--base")
    head = require_sha(options.head, "--head")
    previous = entry["branches"].get(options.name)
    moved = previous is not None and (previous["base"] != base or previous["head"] != head)
    if previous is not None and previous["frozen"] and moved:
        print("ci-campaign: branch " + options.name + " is frozen at "
              + previous["base"][:12] + ".." + previous["head"][:12]
              + "; unfreeze or record a new branch instead", file=sys.stderr)
        return 1
    if previous is not None and moved:
        blocking = open_attempts_on_branch(entry, options.name)
        if blocking:
            print("ci-campaign: branch " + options.name + " moved while attempts "
                  + ", ".join(str(attempt) for attempt in blocking)
                  + " are open; wait for finalization or record a new branch", file=sys.stderr)
            return 1
    history: list[HistoryEntry] = list(previous["history"]) if previous is not None else []
    if previous is not None and moved:
        history = history + [{"base": previous["base"], "head": previous["head"]}]
    if options.frozen is not None:
        frozen = options.frozen == "true"
    else:
        frozen = previous["frozen"] if previous is not None else False
    branch: BranchRecord = {"base": base, "head": head, "frozen": frozen, "history": history}
    pull: BranchPullRequest = {}
    kept = previous.get("pull_request") if previous is not None and not options.clear_pull_request else None
    if kept is not None:
        pull = kept.copy()
    if options.repo_url is not None:
        pull["repo"] = options.repo_url
    if options.pr is not None:
        pull["number"] = options.pr
    if options.parent is not None:
        pull["parent"] = options.parent
    if options.merge_revision is not None:
        pull["merge_revision"] = require_sha(options.merge_revision, "--merge-revision")
    if options.stack_trunk is not None:
        pull["stack_trunk"] = options.stack_trunk
    if options.stack_registered is not None:
        pull["stack_registered"] = {"true": True, "false": False, "unknown": None}[options.stack_registered]
        pull["native_chain"] = options.stack_registered == "unknown"
    if pull:
        branch["pull_request"] = pull
    entry["branches"][options.name] = branch
    save_record(path, record)
    print(options.name)
    return 0


def next_attempt(entry: ExperimentRecord) -> int:
    return len(entry["attempts"]) + 1


def command_propose(options: argparse.Namespace) -> int:
    path = Path(options.record)
    record = load_record(path)
    entry = get_experiment(record, options.experiment)
    candidate = require_sha(options.candidate_rev, "--candidate-rev")
    base = require_sha(options.base_rev, "--base-rev")
    accepted = entry["accepted"]["revision"]
    lineage = verify_lineage(options.repo, base, candidate)
    stale_base = base != accepted and not options.as_branch
    if stale_base or lineage["status"] == "rejected":
        reasons: list[str] = []
        if stale_base:
            reasons.append("base " + base + " is not the accepted revision " + accepted
                           + "; rebase the candidate onto " + accepted
                           + " and propose the new revision, or evaluate it with --as-branch")
        if lineage["status"] == "rejected" and lineage["detail"] is not None:
            reasons.append(lineage["detail"])
        reason = "; ".join(reasons)
        rejected: AttemptRecord = {
            "attempt": next_attempt(entry),
            "hypothesis": options.hypothesis or entry["hypothesis"],
            "base_revision": base,
            "candidate_revision": candidate,
            "candidate_patch": options.patch,
            "status": "rejected-stale",
            "lineage": lineage,
            "reason": reason,
            "runs": [],
            "created_at": utc_now(),
        }
        entry["attempts"].append(rejected)
        save_record(path, record)
        print("ci-campaign: stale proposal: " + reason, file=sys.stderr)
        return 1
    if options.as_branch:
        if options.as_branch in record["experiments"]:
            raise CampaignError("experiment exists: " + options.as_branch)
        branched_experiment: ExperimentRecord = {
            "id": options.as_branch,
            "hypothesis": options.hypothesis or entry["hypothesis"],
            "mechanism": entry["mechanism"],
            "scenario": entry["scenario"],
            "budget": {"runs": entry["budget"]["runs"], "spent_runs": 0},
            "owned_paths": entry["owned_paths"],
            "shared_resources": entry["shared_resources"],
            "depends_on": [],
            "competes_with": [options.experiment],
            "baseline": {"revision": base},
            "accepted": {"revision": base, "branch": None, "pr": None},
            "attempts": [],
            "branches": {},
            "disposition": "open",
        }
        inherited_contract = entry.get("contract_digest")
        if inherited_contract is not None:
            branched_experiment["contract_digest"] = inherited_contract
        inherited_owner = entry.get("owner")
        if inherited_owner is not None:
            branched_experiment["owner"] = inherited_owner
        inherited_stack = entry.get("stack")
        if inherited_stack is not None:
            branched_experiment["stack"] = inherited_stack
        branched_experiment["attempts"].append({
            "attempt": 1,
            "hypothesis": options.hypothesis or entry["hypothesis"],
            "base_revision": base,
            "candidate_revision": candidate,
            "candidate_patch": options.patch,
            "treatments": options.treatment or [],
            "status": "proposed",
            "lineage": lineage,
            "reason": "independent branch of " + options.experiment,
            "runs": [],
            "created_at": utc_now(),
        })
        record["experiments"][options.as_branch] = branched_experiment
        save_record(path, record)
        print(options.as_branch + ":1")
        return 0
    attempt: AttemptRecord = {
        "attempt": next_attempt(entry),
        "hypothesis": options.hypothesis or entry["hypothesis"],
        "base_revision": base,
        "candidate_revision": candidate,
        "candidate_patch": options.patch,
        "treatments": options.treatment or [],
        "status": "proposed",
        "lineage": lineage,
        "reason": None,
        "runs": [],
        "created_at": utc_now(),
    }
    entry["attempts"].append(attempt)
    save_record(path, record)
    print(options.experiment + ":" + str(attempt["attempt"]))
    return 0


def find_attempt(entry: ExperimentRecord, number: int) -> AttemptRecord:
    for item in entry["attempts"]:
        if item["attempt"] == number:
            return item
    raise CampaignError("unknown attempt: " + str(number))


def find_run(attempt: AttemptRecord, run_id: str) -> RunRecord | None:
    for run in attempt["runs"]:
        if run["run_id"] == run_id:
            return run
    return None


def closed_message(attempt: AttemptRecord, action: str) -> str:
    reason = attempt.get("reason")
    return ("ci-campaign: attempt " + str(attempt["attempt"]) + " is " + attempt["status"]
            + (" (" + reason + ")" if reason is not None else "") + "; it " + action + "; propose a new attempt instead")


def print_invalid(problems: list[str]) -> int:
    print(json.dumps({"result": "invalid", "problems": problems}, indent=2))
    return 1


def command_record_run(options: argparse.Namespace) -> int:
    path = Path(options.record)
    record = load_record(path)
    entry = get_experiment(record, options.experiment)
    attempt = find_attempt(entry, options.attempt)
    if attempt["status"] not in RECORDABLE:
        print(closed_message(attempt, "accepts no runs"), file=sys.stderr)
        return 1
    if options.branch and options.branch not in entry["branches"]:
        raise CampaignError("unknown branch: " + options.branch)
    raw = load_json(Path(options.evidence))
    try:
        evidence = check_evidence(raw, options.run_id)
    except CampaignError as error:
        return print_invalid([str(error)])
    stored_evidence = as_object(raw, options.run_id + " evidence")
    existing = find_run(attempt, options.run_id)
    if existing is not None and existing["side"] != options.side:
        return print_invalid(["run " + options.run_id + " was recorded as " + existing["side"]
                              + "; a side change requires a new attempt"])
    problems = binding_problems(entry, attempt, options.side, evidence, options.run_id)
    if problems:
        return print_invalid(problems)
    observation = observation_key(evidence["provider"])
    state = run_state(evidence)
    for run in attempt["runs"]:
        if run is not existing and run["observation"] == observation:
            return print_invalid(["provider execution " + observation + " is already recorded as " + run["run_id"]])
    if existing is not None:
        if existing["observation"] != observation:
            return print_invalid(["run " + options.run_id + " is provider execution " + existing["observation"]
                                  + "; a refresh cannot turn it into " + observation])
        if evidence_digest(existing["evidence"]) == evidence_digest(stored_evidence):
            print(options.run_id + " unchanged (" + existing["state"] + ", " + existing["phase"] + ")")
            return 0
        settled = existing["state"] in ("failed", "ineligible") or (
            existing["state"] == "complete"
            and not sample_problems(options.run_id, check_evidence(existing["evidence"], options.run_id)))
        if settled:
            return print_invalid(["run " + options.run_id + " is " + existing["state"]
                                  + "; its evidence is fixed once settled"])
        stale = freshness_problems(attempt, existing["phase"], evidence, options.run_id)
        existing["evidence"] = stored_evidence
        existing["state"] = "ineligible" if stale else state
        existing["refreshed_at"] = utc_now_us()
        if options.branch:
            existing["branch"] = options.branch
        if options.conclusion:
            existing["conclusion"] = options.conclusion
        save_record(path, record)
        if stale:
            return print_invalid([*stale, options.run_id + " keeps its receipt as ineligible; it cannot count"])
        print(options.run_id + " refreshed (" + state + ", " + existing["phase"] + ")")
        return 0
    phase = "confirmation" if attempt["status"] == "confirming" else "screening"
    stale = freshness_problems(attempt, phase, evidence, options.run_id)
    if stale:
        return print_invalid(stale)
    recorded: RunRecord = {
        "run_id": options.run_id,
        "side": options.side,
        "phase": phase,
        "state": state,
        "observation": observation,
        "evidence": stored_evidence,
        "branch": options.branch,
        "conclusion": options.conclusion,
        "recorded_at": utc_now_us(),
    }
    attempt["runs"].append(recorded)
    if entry.get("gate_policy") is None and evidence["gates"]:
        entry["gate_policy"] = gate_policy(evidence)
    if attempt["status"] == "proposed":
        attempt["status"] = "measured"
    entry["budget"]["spent_runs"] = entry["budget"]["spent_runs"] + 1
    save_record(path, record)
    print(options.run_id + " recorded (" + state + ", " + phase + ")")
    return 0


def metric_values(runs: list[tuple[RunRecord, EvidenceRecord]], side: str, metric: str) -> tuple[list[float], list[str]]:
    values: list[float] = []
    problems: list[str] = []
    for run, proven in runs:
        if run["side"] != side:
            continue
        value = proven["metrics"].get(metric)
        if value is None:
            problems.append(run["run_id"] + " has no numeric metric " + metric)
            continue
        if metric == "wall_s" and value < 0:
            problems.append(run["run_id"] + " wall_s is not a nonnegative duration")
            continue
        values.append(float(value))
    return values, problems


def attempt_evidence_digest(attempt: AttemptRecord) -> str:
    rows = sorted((run["run_id"], run["side"], run["phase"], run["state"], run["observation"],
                   evidence_digest(run["evidence"])) for run in attempt["runs"])
    return hashlib.sha256(json.dumps(rows).encode()).hexdigest()


def stored_decision_exit(decision: DecisionRecord) -> int:
    return 1 if decision["result"] == "invalid" else 0


def confirmation_runs(attempt: AttemptRecord, samples_per_side: int) -> tuple[list[RunRecord], list[str]]:
    chosen: list[RunRecord] = []
    short: list[str] = []
    for side in ("baseline", "candidate"):
        runs = [run for run in attempt["runs"]
                if run["phase"] == "confirmation" and run["side"] == side and run["state"] != "ineligible"]
        if len(runs) < samples_per_side:
            short.append(side + " has " + str(len(runs)) + " of " + str(samples_per_side))
        chosen.extend(runs[:samples_per_side])
    return chosen, short


def store_invalid(path: Path, record: CampaignRecord, attempt: AttemptRecord, plan: str,
                  policy: str, problems: list[str]) -> int:
    attempt["decision"] = {
        "plan": plan,
        "result": "invalid",
        "problems": problems,
        "policy_digest": policy,
        "decided_at": utc_now(),
    }
    save_record(path, record)
    return print_invalid(problems)


def command_decide(options: argparse.Namespace) -> int:
    path = Path(options.record)
    record = load_record(path)
    entry = get_experiment(record, options.experiment)
    attempt = find_attempt(entry, options.attempt)
    if options.improvement_rel < 0 or options.improvement_abs < 0 or options.equivalence_rel < 0:
        raise CampaignError("thresholds must be nonnegative")
    if not options.metric:
        raise CampaignError("--metric must name a metric")
    status = attempt["status"]
    confirmation = attempt.get("confirmation")
    if options.plan == "confirmation" and confirmation is not None:
        policy = policy_digest(confirmation_policy(options, confirmation["samples_per_side"]))
    else:
        policy = policy_digest(describe_policy(options.plan, options))
    evidence = attempt_evidence_digest(attempt)
    stored = attempt.get("decision")
    if status in INELIGIBLE:
        print(closed_message(attempt, "is ineligible for decisions"), file=sys.stderr)
        return 1
    if status in FINAL or (status == "selected" and options.plan == "screening"):
        if (stored is not None and stored["plan"] == options.plan
                and stored.get("evidence_digest") == evidence and stored.get("policy_digest") == policy):
            print(json.dumps({"result": stored["result"], "detail": stored.get("detail")}, indent=2))
            return stored_decision_exit(stored)
        print("ci-campaign: attempt " + str(attempt["attempt"]) + " is " + status
              + "; its " + options.plan + " decision is settled and evidence or policy differ; "
              "propose a new attempt instead", file=sys.stderr)
        return 1
    if options.plan == "screening" and status not in SCREENABLE:
        print("ci-campaign: attempt " + str(attempt["attempt"]) + " is " + status
              + "; screening is closed", file=sys.stderr)
        return 1
    if options.plan == "confirmation" and (status != "confirming" or confirmation is None):
        print("ci-campaign: attempt " + str(attempt["attempt"]) + " is " + status
              + "; confirmation requires register-confirmation first", file=sys.stderr)
        return 1
    if options.plan == "confirmation" and confirmation is not None:
        if confirmation["policy_digest"] != policy:
            return store_invalid(path, record, attempt, options.plan, policy, [
                "confirmation policy differs from the registered plan; decide with the registered policy"])
        active, short = confirmation_runs(attempt, confirmation["samples_per_side"])
        if short:
            print(json.dumps({"result": "pending",
                              "reason": "the registered plan needs more confirmation runs: " + "; ".join(short)},
                             indent=2))
            return 0
    else:
        active = [run for run in attempt["runs"] if run["phase"] == "screening"]
    pending = [run["run_id"] for run in active if run["state"] == "pending"]
    if pending:
        print(json.dumps({"result": "pending", "pending": pending}, indent=2))
        return 0
    problems: list[str] = []
    checked: list[tuple[RunRecord, EvidenceRecord]] = []
    for run in active:
        try:
            proven = check_evidence(run["evidence"], run["run_id"])
        except CampaignError as error:
            problems.append(str(error))
            continue
        checked.append((run, proven))
        problems.extend(sample_problems(run["run_id"], proven))
        problems.extend(binding_problems(entry, attempt, run["side"], proven, run["run_id"]))
        problems.extend(freshness_problems(attempt, run["phase"], proven, run["run_id"]))
    baselines = [(run["run_id"], proven) for run, proven in checked if run["side"] == "baseline"]
    candidates = [(run["run_id"], proven) for run, proven in checked if run["side"] == "candidate"]
    allowed = set(attempt.get("treatments") or [])
    problems.extend(message for _, message in comparable_problems(baselines, candidates, allowed))
    if options.plan == "confirmation":
        problems.extend(lineage_problems(attempt))
    if problems:
        return store_invalid(path, record, attempt, options.plan, policy, problems)
    baseline, baseline_problems = metric_values(checked, "baseline", options.metric)
    candidate, candidate_problems = metric_values(checked, "candidate", options.metric)
    if baseline_problems or candidate_problems:
        return store_invalid(path, record, attempt, options.plan, policy, baseline_problems + candidate_problems)
    if not baseline or not candidate:
        return store_invalid(path, record, attempt, options.plan, policy,
                             ["each side needs at least one complete sample"])
    if options.kind == "wall_time" and (len(baseline) < 3 or len(candidate) < 3):
        attempt["decision"] = {
            "plan": options.plan,
            "result": "inconclusive",
            "problems": ["fewer than 3 samples per side for wall_time"],
            "policy_digest": policy,
            "decided_at": utc_now(),
        }
        if attempt["status"] == "proposed":
            attempt["status"] = "measured"
        save_record(path, record)
        print(json.dumps({"result": "inconclusive", "reason": "fewer than 3 samples per side"}, indent=2))
        return 0
    base_median = median(baseline)
    threshold = max(abs(base_median) * options.improvement_rel, options.improvement_abs)
    equivalent_within = max(abs(base_median) * options.equivalence_rel, 0.0)
    seed = int(hashlib.sha256(" ".join(sorted(run["observation"] for run, _ in checked)).encode()).hexdigest()[:16], 16)
    result, detail = decide_samples(
        baseline, candidate, options.direction, threshold, equivalent_within, seed, options.kind
    )
    unrecorded = sorted({field for _, proven in checked for field in DESCRIPTORS
                         if descriptor_value(proven, field) is None})
    decision: DecisionRecord = {
        "plan": options.plan,
        "result": result,
        "metric": options.metric,
        "kind": options.kind,
        "detail": detail,
        "unrecorded_descriptors": unrecorded,
        "evidence_digest": evidence,
        "policy_digest": policy,
        "decided_at": utc_now(),
    }
    attempt["decision"] = decision
    if options.plan == "screening":
        if result == "better":
            attempt["status"] = "selected"
        elif result in ("worse", "equivalent"):
            attempt["status"] = "not-selected"
        else:
            attempt["status"] = "measured"
    elif result == "better":
        expected = entry["accepted"]["revision"]
        if attempt["base_revision"] != expected:
            decision["result"] = "invalid"
            decision["problems"] = ["accepted revision moved to " + expected + " during the run"]
            attempt["status"] = "invalid"
            attempt["reason"] = decision["problems"][0]
        else:
            entry["accepted"]["revision"] = attempt["candidate_revision"]
            attempt["status"] = "accepted"
            decision["accepted_after"] = attempt["candidate_revision"]
    else:
        attempt["status"] = "not-selected"
    save_record(path, record)
    print(json.dumps({"result": decision["result"], "detail": detail}, indent=2))
    return 0 if decision["result"] != "invalid" else 1


def command_register_confirmation(options: argparse.Namespace) -> int:
    path = Path(options.record)
    record = load_record(path)
    entry = get_experiment(record, options.experiment)
    attempt = find_attempt(entry, options.attempt)
    if attempt["status"] != "selected":
        print("ci-campaign: confirmation registers only a selected screening attempt, found "
              + attempt["status"], file=sys.stderr)
        return 1
    if options.improvement_rel < 0 or options.improvement_abs < 0 or options.equivalence_rel < 0:
        raise CampaignError("thresholds must be nonnegative")
    minimum = 3 if options.kind == "wall_time" else 1
    if options.samples < minimum:
        raise CampaignError("--samples must be at least " + str(minimum) + " per side for " + options.kind)
    problems = lineage_problems(attempt)
    if attempt["base_revision"] != entry["accepted"]["revision"]:
        problems.append("accepted revision moved to " + entry["accepted"]["revision"]
                        + "; propose a candidate rebased onto it")
    if problems:
        print("ci-campaign: cannot register confirmation: " + "; ".join(problems), file=sys.stderr)
        return 1
    attempt["confirmation"] = {
        "policy_digest": policy_digest(confirmation_policy(options, options.samples)),
        "metric": options.metric,
        "kind": options.kind,
        "registered_at": utc_now_us(),
        "samples_per_side": options.samples,
    }
    attempt["status"] = "confirming"
    save_record(path, record)
    print(options.experiment + ":" + str(attempt["attempt"]) + " confirming; dispatch "
          + str(options.samples) + " fresh runs per side")
    return 0


def command_combine(options: argparse.Namespace) -> int:
    path = Path(options.record)
    record = load_record(path)
    entry = get_experiment(record, options.experiment)
    base = require_sha(options.base, "--base")
    candidate = require_sha(options.candidate_rev, "--candidate-rev")
    if options.repo:
        try:
            git_describe(options.repo, candidate)
        except CampaignError as error:
            print("ci-campaign: " + str(error), file=sys.stderr)
            return 1
    sources: list[SourceContribution] = []
    for name in options.from_experiment:
        source = get_experiment(record, name)
        accepted = source["accepted"]["revision"]
        contained = git_is_ancestor(options.repo, accepted, candidate) if options.repo else None
        sources.append({"experiment": name, "accepted_revision": accepted, "contained": contained})
    missing = [source["experiment"] for source in sources if source["contained"] is False]
    if missing:
        print("ci-campaign: composed candidate " + candidate + " does not contain accepted revisions from "
              + ", ".join(missing) + "; compose them first", file=sys.stderr)
        return 1
    record["combinations"].append(
        {
            "into": options.experiment,
            "composition_of": sources,
            "base": base,
            "candidate_revision": candidate,
            "branch": options.branch,
            "status": "proposed",
            "needs_remeasure": True,
            "created_at": utc_now(),
        }
    )
    if entry["disposition"] == "open":
        entry["disposition"] = "confirm"
    save_record(path, record)
    print("combination proposed; propose " + candidate + " on " + options.experiment
          + " with --base-rev " + base + " and confirm it")
    return 0


def combination_problems(record: CampaignRecord, combination: CombinationRecord, number: int) -> list[str]:
    into = get_experiment(record, combination["into"])
    attempt = find_attempt(into, number)
    problems: list[str] = []
    if attempt["status"] != "accepted":
        problems.append("attempt " + str(number) + " on " + combination["into"] + " is "
                        + attempt["status"] + ", not an accepted confirmation")
    if attempt["candidate_revision"] != combination["candidate_revision"]:
        problems.append("attempt " + str(number) + " measured " + attempt["candidate_revision"]
                        + ", not the composed candidate " + combination["candidate_revision"])
    if attempt["base_revision"] != combination["base"]:
        problems.append("attempt " + str(number) + " measured against " + attempt["base_revision"]
                        + ", not the composition base " + combination["base"])
    problems.extend(lineage_problems(attempt))
    for source in combination["composition_of"]:
        if source["contained"] is not True:
            problems.append(source["experiment"] + " containment is unverified; combine with --repo")
        if source["experiment"] == combination["into"]:
            continue
        current = get_experiment(record, source["experiment"])["accepted"]["revision"]
        if current != source["accepted_revision"]:
            problems.append(source["experiment"] + " accepted " + current
                            + " since the combination was composed; re-verify before selecting")
    return problems


def command_resolve_combination(options: argparse.Namespace) -> int:
    path = Path(options.record)
    record = load_record(path)
    combinations = record["combinations"]
    if options.index < 0 or options.index >= len(combinations):
        raise CampaignError("unknown combination: " + str(options.index))
    combination = combinations[options.index]
    if combination["status"] != "proposed":
        print("ci-campaign: combination " + str(options.index) + " is already "
              + combination["status"], file=sys.stderr)
        return 1
    if options.verdict == "selected":
        if options.attempt is None:
            print("ci-campaign: selecting a combination requires --attempt naming its accepted confirmation",
                  file=sys.stderr)
            return 1
        problems = combination_problems(record, combination, options.attempt)
        if problems:
            print("ci-campaign: cannot select combination " + str(options.index) + ": "
                  + "; ".join(problems), file=sys.stderr)
            return 1
        combination["confirmed_by"] = {"experiment": combination["into"], "attempt": options.attempt}
        combination["needs_remeasure"] = False
    combination["status"] = options.verdict
    combination["reason"] = options.reason
    combination["resolved_at"] = utc_now()
    save_record(path, record)
    print("combination " + str(options.index) + " " + options.verdict)
    return 0


def read_items(path: Path, key: str) -> tuple[list[JsonObject], int | None]:
    value = load_json(path)
    if isinstance(value, dict) and key in value:
        rows = value[key]
        if not isinstance(rows, list):
            raise CampaignError("expected a list under " + key + " in " + str(path))
        items = [as_object(item, key + " row") for item in rows]
        total = value.get("total_count")
        return items, total if isinstance(total, int) and not isinstance(total, bool) else None
    if isinstance(value, list):
        return [as_object(item, key + " row") for item in value], None
    raise CampaignError("expected a list or an object with " + key + " in " + str(path))


def complete_collection(count: int, total: int | None, expected: int | None) -> bool:
    if expected is not None and count != expected:
        return False
    if total is not None:
        return count == total
    return expected is not None


def complete_statuses(count: int, total: int | None, expected: int | None) -> bool:
    if total is None and expected is None:
        return True
    return complete_collection(count, total, expected)


class JobReceipt(TypedDict):
    id: int
    repo: str
    run_id: str
    run_attempt: int
    head_sha: str
    name: str
    status: str | None
    conclusion: str | None
    created_at: str | None
    started_at: str | None
    completed_at: str | None


class CollectionState(TypedDict):
    endpoint: str
    scope: str
    total: int | None
    rows: int
    complete: bool


class ProviderIdentity(TypedDict):
    repo: str
    run_id: str
    run_attempt: int
    head_sha: str
    created_at: str
    job_ids: list[int]


class Observation(TypedDict):
    source: str
    app: str | None
    id: int | None
    run_id: str | None
    attempt: int | None
    state: str
    conclusion: str | None
    started_at: str | None
    completed_at: str | None
    duration_s: float | None


class GateState(TypedDict):
    context: str
    required_app: str | None
    state: str
    observations: list[Observation]
    attempts: int
    completed_at: str | None
    duration_s: float | None
    via: str | None


class TestsState(TypedDict):
    count: int
    digest: str


class CorrectnessState(TypedDict):
    oracle: str
    passed: bool


class WorkState(TypedDict):
    expected: JsonValue
    expected_digest: str | None
    missing: list[str]
    executed: bool | None
    tests: TestsState | None
    correctness: CorrectnessState | None


class ReadinessState(TypedDict):
    results_known: bool
    acceptable: bool
    completions_known: bool
    work_executed: bool | None


class EvidenceRecord(TypedDict):
    schema: int
    scenario: str
    contract_digest: str | None
    trigger: str
    head: str
    base: str | None
    merge_revision: str | None
    runner_class: str | None
    cache: JsonValue
    coverage: JsonValue
    balancer: JsonValue
    selection: JsonValue
    shards: JsonValue
    provider: ProviderIdentity
    collections: list[CollectionState]
    gates: dict[str, GateState]
    constituents: JsonObject
    unobserved: list[str]
    failed: list[str]
    skipped: list[str]
    wall_s: float | None
    critical_gate: str | None
    components: dict[str, float | None]
    component_notes: list[str]
    metrics: dict[str, float]
    work: WorkState
    complete_run: bool
    readiness: ReadinessState
    collected_at: str


def observation_key(provider: ProviderIdentity) -> str:
    return provider["repo"] + "/actions/runs/" + provider["run_id"] + "/attempts/" + str(provider["run_attempt"])


def strict_int(value: JsonValue) -> int | None:
    return value if isinstance(value, int) and not isinstance(value, bool) else None


def job_name(job: JsonObject, where: str) -> str:
    name = job.get("name")
    if not isinstance(name, str) or name == "":
        raise CampaignError(where + " lacks a job name")
    return name


def job_receipt(job: JsonObject, where: str) -> JobReceipt:
    job_id = strict_int(job.get("id"))
    run_id = strict_int(job.get("run_id"))
    attempt = strict_int(job.get("run_attempt"))
    head = job.get("head_sha")
    url = job.get("run_url")
    if job_id is None:
        raise CampaignError(where + " lacks the provider job id")
    if run_id is None or attempt is None:
        raise CampaignError(where + " lacks the provider run_id and run_attempt")
    if not isinstance(head, str) or head == "":
        raise CampaignError(where + " lacks head_sha")
    if not isinstance(url, str):
        raise CampaignError(where + " lacks run_url, which names the provider repository")
    match = RUN_URL_RE.search(url)
    if match is None or match.group(2) != str(run_id):
        raise CampaignError(where + " run_url " + url + " does not name run " + str(run_id))
    return {
        "id": job_id,
        "repo": match.group(1),
        "run_id": str(run_id),
        "run_attempt": attempt,
        "head_sha": head,
        "name": job_name(job, where),
        "status": opt_str_field(job, "status"),
        "conclusion": opt_str_field(job, "conclusion"),
        "created_at": opt_str_field(job, "created_at"),
        "started_at": opt_str_field(job, "started_at"),
        "completed_at": opt_str_field(job, "completed_at"),
    }


class JobPage(TypedDict):
    label: str
    rows: list[JsonObject]
    total: int | None
    attempt_listing: bool


def collect_jobs(job_pages: list[JobPage],
                 expected_total: int | None) -> tuple[list[JsonObject], list[JobReceipt], list[CollectionState]]:
    rows: list[JsonObject] = []
    receipts: list[JobReceipt] = []
    pages: dict[tuple[str, str, int | None], list[tuple[int, int | None]]] = {}
    listing_kinds: dict[tuple[str, str], set[bool]] = {}
    for page in job_pages:
        raw, items = page["label"], page["rows"]
        if not items:
            raise CampaignError("jobs page " + raw + " is empty; an empty page cannot be attributed to a provider run")
        page_receipts = [job_receipt(item, "jobs page " + raw + " row " + str(position))
                         for position, item in enumerate(items)]
        runs = {(receipt["repo"], receipt["run_id"]) for receipt in page_receipts}
        if len(runs) > 1:
            raise CampaignError("jobs page " + raw + " spans provider runs "
                                + ", ".join(repo + "#" + run for repo, run in sorted(runs))
                                + "; a page belongs to one run's collection")
        repo, run_id = runs.pop()
        attempt: int | None = None
        if page["attempt_listing"]:
            attempts = {receipt["run_attempt"] for receipt in page_receipts}
            if len(attempts) > 1:
                raise CampaignError("attempt jobs page " + raw + " spans attempts "
                                    + ", ".join(str(item) for item in sorted(attempts))
                                    + "; an attempt listing holds one attempt")
            attempt = attempts.pop()
        listing_kinds.setdefault((repo, run_id), set()).add(page["attempt_listing"])
        pages.setdefault((repo, run_id, attempt), []).append((len(items), page["total"]))
        rows.extend(items)
        receipts.extend(page_receipts)
    for (_repo, run_id), kinds in sorted(listing_kinds.items()):
        if len(kinds) > 1:
            raise CampaignError("run " + run_id + " mixes an all-attempt jobs listing (--jobs) with attempt listings "
                                "(--attempt-jobs); their totals count different collections")
    reject_duplicates("jobs", rows)
    if expected_total is not None and len(pages) != 1:
        raise CampaignError("--total-jobs describes one collection, but the jobs span "
                            + str(len(pages)) + " collections")
    collections: list[CollectionState] = []
    for (repo, run_id, attempt), run_pages in sorted(pages.items(), key=lambda item: (item[0][0], item[0][1],
                                                                                       item[0][2] or 0)):
        scope = repo + "/actions/runs/" + run_id + ("" if attempt is None else "/attempts/" + str(attempt))
        totals = {total for _, total in run_pages if total is not None}
        if len(totals) > 1:
            raise CampaignError("jobs pages of " + scope + " disagree on total_count: "
                                + ", ".join(str(total) for total in sorted(totals)))
        total = totals.pop() if totals else None
        count = sum(size for size, _ in run_pages)
        collections.append({
            "endpoint": "jobs" if attempt is None else "attempt_jobs",
            "scope": scope,
            "total": total,
            "rows": count,
            "complete": complete_collection(count, total, expected_total),
        })
    return rows, receipts, collections


def designate_run(receipts: list[JobReceipt], repo: str, run_id: str, run_attempt: int | None,
                  head: str) -> ProviderIdentity:
    run_jobs = [receipt for receipt in receipts if receipt["run_id"] == run_id]
    if not run_jobs:
        raise CampaignError("--run-id " + run_id + " names no run in the jobs receipts; "
                            "collect the designated run's jobs")
    repos = sorted({receipt["repo"] for receipt in run_jobs})
    if repos != [repo]:
        raise CampaignError("--repo " + repo + " does not match the receipts' repository " + ", ".join(repos))
    latest = max(receipt["run_attempt"] for receipt in run_jobs)
    if run_attempt is not None and run_attempt != latest:
        raise CampaignError("receipts show attempt " + str(latest) + " of run " + run_id
                            + "; --run-attempt " + str(run_attempt) + " is not the governing attempt")
    attempt_jobs = [receipt for receipt in run_jobs if receipt["run_attempt"] == latest]
    heads = sorted({receipt["head_sha"] for receipt in attempt_jobs})
    if heads != [head]:
        raise CampaignError("run " + run_id + " ran " + ", ".join(heads) + " but --head names " + head)
    created = [receipt["created_at"] for receipt in attempt_jobs if receipt["created_at"] is not None]
    if not created:
        raise CampaignError("run " + run_id + " attempt " + str(latest)
                            + " jobs carry no created_at; the execution cannot be placed in time")
    return {
        "repo": repo,
        "run_id": run_id,
        "run_attempt": latest,
        "head_sha": head,
        "created_at": min(created, key=parse_time),
        "job_ids": sorted(receipt["id"] for receipt in attempt_jobs),
    }


GITHUB_ACTIONS_SLUG = "github-actions"
RECEIPTS_SCHEMA = 1


@dataclass(frozen=True)
class ProviderInputs:
    jobs: list[JsonObject]
    receipts: list[JobReceipt]
    collections: list[CollectionState]
    checks: list[JsonObject]
    statuses: list[JsonObject]
    required: list[tuple[str, str | None]]
    trigger: str | None
    latest_attempt: int | None


def dump_inputs(options: argparse.Namespace) -> ProviderInputs:
    if not options.jobs and not options.attempt_jobs:
        raise CampaignError("collect requires --receipts, or --jobs or --attempt-jobs dumps for the designated run")
    for flag in ("checks", "statuses", "required"):
        if getattr(options, flag) is None:
            raise CampaignError("collect from dumps requires --" + flag)
    job_pages: list[JobPage] = []
    for raw, attempt_listing in [(raw, False) for raw in options.jobs or []] + [
            (raw, True) for raw in options.attempt_jobs or []]:
        items, total = read_items(Path(raw), "jobs")
        job_pages.append({"label": raw, "rows": items, "total": total, "attempt_listing": attempt_listing})
    jobs, receipts, collections = collect_jobs(job_pages, options.total_jobs)
    checks, check_total = read_items(Path(options.checks), "check_runs")
    reject_duplicates("check_runs", checks)
    collections.append({"endpoint": "check_runs", "scope": options.head, "total": check_total,
                        "rows": len(checks),
                        "complete": complete_collection(len(checks), check_total, options.total_checks)})
    statuses, status_total = read_items(Path(options.statuses), "statuses")
    reject_duplicates("statuses", statuses)
    collections.append({"endpoint": "statuses", "scope": options.head, "total": status_total,
                        "rows": len(statuses),
                        "complete": complete_statuses(len(statuses), status_total, options.total_statuses)})
    required = read_required_gates(Path(options.required))
    return ProviderInputs(jobs, receipts, collections, checks, statuses, required, None, None)


def read_required_gates(path: Path) -> list[tuple[str, str | None]]:
    required_raw = load_json(path)
    if not isinstance(required_raw, list):
        raise CampaignError("required file must be a list of {context, app}")
    required: list[tuple[str, str | None]] = []
    for raw_entry in required_raw:
        required_item = as_object(raw_entry, "required entry")
        context_value = required_item.get("context")
        if not isinstance(context_value, str) or context_value == "":
            raise CampaignError("required entries must be objects with a context")
        app = required_item.get("app")
        if app is not None and (not isinstance(app, str) or not app):
            raise CampaignError("required entry app must be a nonempty string or null")
        required.append((context_value, app))
    if len(set(required)) != len(required):
        raise CampaignError("required file lists the same context and App more than once")
    return required


class ReceiptsBundle(TypedDict):
    schema: int
    repo: str
    run_id: str
    head_sha: str
    branch: str
    transport: str
    fetched_at: str
    run: ghapi.WorkflowRun
    jobs: ghapi.WorkflowJobs
    rollup: ghapi.StatusCheckRollup
    rules: list[ghapi.BranchRule]
    protection: ghapi.Branch


def lowered(value: str | None) -> str | None:
    return value.lower() if value is not None else None


def rollup_check_row(node: ghapi.RollupCheckRun, head: str) -> JsonObject:
    suite = node["checkSuite"]
    app = suite["app"] if suite is not None else None
    run = suite["workflowRun"] if suite is not None else None
    return {
        "id": node["databaseId"],
        "name": node["name"],
        "status": node["status"].lower(),
        "conclusion": lowered(node["conclusion"]),
        "started_at": node["startedAt"],
        "completed_at": node["completedAt"],
        "head_sha": head,
        "app": {"slug": app["slug"], "id": app["databaseId"]} if app is not None else None,
        "check_suite": {"id": suite["databaseId"]} if suite is not None else None,
        "workflow_run_id": run["databaseId"] if run is not None else None,
        "details_url": node["detailsUrl"],
    }


def rollup_status_row(node: ghapi.RollupStatusContext) -> JsonObject:
    creator = node["creator"]
    login = None
    if creator is not None:
        login = creator["login"] + "[bot]" if creator["__typename"] == "Bot" else creator["login"]
    return {
        "context": node["context"],
        "state": node["state"].lower(),
        "created_at": node["createdAt"],
        "updated_at": node["updatedAt"],
        "target_url": node["targetUrl"],
        "creator": {"login": login} if login is not None else None,
    }


def required_app(app_id: int | None, slugs: dict[int, str]) -> str | None:
    if app_id is None:
        return None
    if app_id == ghapi.GITHUB_ACTIONS_APP_ID:
        return GITHUB_ACTIONS_SLUG
    return slugs.get(app_id, "app-id:" + str(app_id))


def check_receipts(value: JsonValue, path: str) -> ReceiptsBundle:
    bundle = as_object(value, "receipts " + path)
    schema = bundle.get("schema")
    if type(schema) is not int or schema != RECEIPTS_SCHEMA:
        raise CampaignError("receipts " + path + " has schema " + json.dumps(schema)
                            + "; this tool reads schema " + str(RECEIPTS_SCHEMA))
    for key in ("repo", "run_id", "head_sha", "branch", "transport", "fetched_at"):
        as_str(bundle.get(key), "receipts." + key)
    try:
        ghapi.parse(bundle.get("run"), ghapi.WorkflowRun, "receipts run")
        ghapi.parse(bundle.get("jobs"), ghapi.WorkflowJobs, "receipts jobs")
        ghapi.parse(bundle.get("rollup"), ghapi.StatusCheckRollup, "receipts rollup")
        ghapi.parse_list(bundle.get("rules"), ghapi.BranchRule, "receipts rules")
        ghapi.parse(bundle.get("protection"), ghapi.Branch, "receipts protection")
    except ghapi.GitHubError as error:
        raise CampaignError(path + ": " + str(error)) from error
    return cast(ReceiptsBundle, bundle)


def receipt_inputs(options: argparse.Namespace) -> ProviderInputs:
    dump_flags = [flag for flag in ("jobs", "attempt_jobs", "checks", "statuses", "total_jobs",
                                    "total_checks", "total_statuses") if getattr(options, flag) is not None]
    if dump_flags:
        raise CampaignError("--receipts already holds the provider data; drop "
                            + ", ".join("--" + flag.replace("_", "-") for flag in dump_flags))
    bundle = check_receipts(load_json(Path(options.receipts)), options.receipts)
    run = bundle["run"]
    if bundle["repo"] != options.repo or bundle["run_id"] != str(options.run_id) or str(run["id"]) != str(options.run_id):
        raise CampaignError("receipts describe " + bundle["repo"] + " run " + bundle["run_id"]
                            + ", not --repo " + options.repo + " --run-id " + str(options.run_id))
    if run["head_sha"] != options.head or bundle["head_sha"] != options.head:
        raise CampaignError("receipts ran " + run["head_sha"] + " but --head names " + options.head)
    try:
        required_checks = ghapi.required_checks(bundle["rules"], bundle["protection"])
    except ghapi.GitHubError as error:
        raise CampaignError(options.receipts + ": " + str(error)) from error
    jobs_page = bundle["jobs"]
    job_rows = [as_object(check_json_value(job, "receipts job"), "receipts job") for job in jobs_page["jobs"]]
    jobs, receipts, collections = collect_jobs(
        [{"label": options.receipts + " jobs", "rows": job_rows, "total": jobs_page["total_count"],
          "attempt_listing": False}], None)
    rollup = bundle["rollup"]
    checks: list[JsonObject] = []
    statuses: list[JsonObject] = []
    slugs: dict[int, str] = {}
    for node in rollup["nodes"]:
        if node["__typename"] == "CheckRun":
            suite = node["checkSuite"]
            app = suite["app"] if suite is not None else None
            if app is not None and app["databaseId"] is not None:
                slugs[app["databaseId"]] = app["slug"]
            checks.append(rollup_check_row(node, options.head))
        else:
            statuses.append(rollup_status_row(node))
    reject_duplicates("check_runs", checks)
    collections.append({"endpoint": "status_check_rollup", "scope": options.head, "total": rollup["total_count"],
                        "rows": len(rollup["nodes"]),
                        "complete": rollup["complete"] and len(rollup["nodes"]) == rollup["total_count"]})
    required = [(check["context"], required_app(check["app_id"], slugs)) for check in required_checks]
    if options.required is not None:
        if required:
            raise CampaignError("--required cannot replace required checks from GitHub")
        required = read_required_gates(Path(options.required))
    elif not required:
        raise CampaignError("no required checks are configured for " + bundle["branch"]
                            + "; pass --required with the campaign's gate policy")
    trigger = run["run_started_at"] if run["run_started_at"] is not None else run["created_at"]
    return ProviderInputs(jobs, receipts, collections, checks, statuses, required, trigger, run["run_attempt"])


def command_fetch(options: argparse.Namespace) -> int:
    try:
        client = ghapi.default_client()
        run = ghapi.workflow_run(client, options.repo, options.run_id)
        jobs = ghapi.workflow_jobs(client, options.repo, run["id"])
        rollup = ghapi.status_check_rollup(client, options.repo, run["head_sha"])
        branch = options.branch
        if branch is None:
            branch = ghapi.repository(client, options.repo)["default_branch"]
        rules = ghapi.branch_rules(client, options.repo, branch)
        protection = ghapi.branch(client, options.repo, branch)
    except ghapi.GitHubError as error:
        print("ci-campaign: fetch failed, nothing written: " + str(error), file=sys.stderr)
        return 1
    bundle: ReceiptsBundle = {
        "schema": RECEIPTS_SCHEMA,
        "repo": options.repo,
        "run_id": str(run["id"]),
        "head_sha": run["head_sha"],
        "branch": branch,
        "transport": client.transport.name,
        "fetched_at": utc_now(),
        "run": run,
        "jobs": jobs,
        "rollup": rollup,
        "rules": rules,
        "protection": protection,
    }
    write_json(Path(options.out), bundle)
    print(options.out)
    return 0


def gate_observation(
    source: str,
    app: str | None,
    identity: int | None,
    run_id: str | None,
    attempt: int | None,
    state: str,
    conclusion: JsonValue,
    started: JsonValue,
    completed: JsonValue,
) -> Observation:
    started_at = started if isinstance(started, str) else None
    finished_at = completed if isinstance(completed, str) else None
    return {
        "source": source,
        "app": app,
        "id": identity,
        "run_id": run_id,
        "attempt": attempt,
        "state": state,
        "conclusion": conclusion if isinstance(conclusion, str) else None,
        "started_at": started_at,
        "completed_at": finished_at,
        "duration_s": step_duration(started_at, finished_at),
    }


def is_terminal(item: Observation) -> bool:
    return item["state"] == "completed" and item["conclusion"] in TERMINAL


def observation_sort_key(item: Observation) -> tuple[str, str]:
    started = item["started_at"]
    completed = item["completed_at"]
    return (started if started is not None else "", completed if completed is not None else "")


def governing_observation(observations: list[Observation]) -> Observation | None:
    if len(observations) == 1:
        return observations[0]
    identified = [(item["id"], item) for item in observations if item["id"] is not None]
    if len(identified) == len(observations):
        return max(identified, key=lambda pair: pair[0])[1]
    if not all(is_terminal(item) for item in observations):
        return None
    return max(observations, key=observation_sort_key)


def observation_sequence(item: Observation) -> tuple[str, str]:
    sequence = "status" if item["source"] == "statuses" else "check"
    return sequence, str(item["app"])


def resolve_gate(observations: list[Observation]) -> tuple[str, Observation | None]:
    if not observations:
        return "unobserved", None
    groups: dict[tuple[str, str], list[Observation]] = {}
    for item in observations:
        groups.setdefault(observation_sequence(item), []).append(item)
    latest: list[Observation] = []
    for items in groups.values():
        governing = governing_observation(items)
        if governing is None:
            return "unresolved", None
        latest.append(governing)
    bad = [item for item in latest if is_terminal(item) and item["conclusion"] in TERMINAL_BAD]
    if bad:
        conclusion = bad[0]["conclusion"]
        return conclusion if isinstance(conclusion, str) else "failure", bad[0]
    if not all(is_terminal(item) for item in latest):
        return "running", None
    finished = [item for item in latest if isinstance(item["completed_at"], str)]
    via = max(finished, key=lambda item: str(item["completed_at"])) if finished else latest[-1]
    if all(item["conclusion"] == "skipped" for item in latest):
        return "skipped", via
    return "success", via


def item_identity(source: str, item: JsonObject) -> str:
    if source in ("jobs", "check_runs", "statuses") and item.get("id") is not None:
        return source + ":id:" + str(item["id"])
    return source + ":row:" + hashlib.sha256(
        json.dumps(item, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def reject_duplicates(source: str, items: list[JsonObject]) -> None:
    seen: dict[str, int] = {}
    for position, item in enumerate(items):
        identity = item_identity(source, item)
        if identity in seen:
            raise CampaignError(source + " row " + str(position) + " duplicates row "
                                + str(seen[identity]) + "; a repeated page is not a complete collection")
        seen[identity] = position


def reject_mixed_runs(head: str, jobs: list[JsonObject], checks: list[JsonObject]) -> None:
    observed: set[str] = set()
    for item in jobs + checks:
        sha = item.get("head_sha")
        if isinstance(sha, str) and sha != "":
            observed.add(sha)
    if len(observed) > 1:
        raise CampaignError("dumps span revisions " + ", ".join(sorted(observed))
                            + "; collect one revision per evidence file")
    if observed and head not in observed:
        raise CampaignError("dumps identify " + ", ".join(sorted(observed))
                            + " but --head names " + head)


def step_duration(started: JsonValue, completed: JsonValue) -> float | None:
    if not isinstance(started, str) or not isinstance(completed, str):
        return None
    try:
        return (parse_time(completed) - parse_time(started)).total_seconds()
    except ValueError:
        return None


def opt_str_field(owner: JsonObject, key: str) -> str | None:
    value = owner.get(key)
    return value if isinstance(value, str) else None


def req_bool_or_none(owner: JsonObject, key: str, what: str) -> bool | None:
    value = owner.get(key)
    if value is None:
        return None
    return as_bool(value, what + "." + key)


def req_float_dict(owner: JsonObject, key: str, what: str) -> dict[str, float]:
    raw = as_object(owner.get(key), what + "." + key)
    checked: dict[str, float] = {}
    for name, value in raw.items():
        if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
            raise CampaignError(what + "." + key + "." + name + " must be a finite number")
        checked[name] = float(value)
    return checked


def check_provider(value: JsonValue, label: str) -> ProviderIdentity:
    owner = as_object(value, label + ".provider")
    job_ids: list[int] = []
    for item in as_list(owner.get("job_ids"), label + ".provider.job_ids"):
        job_id = strict_int(item)
        if job_id is None:
            raise CampaignError(label + ".provider.job_ids must hold integers")
        job_ids.append(job_id)
    return {
        "repo": as_str(owner.get("repo"), label + ".provider.repo"),
        "run_id": as_str(owner.get("run_id"), label + ".provider.run_id"),
        "run_attempt": as_int(owner.get("run_attempt"), label + ".provider.run_attempt"),
        "head_sha": as_str(owner.get("head_sha"), label + ".provider.head_sha"),
        "created_at": as_str(owner.get("created_at"), label + ".provider.created_at"),
        "job_ids": job_ids,
    }


def check_collection(value: JsonValue, label: str) -> CollectionState:
    owner = as_object(value, label + " collection")
    total = owner.get("total")
    return {
        "endpoint": as_str(owner.get("endpoint"), label + ".collection.endpoint"),
        "scope": as_str(owner.get("scope"), label + ".collection.scope"),
        "total": None if total is None else as_int(total, label + ".collection.total"),
        "rows": as_int(owner.get("rows"), label + ".collection.rows"),
        "complete": as_bool(owner.get("complete"), label + ".collection.complete"),
    }


def check_observation(value: JsonValue) -> Observation:
    owner = as_object(value, "gate observation")
    duration = owner.get("duration_s")
    return {
        "source": as_str(owner.get("source"), "observation.source"),
        "app": opt_str_field(owner, "app"),
        "id": strict_int(owner.get("id")),
        "run_id": opt_str_field(owner, "run_id"),
        "attempt": strict_int(owner.get("attempt")),
        "state": as_str(owner.get("state"), "observation.state"),
        "conclusion": opt_str_field(owner, "conclusion"),
        "started_at": opt_str_field(owner, "started_at"),
        "completed_at": opt_str_field(owner, "completed_at"),
        "duration_s": float(duration) if isinstance(duration, (int, float)) and not isinstance(duration, bool) else None,
    }


def check_gate(name: str, value: JsonValue) -> GateState:
    owner = as_object(value, "gate " + name)
    completed = owner.get("completed_at")
    duration = owner.get("duration_s")
    return {
        "context": as_str(owner.get("context"), "gate.context"),
        "required_app": opt_str_field(owner, "required_app"),
        "state": as_str(owner.get("state"), "gate.state"),
        "observations": [check_observation(item) for item in as_list(owner.get("observations"), "gate.observations")],
        "attempts": as_int(owner.get("attempts"), "gate.attempts"),
        "completed_at": completed if isinstance(completed, str) else None,
        "duration_s": float(duration) if isinstance(duration, (int, float)) and not isinstance(duration, bool) else None,
        "via": opt_str_field(owner, "via"),
    }


def check_readiness(value: JsonValue) -> ReadinessState:
    owner = as_object(value, "evidence.readiness")
    return {
        "results_known": as_bool(owner.get("results_known"), "readiness.results_known"),
        "acceptable": as_bool(owner.get("acceptable"), "readiness.acceptable"),
        "completions_known": as_bool(owner.get("completions_known"), "readiness.completions_known"),
        "work_executed": req_bool_or_none(owner, "work_executed", "readiness"),
    }


def check_work(value: JsonValue, label: str) -> WorkState:
    owner = as_object(value, label + ".work")
    tests_raw = owner.get("tests")
    tests: TestsState | None = None
    if tests_raw is not None:
        tests_owner = as_object(tests_raw, label + ".work.tests")
        tests = {"count": as_int(tests_owner.get("count"), label + ".work.tests.count"),
                 "digest": as_str(tests_owner.get("digest"), label + ".work.tests.digest")}
    correctness_raw = owner.get("correctness")
    correctness: CorrectnessState | None = None
    if correctness_raw is not None:
        correctness_owner = as_object(correctness_raw, label + ".work.correctness")
        correctness = {"oracle": as_str(correctness_owner.get("oracle"), label + ".work.correctness.oracle"),
                       "passed": as_bool(correctness_owner.get("passed"), label + ".work.correctness.passed")}
    return {
        "expected": owner.get("expected"),
        "expected_digest": opt_str_field(owner, "expected_digest"),
        "missing": as_str_list(owner.get("missing"), label + ".work.missing"),
        "executed": req_bool_or_none(owner, "executed", label + ".work"),
        "tests": tests,
        "correctness": correctness,
    }


def receipt_problems(evidence: EvidenceRecord, label: str) -> list[str]:
    provider = evidence["provider"]
    problems: list[str] = []
    if provider["head_sha"] != evidence["head"]:
        problems.append("provider head " + provider["head_sha"] + " differs from evidence head " + evidence["head"])
    run_rows: list[JobReceipt] = []
    for position, row in enumerate(as_list(evidence["constituents"].get("jobs"), label + ".constituents.jobs")):
        job = as_object(row, label + ".constituents.jobs row")
        receipt = job_receipt(job, label + " constituent job " + str(position))
        if receipt["run_id"] == provider["run_id"]:
            run_rows.append(receipt)
    designated = [row for row in run_rows if row["run_attempt"] == provider["run_attempt"]]
    if not designated:
        return [*problems, "no retained job receipt belongs to run " + provider["run_id"]
                + " attempt " + str(provider["run_attempt"])]
    if any(row["run_attempt"] > provider["run_attempt"] for row in run_rows):
        problems.append("retained receipts show a later attempt of run " + provider["run_id"])
    if sorted(row["id"] for row in designated) != provider["job_ids"]:
        problems.append("provider job_ids differ from the retained job receipts")
    if {row["repo"] for row in designated} != {provider["repo"]}:
        problems.append("provider repo " + provider["repo"] + " differs from the retained job receipts")
    if {row["head_sha"] for row in designated} != {provider["head_sha"]}:
        problems.append("retained job receipts ran a different revision than " + provider["head_sha"])
    created = [row["created_at"] for row in designated if row["created_at"] is not None]
    if not created or min(created, key=parse_time) != provider["created_at"]:
        problems.append("provider created_at differs from the retained job receipts")
    return problems


def check_evidence(value: JsonValue, label: str) -> EvidenceRecord:
    owner = as_object(value, label)
    if owner.get("schema") != EVIDENCE_SCHEMA:
        raise CampaignError(label + " requires evidence schema " + str(EVIDENCE_SCHEMA)
                            + ", got " + str(owner.get("schema")) + "; recollect it with this collector")
    wall = owner.get("wall_s")
    if wall is not None and (isinstance(wall, bool) or not isinstance(wall, (int, float))):
        raise CampaignError(label + " wall_s is not a nonnegative duration")
    critical = owner.get("critical_gate")
    components = as_object(owner.get("components"), label + ".components")
    component_values: dict[str, float | None] = {}
    for name, entry in components.items():
        if entry is None:
            component_values[name] = None
        elif isinstance(entry, bool) or not isinstance(entry, (int, float)):
            raise CampaignError(label + ".components." + name + " is not a number")
        else:
            component_values[name] = float(entry)
    evidence: EvidenceRecord = {
        "schema": EVIDENCE_SCHEMA,
        "scenario": as_str(owner.get("scenario"), label + ".scenario"),
        "contract_digest": opt_str_field(owner, "contract_digest"),
        "trigger": as_str(owner.get("trigger"), label + ".trigger"),
        "head": as_str(owner.get("head"), label + ".head"),
        "base": opt_str_field(owner, "base"),
        "merge_revision": opt_str_field(owner, "merge_revision"),
        "runner_class": opt_str_field(owner, "runner_class"),
        "cache": owner.get("cache"),
        "coverage": owner.get("coverage"),
        "balancer": owner.get("balancer"),
        "selection": owner.get("selection"),
        "shards": owner.get("shards"),
        "provider": check_provider(owner.get("provider"), label),
        "collections": [check_collection(item, label)
                        for item in as_list(owner.get("collections"), label + ".collections")],
        "gates": {name: check_gate(name, item) for name, item in as_object(owner.get("gates"), label + ".gates").items()},
        "constituents": as_object(owner.get("constituents"), label + ".constituents"),
        "unobserved": as_str_list(owner.get("unobserved"), label + ".unobserved"),
        "failed": as_str_list(owner.get("failed"), label + ".failed"),
        "skipped": as_str_list(owner.get("skipped"), label + ".skipped"),
        "wall_s": float(wall) if isinstance(wall, (int, float)) else None,
        "critical_gate": critical if isinstance(critical, str) else None,
        "components": component_values,
        "component_notes": as_str_list(owner.get("component_notes"), label + ".component_notes"),
        "metrics": req_float_dict(owner, "metrics", label),
        "work": check_work(owner.get("work"), label),
        "complete_run": as_bool(owner.get("complete_run"), label + ".complete_run"),
        "readiness": check_readiness(owner.get("readiness")),
        "collected_at": as_str(owner.get("collected_at"), label + ".collected_at"),
    }
    problems = receipt_problems(evidence, label)
    if problems:
        raise CampaignError(label + " provider identity does not match its receipts: " + "; ".join(problems))
    return evidence


def summarize_step(step: JsonValue) -> JsonObject:
    record = as_object(step, "step")
    return {
        "name": opt_str_field(record, "name"),
        "conclusion": opt_str_field(record, "conclusion"),
        "duration_s": step_duration(record.get("started_at"), record.get("completed_at")),
    }


def summarize_job(job: JsonObject, receipt: JobReceipt) -> JsonObject:
    raw_steps = job.get("steps")
    steps = raw_steps if isinstance(raw_steps, list) else []
    summarized_steps: list[JsonValue] = [summarize_step(step) for step in steps]
    return {
        "id": receipt["id"],
        "run_id": int(receipt["run_id"]),
        "run_attempt": receipt["run_attempt"],
        "run_url": opt_str_field(job, "run_url"),
        "head_sha": receipt["head_sha"],
        "name": receipt["name"],
        "conclusion": receipt["conclusion"],
        "status": receipt["status"],
        "created_at": receipt["created_at"],
        "started_at": receipt["started_at"],
        "completed_at": receipt["completed_at"],
        "duration_s": step_duration(receipt["started_at"], receipt["completed_at"]),
        "labels": job.get("labels"),
        "steps": summarized_steps,
    }


def summarize_check(run: JsonObject) -> JsonObject:
    raw_app = run.get("app")
    app = raw_app if isinstance(raw_app, dict) else {}
    return {
        "id": strict_int(run.get("id")),
        "head_sha": opt_str_field(run, "head_sha"),
        "name": opt_str_field(run, "name"),
        "app": opt_str_field(app, "slug"),
        "conclusion": opt_str_field(run, "conclusion"),
        "state": opt_str_field(run, "status"),
        "started_at": opt_str_field(run, "started_at"),
        "completed_at": opt_str_field(run, "completed_at"),
        "duration_s": step_duration(run.get("started_at"), run.get("completed_at")),
    }


def json_digest(value: JsonValue) -> str:
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


class ExpectedJob(TypedDict):
    match: str
    instances: int


GLOB_CHARS = ("*", "?", "[")


def expected_job(item: JsonValue, where: str) -> ExpectedJob:
    if isinstance(item, str):
        if any(char in item for char in GLOB_CHARS):
            raise CampaignError(where + " " + json.dumps(item) + " is a job family; write {\"match\": "
                                + json.dumps(item) + ", \"instances\": N} so every expected instance is counted")
        return {"match": item, "instances": 1}
    family = as_object(item, where)
    unknown = sorted(set(family) - {"match", "instances"})
    if unknown:
        raise CampaignError(where + " has unknown keys: " + ", ".join(unknown))
    instances = as_int(family.get("instances"), where + ".instances")
    if instances < 1:
        raise CampaignError(where + ".instances must be at least 1")
    return {"match": as_str(family.get("match"), where + ".match"), "instances": instances}


def expected_alternatives(spec: JsonObject) -> list[list[ExpectedJob]]:
    groups: list[list[ExpectedJob]] = []
    for position, item in enumerate(as_list(spec.get("jobs"), "--expected-work.jobs")):
        where = "--expected-work.jobs entry " + str(position)
        if isinstance(item, list):
            if not item:
                raise CampaignError(where + " names no job")
            groups.append([expected_job(choice, where + " alternative " + str(index))
                           for index, choice in enumerate(item)])
        else:
            groups.append([expected_job(item, where)])
    if not groups:
        raise CampaignError("--expected-work must name at least one expected job")
    return groups


def coverage_gap(expected: ExpectedJob, designated: list[JobReceipt]) -> str | None:
    matching = sorted((receipt for receipt in designated if fnmatch.fnmatchcase(receipt["name"], expected["match"])),
                      key=lambda receipt: receipt["name"])
    unsuccessful = [receipt["name"] + " " + str(receipt["conclusion"] or receipt["status"] or "unknown")
                    for receipt in matching if receipt["conclusion"] != "success"]
    if len(matching) == expected["instances"] and not unsuccessful:
        return None
    gap = expected["match"] + ": " + str(len(matching) - len(unsuccessful)) + " of " + str(expected["instances"]) + \
        " expected instances succeeded"
    if len(matching) != expected["instances"]:
        gap += " (" + str(len(matching)) + " matching jobs)"
    if unsuccessful:
        gap += " (" + ", ".join(unsuccessful) + ")"
    return gap


def assess_work(options: argparse.Namespace, designated: list[JobReceipt], unobserved: list[str]) -> WorkState:
    work: WorkState = {"expected": None, "expected_digest": None, "missing": [], "executed": None,
                       "tests": None, "correctness": None}
    if options.expected_work:
        spec = as_object(load_json(Path(options.expected_work)), "--expected-work")
        missing: list[str] = []
        for group in expected_alternatives(spec):
            gaps = [coverage_gap(choice, designated) for choice in group]
            if all(gap is not None for gap in gaps):
                missing.append(" | ".join(gap for gap in gaps if gap is not None))
        work["expected"] = spec
        work["expected_digest"] = json_digest(spec)
        work["missing"] = missing
        if not missing:
            work["executed"] = True
        elif not unobserved:
            work["executed"] = False
    if options.executed_tests:
        tests = sorted(set(as_str_list(load_json(Path(options.executed_tests)), "--executed-tests")))
        if not tests:
            raise CampaignError("--executed-tests names no test")
        tests_json: list[JsonValue] = list(tests)
        work["tests"] = {"count": len(tests), "digest": json_digest(tests_json)}
    if options.correctness:
        oracle = as_object(load_json(Path(options.correctness)), "--correctness")
        work["correctness"] = {"oracle": as_str(oracle.get("oracle"), "--correctness.oracle"),
                               "passed": as_bool(oracle.get("passed"), "--correctness.passed")}
    return work


def command_collect(options: argparse.Namespace) -> int:
    if not options.repo or not options.run_id or not options.head:
        raise CampaignError("collect requires --repo, --run-id, and --head provider selectors")
    inputs = receipt_inputs(options) if options.receipts is not None else dump_inputs(options)
    jobs, receipts, collections = inputs.jobs, inputs.receipts, inputs.collections
    checks, statuses, required_entries = inputs.checks, inputs.statuses, inputs.required
    if not required_entries:
        raise CampaignError("no required checks define this run's gates; a run with no gates cannot be complete")
    reject_mixed_runs(options.head, jobs, checks)
    provider = designate_run(receipts, options.repo, str(options.run_id), options.run_attempt, options.head)
    if inputs.latest_attempt is not None and provider["run_attempt"] != inputs.latest_attempt:
        raise CampaignError("the run receipt names attempt " + str(inputs.latest_attempt) + " but the jobs reach attempt "
                            + str(provider["run_attempt"]) + "; refetch the run")
    trigger_text = options.trigger if options.trigger is not None else inputs.trigger
    if trigger_text is None:
        raise CampaignError("collect from dumps requires --trigger")
    trigger = parse_time(trigger_text)
    if trigger > parse_time(provider["created_at"]):
        raise CampaignError("trigger " + trigger_text + " is after run " + provider["run_id"]
                            + " created its first job at " + provider["created_at"])
    job_ids = {receipt["id"] for receipt in receipts}
    receipts_by_name: dict[str, list[JobReceipt]] = {}
    for receipt in receipts:
        receipts_by_name.setdefault(receipt["name"], []).append(receipt)
    checks_by_gate: dict[tuple[str, str], list[JsonObject]] = {}
    for run in checks:
        raw_app = run.get("app")
        app_object = raw_app if isinstance(raw_app, dict) else {}
        checks_by_gate.setdefault((str(run.get("name")), str(app_object.get("slug"))), []).append(run)
    statuses_by_context: dict[str, list[JsonObject]] = {}
    for status in statuses:
        statuses_by_context.setdefault(str(status.get("context")), []).append(status)
    contexts = [context for context, _ in required_entries]
    gates: dict[str, GateState] = {}
    for context, app in required_entries:
        key = context if contexts.count(context) == 1 else context + " [" + str(app) + "]"
        observations: list[Observation] = []
        if app is None or app == GITHUB_ACTIONS_SLUG:
            for receipt in receipts_by_name.get(context, []):
                observations.append(
                    gate_observation(
                        "actions", "github-actions", receipt["id"], receipt["run_id"], receipt["run_attempt"],
                        receipt["status"] or "completed", receipt["conclusion"],
                        receipt["started_at"], receipt["completed_at"],
                    )
                )
        for (name, slug), runs in checks_by_gate.items():
            if name != context:
                continue
            if app is not None and slug != app:
                continue
            for run in runs:
                identity = strict_int(run.get("id"))
                if slug == "github-actions" and identity is not None and identity in job_ids:
                    continue
                observations.append(
                    gate_observation(
                        "check-runs", slug, identity, None, None, str(run.get("status", "completed")),
                        run.get("conclusion"), run.get("started_at"), run.get("completed_at"),
                    )
                )
        for status in statuses_by_context.get(context, []):
            raw_creator = status.get("creator")
            creator_record = raw_creator if isinstance(raw_creator, dict) else {}
            creator = creator_record.get("login")
            creator_name = creator if isinstance(creator, str) else None
            if app not in (None, "github-actions"):
                continue
            if app == "github-actions" and creator_name != "github-actions[bot]":
                continue
            state = str(status.get("state"))
            conclusion = {"success": "success", "failure": "failure", "error": "failure",
                          "pending": None, "expected": None}.get(state, state)
            finished = conclusion in TERMINAL
            status_completed = status.get("updated_at") if finished else None
            observations.append(
                gate_observation(
                    "statuses", creator_name, strict_int(status.get("id")), None, None,
                    "completed" if finished else "queued", conclusion,
                    status.get("created_at"), status_completed,
                )
            )
        state, via = resolve_gate(observations)
        gates[key] = {
            "context": context,
            "required_app": app,
            "state": state,
            "observations": observations,
            "attempts": len(observations),
            "completed_at": via["completed_at"] if via is not None else None,
            "duration_s": via["duration_s"] if via is not None else None,
            "via": via["source"] if via is not None else None,
        }
    unobserved = sorted(name for name, gate in gates.items() if gate["state"] in ("unobserved", "running", "unresolved"))
    failed = sorted(name for name, gate in gates.items() if gate["state"] in TERMINAL_BAD)
    skipped = sorted(name for name, gate in gates.items() if gate["state"] == "skipped")
    designated = [receipt for receipt in receipts
                  if receipt["run_id"] == provider["run_id"] and receipt["run_attempt"] == provider["run_attempt"]]
    work = assess_work(options, designated, unobserved)
    results_known = not unobserved and all(collection["complete"] for collection in collections)
    acceptable = not unobserved and all(gate["state"] in TERMINAL_OK for gate in gates.values())
    completions_known = not unobserved and all(gate["completed_at"] is not None for gate in gates.values())
    complete_run = results_known and acceptable and completions_known
    wall_s: float | None = None
    critical_gate: str | None = None
    if not unobserved and gates:
        finished = [gate["completed_at"] for gate in gates.values() if gate["completed_at"] is not None]
        latest = max(finished, default=None)
        if latest is not None:
            wall_s = (parse_time(latest) - trigger).total_seconds()
            critical_gate = max(gates, key=lambda name: gate_completed_at(gates[name]))
    components: dict[str, float | None] = {
        "queue_s": None,
        "runner_wait_s": None,
        "setup_s": None,
        "execution_s": None,
        "downstream_s": None,
    }
    component_notes = [
        "components stay null where the provider dump does not expose them;",
        "pass --components with caller-derived values to fill them in.",
    ]
    if options.components:
        override = load_json(Path(options.components))
        if not isinstance(override, dict):
            raise CampaignError("--components must be a JSON object")
        for name in components:
            if name not in override:
                continue
            value = override[name]
            if isinstance(value, bool) or not isinstance(value, (int, float)):
                raise CampaignError("--components." + name + " is not a number")
            components[name] = float(value)
    job_rows: list[JsonValue] = [summarize_job(job, receipt) for job, receipt in zip(jobs, receipts, strict=True)]
    skipped_rows: list[JsonValue] = list(sorted({receipt["name"] for receipt in designated
                                                 if receipt["conclusion"] == "skipped"}))
    check_rows: list[JsonValue] = [summarize_check(run) for run in checks]
    constituents: JsonObject = {
        "jobs": job_rows,
        "skipped_jobs": skipped_rows,
        "check_runs": check_rows,
    }
    extra_metrics: dict[str, float] = {}
    if options.metrics:
        extra_raw = load_json(Path(options.metrics))
        if not isinstance(extra_raw, dict):
            raise CampaignError("--metrics must be a JSON object")
        if "wall_s" in extra_raw:
            raise CampaignError("wall_s is a provider-derived metric and cannot be overridden by --metrics")
        for name, value in extra_raw.items():
            if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
                raise CampaignError("--metrics value for " + name + " is not a finite number")
            extra_metrics[name] = float(value)
    metrics: dict[str, float] = dict(extra_metrics)
    if wall_s is not None:
        metrics["wall_s"] = wall_s
    evidence: EvidenceRecord = {
        "schema": EVIDENCE_SCHEMA,
        "scenario": options.scenario,
        "contract_digest": options.contract_digest,
        "trigger": trigger_text,
        "head": options.head,
        "base": options.base,
        "merge_revision": options.merge_revision,
        "runner_class": options.runner_class,
        "cache": options.cache,
        "coverage": options.coverage,
        "balancer": options.balancer,
        "selection": options.selection,
        "shards": options.shards,
        "provider": provider,
        "collections": collections,
        "gates": gates,
        "constituents": constituents,
        "unobserved": unobserved,
        "failed": failed,
        "skipped": skipped,
        "wall_s": wall_s,
        "critical_gate": critical_gate,
        "components": components,
        "component_notes": component_notes,
        "metrics": metrics,
        "work": work,
        "complete_run": complete_run,
        "readiness": {
            "results_known": results_known,
            "acceptable": acceptable,
            "completions_known": completions_known,
            "work_executed": work["executed"],
        },
        "collected_at": utc_now(),
    }
    write_json(Path(options.out), evidence)
    print(options.out)
    return 0


def gate_completed_at(gate: GateState) -> str:
    completed = gate["completed_at"]
    return completed if completed is not None else ""


def sample_problems(label: str, evidence: EvidenceRecord) -> list[str]:
    problems: list[str] = []
    for field, value in (("scenario", evidence["scenario"]), ("head", evidence["head"]),
                         ("contract_digest", evidence["contract_digest"]),
                         ("runner_class", evidence["runner_class"])):
        if value is None or value == "":
            problems.append(label + " is missing required provenance: " + field)
    for collection in evidence["collections"]:
        if not collection["complete"]:
            problems.append(label + " " + collection["endpoint"] + " collection for "
                            + collection["scope"] + " is incomplete")
    if not evidence["gates"]:
        problems.append(label + " has no required gates; a run with no gates cannot be complete")
    for gate in evidence["unobserved"]:
        problems.append(label + " gate " + gate + " has no governing terminal observation")
    for gate in evidence["failed"]:
        problems.append(label + " gate " + gate + " failed")
    readiness = evidence["readiness"]
    for field in ("results_known", "acceptable", "completions_known"):
        if readiness[field] is not True:
            problems.append(label + " " + field + " is not established")
    if evidence["complete_run"] is not True:
        problems.append(label + " is not a complete run")
    wall = evidence["wall_s"]
    if wall is None or wall < 0:
        problems.append(label + " wall_s is not a nonnegative duration")
    executed = evidence["work"]["executed"]
    if executed is None:
        problems.append(label + " workload execution is unknown; collect with --expected-work")
    elif executed is False:
        problems.append(label + " expected work did not execute: " + ", ".join(evidence["work"]["missing"]))
    return problems


SHARED_FIELDS = ("scenario", "contract_digest", "runner_class", "provider.repo", "work.expected_digest", "gate_policy")


def shared_value(evidence: EvidenceRecord, field: str) -> JsonValue:
    if field == "scenario":
        return evidence["scenario"]
    if field == "contract_digest":
        return evidence["contract_digest"]
    if field == "runner_class":
        return evidence["runner_class"]
    if field == "provider.repo":
        return evidence["provider"]["repo"]
    if field == "work.expected_digest":
        return evidence["work"]["expected_digest"]
    if field == "gate_policy":
        return [{"context": item["context"], "app": item["app"]} for item in gate_policy(evidence)]
    raise CampaignError("unknown shared field: " + field)


def descriptor_value(evidence: EvidenceRecord, field: str) -> JsonValue:
    if field == "selection":
        return evidence["selection"]
    if field == "coverage":
        return evidence["coverage"]
    if field == "balancer":
        return evidence["balancer"]
    if field == "shards":
        return evidence["shards"]
    if field == "cache":
        return evidence["cache"]
    raise CampaignError("unknown treatment field: " + field)


Sample: TypeAlias = tuple[str, EvidenceRecord]


def distinct(samples: list[Sample], value: Callable[[EvidenceRecord], JsonValue]) -> list[str]:
    return sorted({json.dumps(value(evidence), sort_keys=True) for _, evidence in samples})


def comparable_problems(baselines: list[Sample], candidates: list[Sample], allowed: set[str]) -> list[tuple[str, str]]:
    everything = baselines + candidates
    found: list[tuple[str, str]] = []
    for field in SHARED_FIELDS:
        values = distinct(everything, lambda evidence, name=field: shared_value(evidence, name))
        if len(values) > 1:
            found.append((field, "samples differ in " + field + ": " + ", ".join(values)))
    treated: set[str] = set()
    for field in DESCRIPTORS:
        for side, samples in (("baseline", baselines), ("candidate", candidates)):
            if len(distinct(samples, lambda evidence, name=field: descriptor_value(evidence, name))) > 1:
                found.append((field, side + " samples differ in " + field + "; a descriptor stays fixed within a side"))
        if len(distinct(everything, lambda evidence, name=field: descriptor_value(evidence, name))) > 1:
            if field in allowed:
                treated.add(field)
            else:
                found.append((field, "baseline and candidate differ in " + field
                              + "; declare it as a treatment or keep it fixed"))
    if "shards" in treated:
        tests = [evidence["work"]["tests"] for _, evidence in everything]
        if any(item is None for item in tests):
            found.append(("shards", "a shards treatment needs executed test identities (--executed-tests) on every sample"))
        elif len({item["digest"] for item in tests if item is not None}) > 1:
            found.append(("shards", "sharded samples executed different test sets"))
    if "selection" in treated:
        for label, evidence in candidates:
            correctness = evidence["work"]["correctness"]
            if correctness is None or correctness["passed"] is not True:
                found.append(("selection", label + " lacks a passing correctness oracle (--correctness) "
                              "for the selection treatment"))
    owners: dict[str, str] = {}
    for label, evidence in everything:
        key = observation_key(evidence["provider"])
        if key in owners:
            found.append(("observation", label + " and " + owners[key] + " are the same provider execution " + key))
        else:
            owners[key] = label
    return found


def checked_evidence(label: str, path: Path) -> tuple[EvidenceRecord | None, list[str]]:
    try:
        return check_evidence(load_json(path), label), []
    except CampaignError as error:
        return None, [str(error)]


def command_compare(options: argparse.Namespace) -> int:
    allowed = set(options.allow_differing or [])
    baseline, baseline_problems = checked_evidence("baseline", Path(options.baseline))
    candidate, candidate_problems = checked_evidence("candidate", Path(options.candidate))
    incomplete = baseline_problems + candidate_problems
    differing: list[tuple[str, str]] = []
    if baseline is not None and candidate is not None:
        incomplete = incomplete + sample_problems("baseline", baseline) + sample_problems("candidate", candidate)
        differing = comparable_problems([("baseline", baseline)], [("candidate", candidate)], allowed)
    if differing or incomplete or baseline is None or candidate is None:
        report = {"comparable": False,
                  "differing": sorted({field for field, _ in differing}),
                  "problems": [message for _, message in differing],
                  "incomplete": sorted(incomplete)}
        if options.out:
            write_json(Path(options.out), report)
        print(json.dumps(report, indent=2))
        return 1
    base_wall = baseline["wall_s"]
    cand_wall = candidate["wall_s"]
    if base_wall is None or cand_wall is None:
        raise CampaignError("eligible evidence lacks wall_s")
    gate_deltas: dict[str, float] = {}
    for name, base_gate in baseline["gates"].items():
        cand_gate = candidate["gates"].get(name)
        if cand_gate is None:
            continue
        if base_gate["duration_s"] is not None and cand_gate["duration_s"] is not None:
            gate_deltas[name] = cand_gate["duration_s"] - base_gate["duration_s"]
    unrecorded = sorted({field for evidence in (baseline, candidate) for field in DESCRIPTORS
                         if descriptor_value(evidence, field) is None} - allowed)
    comparable = {
        "comparable": True,
        "baseline_wall_s": base_wall,
        "candidate_wall_s": cand_wall,
        "delta_s": cand_wall - base_wall,
        "relative": (cand_wall - base_wall) / abs(base_wall) if base_wall else None,
        "critical_gate": {"baseline": baseline["critical_gate"], "candidate": candidate["critical_gate"]},
        "gate_deltas_s": gate_deltas,
        "unrecorded_descriptors": unrecorded,
    }
    if options.out:
        write_json(Path(options.out), comparable)
    print(json.dumps(comparable, indent=2))
    return 0


class OpenAttemptRun(TypedDict):
    run_id: str
    side: str
    phase: str
    state: str
    observation: str
    branch: str | None
    head: str | None


class OpenAttemptSummary(TypedDict):
    attempt: int
    status: str
    lineage: str
    base: str
    candidate: str
    runs: list[OpenAttemptRun]


class ExperimentSummary(TypedDict):
    disposition: str
    accepted: str
    attempts: int
    last_result: str | None
    open_attempts: list[OpenAttemptSummary]
    budget: BudgetState
    over_budget: bool


def summarize_run(run: RunRecord, branches: dict[str, BranchRecord]) -> OpenAttemptRun:
    branch = run.get("branch")
    head: str | None = None
    if branch is not None:
        known = branches.get(branch)
        if known is not None:
            head = known["head"]
    return {"run_id": run["run_id"], "side": run["side"], "phase": run["phase"], "state": run["state"],
            "observation": run["observation"], "branch": branch, "head": head}


def summarize_experiment(entry: ExperimentRecord) -> ExperimentSummary:
    last_result: str | None = None
    for attempt in reversed(entry["attempts"]):
        decision = attempt.get("decision")
        if decision is not None:
            last_result = decision["result"]
            break
    open_attempts: list[OpenAttemptSummary] = []
    for item in entry["attempts"]:
        if item["status"] in CLOSED:
            continue
        open_attempts.append({
            "attempt": item["attempt"],
            "status": item["status"],
            "lineage": item["lineage"]["status"],
            "base": item["base_revision"],
            "candidate": item["candidate_revision"],
            "runs": [summarize_run(run, entry["branches"]) for run in item["runs"]],
        })
    spent = entry["budget"]["spent_runs"]
    return {
        "disposition": entry["disposition"],
        "accepted": entry["accepted"]["revision"],
        "attempts": len(entry["attempts"]),
        "last_result": last_result,
        "open_attempts": open_attempts,
        "budget": entry["budget"],
        "over_budget": spent > entry["budget"]["runs"],
    }


def command_status(options: argparse.Namespace) -> int:
    record = load_record(Path(options.record))
    summary = {
        "campaign": record["campaign"],
        "objective": record["objective"],
        "experiments": {
            name: summarize_experiment(entry) for name, entry in record["experiments"].items()
        },
        "combinations": [
            {
                "into": item["into"],
                "composition_of": [source["experiment"] for source in item["composition_of"]],
                "status": item["status"],
            }
            for item in record["combinations"]
        ],
        "updated_at": record["updated_at"],
    }
    print(json.dumps(summary, indent=2))
    return 0


def command_context(options: argparse.Namespace) -> int:
    record = load_record(Path(options.record))
    lines = [
        "campaign " + record["campaign"] + ": " + record["objective"],
        "record: " + options.record,
    ]
    for name, entry in record["experiments"].items():
        summary = summarize_experiment(entry)
        last = summary["last_result"]
        lines.append(
            "experiment " + name + ": " + summary["disposition"]
            + ", accepted " + summary["accepted"][:12]
            + ", attempts " + str(summary["attempts"])
            + ", last " + (last if last is not None else "none")
            + ", budget " + str(summary["budget"]["spent_runs"]) + "/" + str(summary["budget"]["runs"])
            + (", OVER BUDGET" if summary["over_budget"] else "")
        )
        for attempt in summary["open_attempts"]:
            lines.append(
                "  attempt " + str(attempt["attempt"]) + " " + attempt["status"]
                + ": base " + attempt["base"][:12] + " candidate " + attempt["candidate"][:12]
                + ", lineage " + attempt["lineage"]
            )
            for run in attempt["runs"]:
                handle = (run["run_id"] + " (" + run["side"] + ", " + run["phase"] + ", " + run["state"]
                          + ") provider " + run["observation"])
                if run["branch"] is not None:
                    head = run["head"] if run["head"] is not None else "unknown"
                    handle += " on branch " + run["branch"] + "@" + head[:12]
                lines.append("    run " + handle)
        for branch_name, branch in entry["branches"].items():
            pull = branch.get("pull_request")
            if pull is not None and pull.get("number") is not None:
                repo = pull.get("repo")
                trunk = pull.get("stack_trunk")
                registered = pull.get("stack_registered")
                lines.append(
                    "  branch " + branch_name + " PR #" + str(pull["number"])
                    + " in " + (repo if repo is not None else "unknown repo")
                    + " head " + branch["head"][:12]
                    + (" frozen" if branch["frozen"] else "")
                    + (" stack trunk " + trunk if trunk is not None else "")
                    + (" (native stack)" if registered is True
                       else " (plain chain)" if registered is False else "")
                )
    for item in record["combinations"]:
        lines.append(
            "combination into " + item["into"] + " from "
            + "+".join(source["experiment"] for source in item["composition_of"])
            + ": " + item["status"]
            + (", remeasure before trusting it" if item["needs_remeasure"] else ", confirmed")
            + " candidate " + item["candidate_revision"][:12]
        )
    lines.append("next: refresh pending runs from their provider handles, reconcile branches and PRs, "
                 "then dispatch only what is missing.")
    print("\n".join(lines))
    return 0


class CampaignParser(argparse.ArgumentParser):
    def error(self, message: str) -> NoReturn:
        super().error(message + f". See {self.prog} -h.")


class CampaignHelp(argparse.RawDescriptionHelpFormatter, argparse.ArgumentDefaultsHelpFormatter):
    pass


def version_text() -> str:
    return VERSION + "\n\n" + FOOTER if sys.stdout.isatty() else VERSION


def command_version(_options: argparse.Namespace) -> int:
    print(version_text())
    return 0


def campaign_commands() -> tuple[CampaignParser, Mapping[str, argparse.ArgumentParser]]:
    parser = CampaignParser(
        prog="ci-campaign", allow_abbrev=False,
        description="Collect GitHub Actions evidence and track CI experiments. Exit 0 for a completed command "
        "(inspect the verdict), 1 for a negative verdict or failed operation, and 2 for invalid input. "
        "SIGINT, SIGTERM, SIGHUP, and SIGQUIT stop the current operation and preserve committed files "
        "(130 or 143 in a shell). A second signal can interrupt cleanup.",
    )
    parser.add_argument("--version", action="store_true", help="print the source version")
    sub = parser.add_subparsers(dest="command", metavar="COMMAND")

    def command(name: str, description: str, example: str, details: str = "") -> argparse.ArgumentParser:
        epilog = f"Example: ci-campaign {name}" + (f" {example}" if example else "")
        if details:
            epilog += "\n" + details
        page = sub.add_parser(name, description=description, epilog=epilog,
                              formatter_class=CampaignHelp, allow_abbrev=False, add_help=False)
        page.add_argument("-h", "--help", action="help", help=argparse.SUPPRESS)
        return page

    init = command("init", "Create a campaign record.",
                   "--record campaign.json --campaign pr-ci --objective 'Shorten PR CI'")
    init.add_argument("--record", required=True, help="path to the campaign record")
    init.add_argument("--campaign", required=True, help="campaign name")
    init.add_argument("--objective", required=True, help="pipeline outcome to improve")
    init.add_argument("--force", action="store_true", help="replace an existing campaign record")
    init.set_defaults(function=command_init)

    add = command("add-experiment", "Register an experiment family.",
                   "--record campaign.json --id cache --hypothesis 'Restore dependencies' --mechanism 'Skip repeated downloads' --scenario pr --baseline aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    add.add_argument("--record", required=True, help="path to the campaign record")
    add.add_argument("--id", required=True, help="experiment ID")
    add.add_argument("--hypothesis", required=True, help="change and improvement you expect")
    add.add_argument("--mechanism", required=True, help="work that should disappear or overlap")
    add.add_argument("--scenario", required=True, help="workload scenario name")
    add.add_argument("--baseline", required=True, help="starting revision")
    add.add_argument("--contract-digest", default=None, help="identity of the evaluation contract")
    add.add_argument("--owner", default=None, help="experiment owner")
    add.add_argument("--budget-runs", type=int, default=10, help="maximum planned provider runs")
    add.add_argument("--owned-paths", default=None, help="comma-separated paths reserved for the experiment")
    add.add_argument("--shared-resources", default=None, help="comma-separated shared resources to coordinate")
    add.add_argument("--depends-on", default=None, help="comma-separated prerequisite experiment IDs")
    add.add_argument("--competes-with", default=None, help="comma-separated alternative experiment IDs")
    add.set_defaults(function=command_add_experiment)

    branch = command("set-branch", "Record a branch composition.",
                   "--record campaign.json --experiment cache --name ci/cache --base aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --head bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    branch.add_argument("--record", required=True, help="path to the campaign record")
    branch.add_argument("--experiment", required=True, help="experiment ID")
    branch.add_argument("--name", required=True, help="branch name")
    branch.add_argument("--base", required=True, help="base revision")
    branch.add_argument("--head", required=True, help="head commit SHA")
    branch.add_argument("--pr", type=int, default=None, help="pull request number")
    branch.add_argument("--repo-url", default=None, help="repository URL for the pull request")
    branch.add_argument("--parent", default=None, help="direct parent in the stack")
    branch.add_argument("--merge-revision", default=None, help="revision produced by merging head with base")
    branch.add_argument("--stack-trunk", default=None, help="trunk of the pull request stack")
    branch.add_argument("--stack-registered", choices=["true", "false", "unknown"], default=None, help="whether the provider registered the stack")
    branch.add_argument("--frozen", choices=["true", "false"], default=None, help="whether the branch composition is frozen")
    branch.add_argument("--clear-pull-request", action="store_true", help="drop recorded PR and stack metadata")
    branch.set_defaults(function=command_set_branch)

    propose = command("propose", "Propose a candidate against the accepted revision.",
                   "--record campaign.json --experiment cache --repo . --base-rev aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --candidate-rev bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    propose.add_argument("--record", required=True, help="path to the campaign record")
    propose.add_argument("--experiment", required=True, help="experiment ID")
    propose.add_argument("--candidate-rev", required=True, help="candidate commit SHA")
    propose.add_argument("--base-rev", required=True, help="revision the candidate was developed against")
    propose.add_argument("--hypothesis", default=None, help="change and improvement you expect")
    propose.add_argument("--patch", default=None, help="candidate patch identity")
    propose.add_argument("--treatment", action="append", default=None, help="workload dimension the experiment deliberately changes (repeatable)")
    propose.add_argument("--repo", default=None, help="worktree for read-only lineage checks")
    propose.add_argument("--as-branch", default=None, help="new independent experiment ID for a stale proposal")
    propose.set_defaults(function=command_propose)

    record_run = command("record-run", "Attach provider evidence to an attempt.",
                   "--record campaign.json --experiment cache --attempt 1 --run-id candidate-1 --side candidate --evidence evidence.json")
    record_run.add_argument("--record", required=True, help="path to the campaign record")
    record_run.add_argument("--experiment", required=True, help="experiment ID")
    record_run.add_argument("--attempt", type=int, required=True, help="campaign attempt number")
    record_run.add_argument("--run-id", required=True, help="campaign label for this execution")
    record_run.add_argument("--side", required=True, help="baseline or candidate")
    record_run.add_argument("--evidence", required=True, help="normalized evidence JSON file")
    record_run.add_argument("--branch", default=None, help="recorded branch for this execution")
    record_run.add_argument("--conclusion", default=None, help="recorded provider conclusion")
    record_run.set_defaults(function=command_record_run)

    decide = command("decide", "Decide an attempt from recorded runs.",
                   "--record campaign.json --experiment cache --attempt 1")
    decide.add_argument("--record", required=True, help="path to the campaign record")
    decide.add_argument("--experiment", required=True, help="experiment ID")
    decide.add_argument("--attempt", type=int, required=True, help="campaign attempt number")
    decide.add_argument("--plan", choices=["screening", "confirmation"], default="screening", help="decision phase")
    decide.add_argument("--metric", default="wall_s", help="metric key to compare")
    decide.add_argument("--kind", choices=["wall_time", "exact"], default="wall_time", help="statistical timing comparison or exact comparison")
    decide.add_argument("--direction", choices=["min", "max"], default="min", help="which direction improves the metric")
    decide.add_argument("--improvement-rel", type=float, default=0.05, help="minimum relative improvement")
    decide.add_argument("--improvement-abs", type=float, default=0.0, help="minimum absolute improvement")
    decide.add_argument("--equivalence-rel", type=float, default=0.0, help="relative equivalence margin")
    decide.set_defaults(function=command_decide)

    confirm = command("register-confirmation", "Register a fresh confirmation plan.",
                   "--record campaign.json --experiment cache --attempt 1 --samples 3")
    confirm.add_argument("--record", required=True, help="path to the campaign record")
    confirm.add_argument("--experiment", required=True, help="experiment ID")
    confirm.add_argument("--attempt", type=int, required=True, help="campaign attempt number")
    confirm.add_argument("--metric", default="wall_s", help="metric key to compare")
    confirm.add_argument("--kind", choices=["wall_time", "exact"], default="wall_time", help="statistical timing comparison or exact comparison")
    confirm.add_argument("--direction", choices=["min", "max"], default="min", help="which direction improves the metric")
    confirm.add_argument("--improvement-rel", type=float, default=0.05, help="minimum relative improvement")
    confirm.add_argument("--improvement-abs", type=float, default=0.0, help="minimum absolute improvement")
    confirm.add_argument("--equivalence-rel", type=float, default=0.0, help="relative equivalence margin")
    confirm.add_argument("--samples", type=int, default=3, help="confirmation runs per side the decision uses (default 3)")
    confirm.set_defaults(function=command_register_confirmation)

    fetch = command(
        "fetch", "Read one workflow run's GitHub receipts into a bundle.",
        "--repo OWNER/REPO --run-id 123 --out receipts.json",
        "Uses gh api when gh is on PATH. With the HTTP transport, set GH_TOKEN or GITHUB_TOKEN; "
        "GITHUB_API_URL defaults to https://api.github.com. The bundle is written after all requests succeed.")
    fetch.add_argument("--repo", required=True, help="owner/name")
    fetch.add_argument("--run-id", required=True, type=int, help="workflow run ID")
    fetch.add_argument("--branch", default=None,
                       help="branch whose required checks define the gates (default: the repository's default branch)")
    fetch.add_argument("--out", required=True, help="receipts bundle to write")
    fetch.set_defaults(function=command_fetch)

    collect = command("collect", "Normalize fetched receipts or provider dumps into evidence.",
                   "--receipts receipts.json --repo OWNER/REPO --run-id 123 --head bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb --scenario pr --out evidence.json")
    collect.add_argument("--receipts", default=None, help="bundle written by fetch; replaces the dump flags")
    collect.add_argument("--jobs", action="append", default=None,
                         help="page of an all-attempt jobs listing (filter=all); its total_count covers every attempt")
    collect.add_argument("--attempt-jobs", action="append", default=None,
                         help="page of one attempt's jobs listing (runs/N/attempts/M/jobs); its total covers that attempt")
    collect.add_argument("--checks", default=None, help="check-runs dump for the head (required without --receipts)")
    collect.add_argument("--statuses", default=None, help="commit statuses dump (required without --receipts)")
    collect.add_argument("--required", default=None,
                         help="JSON list of {context, app} gates for dumps or a branch with no required GitHub checks")
    collect.add_argument("--trigger", default=None,
                         help="ISO time the measured change was pushed (default with --receipts: run start)")
    collect.add_argument("--scenario", required=True, help="workload scenario name")
    collect.add_argument("--repo", required=True, help="GitHub repository in owner/name form")
    collect.add_argument("--run-id", required=True, help="provider workflow run ID")
    collect.add_argument("--run-attempt", type=int, default=None, help="provider run attempt number")
    collect.add_argument("--head", required=True, help="head commit SHA")
    collect.add_argument("--out", required=True, help="output JSON file")
    collect.add_argument("--total-jobs", type=int, default=None, help="provider job count for the supplied jobs dump")
    collect.add_argument("--total-checks", type=int, default=None, help="provider check run count for the supplied check runs dump")
    collect.add_argument("--total-statuses", type=int, default=None, help="provider status count for the supplied statuses dump")
    collect.add_argument("--contract-digest", default=None, help="identity of the evaluation contract")
    collect.add_argument("--base", default=None, help="base revision")
    collect.add_argument("--merge-revision", default=None, help="revision produced by merging head with base")
    collect.add_argument("--runner-class", default=None, help="runner class, including relevant platform and architecture")
    collect.add_argument("--cache", default=None, help="cache regime or key identity")
    collect.add_argument("--coverage", default=None, help="coverage artifact identity")
    collect.add_argument("--balancer", default=None, help="balancer artifact identity")
    collect.add_argument("--selection", default=None, help="test selection input or selected-test digest")
    collect.add_argument("--shards", default=None, help="shard assignment identity")
    collect.add_argument("--components", default=None, help="JSON file with additional timing components")
    collect.add_argument("--metrics", default=None, help="JSON file with additional finite numeric metrics")
    collect.add_argument("--expected-work", default=None,
                         help="JSON {\"jobs\": [name, {\"match\": glob, \"instances\": N}, or [alternatives]]}; "
                              "every expected instance must succeed")
    collect.add_argument("--executed-tests", default=None, help="JSON list of executed test IDs")
    collect.add_argument("--correctness", default=None, help="JSON {\"oracle\": NAME, \"passed\": BOOL}")
    collect.set_defaults(function=command_collect)

    compare = command("compare", "Judge two evidence files comparable or not.",
                   "--baseline baseline.json --candidate evidence.json")
    compare.add_argument("--baseline", required=True, help="baseline evidence JSON file")
    compare.add_argument("--candidate", required=True, help="candidate evidence JSON file")
    compare.add_argument("--allow-differing", action="append", default=None, help="declared treatment (repeatable)")
    compare.add_argument("--out", default=None, help="output JSON file")
    compare.set_defaults(function=command_compare)

    combine = command("combine", "Record a composition of accepted changes.",
                   "--record campaign.json --experiment cache --from-experiment setup --repo . --base aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --candidate-rev bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    combine.add_argument("--record", required=True, help="path to the campaign record")
    combine.add_argument("--experiment", required=True, help="experiment ID")
    combine.add_argument("--from-experiment", action="append", required=True, help="source experiment ID (repeatable)")
    combine.add_argument("--base", required=True, help="base revision")
    combine.add_argument("--candidate-rev", required=True, help="candidate commit SHA")
    combine.add_argument("--repo", default=None, help="worktree for read-only lineage checks")
    combine.add_argument("--branch", default=None, help="branch holding the composed candidate")
    combine.set_defaults(function=command_combine)

    resolve = command("resolve-combination", "Close a proposed combination.",
                   "--record campaign.json --index 1 --verdict selected --attempt 2")
    resolve.add_argument("--record", required=True, help="path to the campaign record")
    resolve.add_argument("--index", type=int, required=True, help="combination index")
    resolve.add_argument("--verdict", choices=["selected", "rejected"], required=True, help="final disposition")
    resolve.add_argument("--attempt", type=int, default=None, help="accepted confirmation attempt that measured the composition")
    resolve.add_argument("--reason", default=None, help="reason for the final disposition")
    resolve.set_defaults(function=command_resolve_combination)

    status = command("status", "Resume brief for the campaign record.",
                   "--record campaign.json")
    status.add_argument("--record", required=True, help="path to the campaign record")
    status.set_defaults(function=command_status)

    context = command("context", "One-screen continuation brief.",
                   "--record campaign.json")
    context.add_argument("--record", required=True, help="path to the campaign record")
    context.set_defaults(function=command_context)

    command("version", "Print the source version.", "").set_defaults(function=command_version)
    return parser, sub.choices


class CampaignInterrupt(BaseException):
    def __init__(self, signum: int) -> None:
        self.signum = signum


def interrupt(signum: int, _frame: FrameType | None) -> None:
    signal.signal(signum, signal.SIG_DFL)
    raise CampaignInterrupt(signum)


def main() -> int:
    try:
        for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
            signal.signal(signum, interrupt)
        parser, commands = campaign_commands()
        if sys.argv[1:] in ([], ["-h"], ["--help"]):
            print(parser.format_help().rstrip())
            for name, subcommand in commands.items():
                print(f"\n{name}\n{subcommand.format_help().rstrip()}")
            print("\n" + FOOTER)
            return 0
        options = parser.parse_args()
        if options.version:
            if options.command is not None:
                parser.error("--version must be used without a command")
            return command_version(options)
        code = options.function(options)
        return code if isinstance(code, int) else 2
    except CampaignError as error:
        print("ci-campaign: " + str(error), file=sys.stderr)
        return 2
    except OSError as error:
        print("ci-campaign: " + str(error), file=sys.stderr)
        return 1
    except CampaignInterrupt as error:
        print("ci-campaign: interrupted; files keep their last completed write", file=sys.stderr)
        os.kill(os.getpid(), error.signum)
        return 128 + error.signum


if __name__ == "__main__":
    sys.exit(main())
