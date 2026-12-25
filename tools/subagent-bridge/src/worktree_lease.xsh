##! Releases the lease that a finished session still holds on its worktree.

error LeaseError = Unrecognized

const SESSION_ID = rx"^usrw_[0-9a-f-]{36}$"

type Owner = {version: Int, cwd: Str, session_id: Str}

proc owner_of(lease: Path, cwd: Str) -> Result[Str?, Error] {
  match fs.stat(lease) {
    Ok(stat) => { return Err(LeaseError.Unrecognized("Unrecognized worktree lease path; inspect before retrying")) when stat.kind != "dir" }
    Err(is NotFound) => { return Ok(null) }
    Err(failure) => { return Err(failure) }
  }
  let owner = json.decode((lease / "owner.json").read_text()?)?.require(Owner)?
  return Err(LeaseError.Unrecognized("Invalid worktree admission lease")) when owner.version != 1 or owner.cwd != cwd or !SESSION_ID.matches(owner.session_id)
  Ok(owner.session_id)
}

## Releases the lease on a worktree when the given session holds it, and leaves any other lease alone.
export proc release(state_directory: Path, cwd: Str, session_id: Str) -> Result[Unit, Error] {
  let name = f".active-worktree-{bytes.from_text(cwd).sha256().hex()}"
  let holder = owner_of(state_directory / name, cwd)?
  return Ok() when holder != session_id
  with state = fs.open_root(state_directory)? {
    state.remove(fp"{name}/owner.json".require()?)?
    state.remove(fp"{name}".require()?, dir: true)
  }
}
