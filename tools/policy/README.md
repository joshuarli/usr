# Model policy projections

[`harnesses.json`](../../harnesses.json) is the single on/off control for every
harness, subscription provider and the shared bridge, and it sets the [order of the bridge routes](#route-order).
Flip one boolean or move one route, then run `make generate`.

Generation and `generate --check` reject a rendered Codex or Claude lean
contract that reaches the startup byte limit including its bootstrap.
The error identifies the projection and combined size before any writes.
Adjust the shared rule or authored contract at its source.

`sh tools/policy/policy.sh generate --contracts` prints the checkout-relative
paths for normal and lean projections, bootstrap, entry links, Claude child
and River contracts, plus the exclusive lean byte limit. This read-only
inventory describes expected paths. Run the instruction tests to check
the installed layout in the checkout.
Disabled harnesses disappear from shared instructions, delegation tables and
native reopen commands; their configured pins and authored definitions remain in
source so enabling the same switch restores them. Read-only transcript locations
are not launch capability: [`resume-session`](../../dotfiles/base/.agents/skills/resume-session/references/locate.md)
keeps every documented source, including a disabled one, so historical work
stays recoverable after a harness is switched off. Runtime launch and probe
guards read the switches directly. `opencode-go` controls the headless provider
independently of the native `opencode` harness, while `pi` disables all SDK lanes.
No enabled route means a blocked tier; generation never invents a replacement.
`fx-worker` is an independent feature switch for the FX worker runtime:
with `fx`, `opencode-go` and `fx-worker` enabled, `scout`, `mechanic` and `worker` admit FX on
OpenCode Go and, while `vercel-token-pass` is on, FX on the Vercel Token Pass gateway. It is on by default.
`xfx-worker` is an independent, off-by-default feature switch for the opt-in XFX worker runtime:
with `xfx`, `opencode-go` and `xfx-worker` enabled, `scout`, `mechanic`, `worker` and `expert` admit XFX on OpenCode Go, the dedicated-key `gateway` (while `vercel-token-pass` is on) and the dedicated-key `openrouter` ZDR route (while `openrouter` is on). `scout`, `mechanic` and `worker` also admit the `subscription` broker route while the off-by-default `xfx-subscription` is on; `expert` never does, because the single pinned effort of that route is High. The XFX worker path itself is carried by the xfx-worker bridge PR, which
consumes these pins and switches. The `vercel-token-pass` switch independently controls the native Gateway provider for managed delegation; credentials must be the dedicated restricted key. `fx-worker` governs admission only: admitted FX
sessions resume, steer and continue while `fx` and `opencode-go` stay enabled.

The [XFX + XD adoption campaign](../../docs/roadmap.md#campaign-xfx--xd-adoption-and-harness-retirement) adds independent `xfx`, `xfx-worker` and `xfx-subscription` switches, all off by default; the `xfx` capability row and resume command are generated now, and the opt-in XFX worker routes are projected from the same typed policy when `xfx`, `opencode-go` and `xfx-worker` are enabled. `xfx-subscription` gates the Sign in with ChatGPT subscription provider route (XFX X6), keeping usr policy as the authority over the single pinned model, single effort and local `XfxSubscriptionBudgets`; the generated subscription profile uses broker auth and a loopback placeholder, so trusted credentials never appear in config. Until the principal approves a production default change, `fx`, `fx-worker`, `pi`, `codex` and `codex-bridge-worker` keep their current defaults and enabling `xfx`, `xfx-worker` or the subscription route is opt-in only.

## Route order

`bridge-route-order` in `harnesses.json` ranks the bridge routes, first choice first, for all four tiers. To prefer
another route, move its line and run `make generate`; no code changes. A route is named by its executor and provider:
`pi:openai` is direct OpenAI API credit, `fx:gateway` is FX on the Vercel Token Pass.

The list names every route once, including those that are switched off, so a switch never needs an edit of the order.
Each tier uses only the routes that its switches and pins allow. `pi:openrouter` stays last, because its spend gates
apply to a terminal route. Generation and the bridge refuse any other list. The bridge reads the order at each
admission and fallback, so a running worker keeps its route and falls back in the new order.

## Other switches

`subagent-bridge` is an independent feature switch. When false, it
removes bridge routes and Codex MCP registration, makes Claude/Pi sync remove
owned bridge registrations, and projects native delegation and scope checks
into every harness's instructions. Native Pi profiles, provider switches and
the other harnesses remain usable. The runtime rereads the switch before
provider probes, launches, resumes and fallback; an existing MCP process lists
no worker tools while disabled. Help, policy export and inspection, watching
or cancellation of existing work remain available for recovery.
The Devin parent ban is stricter: it rejects every bridge CLI and MCP entry,
including help and recovery, independently of this global switch.

Rules both instruction contracts state alike (project tool selection, third-party posting, scratch and `.work`, commit format, disk pressure, shell safety) live once in [`contract_rules.xsh`](contract_rules.xsh) and render into the `shared-rules` block of every normal and lean contract. Native pin tables render into the orchestrate skill's `references/pins.md`, not `SKILL.md`.

`make toggle-subagent-bridge` flips only this boolean, regenerates policy,
and stages exactly those changes. It honors the policy
claim and refuses stale projections or unstaged edits to affected files before
writing. Already staged edits and unrelated work are preserved, so two toggles
before a commit restore the original state. It does not commit or sync a home.
After pulling the change on a host, normal `sh sync` reconciles registrations;
start a fresh harness session to load the generated native instructions.

`make toggle-devin-free` uses the same toggle transaction for the independent
`devin-free` switch. True pins the Devin coordinator, default subagent and
managed native profiles to SWE-2.1 Max; false selects the native `fusion`
family and removes the default subagent override. Both modes bypass the shared
`orchestrate`/`decide` router and always ban the Pi bridge, even when that bridge
is enabled globally. This switch changes no other harness or Pi provider.
See [Devin modes](../../docs/agent-setup.md#devin-free-and-fusion-modes).

[Pi Code Mode policy](../pi/codemode-policy.json) enables hybrid tools for
every session in the interactive OpenAI API profile, whatever model and
reasoning level is selected. The profile checks the selected model at session
start and before each prompt, including after resume. Its read-only scout
keeps direct read tools only, as do ordinary Pi, its OpenCode Go
lanes, and batch `pi-codex-api`. The managed Pi agent-mail registration uses
direct MCP exposure. Explicit Pi experiments can still opt in with
`--tools +codemode`.

`make toggle-pi-code-mode` flips and stages the `enabled` field in that policy.
With the switch off, new interactive API sessions and their native children
use direct tools. Restart the interactive API process to load a change.

Root admission plans and native exceptions are authored in
[`policy_data.xsh`](policy_data.xsh): `plan_of` gives one typed
`AdmissionPlan` per admitted bridge tier (`scout`, `mechanic`, `worker`: an ordered Pi list, Codex, the optional `fx-worker` routes and the opt-in `xfx-worker` routes for OpenCode Go, the dedicated-key `gateway` and `openrouter` connections and the opt-in `subscription` broker, and the terminal OpenRouter route), and `routes_of` derives the ordered route
list that the JSON export, the tables and the MCP summary share after applying
the harness switches. `expert` carries the opt-in XFX OpenCode Go, gateway and OpenRouter pins ahead of its three exact SDK Max routes (OpenCode Go, Token Pass, then the terminal OpenRouter route), with no subscription route, and admission-only provider fallback; native parents keep their own expert lanes. Nested Pi pins, tool sets and
descendant ceilings are authored in the same module, and `policy_for` composes
everything into one pure `Policy` value. The bridge loads that module; it never
parses Markdown.

The [bridge safety contract](../subagent-bridge/README.md#safety-and-durability)
owns admitted model snapshots, legacy decoding, request validation and worktree
leases. Policy changes preserve those contracts. Session defaults other than the Devin mode and
instruction-profile selection remain outside the policy generator's ownership.

From the repository root:

```
make generate
make check-generated
make policy
```

`generate` renders checked-in policy tables, bounded instruction blocks, native
Pi profile fields, Pi subagent settings, OpenCode tier models and generated paid failover agents,
Antigravity native agent tier selectors, Copilot native pilot agent pins, synchronized global instructions,
FX interactive settings (`tools/sync/fx-settings.json`) and native FX profiles under
`dotfiles/base/.fx/agents/`, and XFX profiles under `dotfiles/base/.fx/profiles/`. The FX projection derives the OpenCode Go DeepSeek 1214 connection,
command credential helper, interactive effort and per-tier profiles from the same typed Go pins and
FX tool scope. Profiles include `toolbox` so shared skills remain available, deny MCP servers, and
reject Gateway or Muse Spark defaults. The generated FX settings name no Gateway credential source; see [Token Pass](../../docs/token-pass.md). OpenRouter ZDR profiles stay omitted because FX profiles
cannot select a provider connection: all five request constraints (`zdr`, `data_collection`,
`require_parameters`, `allow_fallbacks`, `max_price`) can live in a custom connection's request
fragment, but that applies only to the configured connection and does not bind a profile to
OpenRouter. FX also has no fail-closed ZDR endpoint or key-budget admission preflight;
the `fx.openRouter` field of the export records the reason. XFX profiles are generated from the same typed
policy at `dotfiles/base/.fx/profiles/{scout,mechanic,worker,expert,interactive}/settings.json` using
`xfxWorker.tiers` and the typed `xfx` profiles and loopback endpoint: scout is read-only at low effort,
mechanic and worker are writers at high, expert is a writer at max, and interactive adds `toolbox` with ask/allow permissions.
The worker bridge substitutes its per-run proxy on `providers.opencode-go.base_url`. The typed routes
also generate `gateway` and `openrouter` writer profiles from `xfxWorker.gatewayTiers`,
`xfxWorker.openRouterTiers` and `xfx.connections`: both pin the single approved
`deepseek/deepseek-v4.1-flash-1214` checkpoint at the worker pin (max, also the expert pin) and authenticate with `auth: {type: file}` at the
absolute placeholder key paths `XFX_TOKEN_PASS_KEY_PATH` and `XFX_OPENROUTER_KEY_PATH` (the bridge
admits both routes and writes a per-run mode-0600 key file outside the worker FX_HOME from the
`VERCEL_TOKEN_PASS_API_KEY` / `OPENROUTER_API_KEY` vault value, removed at teardown; generated config
never carries key material). The
`subscription` profile pins `XFX_SUBSCRIPTION_MODEL` at `XFX_SUBSCRIPTION_EFFORT`, uses broker auth
with the `http://127.0.0.1:0/v1` loopback placeholder and emits `max_agent_steps` from
`XfxSubscriptionBudgets`; the bridge enforces the step limit and wall deadline and records the
remaining typed bounds (tool calls, output tokens, attempts, continuations) as policy data only. The
`stencil` profile pins `XFX_STENCIL_MODEL` at `XFX_STENCIL_EFFORT` on the worker writer permission
tier, with broker auth and the `http://127.0.0.1:0/v1` loopback placeholder. `xfx.openRouter` records that the dedicated route is projected with
producer-side ZDR and spend gates. The `xfx-settings-and-profiles-match-the-typed-policy` fixture
compares every schema field with the recorded golden in
`tools/policy/tests/fixtures/xfx-settings-generate.json`: the pinned `xfx settings generate` output for
OpenCode Go plus usr's `mcp_goal_*` and `mcp_agent-mail_*` permission overlay on non-scout profiles (scout stays
exact), and the typed route goldens; it runs a real
pinned `xfx` artifact when `XFX_ARTIFACT` names an archive or directory, comparing its `xfx settings generate`
output after applying the same `xfx_mcp_extension` overlay, and checking `xfx status --json`
and `xfx doctor --json` accept the generated gateway/openrouter profiles with a mode-0600 key file
and fail closed without it or with a shared one, that other models and efforts are refused, and that
the subscription profile is a valid loopback broker route.
`policy.generated.json` is the same deterministic export for Python consumers and the `usage routing` status view.
`policy` prints that JSON without reading credentials or probing providers.
Live availability belongs to `worker_model_check`.
The installed `subagent-bridge policy` command prints the checked-in export, and refuses when
its switches differ from `harnesses.json`.
`check-generated` verifies the projections stay current.

Edit the policy, run `make generate`, and review the generated diff. Session
defaults other than the Devin mode, profile descriptions, unrelated harness settings and authored
instructions remain outside generator ownership. Native Pi `expert` and the
bridge's `expert` admission plan are separate allocations. `GO_TIER_MODELS` owns
the former; `plan_of("expert")` owns the latter.

[`templates/pi-settings.json`](templates/pi-settings.json) is the authored source
for Pi settings. Edit session defaults and per-profile custom settings there;
`dotfiles/base/.pi/agent/settings.json` is its generated effective projection.
The template omits managed model pins, which still come from the typed policy.
Generation omits disabled profiles from `agentOverrides` and `modelScope.agents`,
filters the model allowlist, and filters each profile's `allowedAgents` to
installed enabled children. This keeps the SDK from resolving absent profiles.
Custom settings survive toggling because they remain in the source template.


Named `policy:begin` / `policy:end` blocks are the only Markdown template
mechanism. Their reversible templates live in `policy_text.xsh` and
`harness_context.xsh`, outside installed agent context. Native-parent instructions
share one block so disabled harness names do not survive as empty markers;
disabled content is removed, never hidden in comments. Rendering rejects missing, duplicate, nested, malformed and unknown
markers before changing any output. Native profile frontmatter uses the same
markers in YAML comments. Generated documents are ordinary, complete files;
session hooks and installed harnesses never run a renderer.

Every input is read and every result rendered before writing. Unchanged files
are untouched; a second generation is a no-op. Changed outputs are staged beside
their destination and individually renamed. A process crash between renames can
leave a partial generation; `make check-generated` detects it and rerunning
`make generate` repairs it. If an interrupted writer leaves a `.policy-tmp` file,
inspect and remove that staging file after the writer has stopped, then rerun.
Generation does not change the home configuration or
perform installation. It requires neither the Pi SDK nor npm packages.

When a role is removed, the previous JSON export identifies formerly managed
entries only to detect leftovers. Generation refuses to proceed while a retired
Pi, FX or OpenCode profile or harness entry remains and names the exact removal required.
It never deletes a profile body, custom agent or configuration object based on
that snapshot. Remove the retired entries explicitly and regenerate. Malformed
snapshots fail before any output is changed.

`check-generated` is read-only and reports stale paths. Both `sh sync check` and
the dedicated policy workflow run it. It never consults the policy claim and is
never blocked by one. The focused regression command is:

```
sh tools/policy/tests/run.sh generate
sh tools/policy/tests/run.sh pins
sh tools/policy/tests/run.sh toggle
TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh policy-claim
sh dotfiles/xsh-test.sh orchestrate
```

## The shared policy claim

Two sessions once edited the model policy concurrently in different worktrees
of this checkout; the collision surfaced only when a push was rejected, after
both had built and tested, and a seventeen-file rebase followed. The policy
claim exists so the second session learns at the start of policy work, not at
push, that another live session holds the area.

The claim is one JSON record at `<checkout root>/.work/policy-claim/claim.json`,
where the checkout root is the parent of the Git common dir
(`git rev-parse --git-common-dir`), so every worktree of the checkout resolves
to the same file. It sits beside the bridge's shared state under the ignored
`.work/` tree. The record names the owner (the first agent/session identifier
found in the environment — `USR_SESSION_ID`, then the Claude, Pi, Codex,
OpenCode, Devin or generic agent session variables — else `user@host`), the
branch, the worktree path, the session process id and the start time. The pid
is chosen by walking the ancestor chain past transient `sh -c` command shells,
`make`, the policy launchers and the XSH runtime to the long-lived harness or interactive shell. The age bound is
the final guard in both directions: no claim can be taken over within it
whatever the guess, and an abandoned claim is always recoverable after it. Sessions on other machines or in other
clones are out of scope: the file is local to this checkout, and a record
whose host differs cannot have its process verified, so the age bound alone
decides those.

A claim is stale only when its recorded process is gone (or unverifiable
across hosts) **and** its age exceeds twelve hours — never on one signal
alone. A live process keeps its claim indefinitely; a young claim outlives a
racy or mis-recorded pid. Nothing expires silently: every takeover or removal
reports the prior record, the liveness reading and the age comparison. A
corrupt claim file blocks with instructions until it ages past the bound.

Enforcement sits where policy edits become real. Write-mode generation
(`make generate`, `tools/policy/policy.sh generate`) refuses to run while another
live session holds the claim, naming the holder's branch, owner and start time
plus the commands to inspect or break it; a stale claim is reported and taken
over for the calling worktree. `--check` and `--json` never consult the claim.
The management commands are:

```
make policy-claim     # claim the area before editing model policy
make policy-claims    # show the current claim and its staleness reading
make policy-release   # release this worktree's claim when policy work is done
```

`sh tools/policy/claim.sh break` force-removes a claim after coordinating
with its owner; it prints the removed record. Generation without any claim
still proceeds — the claim is an advisory contract between sessions, kept
lightweight so agents and humans actually follow it — but no write-mode
generation ever runs over another live session's claim. Mutations are
serialized by a lock directory with an abandoned-lock bound, so concurrent
claimants cannot silently overwrite each other.

The generator tests prove reproduction, ownership and propagation. They disable
each switch independently, disable every harness together, and restore the
original instructions byte-for-byte after reenabling; repeated generation in
either state is a no-op. One
hand-written list names every remaining policy dimension (Codex
pins per lower tier, the Pi fallback list, OpenCode tiers and failover, native
fallback, direct Antigravity models, banned families and each native Pi field);
each entry must change a rendered projection other than the JSON export or be
rejected. Add a line there when a dimension is added. The native-fallback
reasons, the OpenCode bridge and free-parent rules and the direct-model
availability check have fixed meaning and are stated in the renderer prose, not
exported. Independent
bridge behavior tests establish approved routing and fallback behavior; matching
generated representations alone does not establish policy correctness.

`make toggle-codex-bridge-worker` independently controls Codex worker admission through the shared bridge. It defaults to off; native Codex and its ability to consume bridge workers are unchanged. Devin is native-only and has no worker switch.
