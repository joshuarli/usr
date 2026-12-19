##! usr-hook against the XSH standards hook: selection, hook output, exit status and session state.

use xsh_test

let parallel = cpu.count()
let jobs = if parallel < 8 { parallel } else { 8 }
let xsh = applet.current_exe()?
const BATCH = 48

type Probe = {root: Path, binary: Path, wrapper: Path, tree: Path, home: Path, shim: Path}
type Observed = {stdout: Str, state: Str, spawns: Int}
type Compared = {stdout: Str, spawns: Int}
type Reason = {file: Str}
type Selected = {name: Str, reasons: List[Reason]}
type Job = {index: Int, name: Str}
type Rule = {paths: List[Str], content: List[Str]}

let root = p".".resolve()?
let crate = fp"{root}/tools/usr-hook"
let wrapper = fp"{root}/dotfiles/base/.local/bin/standards"
let standards = fp"{root}/dotfiles/base/.agents/standards"
let configured_cache = env.get_or("SYNC_XSH_CACHE", "")?
let sync_cache = if configured_cache == "" { f"{root}/.work/tmp/standards-xsh-cache" } else { configured_cache }
let prepared_cache = fp"{root}/.work/tmp/standards-xsh-prepared"
let base_path = env.get_or("PATH", "/usr/bin:/bin")?

pure rep(text: Str, count: Int) -> Str {
  [text for _ in range(count)].join(separator: "")
}

pure advance(seed: Int) -> Int {
  (seed * 1103515245 + 12345) % 2147483648
}

pure draw(seed: Int, bound: Int) -> Int {
  seed / 65536 % bound
}

proc present(location: Path) -> Bool {
  fs.stat(location, follow_symlinks: true) is Ok(_)
}

proc is_file(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: true) {
    Ok(found) => found.kind == "file"
    Err(_) => false
  }
}

proc build() -> Result[Path, Error] {
  let override = env.get_or("USR_HOOK_BIN", "")?
  return Ok(Path(override)) when override != ""
  let target = fp"{root}/.work/target-standards-native"
  let ran = xsh_test.exec(["cargo", "build", "--quiet", "--release", "--locked", "--manifest-path", f"{crate}/Cargo.toml"], root,
                          overlay: {CARGO_TARGET_DIR: target.display()}, limit: 3600s)?
  xsh_test.expect(ran.code == 0, f"usr-hook build failed:\n{ran.err}")?
  Ok(fp"{target}/release/usr-hook")
}

proc toolchain_ready() -> Bool {
  return true when env.get_or("USR_HOOK_BIN", "")? != ""
  match xsh_test.exec(["cargo", "--version"], root) {
    Ok(ran) => ran.code == 0
    Err(_) => false
  }
}

proc make_probe(scratch: Path, binary: Path, link: Path) -> Result[Probe, Error] {
  let home = fp"{scratch}/home"
  fp"{home}/.local/bin".mkdir(parents: true)?
  fs.symlink(link, fp"{home}/.local/bin/standards")?
  fp"{home}/tmp".mkdir()?
  let shim = fp"{scratch}/shim"
  shim.mkdir(parents: true)?
  fp"{scratch}/logs".mkdir(parents: true)?
  let real = process.which("uname")?
  fp"{shim}/uname".write(f"#!/bin/sh\nif [ -n \"$SPAWN_LOG\" ]; then echo x >> \"$SPAWN_LOG\"; fi\nexec '{real.display()}' \"$@\"\n", mode: 0o755)?
  Ok(Probe(root: scratch, binary: binary, wrapper: link, tree: link.parent().parent().parent().parent().parent(), home: home, shim: shim))
}

pure hermetic(probe: Probe, cache: Path, log: Path?) -> List[Str] {
  let base = ["/usr/bin/env", "-i", f"SYNC_XSH_CACHE={sync_cache}", f"HOME={probe.home}", f"XDG_CACHE_HOME={cache}", f"XSH_PREPARED_CACHE={prepared_cache}",
              f"TMPDIR={probe.home}/tmp", "LC_ALL=C", f"PATH={probe.shim}:{base_path}"]
  if log == null { base } else { base + [f"SPAWN_LOG={log ?? p""}"] }
}

proc session_state(cache: Path) -> Result[Str, Error] {
  let directory = fp"{cache}/standards-hook"
  return Ok("") when !present(directory)
  let names = [entry.name for entry in fs.children(directory)?] |> sort()
  return Ok("") when names.is_empty()
  fp"{directory}/{names[0]}".read_text()
}

proc observe(probe: Probe, command: List[Str], event: Str, name: Str, count: Bool) -> Result[Observed, Error] {
  let cache = fp"{probe.root}/cache/{name}"
  let log = fp"{probe.root}/logs/{name}"
  let words = hermetic(probe, cache, if count { log } else { null })
  let ran = xsh_test.exec(words + command, root, input: event, limit: 30s)?
  xsh_test.expect(ran.code == 0, f"{command.join(separator: " ")} exited {ran.code}: {ran.err}")?
  let spawns = if count and present(log) { log.read_text()?.fields().len() } else { 0 }
  Ok(Observed(stdout: ran.out, state: session_state(cache)?, spawns: spawns))
}

proc event_text(cwd: Str, file: Str, tool: Bool, session: Str) -> Result[Str, Error] {
  if tool {
    json.encode({hook_event_name: "PostToolUse", cwd: cwd, tool_name: "Edit", tool_input: {file_path: file}, session_id: session})
  } else {
    json.encode({hook_event_name: "PostToolUse", cwd: cwd, tool_input: {file_path: file}, session_id: session})
  }
}

pure launched(probe: Probe) -> List[Str] {
  [fp"{probe.home}/.local/bin/standards".display(), "hook"]
}

## The reference hook without its launcher scripts, which cost more than the hook and add nothing to its output.
proc direct(probe: Probe) -> List[Str] {
  [f"XSH_MODULE_PATH={probe.tree}/tools/sync", xsh.display(), fp"{probe.tree}/tools/standards/standards.xsh".display(), "hook"]
}

proc compare(probe: Probe, cwd: Str, file: Str, tool: Bool, name: Str, command: List[Str]) -> Result[Compared, Error] {
  let event = event_text(cwd, file, tool, name)?
  let native = observe(probe, [probe.binary.display(), "standards"], event, f"n-{name}", true)?
  let reference = observe(probe, command, event, f"r-{name}", false)?
  xsh_test.expect(native.stdout == reference.stdout and native.state == reference.state,
                  f"native and reference differ for {file}:\n native {json.encode(native.stdout)?} {json.encode(native.state)?}\n xsh {json.encode(reference.stdout)?} {json.encode(reference.state)?}")?
  Ok(Compared(stdout: native.stdout, spawns: native.spawns))
}

