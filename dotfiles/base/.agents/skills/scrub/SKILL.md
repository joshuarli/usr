---
name: scrub
description: "Use for /scrub: audit a repository and its full Git history for private or real-life information (peoples names, handles, emails, captured datasets, local paths), classify what must go, and prepare a backed-up rewrite that replaces it with synthetic fixtures. Skip live credential incidents."
disable-model-invocation: true
metadata:
  opencode/autoinvoke: "false"
---

# Scrub private information from a repository

## Settle the policy before scanning

- Ask the owner which identities are acceptable. Their own name and public handle are usually fine; a personal email address usually is not. Replace it with the GitHub `users.noreply` address rather than deleting attribution.
- Classify every hit into one of four buckets and record why:
  - **Scrub**: third-party handles, display names, user/post IDs, verbatim captured text, follow/like state, local home paths, captured datasets exported from a real account.
  - **Keep**: legal attribution in vendored code and license headers (copyright holder names/emails), upstream project credits, public figures used as documented examples.
  - **Keep**: synthetic fixtures (`example.com`, `alice`/`bob`, fake tokens, reserved `.localhost` hosts, package scopes, decorators, `@2x.png`).
  - **Rotate first**: real credentials, cookies, session tokens. A history rewrite does not invalidate them; rotate at the provider before touching history.
- Read `TODO.md`, `docs/rfc/`, and issue notes first. The owner may already have written the decision and the affected paths; a draft RFC is not authorization, but it is the best map of the exposure.

## Audit the whole object store, not just HEAD

- Inventory local branches, tags, notes, stash, remote branches, host-managed `refs/pull/*`, and any `refs/preserved/*` or other local-only namespaces. Record object IDs before any rewrite.
- Scan commit metadata (`%an <%ae>`, `%cn <%ce>`, `Co-Authored-By` trailers) separately from file content.
- Walk every blob reachable from `--all`, not only checked-out files. Search for: email domains, `x.com|twitter.com|instagram.com|threads.net` URL handles, `@handle` tokens, `username|screen_name|handle|display_name` fields, `sessionid|csrftoken|Cookie:` headers, private-key headers, token prefixes, and `/Users/<name>/`, `/home/<name>/`, `C:\Users\`, `/var/folders/`.
- Rank blobs by size and inspect the largest non-generated ones. Real captured datasets (TSV/JSONL archives, saved conversations) are usually the largest blobs that are not build output or generated bindings; a retired file can still dominate history.
- When a fixture contains real data, inspect its consumers. Replace the fixture and its paired assertions with the same synthetic values so tests stay green in every rewritten commit.

## Back up, then rewrite in an isolated clone

- Save a `git clone --mirror` outside both the repo object store and disposable scratch. Clone from that mirror into an independent directory and verify `fsck` and ref counts before proceeding. Record the backup path and restore commands in the report.
- Rewrite a fresh mirror clone with an explicit allowlist of rules; leave the working checkout and remote untouched until the candidate is approved.
- Use `git filter-repo` (`uv tool install git-filter-repo` when missing). Its callbacks take Python *bodies*, so any helper file must be ASCII-only: bytes literals reject non-ASCII characters, including em dashes.
- Drop whole dataset files with `--file-info-callback` returning `(None, mode, blob_id)`. Replace a real fixture wholesale by returning `value.insert_file_with_contents(synthetic)` for that filename.
- `--replace-text` is skipped when `--file-info-callback` is present. Pass the rules file anyway and call `value.apply_replace_text(contents)` inside the callback, inserting a new blob only when the contents changed. Apply the same file to `--replace-message` for commit messages.
- Large obsolete artifacts in the same history are handled by [git-history-trim](../git-history-trim/SKILL.md), not by these rules.
- Rewrite only the email fields with `--email-callback`; keep author names unless the owner asks otherwise. Keep commit counts and ref topology stable.

## Verify the candidate

- Re-scan every rewritten ref for each known sensitive needle; require zero hits. Confirm removed paths are absent and that `git fsck` is clean.
- Check commit and ref counts against the backup, measure packed size before and after from comparably packed copies, and verify paired fixture/test values and JSON validity for any synthetic replacement.
- Run the narrowest existing check for each affected current-tree consumer; do not widen to a full suite without a specific risk.
- State plainly what a rewrite cannot do: GitHub `refs/pull/*` pins, cached commit SHAs, forks, and other clones still expose old objects. Rewriting an already-public repo removes content from ordinary clones, not from every copy.

## Publish only after confirmation

- Present the exact rules, removed and retained material, size change, backup location, verification, affected refs, and hosting caveats. Ask for explicit confirmation of that candidate before force-pushing or resetting working checkouts.
- After approval, re-read live remote refs; if they drift, update the candidate and ask again. Push only approved writable refs with per-ref leases, then verify a fresh ordinary clone and keep the backup available.
- Update the working checkouts to the rewritten history and tell every collaborator to re-clone rather than merge, so old objects cannot be reintroduced.

**Report:** policy decisions and their owner, needles scanned and residual count, files removed/replaced, packed bytes before and after, backup location and restore commands, verification performed, ref scope, publication status, and exposure that remains outside your control.
