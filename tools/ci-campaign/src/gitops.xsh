##! Whether a candidate descends from its base.

use jv
use model
use stdlib.git

## The lineage of a candidate: verified when the repository shows base as its ancestor.
export proc verify_lineage(repo: Str?, base: Str, candidate: Str) -> Result[model.LineageRecord, Error] {
  var lineage = model.LineageRecord(status: .Unverified, base: base, candidate: candidate, repo: repo, detail: null)
  if repo == null {
    lineage.detail = "proposed without --repo; ancestry was not checked"
    return Ok(lineage)
  }
  let root = Path(repo)
  for revision in [base, candidate] {
    if let Err(failure) = git.commit_id(root, revision) {
      lineage.detail = "lineage could not be checked: " + failure.message
      return Ok(lineage)
    }
  }
  if !(git.is_ancestor(root, base, candidate) ?? { |failure| return Err(jv.invalid(failure.message)) }) {
    lineage.status = .LineageRejected
    lineage.detail = "candidate " + candidate + " is not a descendant of base " + base + " in " + repo
    return Ok(lineage)
  }
  lineage.status = .Verified
  Ok(lineage)
}