proc announced(stdout: Str) -> Result[List[Str], Error] {
  return Ok([]) when stdout == ""
  let text = json.decode(stdout)?.require(Map[Any])?.get("hookSpecificOutput")?.require(Map[Any])?.get("additionalContext")?.require(Str)?
  let shape = regex.compile("`([a-z0-9-]+)` \\(")?
  Ok([shape.captures(found.text)[1] for found in shape.find(text)])
}

proc select_batch(files: List[Str], cwd: Path, directory: Path) -> Result[Map[List[Str]], Error] {
  let ran = xsh_test.exec([wrapper.display(), "--dir", directory.display(), "select", "--json", "--"] + files, cwd, overlay: {SYNC_XSH_CACHE: sync_cache})?
  xsh_test.expect(ran.code == 0, f"standards select exited {ran.code}: {ran.err}")?
  var selected: Map[List[Str]] = {}
  for standard in json.decode(ran.out)?.require(List[Selected])? {
    for file in [reason.file for reason in standard.reasons].to_set().to_list() |> sort() {
      selected[file] = (selected.get(file) ?? []) + [standard.name]
    }
  }
  Ok(selected)
}

proc expected(files: List[Str], cwd: Path, directory: Path) -> Result[Map[List[Str]], Error] {
  let real = cwd.resolve()?
  var target: Map[Str] = {}
  for file in files { target[file] = fp"{cwd}/{file}".resolve()?.relative_to(real).display() }
  let unique = target.values().to_set().to_list() |> sort()
  var chosen: Map[List[Str]] = {}
  for file in unique { chosen[file] = [] }
  var start = 0
  while start < unique.len() {
    let stop = if start + BATCH < unique.len() { start + BATCH } else { unique.len() }
    for {key: file, value: names} in select_batch(unique[start..stop], cwd, directory)? {
      chosen[file] = names
    }
    start += BATCH
  }
  var selected: Map[List[Str]] = {}
  for file in files { selected[file] = chosen.get(target[file]) ?? [] }
  Ok(selected)
}

proc is_plain(location: Path) -> Result[Bool, Error] {
  return Ok(false) when fs.stat(location, follow_symlinks: true)?.size > 1048576
  match location.read_text() {
    Ok(text) => Ok(regex.compile("^[\\t-\\r -~]*$")?.matches(text))
    Err(_) => Ok(false)
  }
}

pure jobs_for(label: Str, files: List[Str]) -> List[Job] {
  [Job(index: index, name: f"{label}{index}") for index in range(files.len())]
}

## Compares usr-hook with the XSH hook for every file, checks the selection against standards select, and returns how many ran the reference.
proc check_files(probe: Probe, files: List[Str], cwd: Path, directory: Path, label: Str, tool: Bool, parent_cwd: Bool, must_stay_native: Bool) -> Result[Int, Error] {
  let selections = expected(files, cwd, directory)?
  let command = direct(probe)
  let results = jobs_for(label, files) |> par-map(jobs: jobs) { |job|
    let file = files[job.index]
    let place = if parent_cwd { fp"{cwd}/{file}".parent().display() } else { cwd.display() }
    compare(probe, place, fp"{cwd}/{file}".display(), tool, job.name, command)
  }
  var fallbacks = 0
  for index in range(files.len()) {
    let file = files[index]
    let found = results[index]?
    let names = announced(found.stdout)?
    let want = selections.get(file) ?? []
    xsh_test.expect(names == want, f"{file}: standards select chose {json.encode(want)?}, usr-hook announced {json.encode(names)?}")?
    fallbacks += found.spawns
    if found.spawns > 0 and must_stay_native {
      xsh_test.expect(!is_plain(fp"{cwd}/{file}")?, f"{file}: printable ASCII text ran the reference")?
    }
  }
  Ok(fallbacks)
}

proc write_file(base: Path, name: Str, text: Str) -> Result[Path, Error] {
  let target = fp"{base}/{name}"
  target.parent().mkdir(parents: true)?
  target.write(text)?
  Ok(target)
}

proc tracked() -> Result[List[Str], Error] {
  let listing = cd (root) { run.text git ls-files -z }?
  Ok([name for name in listing.split("\u{0}") if name != "" and is_file(fp"{root}/{name}")])
}

type Example = {standard: Str, index: Int, path: Str, text: Str}

proc examples() -> Result[List[Example], Error] {
  var found: List[Example] = []
  let files = [entry for entry in fs.children(standards)? if entry.name.ends_with(".md")] |> sort-by .name
  for entry in files {
    let parts = entry.path.read_text()?.split("+++")
    let data = toml.decode(parts[1])?.require(Map[Any])?
    let table = data.get("examples")?.require(Map[Any])?
    let items = table.get("match")?.require(List[Any])? + (table.get("skip") ?? []).require(List[Any])?
    for index in range(items.len()) {
      let item = items[index]
      match item.require(Str) {
        Ok(route) => { found = found.push(Example(standard: entry.name.replace(".md", with: ""), index: index, path: route, text: "")) }
        Err(_) => {
          let fields = item.require(Map[Any])?
          found = found.push(Example(standard: entry.name.replace(".md", with: ""), index: index, path: fields.get("path")?.require(Str)?,
                                     text: (fields.get("text") ?? "").require(Str)?))
        }
      }
    }
  }
  Ok(found)
}
pure paths() -> List[Str] {
  [
  "a.rs",
  "Cargo.toml",
  "x.py",
  "bin/run",
  "tools/x.sh",
  "Makefile",
  "README.md",
  "src/main.rs",
  "docs/x.txt",
  "src/bin/tool.rs",
  "a/b/src/main.rs",
  ".github/workflows/ci.yml",
  "svc/.github/workflows/ci.yml",
  ".github/actions/x/action.yml",
  "action.yaml",
  "Cargo.lock",
  "a.min.css",
  "a.css",
  "tests/fixtures/x.py",
  "fixtures/a/b.py",
  "a b.py",
  "a-b_c.d.sh",
  "x_darwin.sh",
  "linux/x.sh",
  "macos/a.py",
  "src/watch_linux.rs",
  "x-macos",
  "tsconfig.build.json",
  ".oxlintrc.json",
  "vite.config.mts",
  "schema.sql",
  "a/schema.x",
  "migrations/x/0001.sql",
  "cli/main.go",
  "cmd/x/main.go",
  "cli.py",
  "pkg/__main__.py",
  "a.TS",
  "dir.bin/x",
  "Dockerfile",
  "images/app.Dockerfile",
  "gen/api_pb2.py",
  "build.zig.zon",
  "web/App.tsx",
  "a/.hidden",
  "x/y/z/deep.mjs",
  "pyproject.toml",
  "bin",
  "a.sh.bak",
]
}

