##! What each harness can do, how that was shown, and the tables that say so.

use policy_data as data

## How well a harness's capability is shown. Verified names an automated check that exercises the operation, manual is a
## documented procedure, unverified is advertised without evidence, and unsupported has no path.
export enum CapabilityStatus: Str { Verified = "verified", Manual = "manual", Unverified = "unverified", Unsupported = "unsupported" }

## One operation, its status on every harness, and the named check behind each verified status.
export type Capability = {id: Str, label: Str, detail: Str, status: Map[CapabilityStatus], evidence: Map[Str]}

const SERVER_TEST = "tools/subagent-bridge/test/server.test.ts"
const SUPERVISOR_TEST = "tools/subagent-bridge/test/pi-supervisor.test.ts"
const HYBRID_TEST = "tools/subagent-bridge/test/hybrid.test.ts"
const OWNER_TEST = "tools/subagent-bridge/test/owner.test.ts"
const SESSION_TEST = "tools/session/tests/test.sh"
const INSTRUCTIONS_TEST = "dotfiles/instructions-test.xsh"
const LABELS: Map[Str] = {
  claude: "Claude Code", codex: "Codex", pi: "Pi", opencode: "OpenCode", "opencode-go": "OpenCode Go", devin: "Devin",
  antigravity: "Antigravity", copilot: "Copilot CLI", fx: "FX", grok: "Grok Build", muse: "Muse", deepseek: "DeepSeek Harness", openrouter: "OpenRouter",
}

## A harness's name in prose.
export pure harness_label(id: data.Switch) -> Str {
  LABELS[f"{id}"]
}

pure statuses(fallback: CapabilityStatus, overrides: Map[CapabilityStatus]) -> Map[CapabilityStatus] {
  {...{[f"{id}"]: fallback for id in data.HARNESSES}, "opencode-go": Unsupported, ...overrides}
}

pure parents(path: Str) -> Map[Str] {
  {claude: path, codex: path, pi: path}
}

## Every capability, in display order. The bridge operations belong to its registered parents only.
export pure capabilities() -> List[Capability] {
  let bridge = statuses(Unsupported, {claude: Verified, codex: Verified, pi: Verified})
  [
    Capability(
      id: "contract", label: "Contract", detail: "Loads a generated instruction projection at session start.",
      status: statuses(Manual, {claude: Verified, codex: Verified}),
      evidence: {claude: INSTRUCTIONS_TEST, codex: INSTRUCTIONS_TEST},
    ),
    Capability(
      id: "bridge", label: "Bridge", detail: "Delegates through the shared MCP bridge instead of a native-only path.",
      status: bridge, evidence: parents(SERVER_TEST),
    ),
    Capability(
      id: "native", label: "Native", detail: "Has a pinned native child path with model and effort mapping.",
      status: statuses(Unsupported, {claude: Manual, codex: Manual, opencode: Manual, devin: Manual, antigravity: Manual, copilot: Manual, pi: Verified, deepseek: Unverified}),
      evidence: {pi: "tools/subagent-bridge/test/native-delegation.test.ts"},
    ),
    Capability(
      id: "lane", label: "Lane", detail: "Registers a durable lane and records its final acceptance check.",
      status: statuses(Unsupported, {claude: Manual, codex: Manual, pi: Manual, opencode: Manual, devin: Manual, antigravity: Manual, copilot: Manual}),
      evidence: {},
    ),
    Capability(
      id: "supervision", label: "Supervision", detail: "Reads shared status, a pending worker question and live tool activity.",
      status: bridge, evidence: parents(SUPERVISOR_TEST),
    ),
    Capability(
      id: "control", label: "Control", detail: "Steers, interrupts or resumes a child through shared commands.",
      status: bridge, evidence: parents(HYBRID_TEST),
    ),
    Capability(
      id: "handoff", label: "Handoff", detail: "Rebinds a persisted job after the owning client restarts.",
      status: bridge, evidence: parents(OWNER_TEST),
    ),
    Capability(
      id: "history", label: "History", detail: "Reads a retired transcript for cross-harness recovery.",
      status: statuses(Manual, {claude: Verified, codex: Verified, pi: Verified, opencode: Verified, devin: Verified, antigravity: Verified, copilot: Unsupported, grok: Unsupported}),
      evidence: {...parents(SESSION_TEST), opencode: SESSION_TEST, devin: SESSION_TEST, antigravity: SESSION_TEST},
    ),
    Capability(
      id: "mail", label: "Mail", detail: "Receives mail at a turn boundary automatically, or has a documented polling step.",
      status: statuses(Manual, {claude: Verified, grok: Unsupported}), evidence: {claude: "dotfiles/mail-test.xsh"},
    ),
  ]
}

## The status of every capability on every harness.
export pure capability_table(all: List[Capability], switches: List[data.SwitchState]) -> Str {
  let header = "| Harness | Switch |" + [f" {capability.label} |" for capability in all].join("")
  let rule = "| --- | --- |" + [" --- |" for _ in all].join("")
  let rows = collect {
    for id in data.HARNESSES {
      let cells = [f"{capability.status[f"{id}"]}" for capability in all].join(" | ")
      yield f"| {harness_label(id)} | {if data.on(switches, id) { "on" } else { "off" }} | {cells} |"
    }
  }
  [header, rule, @rows].join("\n")
}

## The named check behind every verified status.
export pure capability_evidence_table(all: List[Capability]) -> Str {
  let rows = collect {
    for capability in all {
      for id in data.HARNESSES {
        if capability.status[f"{id}"] == Verified {
          yield f"| {harness_label(id)} | {capability.label} | `{capability.evidence[f"{id}"]}` |"
        }
      }
    }
  }
  ["| Harness | Capability | Named check |", "| --- | --- | --- |", @rows].join("\n")
}

## What each capability means.
export pure capability_definitions(all: List[Capability]) -> Str {
  [f"- **{capability.label}:** {capability.detail}" for capability in all].join("\n")
}
