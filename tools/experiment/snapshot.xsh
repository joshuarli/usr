##! Candidate snapshots: the working tree published as a commit on a ref, with a retained patch.

use gitops
use state
use stdlib.git
use value

## Why a candidate built on an older checkout cannot be measured against the accepted revision.
export proc stale_basis_error(root: Path, experiment: Str, basis: Str, accepted: Str) -> Result[Str, Error] {
  let changed = git.output(root, ["diff", "--name-only", "-z", "--no-renames", basis + "..." + accepted])?.utf8()?
  let paths = [item for item in changed.split("\u{0}") if item != ""]
  var shown = paths[0..if paths.len() > 5 { 5 } else { paths.len() }].join(separator: ", ")
  if paths.len() > 5 { shown = shown + f", ... ({paths.len()} paths)" }
  let missing = if paths.is_empty() { "" } else { f"; accepted changed {shown} since that basis" }
  Ok(f"candidate is based on HEAD {basis}, which does not contain the accepted revision {accepted}{missing}. Check out " +
     state.accepted_ref(experiment) + " and rebuild the candidate on it, or re-point the experiment with experiment baseline --revision REV")
}

proc tree_of(root: Path, head: Str, index: Path) -> Result[Str, Error] {
  let variables = ["GIT_INDEX_FILE=" + index.display()]
  let _ = git.text(root, ["read-tree", head], variables: variables)?
  let _ = git.text(root, ["add", "-A"], variables: variables)?
  Ok(git.text(root, ["write-tree"], variables: variables)?.trim())
}

proc patch_file(state_dir: Path, attempt: Int) -> Path {
  fp"{state_dir}/candidates/{attempt:04}.patch"
}

## Publish the working tree on top of HEAD as a commit on the attempt's ref, and retain its patch.
## A checkout whose HEAD does not descend from the accepted revision still publishes both, then fails.
export proc candidate(root: Path, state_dir: Path, experiment: Str, accepted: Str, attempt: Int, hypothesis: Str) -> Result[state.Snapshot, Error] {
  let head = git.commit_id(root, "HEAD")?
  let scratch = fp"{state_dir}/tmp"
  scratch.mkdir(true)?
  let index = fp"{scratch}/index-{value.token(16)}"
  let built = tree_of(root, head, index)
  if state.kind_of(index) != null {
    let _ = index.remove()
  }
  let tree = built?
  let accepted_tree = git.text(root, ["rev-parse", accepted + "^{tree}"])?.trim()
  value.ensure(tree != accepted_tree, "candidate is identical to the accepted revision")?
  let based = git.is_ancestor(root, accepted, head)?
  let parent = if based { accepted } else { head }
  let summary = hypothesis.trim()
  let message = f"experiment {attempt}: " + (if summary.count_chars() > 200 { summary[0..200] } else { summary })
  let commit = git.text(root, ["-c", "user.name=usr-experiment", "-c", "user.email=experiment@usr.invalid", "commit-tree", tree,
                                 "-p", parent, "-m", message])?.trim()
  let reference = "refs/experiments/" + experiment + "/" + f"{attempt}"
  let _ = git.text(root, ["update-ref", "--stdin"], input: bytes.from_text(f"create {reference} {commit}\n"))?
  let retained = patch_file(state_dir, attempt)
  retained.parent().mkdir(true)?
  value.ensure(state.kind_of(retained) == null, f"candidate patch already exists: {retained.display()}")?
  value.write_private(retained, git.output(root, ["diff", "--binary", parent, commit])?)?
  if !based { return Err(value.failure(stale_basis_error(root, experiment, head, accepted)?)) }
  Ok(state.Snapshot(commit: commit, ref: reference, patch: retained.display(), head: head, tree: tree))
}

## The candidate a pending operation published before it stopped, rebuilt from its ref; null when none was.
export proc recover(root: Path, current: state.State, state_dir: Path, pending: state.Pending) -> Result[state.Snapshot?, Error] {
  let reference = "refs/experiments/" + current.experiment + "/" + f"{pending.attempt}"
  let commit = gitops.optional(root, ["rev-parse", "--verify", reference])
  if commit == null { return Ok(null) }
  let found = commit ?? ""
  let retained = patch_file(state_dir, pending.attempt)
  if state.kind_of(retained) == null {
    value.write_private(retained, git.output(root, ["diff", "--binary", found + "^", found])?)?
  }
  let tree = git.text(root, ["rev-parse", found + "^{tree}"])?.trim()
  Ok(state.Snapshot(commit: found, ref: reference, patch: retained.display(), head: null, tree: tree))
}