pure texts() -> List[Str] {
  [
  "",
  "\n",
  "\r\n",
  "  \n",
  "x",
  "#!/bin/sh\n",
  "#!/bin/sh\r\n",
  "#!/usr/bin/env -S bash\n",
  "#!/usr/bin/env python3\n",
  "#!/usr/bin/python3.12\r\nx = 1\n",
  "x\n#!/bin/sh\n",
  "#!",
  "#! /bin/zsh -e\n",
  "unsafe",
  "unsafe\n",
  "_unsafe\n",
  "unsafe_\n",
  "Unsafe\n",
  "x unsafe {",
  "SIGINT\r\n",
  "trap cleanup INT\n",
  "trap\tx\tEXIT",
  "pub fn f() {}\n",
  "  pub async unsafe extern \"C\" fn f();\n",
  "\tpub(crate) fn f() {}\n",
  "pub struct A;\n\n",
  "x\npub struct A;",
  "[features]\n",
  " [features]\n",
  "description = \"x\"\n",
  "license=\"MIT\"\r\n",
  "from  'effect'\n",
  "import(\"@effect/x\")\n",
  "from\t\"solid-js\"\n",
  "CREATE\tTABLE x\n",
  "create\ntable x\n",
  "begin  immediate\n",
  "idempotency\n",
  "lease_x\n",
  "password\n",
  "PASSWORD:\n",
  "api-key\n",
  "api_key\n",
  "apikey\n",
  "execute(f'x')\n",
  "execute( f\"x\")\n",
  "verify = False\n",
  rep("x", 5000) + "\nunsafe\n",
  rep("\n", 3000) + "unsafe",
  "windows-msvc\n",
  "foo.exe\n",
  "cfg(target_os)\n",
  "cfg!(x, windows)\n",
  "x86_64-unknown-linux-gnu\n",
  "manylinux2014\n",
  "macosx_11_0_arm64\n",
  "runs-on: x\n",
  "--platform linux/amd64\n",
  "platforms: linux/arm64\n",
  "i386\n",
  "i686\n",
  "armv7\n",
  "/proc/x\n",
  "/sys/class\n",
  "apk  add x\n",
  "\"stat\", \"-f\"\n",
  "\"sed\",\t\"-i\"\n",
  "go func() {}\n",
  "go  func\n",
  "Thread(x)\n",
  "threading.x\n",
  "std::thread::spawn(f);\nJoinHandle\n",
  "listener.serve (x)\n",
  "accept\t(\n",
  "enum  ParseError {}\n",
  "impl Foo Error for X\n",
  "exit  3\n",
  "error {\n",
  "throws(\n",
  "process.argv\n",
  "flag.String\n",
  "getopt\n",
  "getopts\n",
  "ArgumentParser\n",
  "clap::Parser\n",
  "(commander)\n",
  "yargs\n",
  "AbortController\n",
  "AbortSignal\n",
  "KeyboardInterrupt\n",
  "#[no_mangle]\n",
  "#[ unsafe ( no_mangle)]\n",
  "static mut X: u8 = 0;\n",
  "from_raw_parts_mut\n",
  "extern \"C\" {}\n",
  "\x0b\x0cunsafe\x0b\n",
  "sys.platform\n",
  "platform.system(\n",
  "os.name == 'nt'\n",
  "os.name !=\n",
  "#if os(macOS)\n",
  "builtin.os.tag\n",
]
}

pure glob_sets() -> List[List[Str]] {
  [
    ["*.rs"],
    ["**/foo"],
    ["a/**/b"],
    ["a/**"],
    ["/x/*.py"],
    ["*", "!*.md"],
    ["src/*/lib.rs"],
    ["?x?"],
    ["*/*"],
    ["**"],
    ["foo/"],
    ["/foo/"],
    ["a**b"],
    ["**/*.min.js", "!vendor/"],
    ["*.tar.gz"],
    ["*-x"],
    ["a?*"],
    ["**/**/x"],
    ["x/**/**"],
    ["*/**/y"],
    [".*"],
    ["**/.git/"],
    ["dir/*", "!dir/skip*", "dir/skip-not"],
    ["/a", "!a/b"],
    ["a/b/"],
    ["*a*b*a*"],
    ["**/b/**/a"],
    ["x/y/z"],
    ["/**/x"],
    ["/**"],
    ["**/"],
    ["*.py", "!test_*.py", "test_keep.py"],
    ["a/*/**"],
    ["??"],
    ["a.b", "!a.b/c"],
    ["**/lib.rs", "!/lib.rs"],
  ]
}

pure unproven_glob_sets() -> List[List[Str]] {
  [
    ["[ab]x"],
    ["[!a]x"],
    ["x\\*y"],
    ["a{b,c}"],
    ["café"],
    ["a+b"],
    ["a b"],
    ["a b[c]"],
  ]
}

pure contents() -> List[Str] {
  [
  r"^x$",
  r"^\s*foo",
  r"bar$",
  r"^$",
  r"(?i)^ABC",
  r"a.c",
  r"x{2,3}y",
  r"[^a-c]d",
  r"\bfoo\b",
  r"foo\s+bar",
  r"\S\s*$",
  r"^\w+\.?$",
  r"(a|b)+c?d",
  r"x\n",
  r"a\sb",
  r"\d{2}",
  r"(?i)\bfoo\B",
  r"[a-c]+\s+[^\s]",
  r"(?:ab)*$",
  r"^#!\s*\S*/(env\s+)?sh\b",
  r"a.*b",
  r"a.+?b",
  r"\x41",
  r"[\x41-\x43]y",
  r"[\s]x",
  r"[\w-]+$",
  r"^ ",
  r" $",
  r"\t$",
  r"^\t",
]
}

pure unproven_contents() -> List[Str] {
  [
  r"(?s)a.b",
  r"a*+",
  r"\Aa",
  r"café",
  r"(?P<n>a)b",
  r"[]a]x",
]
}

pure tokens() -> List[Str] {
  [
  "a",
  "b",
  "c",
  "d",
  "x",
  "y",
  "foo",
  "bar",
  "ABC",
  "A",
  "1",
  "22",
  ".",
  "_",
  "-",
  " ",
  "  ",
  "\n",
  "\r\n",
  "\t",
  "\x0b",
  "#!/bin/sh",
  "env ",
]
}
proc variants(text: Str, number: Int) -> Result[Str, Error] {
  Ok(match number {
    0 => text
    1 => text.replace("\n", with: "\r\n")
    2 => regex.compile("\n+$")?.replace(text, with: "")
    3 => "\n" + text
    4 => text.upper()
    5 => text.lower()
    6 => "  " + text
    7 => text + "\n\n"
    8 => "x\r" + text
    else => text.replace(" ", with: "\t")
  })
}

