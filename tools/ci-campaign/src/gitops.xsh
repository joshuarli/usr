##! Read-only git queries: whether a candidate descends from its base.

use errors
use jv
use model

## The exit status and text a git command produced.
export type GitOutput = {code: Int, stdout: Str, stderr: Str}

proc run_git(repo: Str, args: List[Str]) -> Result[GitOutput, Error] {
  let argv = ["-C", repo] + args
  let attempt = try run.capture --text --timeout=60s git @argv
  match attempt {
    Ok(out) => Ok(GitOutput(code: out.status.exit_code()?, stdout: out.stdout, stderr: out.stderr))
    Err(ProcessError.Timeout {..}) => Err(jv.invalid("git " + args[0] + " in " + repo + " timed out after 60s"))
    Err(failure) => Err(errors.CampaignError.Operation(failure.message))
  }
}

## The full commit ID a revision names in a repository.
export proc git_describe(repo: Str, revision: Str) -> Result[Str, Error] {
  let result = run_git(repo, ["rev-parse", "--verify", "--end-of-options", revision + "^{commit}"])?
  if result.code != 0 {
    return Err(jv.invalid("git cannot resolve " + revision + " in " + repo))
  }
  Ok(result.stdout.trim())
}

## Whether base is an ancestor of candidate.
export proc git_is_ancestor(repo: Str, base: Str, candidate: Str) -> Result[Bool, Error] {
  let result = run_git(repo, ["merge-base", "--is-ancestor", "--end-of-options", base, candidate])?
  if result.code != 0 and result.code != 1 {
    return Err(jv.invalid("git merge-base failed in " + repo + ": " + result.stderr.trim()))
  }
  Ok(result.code == 0)
}

## The lineage of a candidate: verified when the repository shows base as its ancestor.
export proc verify_lineage(repo: Str?, base: Str, candidate: Str) -> Result[model.LineageRecord, Error] {
  var lineage = model.LineageRecord(status: .Unverified, base: base, candidate: candidate, repo: repo, detail: null)
  if repo == null {
    lineage.detail = "proposed without --repo; ancestry was not checked"
    return Ok(lineage)
  }
  match git_describe(repo, base) {
    Ok(_) => {}
    Err(failure) => {
      lineage.detail = "lineage could not be checked: " + failure.message
      return Ok(lineage)
    }
  }
  match git_describe(repo, candidate) {
    Ok(_) => {}
    Err(failure) => {
      lineage.detail = "lineage could not be checked: " + failure.message
      return Ok(lineage)
    }
  }
  if !git_is_ancestor(repo, base, candidate)? {
    lineage.status = .LineageRejected
    lineage.detail = "candidate " + candidate + " is not a descendant of base " + base + " in " + repo
    return Ok(lineage)
  }
  lineage.status = .Verified
  Ok(lineage)
}
