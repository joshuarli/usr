import { HARNESS_IDS, HARNESS_LABELS, type HarnessId, type HarnessSwitches } from "../pi-subagent-bridge/src/harnesses.ts"

export const CAPABILITY_STATUSES = ["verified", "manual", "unverified", "unsupported"] as const
export type CapabilityStatus = (typeof CAPABILITY_STATUSES)[number]
export type CapabilityId = "contract" | "bridge" | "native" | "lane" | "supervision" | "control" | "handoff" | "history" | "mail"

export type Capability = {
  readonly id: CapabilityId
  readonly label: string
  readonly detail: string
  readonly status: Readonly<Record<HarnessId, CapabilityStatus>>
  readonly evidence: Partial<Readonly<Record<HarnessId, string>>>
}

function all(status: CapabilityStatus): Record<HarnessId, CapabilityStatus> {
  return Object.fromEntries(HARNESS_IDS.map(id => [id, status])) as Record<HarnessId, CapabilityStatus>
}

function statuses(defaultStatus: CapabilityStatus, overrides: Partial<Record<HarnessId, CapabilityStatus>>): Record<HarnessId, CapabilityStatus> {
  return { ...all(defaultStatus), "opencode-go": "unsupported", ...overrides }
}

const BRIDGE_PARENTS = { claude: "verified", codex: "verified", pi: "verified" } as const
const NATIVE_ONLY = { opencode: "unverified", devin: "unverified", "command-code": "unverified", antigravity: "unverified", copilot: "unverified" } as const

/**
 * A status describes demonstrated behavior, not configuration presence.
 * `verified` must name an automated check that exercises the operation;
 * `manual` is a documented procedure; `unverified` is advertised without
 * evidence; `unsupported` has no path. Bridge operations are parent-side
 * shared commands and are unsupported where no bridge registration exists.
 */
export const CAPABILITIES: readonly Capability[] = [
  {
    id: "contract", label: "Contract",
    detail: "Loads a generated instruction projection at session start.",
    status: statuses("manual", { claude: "verified", codex: "verified" }),
    evidence: {
      claude: "dotfiles/instructions-test.py",
      codex: "dotfiles/instructions-test.py",
    },
  },
  {
    id: "bridge", label: "Bridge",
    detail: "Delegates through the shared MCP bridge instead of a native-only path.",
    status: statuses("unsupported", BRIDGE_PARENTS),
    evidence: {
      claude: "tools/pi-subagent-bridge/test/server.test.ts",
      codex: "tools/pi-subagent-bridge/test/server.test.ts",
      pi: "tools/pi-subagent-bridge/test/server.test.ts",
    },
  },
  {
    id: "native", label: "Native",
    detail: "Has a pinned native child path with model and effort mapping.",
    status: statuses("unsupported", { ...NATIVE_ONLY, claude: "manual", codex: "manual", pi: "verified" }),
    evidence: { pi: "tools/pi-subagent-bridge/test/native-delegation.test.ts" },
  },
  {
    id: "lane", label: "Lane",
    detail: "Registers a durable lane and records its final acceptance check.",
    status: statuses("unsupported", { ...NATIVE_ONLY, claude: "manual", codex: "manual", pi: "manual",
      opencode: "manual", devin: "manual", "command-code": "manual", antigravity: "manual", copilot: "manual" }),
    evidence: {},
  },
  {
    id: "supervision", label: "Supervision",
    detail: "Reads shared status, a pending worker question and live tool activity.",
    status: statuses("unsupported", BRIDGE_PARENTS),
    evidence: {
      claude: "tools/pi-subagent-bridge/test/pi-supervisor.test.ts",
      codex: "tools/pi-subagent-bridge/test/pi-supervisor.test.ts",
      pi: "tools/pi-subagent-bridge/test/pi-supervisor.test.ts",
    },
  },
  {
    id: "control", label: "Control",
    detail: "Steers, interrupts or resumes a child through shared commands.",
    status: statuses("unsupported", BRIDGE_PARENTS),
    evidence: {
      claude: "tools/pi-subagent-bridge/test/hybrid.test.ts",
      codex: "tools/pi-subagent-bridge/test/hybrid.test.ts",
      pi: "tools/pi-subagent-bridge/test/hybrid.test.ts",
    },
  },
  {
    id: "handoff", label: "Handoff",
    detail: "Rebinds a persisted job after the owning client restarts.",
    status: statuses("unsupported", BRIDGE_PARENTS),
    evidence: {
      claude: "tools/pi-subagent-bridge/test/owner.test.ts",
      codex: "tools/pi-subagent-bridge/test/owner.test.ts",
      pi: "tools/pi-subagent-bridge/test/owner.test.ts",
    },
  },
  {
    id: "history", label: "History",
    detail: "Reads a retired transcript for cross-harness recovery.",
    status: statuses("manual", { claude: "verified", codex: "verified", pi: "verified", opencode: "verified",
      devin: "verified", antigravity: "verified", copilot: "unverified" }),
    evidence: {
      claude: "tools/session/tests/test_session.py",
      codex: "tools/session/tests/test_session.py",
      pi: "tools/session/tests/test_session.py",
      opencode: "tools/session/tests/test_session.py",
      devin: "tools/session/tests/test_session.py",
      antigravity: "tools/session/tests/test_session.py",
    },
  },
  {
    id: "mail", label: "Mail",
    detail: "Receives mail at a turn boundary automatically, or has a documented polling step.",
    status: statuses("manual", { claude: "verified" }),
    evidence: { claude: "tools/mail/test_mail.py" },
  },
]

export function capabilityTable(switches: HarnessSwitches): string {
  const header = ["| Harness | Switch |", ...CAPABILITIES.map(capability => " " + capability.label + " |")].join("")
  const rule = ["| --- | --- |", ...CAPABILITIES.map(() => " --- |")].join("")
  const rows = HARNESS_IDS.map(id => {
    const state = switches[id] ? "on" : "off"
    return `| ${HARNESS_LABELS[id]} | ${state} | ` + CAPABILITIES.map(capability => capability.status[id]).join(" | ") + " |"
  })
  return [header, rule, ...rows].join("\n")
}

export function capabilityEvidenceTable(): string {
  const rows: string[] = []
  for (const capability of CAPABILITIES) {
    for (const id of HARNESS_IDS) {
      if (capability.status[id] !== "verified") continue
      const check = capability.evidence[id]
      if (!check) throw new Error(`Verified capability ${capability.id} on ${id} has no named check`)
      rows.push(`| ${HARNESS_LABELS[id]} | ${capability.label} | \`${check}\` |`)
    }
  }
  return ["| Harness | Capability | Named check |", "| --- | --- | --- |", ...rows].join("\n")
}

export function capabilityDefinitions(): string {
  return CAPABILITIES.map(capability => `- **${capability.label}:** ${capability.detail}`).join("\n")
}

export function capabilityGaps(switches: HarnessSwitches): Array<{ harness: HarnessId; capability: CapabilityId; label: string }> {
  const gaps: Array<{ harness: HarnessId; capability: CapabilityId; label: string }> = []
  for (const id of HARNESS_IDS) {
    if (!switches[id]) continue
    for (const capability of CAPABILITIES) {
      if (capability.status[id] === "unverified") gaps.push({ harness: id, capability: capability.id, label: capability.label })
    }
  }
  return gaps
}
