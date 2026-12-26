# Fireworks Nexus

Nexus is an opt-in inference provider, not a new harness. The managed OpenCode V2
configuration exposes `nexus/auto` through its existing OpenAI-compatible
runtime at `https://api.fireworks.ai/inference/v1`. Pi already has a native
Fireworks provider. Neither needs Nexus Desktop or the Nexus CLI.

Create an API key in [Nexus settings](https://nexus.fireworks.ai/) on the
account holding the promotional allocation. Set a spend limit and disable
closed-model Provider Keys/overage in the Nexus account if applicable before
testing. Do not assume the key prefix proves the billing scope. Store the
dedicated key in the existing vault:

```sh
vault set NEXUS_API_KEY
export NEXUS_API_KEY="$(vault get NEXUS_API_KEY)"
```

Use the existing private environment mechanism to persist this if desired.
Do not commit a key, use an ordinary metered Fireworks key, or enable automatic
vault unlock at shell startup. Do not save a conflicting key under the Nexus
provider in OpenCode; saved credentials can override environment credentials.

## OpenCode

After pulling and reconciling links, start OpenCode in the environment above
(restart any existing background server first), and select `nexus/auto` in
`/models`. The existing default model and native subagent assignments are
unchanged.

## Pi

The native Fireworks provider reads `FIREWORKS_API_KEY`. In a separate session,
expose the dedicated Nexus key under that variable, and inspect the installed
catalog for models allowed by your plan:

```sh
export FIREWORKS_API_KEY="$NEXUS_API_KEY"
pi --list-models fireworks
```

Choose the Fireworks model in Pi's model picker; use the Auto entry if present
and your plan permits it. If the pinned catalog lacks Auto, use OpenCode's
explicit `nexus/auto` entry until a reviewed Pi catalog update is available.
Do not change the managed default or overwrite an unrelated saved Fireworks
credential. Named router entitlement varies by plan.

## XFX migration

The [XFX + XD adoption campaign](roadmap.md#campaign-xfx--xd-adoption-and-harness-retirement)
is the long-term home for automated Nexus inference. Keep the native OpenCode
configuration as a transitional manual path. Do not add a second provider
runtime, new TypeScript/JavaScript automation, or a Pi-specific bridge expansion
solely for Nexus. Qualify the OpenAI-compatible transport in XFX and add the
opt-in route to usr's XSH policy (`tools/policy/policy_data.xsh`) only after its
model, effort, entitlement and budget contract is established. Existing route
ordering and defaults remain unchanged; see [#310](https://github.com/joshuarli/usr/issues/310).

## Qualification and billing

First make a short, explicit request in a disposable directory and confirm
that the Nexus dashboard charges the promotional allocation. Verify a read-only
tool call, streaming, and a subsequent tool result before relying on agentic
coding. Auto can select different upstream models per turn, and account-level
Provider Keys can enable closed-model traffic even when a harness sends only
the Fireworks key. Keep those disabled or configure a Fireworks-only account
routing policy. The local configuration cannot guarantee promotional billing
or cap spend; the service account's controls must enforce that.

Automatic subagent-bridge admission is deliberately not enabled in this
initial integration. Its typed policy requires an exact model/effort contract;
a generic Auto alias does not establish that contract. Qualify a fixed
entitled model, or explicitly define a separate Auto tier policy, before
adding an opt-in XFX worker route. Never route an exhausted promotional allocation
to a metered key silently.

References: [Nexus API](https://docs.fireworks.ai/nexus),
[Nexus Auto](https://docs.fireworks.ai/nexus/harnesses/opencode),
[Pi](https://docs.fireworks.ai/nexus/harnesses/pi),
[OpenCode V2 provider configuration](https://opencode.ai/docs/providers).