proc prepare(binary: Path, scratch: Path) -> Result[Probe, Error] {
  make_probe(scratch, binary, wrapper)
}

proc every_tracked_file(probe: Probe) -> Result[Unit, Error] {
  let files = tracked()?
  let fallbacks = check_files(probe, files, root, standards, "t", true, false, true)?
  eprint f"{files.len()} tracked files, {fallbacks} reference fallbacks"
  Ok()
}

proc every_example(probe: Probe, repo: Path) -> Result[Unit, Error] {
  var names: List[Str] = []
  for example in examples()? {
    let _ = write_file(repo, example.path, example.text)?
    names = names.push(example.path)
  }
  let _ = check_files(probe, names, repo, standards, "e", true, false, true)?
  Ok()
}

proc example_text_variants(probe: Probe, repo: Path) -> Result[Unit, Error] {
  var names: List[Str] = []
  for example in examples()? {
    if example.text != "" {
      for number in range(10) {
        let name = f"v{number}/{example.index}-{example.standard}/{example.path}"
        let _ = write_file(repo, name, variants(example.text, number)?)?
        names = names.push(name)
      }
    }
  }
  let _ = check_files(probe, names, repo, standards, "x", true, false, true)?
  Ok()
}

proc path_and_text_matrix(probe: Probe, repo: Path) -> Result[Unit, Error] {
  var names: List[Str] = []
  let all_texts = texts()
  let all_paths = paths()
  for number in range(all_texts.len()) {
    for index in range(all_paths.len()) {
      let route = all_paths[index]
      if (number + index) % 3 == 0 or route in ["x.py", "a.rs", "tools/x.sh", "Cargo.toml"] {
        let name = f"m{number}-{index}/{route}"
        let _ = write_file(repo, name, all_texts[number])?
        names = names.push(name)
      }
    }
  }
  let _ = check_files(probe, names, repo, standards, "m", true, false, true)?
  Ok()
}

proc paths_alone(probe: Probe, repo: Path) -> Result[Unit, Error] {
  var names: List[Str] = []
  let all_paths = paths()
  for index in range(all_paths.len()) {
    let name = f"paths{index}/{all_paths[index]}"
    let _ = write_file(repo, name, "x\n")?
    names = names.push(name)
  }
  let _ = check_files(probe, names, repo, standards, "p", true, false, true)?
  Ok()
}

type Trigger = {content: List[Str], shebang: List[Str]}
type Entry = {triggers: List[Trigger]}
type Manifest = {standards: List[Entry]}

proc random_texts(probe: Probe, repo: Path) -> Result[Unit, Error] {
  let manifest = json.read(fp"{root}/tools/standards/hook-manifest.json")?.require(Manifest)?
  let word = regex.compile("[A-Za-z_][A-Za-z0-9_]+")?
  var found: List[Str] = []
  for entry in manifest.standards {
    for trigger in entry.triggers {
      for pattern in trigger.content + trigger.shebang {
        found = found + [hit.text for hit in word.find(pattern)]
      }
    }
  }
  let words = found.to_set().to_list() |> sort()
  let glue = [" ", "  ", "\t", "\n", "\r\n", "\x0b", "\x0c", "(", ")", "{", "}", "[", "]", ":", "::", ".", ",", "\"", "'", "-", "_", "=", "!=",
              "/", "#", "#!", "*", "0", "9", "\n#!/bin/", "pub ", "fn ", "env ", "-S "]
  let targets = ["x.py", "a.rs", "bin/run", "Cargo.toml", "x.sh", "a.ts", "Makefile", "docs/x.txt"]
  var seed = 20261204
  var names: List[Str] = []
  for number in range(700) {
    var pieces: List[Str] = []
    seed = advance(seed)
    let count = 2 + draw(seed, 13)
    for _ in range(count) {
      seed = advance(seed)
      let pool = if draw(seed, 100) < 60 { words } else { glue }
      seed = advance(seed)
      pieces = pieces.push(pool[draw(seed, pool.len())])
      seed = advance(seed)
      if draw(seed, 100) < 70 {
        seed = advance(seed)
        pieces = pieces.push(glue[draw(seed, glue.len())])
      }
    }
    seed = advance(seed)
    let name = f"fuzz{number}/{targets[draw(seed, targets.len())]}"
    let _ = write_file(repo, name, pieces.join(separator: ""))?
    names = names.push(name)
  }
  same_int("reference fallbacks", check_files(probe, names, repo, standards, "f", true, false, true)?, 0)
}

proc same_int(label: Str, got: Int, want: Int) -> Result[Unit, Error] {
  xsh_test.same_int(label, got, want)
}

proc relative_paths_and_nested_directories(probe: Probe, repo: Path) -> Result[Unit, Error] {
  let _ = write_file(repo, "rel/a/b.py", "x = 1\n")?
  var index = 0
  for name in ["rel/a/b.py", "./rel/a/../a/b.py", "rel//a/./b.py"] {
    index += 1
    let found = compare(probe, repo.display(), name, true, f"rel{index}", launched(probe))?
    xsh_test.same("announced", announced(found.stdout)?.join(separator: ","), "python")?
    same_int("reference starts", found.spawns, 0)?
  }
  Ok()
}

proc concurrent_sessions_keep_separate_state(probe: Probe, repo: Path) -> Result[Unit, Error] {
  let _ = write_file(repo, "c.py", "x = 1\n")?
  let found = [Job(index: index, name: f"c{index}") for index in range(32)] |> par-map(jobs: jobs) { |job|
    compare(probe, repo.display(), fp"{repo}/c.py".display(), true, job.name, launched(probe))
  }
  for result in found {
    let one = result?
    xsh_test.same("announced", announced(one.stdout)?.join(separator: ","), "python")?
    same_int("reference starts", one.spawns, 0)?
  }
  Ok()
}

