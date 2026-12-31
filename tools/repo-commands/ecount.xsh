##! Count extensions using the basename bytes of each visible regular file.

use footer

const USAGE = """
usage: ecount
Count files by extension in the current directory, skipping hidden and ignored files.
Ctrl-C stops at the next entry or output row and exits by SIGINT (130 in a shell).
Repeated interrupts can coalesce during a blocked filesystem read.

  -h, --help  show this help

Examples:
  ecount
"""

type Count = {total: Int, suffix: Bytes}
type Order = {a_total: Int, b_suffix: Str}
pure order(item: Count) -> Order { Order(item.total, item.suffix.hex()) }

proc interrupted() {
  let signals = unix.take_signals()?
  if !signals.is_empty() {
    eprint "ecount: interrupted"
    let _ = io.flush_stderr()
    process.set_signal_action(signals[0], "default")
    process.kill(process.current_pid()?, signal: signals[0])
    exit 1
  }
}

proc report() {
  var counts: Map[Count] = {}
  for entry in fs.walk(p".", gitignore: true, hidden: false, stat: false, ignore_names: [".rgignore"])? {
    interrupted()
    continue unless entry.kind == "file"
    let path = entry.path.bytes().split(b"/")
    let parts = path[path.len() - 1].split(b".")
    continue when parts.len() == 1
    let raw = parts[parts.len() - 1]
    let suffix = bytes.from_ints([if byte >= 65 and byte <= 90 { byte + 32 } else { byte } for byte in raw])?
    let key = suffix.hex()
    let previous = counts.get(key) ?? Count(0, suffix)
    counts[key] = Count(previous.total + 1, suffix)
  }
  interrupted()
  let ordered = [counts[key] for key in counts.keys()] |> sort-by(order) |> collect()
  for item in ordered {
    interrupted()
    let digits = f"{item.total}"
    let padding = if digits.byte_len() < 7 { " ".repeat(7 - digits.byte_len())? } else { "" }
    io.write_stdout_bytes(bytes.concat([bytes.from_text(padding + digits + " "), item.suffix, b"\n"]))
  }
}

if args.is_empty() {
  let _ = unix.signal_setup(["INT", "TERM", "HUP"])?
  defer { interrupted() }
  report()
} else if args[0] in ["--help", "-h"] {
  footer.help(USAGE)
} else {
  eprint f"ecount: unexpected argument: {args[0]} (try ecount -h)"
  exit 2
}
