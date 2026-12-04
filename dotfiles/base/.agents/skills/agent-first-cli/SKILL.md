---
name: agent-first-cli
description: "Apply when designing or changing a command-line tool that an agent must drive, or when adding a one-shot surface to a tool whose main interface is a TUI, GUI, or control API. Make the CLI a complete, machine-readable, bounded control surface with shipped agent instructions. Skip one-off flag tweaks and UI-only polish."
---

# Agent-First CLI

An agent is a first-class user with three constraints: it cannot see a screen, it cannot carry state between processes unless you persist it, and every clarification costs a round trip. A CLI built for a person at a terminal fails all three. Build the CLI so an agent can finish the job without a terminal, without hand-writing protocol frames, and without guessing.

## Audit parity before designing

List every capability the tool has — control-API methods, UI actions, library calls, background operations — and map each to a one-shot command. A capability with no command is a defect, not a missing convenience. Do the same for state: anything the UI can show, an agent must be able to ask for. Record the map in the docs so the next agent can audit it without reading source. Prefer adding commands over pointing the agent at a TUI, a socket, or an RPC client it would have to write itself.

Do not add a subcommand whose name could also be a free-form positional of its parent: `tool search list` makes the query "list" unreachable. Give the read-only operations their own group (`tool searches list`) and keep the original verb unambiguous.

Read the repository's CLI standards and existing schema first. This skill changes what the surface covers; the standards own how it is spelled, documented, and tested.

## The contract

- stdout carries data only; stderr carries progress and warnings; the exit code carries the verdict. A global `--json` makes stdout newline-delimited objects with a stable schema. Text output is for people, never a parser's input.
- Give each exit code a documented meaning *and* an agent action. "Nothing found" is not failure and must say whether to widen the query; "session lost" must say that earlier observations are void; "transfer failed" must say to pick another candidate. Do not collapse distinct verdicts into exit 1.
- Enforce every typed input you advertise, such as an MCP tool's `inputSchema` or a JSON record on stdin. Before any side effect, reject unknown names, missing required fields and wrong JSON types with a usage error. Never spread caller fields into a request: a script that builds arguments at run time can then override the identity or the operation.
- The `design-cli` standard (`~/.agents/standards/design-cli.md`) owns the single schema, complete help, examples, and usage errors. Follow it, and generate shell completions from that same schema.

## Make selection cheap and lossless

An agent should never retype an opaque identifier. Make command outputs pipe back into the next command byte-for-byte: `tool search --json | jq -c 'select(...)' | tool act --stdin`. Keep record shapes stable across producers and consumers so a pick is a line reference, not a transcription.

Give judgement a machine-readable basis. If the task is "pick the highest quality", expose quality as a field or a named sort/filter, not as something inferred from filename spelling. Semantic choices a ranking cannot make (a remix versus an original) stay with the agent and are documented as such.

## Make state observable and durable

- Every state an action changes needs a read command: queue and progress, results of an earlier search, what the service is doing right now. An empty read is a state, not a failure — exit 0 with no records, not exit 4. Pollable reads are request/response; destructive drains are fanned out, not stolen by the first client.
- Actions report an observable outcome. A no-op is distinguishable from a success: a not-found exit code or a `found: false` field, never silence that reads as victory.
- Every wait is bounded, with a documented timeout and an upper bound that rejects typos. Partial work survives process exit; operations are resumable and idempotent. Where several commands share a login or resource, use one long-lived service and route clients to it, so concurrent runs do not evict each other.
- Side effects the agent cannot undo (spending money, contacting third parties, writing to unknown paths, fetching unbounded data) require an explicit flag or prior confirmation, and the docs say so.

## Ship the instructions with the tool

Put an agent-facing guide in the repository and install it from the CLI (`tool skills install`), so the agent that is asked to use the tool gets the contract, command shapes, exit-code table, idioms, and domain judgement without reading source. Treat it as a product surface:

- Generate or test the documented flags, commands, record keys, and examples against the real help and parser, so the guide cannot promise a flag the build does not have. Add a test that walks the command schema and fails until every command has an entry in the guide; otherwise the guide silently falls behind on the next addition.
- Document the workflow end to end for the task the owner actually gives the agent, including what to do on each failure code and when to stop.
- Prefer a bounded, explicit procedure over "use your judgement" where a wrong confident answer is worse than a retryable miss.

## Verify as the agent would

Run the whole task through the CLI with a fixture or local service: discover the command from help, produce records, filter them, pass them back, observe state, handle each failure code, and finish. Assert JSON keys and exit codes rather than prose. Update help, README, docs, the shipped guide, and tests in the same change; code and instructions that disagree are both broken. A new field on an existing record is a contract change: add it to the guide and docs and say so in the reply.

**The test:** could an agent that has only `tool --help` and the shipped guide complete a real multi-step task, choose correctly among alternatives, and know the verdict of every action without parsing stderr or opening a terminal?

**Report:** the parity audit (capability to command), contract changes, commands and records added, guide and doc updates, and the checks run.