proc same_session_race_leaves_a_whole_state_file(probe: Probe, repo: Path) -> Result[Unit, Error] {
  let _ = write_file(repo, "r.py", "x = 1\n")?
  let event = event_text(repo.display(), fp"{repo}/r.py".display(), true, "race")?
  let cache = fp"{probe.root}/cache/race"
  let words = hermetic(probe, cache, null) + [probe.binary.display(), "standards"]
  let outputs = fs.tempdir()?
  defer { outputs.close()? }
  var children: List[ProcessHandle] = []
  for index in range(16) {
    children = children.push(spawn process.command_argv(words[0], words, cwd: root, stdin: bytes.from_text(event),
                                                         stdout: fp"{outputs.host_path()?}/out{index}", stderr: p"/dev/null")?)
  }
  for child in children {
    let done = process.wait_timeout([child], 60s)?
    guard let finished = done else { return Err(xsh_test.TestError.Failed("a racing hook did not exit")) }
    same_int("racing hook exit", finished.status.exit_code()?, 0)?
  }
  var announcing = 0
  for index in range(16) {
    if announced(fp"{outputs.host_path()?}/out{index}".read_text()?)?.join(separator: ",") == "python" { announcing += 1 }
  }
  xsh_test.expect(announcing > 0, "no racing hook announced python")?
  let key = hash.sha256(bytes.from_text("race\u{0}")).hex()
  xsh_test.same("state file", fp"{cache}/standards-hook/{key}".read_text()?, "python\n")?
  xsh_test.same("state entries", [entry.name for entry in fs.children(fp"{cache}/standards-hook")?].join(separator: ","), key)
}

pure synthetic_standard(name: Str, paths: List[Str], content: List[Str]) -> Result[Str, Error] {
  var lines = ["+++", f"name = \"{name}\"", "summary = \"s\"", "", "[[trigger]]"]
  if !paths.is_empty() { lines = lines.push(f"paths = {json.encode(paths)?}") }
  if !content.is_empty() { lines = lines.push(f"content = {json.encode(content)?}") }
  Ok((lines + ["", "[examples]", "match = [\"x\"]", "+++", "# T", "", "## Code", "", "- rule", ""]).join(separator: "\n"))
}

pure rule_name(index: Int) -> Str {
  if index < 10 { f"g0{index}" } else { f"g{index}" }
}

proc mini(scratch: Path, binary: Path, name: Str, rules: List[Rule]) -> Result[Probe, Error] {
  let home = fp"{scratch}/{name}"
  for relative in ["tools/standards/standards.xsh", "tools/standards/help.xsh", "tools/standards/manifest.xsh", "tools/sync/sync_json_text.xsh",
                   "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock", "dotfiles/base/.local/bin/standards"] {
    fp"{home}/{relative}".parent().mkdir(parents: true)?
    fp"{root}/{relative}".copy(to: fp"{home}/{relative}")?
  }
  let mini_wrapper = fp"{home}/dotfiles/base/.local/bin/standards"
  mini_wrapper.chmod(0o755)?
  let directory = fp"{home}/dotfiles/base/.agents/standards"
  directory.mkdir(parents: true)?
  for index in range(rules.len()) {
    fp"{directory}/{rule_name(index)}.md".write(synthetic_standard(rule_name(index), rules[index].paths, rules[index].content)?)?
  }
  let ran = xsh_test.exec([mini_wrapper.display(), "manifest"], root, overlay: {SYNC_XSH_CACHE: sync_cache})?
  xsh_test.same_int("manifest exit", ran.code, 0)?
  xsh_test.same("manifest stderr", ran.err, "")?
  fp"{scratch}/{name}-repo/.git".mkdir(parents: true)?
  make_probe(fp"{scratch}/{name}-probe", binary, mini_wrapper)
}

proc run_probes(probe: Probe, scratch: Path, name: Str, directory: Path, files: List[Str]) -> Result[Int, Error] {
  check_files(probe, files, fp"{scratch}/{name}-repo", directory, name, false, true, false)
}

proc test_globs(binary: Path, scratch: Path) -> Result[Unit, Error] {
  let sets = glob_sets()
  let probe = mini(scratch, binary, "globs", [Rule(paths: globs, content: []) for globs in sets])?
  let directory = fp"{scratch}/globs/dotfiles/base/.agents/standards"
  let parts = ["a", "b", "x", "y", "z", "foo", "src", "lib.rs", "x.py", "test_keep.py", "test_a.py", "a.b", "c", ".github", "vendor",
               "skip1", "dir", ".hidden", "a b", "a-x", "app.min.js", "f.tar.gz", "README.md", "ab", "aXb"]
  var seed = 7
  var generated: List[Str] = []
  for _ in range(900) {
    seed = advance(seed)
    let depth = 1 + draw(seed, 5)
    var pieces: List[Str] = []
    for _ in range(depth) {
      seed = advance(seed)
      pieces = pieces.push(parts[draw(seed, parts.len())])
    }
    generated = generated.push(pieces.join(separator: "/"))
  }
  let names = generated.to_set().to_list() |> sort()
  var files: List[Str] = []
  for name in names {
    if [other for other in names if other.starts_with(name + "/")].is_empty() {
      let target = write_file(fp"{scratch}/globs-repo", name, "x\n")?
      if is_file(target) { files = files.push(name) }
    }
  }
  same_int("reference starts", run_probes(probe, scratch, "globs", directory, files)?, 0)?
  xsh_test.expect(files.len() > 300, f"only {files.len()} files were generated")
}

proc test_contents(binary: Path, scratch: Path) -> Result[Unit, Error] {
  let probe = mini(scratch, binary, "contents", [Rule(paths: ["*"], content: [pattern]) for pattern in contents()])?
  let directory = fp"{scratch}/contents/dotfiles/base/.agents/standards"
  let all_tokens = tokens()
  var seed = 11
  var files: List[Str] = []
  for number in range(500) {
    seed = advance(seed)
    let count = draw(seed, 11)
    var pieces: List[Str] = []
    for _ in range(count) {
      seed = advance(seed)
      pieces = pieces.push(all_tokens[draw(seed, all_tokens.len())])
    }
    let name = f"t{number}/f.txt"
    let _ = write_file(fp"{scratch}/contents-repo", name, pieces.join(separator: ""))?
    files = files.push(name)
  }
  same_int("reference starts", run_probes(probe, scratch, "contents", directory, files)?, 0)
}

proc unproven_rules_run_the_reference(binary: Path, scratch: Path) -> Result[Unit, Error] {
  let cases = [
    {name: "unproven-globs", rules: [Rule(paths: globs, content: []) for globs in unproven_glob_sets()]},
    {name: "unproven-contents", rules: [Rule(paths: ["*"], content: [pattern]) for pattern in unproven_contents()]},
  ]
  for found in cases {
    let probe = mini(scratch, binary, found.name, found.rules)?
    let directory = fp"{scratch}/{found.name}/dotfiles/base/.agents/standards"
    var files: List[Str] = []
    let bodies = ["abc", "x\n", "ay", "ab", "A"]
    for number in range(bodies.len()) {
      let name = f"f{number}.txt"
      let _ = write_file(fp"{scratch}/{found.name}-repo", name, bodies[number])?
      files = files.push(name)
    }
    same_int(found.name, run_probes(probe, scratch, found.name, directory, files)?, files.len())?
  }
  Ok()
}

