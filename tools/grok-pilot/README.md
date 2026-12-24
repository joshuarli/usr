# Grok Build 2.x isolated pilot

Status: **staging candidate; not a qualified usr harness**. No switch, automatic sync, provider route or installation into the user's home is introduced. The pilot never executes the downloaded binary. The owner performs acquisition, provenance review, runtime inspection and authenticated qualification in a fresh disposable environment.

## Discovery record (2026-12-24)

- [Stable pointer](https://x.ai/cli/unified/latest) returned `2.0.25`. This is the exact candidate for the pilot, not a rolling latest selector.
- The [official unified installer](https://x.ai/cli/unified/install.sh) derives `agent-host-2.0.25-macos-aarch64` and its `.sha256` sidecar from the unified feed. It can replace multiple launchers and modify shell profiles and Cursor/Grok configuration. Do not run it for this pilot.
- The uncompressed object and digest are expected at `https://x.ai/cli/unified/agent-host-2.0.25-macos-aarch64` and the same URL plus `.sha256`; the official fallback is `https://storage.googleapis.com/grok-build-public-artifacts/cli/unified/`. Both digest endpoints were inaccessible from the preparation environment. No checksum value is asserted in Git; no bytes were downloaded. The vendor HTTPS sidecar is an integrity/provenance input, not an independently signed manifest. Review the vendor trust model and any code signature before execution.
- [Public Rust tree](https://github.com/xai-org/grok-build/tree/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8) was last committed 2026-09-29 and [SOURCE_REV](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/SOURCE_REV) is `559751fdcec02d413e4c57c8832ab275e4f44980`. Its README still names the legacy installer and `xai-grok-pager-bin`. The unified stable feed postdates this source snapshot. Do not start a legacy-source musl port as though it qualified 2.0.25. Reopen the musl lane when unified source parity or an official native musl artifact is established.
- [Headless/ACP reference](https://docs.grok.com/build/cli/headless-scripting), [CLI reference](https://docs.grok.com/build/cli/reference), [rules](https://docs.grok.com/build/features/project-rules), [skills](https://docs.grok.com/build/features/skills-plugins-marketplaces), [settings](https://docs.grok.com/build/settings/reference), [sandbox](https://docs.grok.com/build/features/sandbox). Docs advertise `--output-format streaming-json`, explicit UUID and resume, `--effort`, `--max-turns`, `--no-auto-update`, `inspect --json`, `models`, and `agent stdio`. Exact availability and semantics in 2.0.25 remain live gates. The docs also describe automatic Claude Code compatibility discovery, which makes isolated configuration discovery especially important.

## Owner handoff

### 1. Run offline checks

From the PR checkout on native Apple Silicon:

```sh
mkdir -p .work/tmp
export TMPDIR="$PWD/.work/tmp"
sh bootstrap/xsh-run aarch64-apple-darwin bootstrap/xsh-runtime.lock tools/grok-pilot/pilot.xsh self-test
sh bootstrap/xsh-run aarch64-apple-darwin bootstrap/xsh-runtime.lock tools/grok-pilot/pilot.xsh pin
sh sync check --changed --base origin/main
```

The staging fixtures cover valid and wrong digest, malformed digest, wrong filename, nonpublication on validation failure, staged config and bytes, receipt status, and refusal to replace an existing directory. The XSH runtime was not available in the preparation environment; these cases have been authored but not executed. Fix any runtime incompatibility before proceeding. No third-party CLI or credential is needed for these checks.

### 2. Acquire and stage the pinned object

Use a new private directory outside the usr checkout so repository instruction discovery cannot accidentally walk into usr. The following is a manual owner procedure, not a sync installer. It assumes native Darwin arm64; stop on any failed command. Do not use a version other than the pin or use a hash computed from the downloaded payload as the expected digest.

```sh
set -eu
test "$(uname -sm)" = "Darwin arm64"
usr_root="$PWD"
umask 077
scratch="$(mktemp -d /tmp/usr-grok-pilot.XXXXXXXX)"
artifact=agent-host-2.0.25-macos-aarch64
base=https://x.ai/cli/unified
curl -fL --proto '=https' --proto-redir '=https' --max-time 60 \
  "$base/$artifact.sha256" -o "$scratch/vendor.sha256"
cat "$scratch/vendor.sha256"
```

Review that sidecar as vendor-provided data. Stop if it is unavailable, malformed, inconsistent with an independently obtained digest, or does not meet your artifact provenance requirements. After reviewing it:

```sh
expected="$(awk 'NR==1 {print $1}' "$scratch/vendor.sha256")"
printf '%s\n' "$expected" | grep -Eq '^[0-9a-f]{64}$'
curl -fL --proto '=https' --proto-redir '=https' --max-time 600 \
  --max-filesize 1073741824 "$base/$artifact" -o "$scratch/$artifact"
shasum -a 256 "$scratch/$artifact"
sh "$usr_root/bootstrap/xsh-run" aarch64-apple-darwin \
  "$usr_root/bootstrap/xsh-runtime.lock" "$usr_root/tools/grok-pilot/pilot.xsh" \
  stage "$scratch/$artifact" "$expected" "$scratch/pilot"
pilot="$scratch/pilot"
file "$pilot/grok"
otool -hv "$pilot/grok"
otool -L "$pilot/grok"
codesign -dv --verbose=4 "$pilot/grok"
codesign --verify --strict --verbose=2 "$pilot/grok"
cat "$pilot/receipt.json"
```

If the primary feed is unavailable, review the official fallback URL and independently repeat the entire sidecar/download process; never silently substitute a different channel or artifact. The staging tool is deliberately local-only; it accepts a reviewed expected digest, rehashes the source and staged bytes, and writes only a new explicit directory. A failed staging step can leave a partial directory: inspect and discard that directory, never retry into it. Stop if the artifact is not the expected native Mach-O or provenance/signature policy fails. Do not remove quarantine or bypass Gatekeeper to force a failing artifact to execute.

### 3. Inspect the actual CLI in isolation

The following convenience shell function intentionally drops ambient credentials, routing keys and host config. This is **profile isolation, not filesystem or network containment**. Prefer a disposable macOS VM or separate test account with no sensitive files. The provider's own sandbox is unqualified. Use only synthetic tasks; do not execute arbitrary repository plugins, hooks or cloud actions.

```sh
pilot_grok() (
  cd "$pilot/workspace"
  env -i HOME="$pilot/home" GROK_HOME="$pilot/home/.grok" \
    TMPDIR="$pilot/tmp" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    "$pilot/grok" --no-auto-update "$@"
)
git -C "$pilot/workspace" init -q
pilot_grok --version
pilot_grok --help
pilot_grok agent stdio --help
pilot_grok inspect --json > "$pilot/inspect-before.json"
```

Confirm `2.0.25` and the unified channel/identity, not a legacy binary. Check the actual help against the flags listed above. Verify that the only discovered rules are the synthetic global and workspace files and that no MCP servers, host plugins, hooks or marketplace entries were imported. Inspect the JSON before authorizing any model calls. If the flags, config, or environment isolation do not behave as documented, stop and fix the pilot before proceeding. If `--no-auto-update` is rejected, do not simply remove it. Verify no unintended binaries or config changed.

For the real shared-instruction/skills check after this passes, use the existing usr instruction generator's native-only projection mechanism; do not add an enabled switch or copy all skills into Git. First test a small fixture skill under the pilot's own `home/.agents/skills` and use `inspect --json` to establish discovery. Then explicitly add the intended shared path in the isolated profile and inspect for duplicate Claude/Grok discovery. Native parent must not get a worker roster or delegation routes until the policy gate is separately reviewed. Keep global instructions as a generated projection, never a second hand-maintained policy.

### 4. Authenticated canaries (owner only)

Authorize the intended account and confirm subscription entitlement, included usage, overage policy, retention and exact model IDs before any calls. Do not inject an API key unless you explicitly intend separately metered API usage. If browser login requires an environment unavailable in the scratch account, use the reviewed supported login method in the isolated environment rather than importing host credentials. Run `pilot_grok login`, then `pilot_grok models` and inspect configuration again. Use only a model ID and effort explicitly confirmed by your account and installed runtime; never assume the names Grok 4.7 or Composer 2.5 are the CLI IDs.

After verifying the strict sandbox and permission rules, with an explicit approved model and effort set in the shell, a first read-only canary can be attempted:

```sh
: "${MODEL:?set a verified, approved model ID}"
: "${EFFORT:?set a verified, approved effort}"
sid="$(uuidgen | tr '[:upper:]' '[:lower:]')"
pilot_grok --model "$MODEL" --effort "$EFFORT" --session-id "$sid" \
  --sandbox strict --max-turns 3 --no-subagents --no-memory --disable-web-search \
  --output-format streaming-json -p 'Read marker.txt only. Report its exact contents and the global and workspace rule markers.' \
  > "$pilot/first.jsonl" 2> "$pilot/first.stderr"
```

Review the recorded exit, actual runtime model and effort evidence, usage and terminal event. A successful exit or model echoed by the assistant does not attest identity. Do not fabricate a model-attest receipt. After checking the result, resume explicitly with `--resume "$sid"` in a separate run; do not use most-recent session selection. Verify session identity and continuity. Do not use `--always-approve` to fix a failing probe. Use the platform's existing bounded execution/admission procedure, and stop rather than retry automatically on quota or authorization errors.

For ACP, use the documented `grok agent stdio` handshake in the isolated environment. Capture raw private traces for initialize, authenticate, session/new, prompt, session/update, permission requests, terminal reason, cancellation and restart. Compare with `tools/subagent-bridge/src/fx-acp-supervisor.ts` and its existing fixtures; do not claim compatibility merely because both use JSON-RPC. The existing FX supervisor remains unchanged until the wire contract and lifecycle are actually established. Keep logs outside Git and scrub evidence before committing. Use a disposable test account or VM for writer/scope checks; permissions alone are not containment.

### 5. Record and promote only with evidence

Use the roadmap's GB-2 through GB-5 acceptance gates. Record per candidate: artifact SHA, CLI version, model/effort requested and independently observed, entitlement/usage and pricing source, terminal reason and exit status, session continuity, scope results, failures and redacted traces. Compare matched lab cases against the current FX/Pi baseline, with correctness first and economics second. Missing cost or token evidence is unknown, not zero. Do not integrate automatic routing, install on regular fleet hosts, use real proprietary repositories or register bridge workers before the owner accepts evidence.

Rollback: close only the pilot's own processes; preserve or delete the isolated scratch profile at the owner's discretion. No changes to `harnesses.json`, existing provider pins, sync defaults, or host launchers are required to run this pilot.
