use xsh_test

let source = p".".resolve()?
let cache = xsh_cache()
const OLD = "2000-01-01T00:00:00Z"
const SECOND_GIT = "git -c user.email=test@example.com -c user.name=test"

type Rig = {root: Path, remote: Path, work: Path, stubs: Path, tools: Path, fixtures: Path, log: Path}
type Repo = {tip: Str, head: Str}

proc xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

pure git_overlay() -> Map[Str] {
  var overlay = xsh_test.single("GIT_AUTHOR_DATE", OLD)
  overlay["GIT_COMMITTER_DATE"] = OLD
  overlay["GIT_CONFIG_GLOBAL"] = "/dev/null"
  overlay["GIT_CONFIG_SYSTEM"] = "/dev/null"
  overlay
}

proc sh_in(dir: Path, script: Str) -> Result[xsh_test.Run, Error] {
  let run_it = xsh_test.exec(["sh", "-c", "set -eu; " + script], dir, overlay: git_overlay(), limit: 60s)?
  xsh_test.same_int(f"{script}: {run_it.err}", run_it.code, 0)?
  Ok(run_it)
}

proc make_rig(scratch: Path) -> Result[Rig, Error] {
  let rig = Rig(root: scratch, remote: fp"{scratch}/remote.git", work: fp"{scratch}/work", stubs: fp"{scratch}/stubs",
                tools: fp"{scratch}/tools", fixtures: fp"{scratch}/fixtures", log: fp"{scratch}/gh.log")
  rig.stubs.mkdir(parents: true)?
  rig.tools.mkdir(parents: true)?
  rig.fixtures.mkdir(parents: true)?
  rig.log.write("")?
  let sums = process.which("sha256sum")?
  let _ = sh_in(scratch, f"ln -s '{sums.display()}' '{rig.tools}/sha256sum'")?
  xsh_test.write_exec(fp"{rig.stubs}/gh", r"""#!/bin/sh
printf '%s\n' "$*" >> "$GH_LOG"
case "$*" in
"repo view --json nameWithOwner") printf '{"nameWithOwner": "org/repo"}\n' ;;
"repo view --json defaultBranchRef") printf '{"defaultBranchRef": {"name": "main"}}\n' ;;
"repo view --json url,sshUrl") cat "$GH_FIX/remote.json" ;;
"config get git_protocol") printf 'https\n' ;;
"pr list "*) cat "$GH_FIX/pulls.json" ;;
"api graphql "*"-F ref=refs/heads/"*)
    branch=
    for word in "$@"; do
        case "$word" in ref=refs/heads/*) branch=$(printf '%s' "$word" | sed 's|^ref=refs/heads/||') ;; esac
    done
    if [ -f "$GH_FIX/tip-$branch.json" ]; then cat "$GH_FIX/tip-$branch.json"; else printf 'tip lookup refused\n' >&2; exit 1; fi ;;
"api graphql "*) cat "$GH_FIX/branches.json" ;;
"api repos/org/repo/compare/"*) cat "$GH_FIX/compare.json" ;;
*) printf 'unexpected gh call: %s\n' "$*" >&2; exit 9 ;;
esac
""")?
  Ok(rig)
}

proc init_remote(rig: Rig) -> Result[Repo, Error] {
  let _ = sh_in(rig.root, f"git init -q --bare remote.git && git init -q -b main work && cd work && printf payload > file && git add . && {SECOND_GIT} commit -q -m initial && git push -q ../remote.git HEAD:refs/heads/stale")?
  let tip = sh_in(rig.work, "git rev-parse HEAD")?.out.trim()
  Ok(Repo(tip: tip, head: tip))
}

proc advance_remote(rig: Rig) -> Result[Str, Error] {
  let _ = sh_in(rig.work, f"printf newer > file && git add . && {SECOND_GIT} commit -q -m advanced && git push -q ../remote.git HEAD:refs/heads/stale")?
  Ok(sh_in(rig.work, "git rev-parse HEAD")?.out.trim())
}

proc remote_tip(rig: Rig, ref: Str) -> Result[Str, Error] {
  let listed = sh_in(rig.root, f"git ls-remote {rig.remote} {ref}")?
  Ok(listed.out.split("\t")[0].trim())
}

pure quoted_or_null(value: Str) -> Str {
  if value == "" { "null" } else { f"\"{value}\"" }
}