proc unsupported_patterns_fail_before_writing_state_or_manifest() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let directory = scratch.host_path()?
  let manifest = fp"{directory}/out.json"
  let rule = fp"{directory}/bad.md"
  let event = json.encode({session_id: "invalid", hook_event_name: "PostToolUse", tool_input: {file_path: rule.display()}})?
  for case in [{field: "content", pattern: r"(?=x)x"}, {field: "shebang", pattern: r"(x)\1"}, {field: "content", pattern: r"a\Z"}, {field: "content", pattern: "a{,2}"}] {
    rule.write(synthetic_standard("bad", [], [case.pattern])?.replace("content =", with: f"{case.field} ="))?
    for arguments in [["manifest", "--out", manifest.display()], ["manifest", "--check"], ["hook"]] {
      let label = f"{case.pattern} {arguments.join(separator: " ")}"
      let ran = xsh_test.exec([wrapper.display(), "--dir", directory.display()] + arguments, root,
                              overlay: {SYNC_XSH_CACHE: sync_cache, XDG_CACHE_HOME: directory.display()}, input: event)?
      same_int(f"{label} exit", ran.code, 2)?
      xsh_test.has(f"{label} stderr", ran.err, "bad.md")?
      xsh_test.has(f"{label} stderr", ran.err, case.pattern)?
      xsh_test.same(f"{label} stdout", ran.out, "")?
      xsh_test.expect(!present(manifest), f"{label}: wrote the manifest")?
      xsh_test.expect(!present(fp"{directory}/standards-hook"), f"{label}: wrote session state")?
    }
  }
  Ok()
}

proc unavailable_standards_remain_silent_for_hook() -> Result[Unit, Error] {
  let empty = fs.tempdir()?
  defer { empty.close()? }
  let ran = xsh_test.exec([wrapper.display(), "--dir", empty.host_path()?.display(), "hook"], root, overlay: {SYNC_XSH_CACHE: sync_cache}, input: "{}")?
  same_int("exit", ran.code, 0)?
  xsh_test.same("stdout", ran.out, "")?
  xsh_test.same("stderr", ran.err, "")
}

proc manifest_matches_the_standards_directory() -> Result[Unit, Error] {
  let ran = xsh_test.exec([wrapper.display(), "manifest", "--check"], root, overlay: {SYNC_XSH_CACHE: sync_cache})?
  same_int("exit", ran.code, 0)?
  xsh_test.same("stderr", ran.err, "")
}

proc nested(fake: Str) -> Result[xsh_test.Run, Error] {
  let dir = fs.tempdir()?
  defer { dir.close()? }
  let bin = dir.host_path()?
  fp"{bin}/cargo".write(fake, mode: 0o755)?
  xsh_test.exec(["sh", "dotfiles/xsh-test.sh", "standards-native", "globs-select-what-xsh-selects"], root,
                overlay: {PATH: f"{bin}:{base_path}"}, drop: ["USR_HOOK_BIN"], limit: 300s)
}

proc unusable_toolchain_skips_binary_cases() -> Result[Unit, Error] {
  let ran = nested("#!/bin/sh\necho 'error: rustup could not choose a version of cargo' >&2\nexit 1\n")?
  xsh_test.expect(ran.code == 0, f"exit {ran.code}: {ran.err}")?
  xsh_test.has("skip notice", ran.out, "SKIP globs-select-what-xsh-selects: cargo has no usable toolchain")?
  xsh_test.has("summary", ran.out, "0 cases passed, 1 skipped")
}

proc failing_build_still_fails() -> Result[Unit, Error] {
  let ran = nested("#!/bin/sh\n[ \"$1\" = --version ] && exit 0\necho 'error: build exploded' >&2\nexit 101\n")?
  xsh_test.expect(ran.code != 0, "a build that fails with a usable cargo must fail the suite")?
  xsh_test.has("build error", ran.err, "usr-hook build failed")?
  xsh_test.has("cargo output", ran.err, "build exploded")
}

proc corpus_in(scratch: Path, name: Str) -> Result[xsh_test.Run, Error] {
  let tree = fp"{scratch}/{name}"
  fp"{tree}/tools/standards".mkdir(parents: true)?
  fp"{tree}/bootstrap".mkdir()?
  for relative in ["tools/standards/reference-corpus.sh", "tools/standards/reference-corpus.xsh", "bootstrap/xsh-run",
                   "bootstrap/xsh-runtime.lock"] {
    fp"{tree}/{relative}".write(fp"{root}/{relative}".read_text()?, mode: 0o755)?
  }
  xsh_test.exec(["sh", "tools/standards/reference-corpus.sh", "check"], tree, overlay: {SYNC_XSH_CACHE: sync_cache}, limit: 300s)
}

proc shallow_clone_skips_the_reference_corpus() -> Result[Unit, Error] {
  let dir = fs.tempdir()?
  defer { dir.close()? }
  let scratch = dir.host_path()?
  let git = "git -c user.email=a@b -c user.name=n"
  let made = xsh_test.exec(["sh", "-c", f"set -e; {git} init -q source; cd source; {git} commit -q --allow-empty -m one; {git} commit -q --allow-empty -m two; cd ..; git clone -q --depth 1 file://{scratch}/source shallow; git clone -q file://{scratch}/source full"], scratch)?
  xsh_test.expect(made.code == 0, f"fixture clones: {made.err}")?
  let skipped = corpus_in(scratch, "shallow")?
  xsh_test.expect(skipped.code == 0, f"shallow exit {skipped.code}: {skipped.err}")?
  xsh_test.has("shallow clone", skipped.out, "SKIP, the corpus replays recorded history and this clone is shallow")?
  let replayed = corpus_in(scratch, "full")?
  xsh_test.expect(replayed.code != 0, "a full clone without the recorded history must fail, not skip")?
  xsh_test.expect(!("SKIP" in replayed.out), f"full clone skipped: {replayed.out}")
}

