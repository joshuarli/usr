##! The lease that keeps one worker at a time on a worktree. It outlives the process that took it, so a crash never frees a worktree in use.

## The lease is not one this bridge can judge, or it belongs to another session.
export error LeaseError = Unrecognized | Taken

const SESSION_ID = rx"^usrw_[0-9a-f-]{36}$"
const ALREADY_EXISTS = 17

type Owner = {version: Int, cwd: Str, session_id: Str}

pure name_of(cwd: Str) -> Str {
  f".active-worktree-{bytes.from_text(cwd).sha256().hex()}"
}

## The session that holds a worktree, or null.
export proc holder(state_directory: Path, cwd: Str) -> Result[Str?, Error] {
  let lease = state_directory / name_of(cwd)
  match fs.stat(lease) {
    Ok(stat) => { return Err(LeaseError.Unrecognized("Unrecognized worktree lease path; inspect before retrying")) when stat.kind != "dir" }
    Err(is NotFound) => { return Ok(null) }
    Err(failure) => { return Err(failure) }
  }
  let recorded = json.decode((lease / "owner.json").read_text() ?? "") ?? { |_|
    return Err(LeaseError.Unrecognized("Incomplete worktree admission lease; inspect before retrying"))
  }
  let invalid = LeaseError.Unrecognized("Invalid worktree admission lease")
  let owner = recorded.require(Owner) ?? { |_| return Err(invalid) }
  return Err(invalid) when owner.version != 1 or owner.cwd != cwd or !SESSION_ID.matches(owner.session_id)
  Ok(owner.session_id)
}

## Takes a free worktree for a session.
export proc claim(state_directory: Path, cwd: Str, session_id: Str) -> Result[Unit, Error] {
  return Err(LeaseError.Unrecognized("Invalid worker session ID")) when !SESSION_ID.matches(session_id)
  let lease = state_directory / name_of(cwd)
  match lease.mkdir(parents: false) {
    Ok(_) => lease.chmod(0o700)?
    Err(failure) => {
      return Err(failure) when failure.errno != ALREADY_EXISTS
      let current = holder(state_directory, cwd)? ?? "(unidentified)"
      return Err(LeaseError.Taken(f"Worktree already has active worker {current}; inspect it before starting another"))
    }
  }
  with state = fs.open_root(state_directory)? {
    let owner = f"{name_of(cwd)}/owner.json"
    errdefer {
      let _ = state.remove(fp"{owner}".require()?)
      let _ = state.remove(fp"{name_of(cwd)}".require()?, dir: true)
    }
    state.write_atomic(fp"{owner}".require()?, json.encode({version: 1, cwd, session_id}, field_order: ["version", "cwd", "session_id"])? + "\n", mode: 0o600)?
    state.fsync(fp"{owner}".require()?)
  }
}

## Makes sure that a session holds its worktree, taking a free one again.
export proc ensure(state_directory: Path, cwd: Str, session_id: Str) -> Result[Unit, Error] {
  let current = holder(state_directory, cwd)?
  return Ok() when current == session_id
  return Err(LeaseError.Taken(f"Worktree is active for worker {current}")) when current != null
  claim(state_directory, cwd, session_id)
}

## Releases the lease on a worktree when the given session holds it, and leaves any other lease alone; whether it released one.
export proc release(state_directory: Path, cwd: Str, session_id: Str) -> Result[Bool, Error] {
  return Ok(false) when holder(state_directory, cwd)? != session_id
  let name = name_of(cwd)
  with state = fs.open_root(state_directory)? {
    state.remove(fp"{name}/owner.json".require()?)?
    state.remove(fp"{name}".require()?, dir: true)?
  }
  Ok(true)
}