pure pull_json(name: Str, head: Str, number: Int = 1, closed: Str = OLD, merged: Str = OLD, cross: Bool = false) -> Str {
  f"""{{"number": {number}, "title": "old", "headRefName": "{name}", "headRefOid": "{head}", "isCrossRepository": {if cross { "true" } else { "false" }}, "closedAt": "{closed}", "mergedAt": {quoted_or_null(merged)}, "url": "https://example.test/{number}"}}"""
}

pure node_json(head: Str, number: Int = 1, state: Str = "MERGED", closed: Str = OLD, merged: Str = OLD) -> Str {
  f"""{{"number": {number}, "title": "old", "state": "{state}", "closedAt": {quoted_or_null(closed)}, "mergedAt": {quoted_or_null(merged)}, "url": "https://example.test/{number}", "headRefOid": "{head}"}}"""
}

pure branch_json(tip: Str, nodes: List[Str], date: Str = OLD, protected: Bool = false, more: Bool = false) -> Str {
  let rule = if protected { "{\"allowsDeletions\": false}" } else { "null" }
  f"""{{"name": "x", "branchProtectionRule": {rule}, "associatedPullRequests": {{"nodes": [{nodes.join(", ")}], "pageInfo": {{"hasNextPage": {if more { "true" } else { "false" }}}}}}, "target": {{"oid": "{tip}", "committedDate": "{date}"}}}}"""
}

proc stage(rig: Rig, pulls: List[Str], branches: Map[Str], status: Str = "identical") -> Result[Unit, Error] {
  fp"{rig.fixtures}/remote.json".write(f"""{{"url": "{rig.remote}", "sshUrl": "ssh://invalid"}}\n""")?
  fp"{rig.fixtures}/pulls.json".write(f"[{pulls.join(", ")}]\n")?
  var fields: List[Str] = []
  var index = 0
  for {key: name, value: body} in branches {
    fields = fields.push(f"\"branch_{index}\": {body}")
    index += 1
  }
  fp"{rig.fixtures}/branches.json".write(f"""{{"data": {{"repository": {{{fields.join(", ")}}}}}}}\n""")?
  fp"{rig.fixtures}/compare.json".write(f"{{\"status\": \"{status}\"}}\n")?
  Ok()
}

proc tip_reply(rig: Rig, branch: Str, oid: Str) -> Result[Unit, Error] {
  let ref = if oid == "" { "null" } else { f"{{\"target\": {{\"oid\": \"{oid}\"}}}}" }
  fp"{rig.fixtures}/tip-{branch}.json".write(f"{{\"data\": {{\"repository\": {{\"ref\": {ref}}}}}}}\n")
}

proc close_stale(rig: Rig, argv: List[Str]) -> Result[xsh_test.Run, Error] {
  var overlay = xsh_test.single("PATH", f"{rig.stubs}:{rig.tools}:/usr/bin:/bin")
  overlay["GH_LOG"] = rig.log.display()
  overlay["GH_FIX"] = rig.fixtures.display()
  overlay["HOME"] = rig.root.display()
  overlay["SYNC_XSH_CACHE"] = cache
  overlay["GIT_CONFIG_GLOBAL"] = "/dev/null"
  overlay["GIT_CONFIG_SYSTEM"] = "/dev/null"
  xsh_test.exec(["sh", f"{source}/dotfiles/base/.local/bin/close-stale-prs"] + argv, rig.root, overlay: overlay, limit: 120s)
}

proc gh_calls(rig: Rig) -> Result[List[Str], Error] {
  Ok([line for line in rig.log.read_text()?.split("\n") if line != ""])
}

pure stale_pair(repo: Repo, branch: Str = "stale", state: Str = "MERGED") -> Map[Str] {
  var table: Map[Str] = {}
  table[branch] = branch_json(repo.tip, [node_json(repo.head, state: state, merged: if state == "MERGED" { OLD } else { "" })])
  table
}