proc gitlink_pointer_change_gates_offline() -> Result[Unit, Error] {
  let dir = fs.tempdir()?
  defer { dir.close()? }
  let scratch = dir.host_path()?
  let rules = fp"{scratch}/rules"
  rules.mkdir(parents: true)?
  fp"{rules}/rusty.md".write(synthetic_standard("rusty", ["*.rs"], [])?)?
  let git = "git -c user.email=a@b -c user.name=n -c protocol.file.allow=always"
  let made = xsh_test.exec(["sh", "-c", f"set -e; {git} init -q inner; cd inner; echo one > v.txt; {git} add .; {git} commit -qm one; echo two > v.txt; {git} commit -qam two; cd ..; {git} init -q repo; cd repo; {git} -c protocol.file.allow=always submodule add -q ../inner sub; echo code > main.rs; {git} add .; {git} commit -qm base; git -C sub checkout -q HEAD~1; {git} add sub; echo more >> main.rs; {git} commit -qam 'pointer and code'; rm -rf sub ../inner"], scratch)?
  xsh_test.expect(made.code == 0, f"fixture setup: {made.err}")?
  let gate = xsh_test.exec([wrapper.display(), "--dir", rules.display(), "gate", "--base", "HEAD^", "--json"], fp"{scratch}/repo")?
  xsh_test.expect(gate.code == 0, f"gitlink gate: {gate.err}")?
  let result = json.decode(gate.out)?.require(Map[Any])?
  xsh_test.same("gate standards", result["standards"].require(List[Str])?.join(separator: ","), "rusty")
}

proc deletion_review_is_opt_in() -> Result[Unit, Error] {
  let dir = fs.tempdir()?
  defer { dir.close()? }
  let scratch = dir.host_path()?
  let repo = fp"{scratch}/repo"
  let rules = fp"{scratch}/rules"
  repo.mkdir()?
  rules.mkdir()?
  fp"{rules}/executable-contracts.md".write(fp"{standards}/executable-contracts.md".read_text()?)?
  let legacy = synthetic_standard("legacy", ["*.md"], [])?
  fp"{rules}/legacy.md".write(legacy.replace("match = [\"x\"]", with: "match = [\"a.md\"]"))?
  let disabled = synthetic_standard("disabled", ["*.md"], [])?
  fp"{rules}/disabled.md".write(disabled.replace("[[trigger]]", with: "review_deletions = false\n[[trigger]]"))?
  let conditional = synthetic_standard("conditional", ["*.md"], ["^$"])?
  fp"{rules}/conditional.md".write(conditional.replace("[[trigger]]", with: "review_deletions = true\n[[trigger]]"))?
  let made = xsh_test.exec(["sh", "-c", "set -e; git init -q; git config user.name Fixture; git config user.email fixture@example.invalid; mkdir -p docs tests vendor src; printf contract > docs/a.md; echo check > tests/test_demo.rs; echo vendor > vendor/ignored.md; echo ordinary > src/math.rs; git add .; git commit -qm base"], repo)?
  xsh_test.expect(made.code == 0, f"fixture setup: {made.err}")?
  let command = [wrapper.display(), "--dir", rules.display(), "select", "--json"]
  let existing = xsh_test.exec(command + ["docs/a.md"], repo)?
  xsh_test.same_int("existing path exit", existing.code, 0)?
  let selected = json.decode(existing.out)?.require(List[Selected])?
  xsh_test.same("existing path standards", [s.name for s in selected].join(separator: ","), "disabled,executable-contracts,legacy")?
  fp"{repo}/docs/a.md".unlink()?
  for phase in ["unstaged", "staged", "committed"] {
    if phase == "staged" {
      let staged = xsh_test.exec(["git", "add", "-u"], repo)?
      xsh_test.same_int("stage deletion", staged.code, 0)?
    } else if phase == "committed" {
      let committed = xsh_test.exec(["git", "commit", "-qm", "remove contract"], repo)?
      xsh_test.same_int("commit deletion", committed.code, 0)?
    }
    let base_args = if phase == "committed" { ["--base", "HEAD^"] } else { [] }
    let ran = xsh_test.exec(command + base_args, repo)?
    xsh_test.expect(ran.code == 0, f"{phase}: {ran.err}")?
    let hits = json.decode(ran.out)?.require(List[Selected])?
    xsh_test.same(f"{phase} standards", [s.name for s in hits].join(separator: ","), "executable-contracts")?
    xsh_test.same(f"{phase} reason", hits[0].reasons[0].file, "docs/a.md")?
  }
  fp"{repo}/tests/test_demo.rs".unlink()?
  let gate = xsh_test.exec([wrapper.display(), "--dir", rules.display(), "gate", "--base", "HEAD^", "--json"], repo)?
  xsh_test.expect(gate.code == 0, f"deletion gate: {gate.err}")?
  let result = json.decode(gate.out)?.require(Map[Any])?
  xsh_test.same("gate standards", result["standards"].require(List[Str])?.join(separator: ","), "executable-contracts")?
  xsh_test.same("dirty deletion", result["unreviewed"].require(List[Str])?.join(separator: ","), "tests/test_demo.rs")?
  let brief = Path(result["brief"].require(Str)?).read_text()?
  xsh_test.has("review includes standard", brief, "## Standard: executable-contracts")?
  xsh_test.has("review explicitly covers removed contracts", brief, "Review removed contracts")?
  xsh_test.has("review includes deleted file", brief, "deleted file mode")?
  xsh_test.has("review includes removed claim", brief, "-contract")?
  let restored = xsh_test.exec(["git", "restore", "tests/test_demo.rs"], repo)?
  xsh_test.same_int("restore dirty deletion", restored.code, 0)?
  fp"{repo}/vendor/ignored.md".unlink()?
  fp"{repo}/src/math.rs".unlink()?
  let skipped = xsh_test.exec(command, repo)?
  xsh_test.same_int("unrelated deletion exit", skipped.code, 0)?
  xsh_test.same_int("unrelated deletion matches", json.decode(skipped.out)?.require(List[Selected])?.len(), 0)?
  let move = xsh_test.exec(["git", "mv", "tests/test_demo.rs", "src/moved.rs"], repo)?
  xsh_test.same_int("rename", move.code, 0)?
  fp"{repo}/docs/new.md".write("new contract")?
  let mixed = xsh_test.exec(command, repo)?
  xsh_test.expect(mixed.code == 0, f"mixed add and delete: {mixed.err}")?
  let mixed_hits = json.decode(mixed.out)?.require(List[Selected])?
  xsh_test.same("mixed standards", [s.name for s in mixed_hits].join(separator: ","), "disabled,executable-contracts,legacy")?
  xsh_test.same("rename old side and added doc", ([reason.file for reason in mixed_hits[1].reasons] |> sort()).join(separator: ","), "docs/new.md,tests/test_demo.rs")?
  fp"{rules}/disabled.md".write(disabled.replace("[[trigger]]", with: "review_deletions = \"true\"\n[[trigger]]"))?
  let malformed = xsh_test.exec(command, repo)?
  xsh_test.same_int("nonboolean deletion opt-in rejected", malformed.code, 2)?
  xsh_test.has("invalid opt-in diagnostic", malformed.err, "review_deletions must be a boolean")?
  xsh_test.same("invalid opt-in has no result", malformed.out, "")?
  Ok()
}

