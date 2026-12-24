use score

cli main(accepted: Path, base: Str, candidate: Path, head: Str, qualify = false) {
  let delta = score.compare(accepted, base, candidate, head)?
  print (json.encode(delta)?)
  exit 1 if qualify and !delta.remaining.is_empty()
}
