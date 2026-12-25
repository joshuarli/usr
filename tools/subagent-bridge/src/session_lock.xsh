##! The lock on a worker session record. Its file names the process that holds it, in the form the bridge's earlier releases read and write.

use json_record as records
use process_table

## Another process holds the lock, or its file names no holder and somebody has to remove it.
export error LockError = Busy | Unverified

## A lock this process holds.
export type Held = {file: Path, token: Str}

type Holder = {pid: Int, proc_start: Str?, token: Str}

const ALREADY_EXISTS = 17
const ATTEMPTS = 3

proc holder_of(file: Path) -> Result[Holder?, Error] {
  let unverified = LockError.Unverified(f"{file} names no holder")
  let value = match records.read(file) {
    Ok(found) => records.object(found) ?? {}
    Err(records.FileError.Missing {..}) => { return Ok(null) }
    Err(_) => { return Err(unverified) }
  }
  let proc_start = records.field(value, "proc_start").require(Str?) ?? { |_| return Err(unverified) }
  let pid = records.integer(value, "pid") ?? 0
  guard let token = records.text(value, "token") else { return Err(unverified) }
  return Err(unverified) when pid <= 0 or "proc_start" not in value
  Ok(Holder(pid:, proc_start:, token:))
}

proc gone(holder: Holder) -> Bool {
  !process_table.exists(holder.pid) or (holder.proc_start != null and !process_table.may_match(holder.pid, holder.proc_start ?? ""))
}

# Another process may replace the lock between the look and the move, so what was moved is looked at again and put back.
proc reclaim(file: Path, token: Str) -> Result[Unit, Error] {
  let moved = fp"{file}.{records.uuid()?}.dead"
  match file.rename(to: moved) {
    Ok(_) => ()
    Err(is NotFound) => { return Ok() }
    Err(failure) => { return Err(failure) }
  }
  let seen = holder_of(moved) ?? null
  if seen == null or seen.token != token { let _ = moved.hardlink(at: file) }
  moved.remove()
}

## Takes the lock, first from a holder that has provably ended.
export proc acquire(file: Path) -> Result[Held, Error] {
  let pid = process.current_pid()?
  let token = records.uuid()?
  let staged = fp"{file}.{token}.tmp"
  staged.write_new(json.encode({pid, proc_start: process_table.start_time(pid), token})?)?
  defer { let _ = staged.remove() }
  staged.chmod(0o600)?
  for _ in range(ATTEMPTS) {
    match staged.hardlink(at: file) {
      Ok(_) => { return Ok(Held(file:, token:)) }
      Err(failure) => { return Err(failure) when failure.errno != ALREADY_EXISTS }
    }
    if let holder = holder_of(file)? {
      return Err(LockError.Busy(f"process {holder.pid} holds {file}")) when !gone(holder)
      reclaim(file, holder.token)?
    }
  }
  Err(LockError.Busy(f"{file} keeps changing hands"))
}

## Gives the lock back. A lock another process has taken since stays.
export proc release(held: Held) -> Result[Unit, Error] {
  let current = holder_of(held.file) ?? null
  return Ok() when current == null or current.token != held.token
  held.file.remove()
}