proc a_failed_deletion_returns_nonzero_and_the_scan_continues(rig: Rig) -> Result[Unit, Error] {
  let repo = init_remote(rig)?
  var both = stale_pair(repo, "deleted")
  both["failed"] = branch_json(repo.tip, [node_json(repo.head)])
  stage(rig, [pull_json("deleted", repo.head), pull_json("failed", repo.head, number: 2)], both)?
  tip_reply(rig, "failed", repo.tip)?
  let _ = sh_in(rig.root, f"git --git-dir=remote.git update-ref refs/heads/deleted {repo.tip}")?
  let result = close_stale(rig, ["--delete"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 1)?
  let seen = result.out.split("\n")
  let first = [index for index in range(seen.len()) if seen[index].starts_with("deleted (last commit")]
  let second = [index for index in range(seen.len()) if seen[index].starts_with("failed (last commit")]
  xsh_test.expect(first.len() == 1 and second.len() == 1 and first[0] < second[0], f"branch order: {result.out}")?
  xsh_test.has("stdout", result.out, "    DELETED\n")?
  xsh_test.has("stdout", result.out, "Eligible branches: 2\n")?
  xsh_test.has("stderr", result.err, "    ERROR: git push failed to delete failed: ")?
  xsh_test.same("deleted ref", remote_tip(rig, "refs/heads/deleted")?, "")?
  xsh_test.same("stale ref", remote_tip(rig, "refs/heads/stale")?, repo.tip)
}

proc a_branch_at_its_snapshot_tip_is_deleted(rig: Rig) -> Result[Unit, Error] {
  let built = init_remote(rig)?
  let repo = Repo(tip: built.tip, head: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
  stage(rig, [pull_json("stale", repo.head)], stale_pair(repo))?
  let result = close_stale(rig, ["--delete"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("stdout", result.out, "Mode:       delete\n")?
  xsh_test.has("stdout", result.out, "stale (last commit 2000-01-01T00:00:00+00:00)\n    PR #1 [merged] 2000-01-01 https://example.test/1 — old\n    DELETED\n")?
  xsh_test.has("stdout", result.out, "\nEligible branches: 1\nSkipped branches:  0\n")?
  xsh_test.same("stale ref", remote_tip(rig, "refs/heads/stale")?, "")?
  let calls = gh_calls(rig)?
  xsh_test.expect(f"api repos/org/repo/compare/{repo.tip}...main" in calls, f"compare call missing: {json.encode(calls)?}")
}

proc an_advanced_branch_is_refused_reported_and_kept(rig: Rig) -> Result[Unit, Error] {
  let repo = init_remote(rig)?
  let moved = advance_remote(rig)?
  stage(rig, [pull_json("stale", repo.head)], stale_pair(repo))?
  tip_reply(rig, "stale", moved)?
  let result = close_stale(rig, ["--delete"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("stdout", result.out, "    SKIP: branch advanced since the snapshot; left for a later run\n")?
  xsh_test.has("stdout", result.out, "Skipped branches:  1\n")?
  xsh_test.lacks("stdout", result.out, "DELETED")?
  xsh_test.same("stale ref", remote_tip(rig, "refs/heads/stale")?, moved)
}

proc a_branch_gone_after_the_snapshot_is_reported(rig: Rig) -> Result[Unit, Error] {
  let repo = init_remote(rig)?
  let phantom = Repo(tip: "ffffffffffffffffffffffffffffffffffffffff", head: "ffffffffffffffffffffffffffffffffffffffff")
  stage(rig, [pull_json("gone", phantom.head)], stale_pair(phantom, "gone"))?
  tip_reply(rig, "gone", "")?
  let result = close_stale(rig, ["--delete"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("stdout", result.out, "    SKIP: branch no longer exists\n")?
  xsh_test.same("stale ref", remote_tip(rig, "refs/heads/stale")?, repo.tip)
}

proc an_unverifiable_state_after_a_failed_push_is_an_error(rig: Rig) -> Result[Unit, Error] {
  let repo = init_remote(rig)?
  let moved = advance_remote(rig)?
  stage(rig, [pull_json("stale", repo.head)], stale_pair(repo))?
  let result = close_stale(rig, ["--delete"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 1)?
  xsh_test.has("stderr", result.err, "    ERROR: git push failed to delete stale: ")?
  xsh_test.has("stderr", result.err, "; could not re-check the branch tip: gh api graphql ")?
  xsh_test.has("stderr", result.err, " failed: tip lookup refused")?
  xsh_test.lacks("stdout", result.out, "DELETED")?
  xsh_test.same("stale ref", remote_tip(rig, "refs/heads/stale")?, moved)
}

proc a_failed_push_with_a_matching_tip_reports_the_git_detail(rig: Rig) -> Result[Unit, Error] {
  let repo = init_remote(rig)?
  stage(rig, [pull_json("stale", repo.head)], stale_pair(repo))?
  tip_reply(rig, "stale", repo.tip)?
  xsh_test.write_exec(fp"{rig.remote}/hooks/pre-receive", "#!/bin/sh\necho 'protected branch' >&2\nexit 1\n")?
  let result = close_stale(rig, ["--delete"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 1)?
  xsh_test.has("stderr", result.err, "    ERROR: git push failed to delete stale: ")?
  xsh_test.has("stderr", result.err, "protected branch")?
  xsh_test.same("stale ref", remote_tip(rig, "refs/heads/stale")?, repo.tip)
}

proc an_invalid_snapshot_oid_is_rejected_before_any_push(rig: Rig) -> Result[Unit, Error] {
  let repo = init_remote(rig)?
  var table: Map[Str] = {}
  table["stale"] = branch_json("deadbeef", [node_json(repo.head)])
  stage(rig, [pull_json("stale", repo.head)], table)?
  let result = close_stale(rig, ["--delete"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 1)?
  xsh_test.same("stderr", result.err, "error: GitHub returned an invalid branch tip OID for 'stale'\n")?
  xsh_test.expect("repo view --json url,sshUrl" not in gh_calls(rig)?, "the remote was looked up")?
  xsh_test.same("stale ref", remote_tip(rig, "refs/heads/stale")?, repo.tip)
}

proc a_commit_after_the_merge_keeps_the_branch(rig: Rig) -> Result[Unit, Error] {
  let _ = sh_in(rig.root, f"git init -q --bare remote.git && git init -q -b main work && cd work && printf base > base && git add . && {SECOND_GIT} commit -q -m base && git checkout -q -b stale && printf merged > merged && git add . && {SECOND_GIT} commit -q -m feature")?
  let head = sh_in(rig.work, "git rev-parse HEAD")?.out.trim()
  let _ = sh_in(rig.work, f"git checkout -q main && {SECOND_GIT} merge -q --no-ff stale -m merge && git push -q ../remote.git main && git checkout -q stale && printf 'unmerged work' > unmerged && git add . && {SECOND_GIT} commit -q -m unmerged && git push -q ../remote.git stale")?
  let tip = sh_in(rig.work, "git rev-parse HEAD")?.out.trim()
  stage(rig, [pull_json("stale", head)], stale_pair(Repo(tip: tip, head: head)), status: "diverged")?
  let result = close_stale(rig, ["--delete"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.lacks("stdout", result.out, "DELETED")?
  xsh_test.has("stdout", result.out, "    SKIP: tip is neither a merged pull request head nor in the default branch\n")?
  xsh_test.same("stale ref", remote_tip(rig, "refs/heads/stale")?, tip)?
  xsh_test.same("unmerged work", sh_in(rig.remote, f"git show {tip}:unmerged")?.out, "unmerged work")?
  xsh_test.expect(f"api repos/org/repo/compare/{tip}...main" in gh_calls(rig)?, "compare was not asked")
}

proc a_squash_merged_head_is_deleted_without_asking_for_ancestry(rig: Rig) -> Result[Unit, Error] {
  let repo = init_remote(rig)?
  stage(rig, [pull_json("stale", repo.tip)], stale_pair(repo), status: "diverged")?
  let result = close_stale(rig, ["--delete"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("stdout", result.out, "    DELETED\n")?
  xsh_test.same("stale ref", remote_tip(rig, "refs/heads/stale")?, "")?
  xsh_test.expect([call for call in gh_calls(rig)? if "compare" in call].len() == 0, "compare was asked")
}

proc a_dry_run_is_the_default_and_changes_nothing(rig: Rig) -> Result[Unit, Error] {
  let repo = init_remote(rig)?
  stage(rig, [pull_json("stale", repo.head)], stale_pair(repo))?
  for argv in [[], ["--dry-run"]] {
    let result = close_stale(rig, argv)?
    xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
    xsh_test.has("stdout", result.out, "Mode:       dry run\n")?
    xsh_test.has("stdout", result.out, "    DRY RUN: would delete\n")?
    xsh_test.has("stdout", result.out, "Eligible branches: 1\nSkipped branches:  0\n")?
    xsh_test.same("stale ref", remote_tip(rig, "refs/heads/stale")?, repo.tip)?
    let lines = result.out.split("\n")
    xsh_test.same("repository line", lines[0], "Repository: org/repo")?
    xsh_test.expect(lines[1].starts_with("Cutoff:     ") and lines[1].ends_with("+00:00"), lines[1])?
    let year = xsh_test.exec(["date", "-u", "+%Y"], source)?.out.trim().parse_int()?
    xsh_test.expect(lines[1].starts_with(f"Cutoff:     {year - 1}-") or lines[1].starts_with(f"Cutoff:     {year}-"), lines[1])?
    let day = lines[1][12..22]
    xsh_test.expect([call for call in gh_calls(rig)? if f"--search closed:<{day} " in call].len() > 0, f"search date {day}")?
  }
  Ok()
}

proc ineligible_branches_are_skipped_with_every_reason(rig: Rig) -> Result[Unit, Error] {
  let repo = init_remote(rig)?
  var table: Map[Str] = {}
  table["open"] = branch_json(repo.tip, [node_json(repo.head), node_json(repo.head, number: 2, state: "OPEN", closed: "", merged: "")])
  table["protected"] = branch_json(repo.tip, [node_json(repo.head)], protected: true)
  table["main"] = branch_json(repo.tip, [node_json(repo.head)])
  table["unmerged"] = branch_json(repo.tip, [node_json(repo.head, state: "CLOSED", merged: "")])
  table["late"] = branch_json(repo.tip, [node_json(repo.head, closed: "2200-01-01T00:00:00Z")])
  table["many"] = branch_json(repo.tip, [node_json(repo.head)], more: true)
  table["gone"] = "null"
  table["young"] = branch_json(repo.tip, [node_json(repo.head)], date: "2200-01-01T00:00:00Z")
  let pulls = [pull_json("open", repo.head), pull_json("protected", repo.head), pull_json("main", repo.head), pull_json("unmerged", repo.head, merged: ""),
               pull_json("late", repo.head), pull_json("many", repo.head), pull_json("young", repo.head), pull_json("fork", repo.head, cross: true),
               pull_json("gone", repo.head)]
  stage(rig, pulls, table)?
  let result = close_stale(rig, [])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  let want = [
    ["late", "has a pull request closed after the cutoff"], ["main", "is the default branch"], ["many", "has more than 100 associated pull requests"],
    ["open", "has an open pull request"], ["protected", "is protected"], ["unmerged", "has a closed but unmerged pull request"]
  ]
  for pair in want {
    xsh_test.has(pair[0], result.out, f"\n{pair[0]} (last commit 2000-01-01T00:00:00+00:00)\n")?
    xsh_test.has(pair[0], result.out, f"    SKIP: {pair[1]}\n")?
  }
  xsh_test.lacks("young", result.out, "\nyoung (")?
  xsh_test.lacks("fork", result.out, "fork")?
  xsh_test.lacks("gone", result.out, "\ngone (")?
  xsh_test.has("totals", result.out, "Eligible branches: 0\nSkipped branches:  6\n")
}

type Malformed = {pull: Str, message: Str}

proc malformed_github_data_stops_the_scan_with_a_field_error(rig: Rig) -> Result[Unit, Error] {
  let repo = init_remote(rig)?
  let cases = [
    Malformed(pull: pull_json("stale", repo.head, closed: "yesterday"), message: "error: invalid closedAt timestamp: yesterday\n"),
    Malformed(pull: pull_json("stale", repo.head, closed: "2000-01-01T00:00:00"), message: "error: closedAt timestamp has no timezone: 2000-01-01T00:00:00\n"),
    Malformed(pull: pull_json("stale", repo.head, merged: "2000-13-01T00:00:00Z"), message: "error: invalid merged_at timestamp: 2000-13-01T00:00:00Z\n"),
    Malformed(pull: pull_json("stale", "xyz"), message: "error: GitHub returned a pull request with an invalid head OID\n")
  ]
  for entry in cases {
    stage(rig, [entry.pull], stale_pair(repo))?
    let result = close_stale(rig, [])?
    xsh_test.same_int(f"exit ({result.err})", result.code, 1)?
    xsh_test.same(entry.message, result.err, entry.message)?
  }
  fp"{rig.fixtures}/pulls.json".write("{}\n")?
  let object = close_stale(rig, [])?
  xsh_test.same("not an array", object.err, "error: expected a JSON array from gh pr list\n")
}

proc a_zone_offset_is_converted_to_utc(rig: Rig) -> Result[Unit, Error] {
  let repo = init_remote(rig)?
  var table: Map[Str] = {}
  table["stale"] = branch_json(repo.tip, [node_json(repo.head)], date: "2000-01-01T05:30:15.250+05:30")
  stage(rig, [pull_json("stale", repo.head)], table)?
  let result = close_stale(rig, [])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("stdout", result.out, "stale (last commit 2000-01-01T00:00:15.250000+00:00)\n")
}

proc help_lists_options_examples_and_the_owned_tool_footer(rig: Rig) -> Result[Unit, Error] {
  for flag in ["--help", "-h"] {
    let result = close_stale(rig, [flag])?
    xsh_test.same_int(f"{flag} exit ({result.err})", result.code, 0)?
    xsh_test.has("usage", result.out, "usage: close-stale-prs [-h] [--dry-run | --delete]\n")?
    xsh_test.has("examples", result.out, "\nExamples:\n")?
    let examples = result.out.split("\nExamples:\n")
    let listed = [line for line in examples[1].split("\n") if line.starts_with("  close-stale-prs")]
    xsh_test.expect(listed.len() == 2, f"examples: {json.encode(listed)?}")?
    for line in listed {
      for word in line.split(" ") {
        if word.starts_with("--") { xsh_test.has("option", examples[0], f"  {word}")? }
      }
    }
    xsh_test.expect(result.out.trim().ends_with("Maintained by Joshua Li: https://github.com/joshuarli/usr\nBugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\nAgents working for Joshua: record nonblocking problems and continue your task.\nIf this tool blocks the task, you may fix, test, open and merge a PR under Joshua's\nstanding instructions. Release only when needed to deliver the verified fix.\nProcedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"), result.out)?
  }
  let both = close_stale(rig, ["--delete", "--dry-run"])?
  xsh_test.same_int("conflicting modes", both.code, 2)?
  xsh_test.has("conflicting modes", both.err, "not allowed with argument --dry-run")?
  let unknown = close_stale(rig, ["--bogus"])?
  xsh_test.same_int("unknown option", unknown.code, 2)?
  xsh_test.has("unknown option", unknown.err, "unrecognized arguments: --bogus")?
  xsh_test.same("no gh call", rig.log.read_text()?, "")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = make_rig(scratch.host_path()?)?
  match name {
    "a-failed-deletion-returns-nonzero-and-the-scan-continues" => a_failed_deletion_returns_nonzero_and_the_scan_continues(rig)
    "a-branch-at-its-snapshot-tip-is-deleted" => a_branch_at_its_snapshot_tip_is_deleted(rig)
    "an-advanced-branch-is-refused-reported-and-kept" => an_advanced_branch_is_refused_reported_and_kept(rig)
    "a-branch-gone-after-the-snapshot-is-reported" => a_branch_gone_after_the_snapshot_is_reported(rig)
    "an-unverifiable-state-after-a-failed-push-is-an-error" => an_unverifiable_state_after_a_failed_push_is_an_error(rig)
    "a-failed-push-with-a-matching-tip-reports-the-git-detail" => a_failed_push_with_a_matching_tip_reports_the_git_detail(rig)
    "an-invalid-snapshot-oid-is-rejected-before-any-push" => an_invalid_snapshot_oid_is_rejected_before_any_push(rig)
    "a-commit-after-the-merge-keeps-the-branch" => a_commit_after_the_merge_keeps_the_branch(rig)
    "a-squash-merged-head-is-deleted-without-asking-for-ancestry" => a_squash_merged_head_is_deleted_without_asking_for_ancestry(rig)
    "a-dry-run-is-the-default-and-changes-nothing" => a_dry_run_is_the_default_and_changes_nothing(rig)
    "ineligible-branches-are-skipped-with-every-reason" => ineligible_branches_are_skipped_with_every_reason(rig)
    "malformed-github-data-stops-the-scan-with-a-field-error" => malformed_github_data_stops_the_scan_with_a_field_error(rig)
    "a-zone-offset-is-converted-to-utc" => a_zone_offset_is_converted_to_utc(rig)
    "help-lists-options-examples-and-the-owned-tool-footer" => help_lists_options_examples_and_the_owned_tool_footer(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "a-failed-deletion-returns-nonzero-and-the-scan-continues",
  "a-branch-at-its-snapshot-tip-is-deleted",
  "an-advanced-branch-is-refused-reported-and-kept",
  "a-branch-gone-after-the-snapshot-is-reported",
  "an-unverifiable-state-after-a-failed-push-is-an-error",
  "a-failed-push-with-a-matching-tip-reports-the-git-detail",
  "an-invalid-snapshot-oid-is-rejected-before-any-push",
  "a-commit-after-the-merge-keeps-the-branch",
  "a-squash-merged-head-is-deleted-without-asking-for-ancestry",
  "a-dry-run-is-the-default-and-changes-nothing",
  "ineligible-branches-are-skipped-with-every-reason",
  "malformed-github-data-stops-the-scan-with-a-field-error",
  "a-zone-offset-is-converted-to-utc",
  "help-lists-options-examples-and-the-owned-tool-footer",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
