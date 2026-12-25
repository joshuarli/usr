##! Finds the state directory that holds a session named from any worktree of its repository.

use json_record as records
use lane_git
use session_record

error LocationError = Invalid

## Where a session's records are, and the worktree it works in.
export type Location = {state_directory: Path, worktree: Str}

pure invalid(message: Str) -> Error {
  LocationError.Invalid(message)
}

proc common_directory(worktree: Path) -> Result[Path, Error] {
  fp"{lane_git.read(worktree, ["rev-parse", "--path-format=absolute", "--git-common-dir"])?}".resolve()
}

## Resolves a session from its ID and a path in its repository.
export proc resolve(given: Str, id: Str) -> Result[Location, Error] {
  return Err(invalid("Invalid cwd")) when given.trim() == "" or records.units(given) > 4096
  let input = path.absolute(fp"{given}")?.normalize()
  let missing = invalid(f"not a Git worktree: {input}")
  let common = common_directory(input.resolve() ?? { |_| return Err(missing) }) ?? { |_| return Err(missing) }
  return Err(invalid("Invalid worker ID")) when !session_record.is_session_id(id)
  let state_directory = common.parent() / ".work" / "worker-bridge"
  let location = state_directory / f"{id}.json"
  let value = match records.read(location) {
    Ok(decoded) => decoded
    Err(records.FileError.Missing {..}) => {
      return Err(invalid(f"no session record at {location}; the given path belongs to a different repository or the session ID is unknown"))
    }
    Err(failure) => { return Err(invalid(f"unreadable session record at {location}: {failure.message}")) }
  }
  let recorded = records.text(records.object(value) ?? {}, "cwd") ?? ""
  return Err(invalid("Invalid persisted worker session")) when recorded == ""
  let worktree = fp"{recorded}".resolve() ?? { |_| return Ok(Location(state_directory:, worktree: recorded)) }
  let own = common_directory(worktree) ?? { |_| return Ok(Location(state_directory:, worktree: recorded)) }
  return Err(invalid(f"Session {id} belongs to a different repository: {recorded}")) when own != common
  Ok(Location(state_directory:, worktree: worktree.display()))
}
