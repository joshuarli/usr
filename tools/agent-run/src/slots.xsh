##! Parse slot-pool specs and order the slots a lane may reserve.

## Raised when a slot-pool spec is malformed.
export error SlotError = Invalid

## The default pool: the build slots, N = 1 to 8. Lanes take these with `flock` for their own builds.
export const BUILD_POOL = "/tmp/stuff-build-slot-{N}.lock:1-8"

## A pool of numbered slots. The build lock for slot N is lock_prefix + N + lock_suffix; agent-run
## reserves the sibling lock file named by reservation, never the build lock itself.
export type Pool = {
  spec: Str,
  lock_prefix: Str,
  lock_suffix: Str,
  lo: Int,
  hi: Int,
}

## Parse "build" or "TEMPLATE:LO-HI", where TEMPLATE is an absolute path containing {N} once.
export proc parse_pool(spec: Str) -> Result[Pool, Error] {
  let text = if spec == "build" { BUILD_POOL } else { spec }
  let colon = text.split(":")
  if colon.len() < 2 {
    return Err(SlotError.Invalid(f"slot pool {spec}: expected build or TEMPLATE:LO-HI"))
  }
  let range = colon[colon.len() - 1]
  let pattern = colon[0..colon.len() - 1].join(separator: ":")
  let ends = range.split("-")
  if ends.len() != 2 {
    return Err(SlotError.Invalid(f"slot pool {spec}: range must be LO-HI"))
  }
  let lo = match ends[0].parse_int() {
    Ok(value) => value
    Err(_) => { return Err(SlotError.Invalid(f"slot pool {spec}: LO must be an integer")) }
  }
  let hi = match ends[1].parse_int() {
    Ok(value) => value
    Err(_) => { return Err(SlotError.Invalid(f"slot pool {spec}: HI must be an integer")) }
  }
  if lo < 0 or hi < lo or hi - lo > 63 {
    return Err(SlotError.Invalid(f"slot pool {spec}: range must satisfy 0 <= LO <= HI with at most 64 slots"))
  }
  if !pattern.starts_with("/") {
    return Err(SlotError.Invalid(f"slot pool {spec}: TEMPLATE must be an absolute path"))
  }
  let halves = pattern.split("{N}")
  if halves.len() != 2 {
    return Err(SlotError.Invalid(f"slot pool {spec}: TEMPLATE must contain {{N}} exactly once"))
  }
  if "\n" in pattern {
    return Err(SlotError.Invalid(f"slot pool {spec}: TEMPLATE must not contain a newline"))
  }
  Ok(Pool(spec: spec, lock_prefix: halves[0], lock_suffix: halves[1], lo: lo, hi: hi))
}

## Slot numbers in the order a lane tries them: the preferred one first, then ascending.
export proc order(pool: Pool, preferred: Str?) -> List[Int] {
  var first: Int? = null
  if let wanted = preferred {
    if let Ok(number) = wanted.parse_int() {
      if number >= pool.lo and number <= pool.hi { first = number }
    }
  }
  var out: List[Int] = []
  if let number = first { out = out.push(number) }
  for number in range(pool.lo, pool.hi + 1) {
    if first == null or number != first { out = out.push(number) }
  }
  out
}

## The build lock path for slot number n.
export pure build_lock(pool: Pool, n: Int) -> Str {
  pool.lock_prefix + f"{n}" + pool.lock_suffix
}

## The reservation lock path for slot number n: the build lock's name plus ".lane".
export pure reservation(pool: Pool, n: Int) -> Str {
  build_lock(pool, n) + ".lane"
}
