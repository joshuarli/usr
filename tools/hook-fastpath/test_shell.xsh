##! The shell shims pass the shell check, and the check rejects shims that change what a tool call sees.
##! Run on macOS arm64: sh bootstrap/xsh-run aarch64-apple-darwin bootstrap/xsh-runtime.lock tools/hook-fastpath/test_shell.xsh
##! Run on Linux x86_64: sh bootstrap/xsh-run x86_64-unknown-linux-musl bootstrap/xsh-runtime.lock tools/hook-fastpath/test_shell.xsh

use shell

error TestError = Failed(message: Str)

const EXEC = "exec \"$real\" \"$@\""

type Mutant = {name: Str, replacement: Str}

proc count_occurrences(text: Str, needle: Str) -> Int {
  var count = 0
  var start = 0
  loop {
    let at = text.find(needle, start)
    if at == null { break }
    count += 1
    start = (at ?? 0) + needle.byte_len()
  }
  count
}

proc run_mutant(name: Str, replacement: Str) -> Result[Unit, Error] {
  let sources = shell.shim_source_paths()?
  let work = shell.work_directory()?
  let scratch = fp"{work}/mutants"
  scratch.mkdir(parents: true)?
  let root = fs.tempdir_in(scratch)?
  defer { let _ = try { root.close() } }
  let directory = root.host_path()?
  var shims: Map[Path] = {}
  for chain in shell.SHIM_NAMES {
    let source = sources.get(chain)?
    let text = source.read_text()?
    let count = count_occurrences(text, EXEC)
    if count != 1 {
      return Err(TestError.Failed(f"{chain} shim ends in one {EXEC}, found {count}"))
    }
    let target = fp"{directory}/{chain}"
    target.write(text.replace(EXEC, with: replacement), 0o755)?
    shims = shims.set(chain, target)
  }
  let report = shell.run_check(shims, ["sh"])?
  if report.failures.is_empty() {
    return Err(TestError.Failed(f"mutant {name} passed the check"))
  }
  Ok()
}

let mutants = [
  Mutant(name: "drops-first-argv", replacement: "shift; " + EXEC),
  Mutant(name: "drops-trailing-argv", replacement: "exec \"$real\" \"$1\" \"$2\""),
  Mutant(name: "status-always-zero", replacement: "\"$real\" \"$@\"; exit 0"),
  Mutant(name: "status-failure-flattened", replacement: "\"$real\" \"$@\"; s=$?; [ \"$s\" -eq 42 ] && s=1; exit \"$s\""),
  Mutant(name: "wrong-cwd", replacement: "cd /; " + EXEC),
  Mutant(name: "drops-env", replacement: "exec /usr/bin/env -i HOME=\"$HOME\" PATH=\"$PATH\" \"$real\" \"$@\""),
  Mutant(name: "ignores-term", replacement: "trap '' TERM; " + EXEC),
]

var failures: List[Str] = []
match shell.run_check() {
  Ok(report) => {
    let details = [f"{failure.case_name}: {failure.reason}" for failure in report.failures]
    if details.is_empty() {
      print "ok   shims conform"
    } else {
      failures = failures.push("shims conform: " + details.join(separator: "; "))
    }
    if "sh" not in report.chains {
      failures = failures.push("shims conform missing chain sh")
    }
    if "bash-no-bash" not in report.chains {
      failures = failures.push("shims conform missing chain bash-no-bash")
    }
  }
  Err(error) => {
    failures = failures.push("shims conform failed: " + error.message)
  }
}

for mutant in mutants {
  match run_mutant(mutant.name, mutant.replacement) {
    Ok(_) => print f"ok   {mutant.name} rejected"
    Err(error) => {
      failures = failures.push(f"mutant {mutant.name}: {error.message}")
    }
  }
}

if failures.is_empty() {
  print f"shell check tests passed ({mutants.len()} mutants rejected)"
  exit 0
}
for failure in failures {
  eprint f"FAIL {failure}"
}
exit 1