proc codex_apply_patch_live_shape(probe: Probe) -> Result[Unit, Error] {
  let patch = "*** Begin Patch\n*** Add File: tools/mdtool/tests/mdtool-test.sh\n+#!/bin/sh\necho hi\n*** End Patch"
  let response = "Exit code: 0\nWall time: 0.1 seconds\nOutput:\nSuccess. Updated the following files:\nA tools/mdtool/tests/mdtool-test.sh\n"
  let event = json.encode({hook_event_name: "PostToolUse", session_id: "codex-live-shape", turn_id: "01live", transcript_path: null, cwd: root.display(), model: "gpt-live", permission_mode: "bypassPermissions", tool_name: "apply_patch", tool_input: {command: patch}, tool_response: response, tool_use_id: "exec-live", tool_target_is_remote: false})?
  let first = observe(probe, [probe.binary.display(), "standards"], event, "n-codex-live", true)?
  let names = announced(first.stdout)?
  xsh_test.expect("shell" in names, f"live Codex apply_patch shape did not announce shell: {json.encode(names)?}: {first.stdout}")?
  let reference = observe(probe, [fp"{probe.home}/.local/bin/standards".display(), "hook"], event, "r-codex-live", false)?
  xsh_test.expect(reference.stdout == first.stdout, "XSH reference differs on the live Codex apply_patch shape")?
  let repeat = observe(probe, [probe.binary.display(), "standards"], event, "n-codex-live", true)?
  xsh_test.expect(repeat.stdout == "", f"repeat live event announced again: {repeat.stdout}")?
  Ok()
}

proc run_case(name: Str, binary: Path, scratch: Path, probe: Probe, repo: Path) -> Result[Unit, Error] {
  match name {
    "deletion-review-is-opt-in" => deletion_review_is_opt_in()
    "gitlink-pointer-change-gates-offline" => gitlink_pointer_change_gates_offline()
    "shallow-clone-skips-the-reference-corpus" => shallow_clone_skips_the_reference_corpus()
    "unusable-toolchain-skips-binary-cases" => unusable_toolchain_skips_binary_cases()
    "failing-build-still-fails" => failing_build_still_fails()
    "every-tracked-file-selects-what-xsh-selects" => every_tracked_file(probe)
    "every-standards-example-selects-what-xsh-selects" => every_example(probe, repo)
    "example-text-variants-select-what-xsh-selects" => example_text_variants(probe, repo)
    "path-and-text-matrix-selects-what-xsh-selects" => path_and_text_matrix(probe, repo)
    "paths-alone-select-what-xsh-selects" => paths_alone(probe, repo)
    "random-texts-select-what-xsh-selects" => random_texts(probe, repo)
    "relative-paths-and-nested-directories" => relative_paths_and_nested_directories(probe, repo)
    "concurrent-sessions-keep-separate-state" => concurrent_sessions_keep_separate_state(probe, repo)
    "same-session-race-leaves-a-whole-state-file" => same_session_race_leaves_a_whole_state_file(probe, repo)
    "globs-select-what-xsh-selects" => test_globs(binary, scratch)
    "contents-select-what-xsh-selects" => test_contents(binary, scratch)
    "unproven-rules-run-the-reference" => unproven_rules_run_the_reference(binary, scratch)
    "codex-apply-patch-live-shape" => codex_apply_patch_live_shape(probe)
    "unsupported-patterns-fail-before-writing-state-or-manifest" => unsupported_patterns_fail_before_writing_state_or_manifest()
    "unavailable-standards-remain-silent-for-hook" => unavailable_standards_remain_silent_for_hook()
    "manifest-matches-the-standards-directory" => manifest_matches_the_standards_directory()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let ready = toolchain_ready()
let binary = if ready { build()? } else { fp"{root}/.work/no-usr-hook" }
let scratch = fs.tempdir()?
let base = scratch.host_path()?
let probe = prepare(binary, base)?
let repo = fp"{base}/repo"
fp"{repo}/.git".mkdir(parents: true)?
## The cases in two parts of about the same duration, so that two CI shards can run them: `files` and `rules` select one part.
const FILES = [
  "every-tracked-file-selects-what-xsh-selects", "every-standards-example-selects-what-xsh-selects",
  "example-text-variants-select-what-xsh-selects", "random-texts-select-what-xsh-selects",
]
const RULES = [
  "path-and-text-matrix-selects-what-xsh-selects", "paths-alone-select-what-xsh-selects", "relative-paths-and-nested-directories",
  "concurrent-sessions-keep-separate-state", "same-session-race-leaves-a-whole-state-file",
  "globs-select-what-xsh-selects", "contents-select-what-xsh-selects", "unproven-rules-run-the-reference",
  "unsupported-patterns-fail-before-writing-state-or-manifest", "unavailable-standards-remain-silent-for-hook",
  "manifest-matches-the-standards-directory", "unusable-toolchain-skips-binary-cases", "failing-build-still-fails",
  "shallow-clone-skips-the-reference-corpus", "deletion-review-is-opt-in", "gitlink-pointer-change-gates-offline",
  "codex-apply-patch-live-shape",
]
let cases = if args.len() == 0 { FILES + RULES } else if args == ["files"] { FILES } else if args == ["rules"] { RULES } else { args }
const NEEDS_BINARY = [
  "every-tracked-file-selects-what-xsh-selects", "every-standards-example-selects-what-xsh-selects",
  "example-text-variants-select-what-xsh-selects", "path-and-text-matrix-selects-what-xsh-selects",
  "paths-alone-select-what-xsh-selects", "random-texts-select-what-xsh-selects", "relative-paths-and-nested-directories",
  "concurrent-sessions-keep-separate-state", "same-session-race-leaves-a-whole-state-file",
  "globs-select-what-xsh-selects", "contents-select-what-xsh-selects", "unproven-rules-run-the-reference",
  "codex-apply-patch-live-shape",
]
var failures = 0
var skipped = 0
for name in cases {
  if !ready and name in NEEDS_BINARY {
    skipped += 1
    print f"SKIP {name}: cargo has no usable toolchain and USR_HOOK_BIN is unset"
    continue
  }
  if !xsh_test.report(name, run_case(name, binary, base, probe, repo)) { failures += 1 }
}
scratch.close()?
exit 1 when failures > 0
print f"{cases.len() - skipped} cases passed, {skipped} skipped"
