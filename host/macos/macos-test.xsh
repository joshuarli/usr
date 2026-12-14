##! Behavior tests for macos: the plist codec, argument parsing, redaction, diffs and the preference commands run against fake defaults, osascript, open and sw_vers executables. Run through host/macos/test.sh.

use macos_args
use macos_prefs
use plist

error TestError = Failed

## Where a test may read and write: the repository root and a fresh scratch directory.
type Ctx = {root: Path, scratch: Path, search: Str}

## One test's isolated fake commands and their state.
type Fixture = {bin: Path, state: Path, work: Path, search: Str}

const DEFAULTS_FAKE = """#!/bin/sh
state=$MACOS_FAKE_STATE
scope=user
if [ "$1" = -currentHost ]; then scope=host; shift; fi
printf '%s %s\n' "$scope" "$*" >> "$state/defaults.log"
case "$1" in
domains)
    if [ -f "$state/domains.$scope" ]; then cat "$state/domains.$scope"; fi
    ;;
export)
    if [ -f "$state/export-fail.$2" ]; then echo "Domain $2 does not exist" >&2; exit 1; fi
    if [ -f "$state/$scope/$2.plist" ]; then cat "$state/$scope/$2.plist"
    else printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0">\n<dict/>\n</plist>\n'; fi
    ;;
import)
    if [ -f "$state/import-fail.$2" ]; then echo "write failed" >&2; exit 1; fi
    echo "import $2" >> "$state/events.log"
    if [ -f "$state/import-ignored.$2" ]; then cat > /dev/null; else cat > "$state/$scope/$2.plist"; fi
    ;;
*)
    echo "unexpected defaults call: $*" >&2
    exit 64
    ;;
esac
"""

const OSASCRIPT_FAKE = """#!/bin/sh
state=$MACOS_FAKE_STATE
printf '%s|%s|%s\n' "$1" "$3" "$#" >> "$state/osascript.log"
printf '%s' "$2" > "$state/osascript.script"
if [ -f "$state/osascript-fail" ]; then echo "not allowed" >&2; exit 1; fi
if [ -f "$state/osascript-reply" ]; then cat "$state/osascript-reply"; exit 0; fi
echo "quit:$3" >> "$state/events.log"
if [ -f "$state/running.$3" ]; then echo running; else echo stopped; fi
"""

const OPEN_FAKE = """#!/bin/sh
state=$MACOS_FAKE_STATE
printf '%s %s\n' "$1" "$2" >> "$state/open.log"
echo "open:$2" >> "$state/events.log"
if [ -f "$state/open-fail" ]; then echo "denied" >&2; exit 1; fi
"""

const SW_VERS_FAKE = """#!/bin/sh
state=$MACOS_FAKE_STATE
echo "$1" >> "$state/sw_vers.log"
if [ -f "$state/sw_vers-fail" ]; then exit 1; fi
case "$1" in
-productVersion) echo 27.0.1 ;;
-buildVersion) echo 26A434 ;;
esac
"""

const DOCK = "com.apple.dock"
const NO_APPS: List[Str] = []

proc failure(message: Str) -> Result[Unit, Error] {
  Err(TestError.Failed(message))
}

proc expect(label: Str, condition: Bool) -> Result[Unit, Error] {
  if !condition { return failure(f"{label}: assertion failed") }
  Ok()
}

proc expect_int(label: Str, got: Int, want: Int) -> Result[Unit, Error] {
  if got != want { return failure(f"{label}: expected {want}, got {got}") }
  Ok()
}

proc expect_str(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  if got != want { return failure(f"{label}: expected {want}, got {got}") }
  Ok()
}

proc expect_lines(label: Str, got: List[Str], want: List[Str]) -> Result[Unit, Error] {
  if got != want { return failure(f"{label}: expected {want.join(" | ")}, got {got.join(" | ")}") }
  Ok()
}

proc expect_value(label: Str, got: plist.Value, want: plist.Value) -> Result[Unit, Error] {
  if got != want {
    let shown = plist.dumps(got)?.utf8()?
    return failure(f"{label}: unexpected value {shown}")
  }
  Ok()
}

proc expect_map(label: Str, got: Map[plist.Value], want: Map[plist.Value]) -> Result[Unit, Error] {
  expect_value(label, plist.Dict(got), plist.Dict(want))
}

proc expect_error(label: Str, outcome: Result[Unit, Error], fragment: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => failure(f"{label}: expected an error containing {fragment}")
    Err(problem) => expect(f"{label}: error {problem.message} lacks {fragment}", fragment in problem.message)
  }
}

pure txt(value: Str) -> plist.Value {
  plist.Text(value)
}

pure num(value: Int) -> plist.Value {
  plist.Integer(value)
}

pure yes() -> plist.Value {
  plist.Flag(true)
}

pure no() -> plist.Value {
  plist.Flag(false)
}

pure dct(entries: Map[plist.Value]) -> plist.Value {
  plist.Dict(entries)
}

proc fresh(ctx: Ctx, name: Str) -> Result[Fixture, Error] {
  let base = fp"{ctx.scratch}/{name}"
  let found = Fixture(bin: fp"{base}/bin", state: fp"{base}/state", work: fp"{base}/work", search: f"{base}/bin:{ctx.search}")
  found.bin.mkdir(parents: true)?
  found.work.mkdir(parents: true)?
  fp"{found.state}/user".mkdir(parents: true)?
  fp"{found.state}/host".mkdir(parents: true)?
  fp"{found.bin}/defaults".write(DEFAULTS_FAKE, 493)?
  fp"{found.bin}/osascript".write(OSASCRIPT_FAKE, 493)?
  fp"{found.bin}/open".write(OPEN_FAKE, 493)?
  fp"{found.bin}/sw_vers".write(SW_VERS_FAKE, 493)?
  Ok(found)
}

pure fake_env(found: Fixture) -> Map[Str] {
  {PATH: found.search, MACOS_FAKE_STATE: found.state.display()}
}

proc seed(found: Fixture, scope: macos_prefs.Scope, domain: Str, values: Map[plist.Value]) -> Result[Unit, Error] {
  let folder = if scope == macos_prefs.ScopeHost { "host" } else { "user" }
  fp"{found.state}/{folder}/{domain}.plist".write(plist.dumps(dct(values))?)?
  Ok()
}

proc set_domains(found: Fixture, scope: macos_prefs.Scope, listing: Str) -> Result[Unit, Error] {
  let folder = if scope == macos_prefs.ScopeHost { "host" } else { "user" }
  fp"{found.state}/domains.{folder}".write(listing)?
  Ok()
}

proc mark(found: Fixture, name: Str) -> Result[Unit, Error] {
  fp"{found.state}/{name}".write("")?
  Ok()
}

proc stored(found: Fixture, domain: Str) -> Result[Map[plist.Value], Error] {
  macos_prefs.load_plist(fp"{found.state}/user/{domain}.plist", "stored domain")
}

proc log_lines(found: Fixture, name: Str) -> Result[List[Str], Error] {
  let logged = fp"{found.state}/{name}"
  if !logged.exists()? { return Ok([]) }
  Ok(logged.read_text()?.split("\n") |> where . != "")
}

proc write_values(target: Path, entries: Map[plist.Value]) -> Result[Unit, Error] {
  target.write(plist.dumps(dct(entries))?)?
  Ok()
}

proc manifest_of(target: Path, domains_found: Map[plist.Value]) -> Result[Unit, Error] {
  write_values(target, {formatVersion: num(1), domains: dct(domains_found)})
}

proc run_in(found: Fixture, argv: List[Str]) -> Result[macos_prefs.Outcome, Error] {
  env (fake_env(found)) { macos_prefs.run_cli(argv, macos_prefs.Darwin) }
}

proc apply_in(found: Fixture, manifest: Path, dry_run: Bool, backup: Path?, restart: List[Str]) -> Result[List[Str], Error] {
  let answer = env (fake_env(found)) {
    let reply = macos_prefs.apply_manifest(manifest, dry_run, backup, restart)
    reply
  }?
  answer
}

proc rollback_in(found: Fixture, backup: Path, dry_run: Bool, restart: List[Str]) -> Result[List[Str], Error] {
  let answer = env (fake_env(found)) {
    let reply = macos_prefs.rollback(backup, dry_run, restart)
    reply
  }?
  answer
}

proc update_in(found: Fixture, plans: List[macos_prefs.Plan], restart: List[Str], action: macos_prefs.Action) -> Result[List[Str], Error] {
  let answer = env (fake_env(found)) {
    let reply = macos_prefs.update_domains(plans, restart, action)
    reply
  }?
  answer
}

proc mode_of(target: Path) -> Result[Int, Error] {
  Ok(fs.stat(target)?.mode % 512)
}

proc listing(directory: Path) -> Result[List[Str], Error] {
  let names = [entry.name for entry in fs.children(directory)?]
  Ok(names |> sort())
}


type ArgCase = {words: List[Str], want: Str}

const ARGUMENT_CASES = [
  ArgCase(words: ["-h"], want: "HELP usage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ..."),
  ArgCase(words: ["bogus"], want: "USAGE\nusage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\nmacos: error: argument command: invalid choice: 'bogus' (choose from 'snapshot', 'promote', 'diff', 'apply', 'rollback', 'lean')\n"),
  ArgCase(words: ["snapshot"], want: "USAGE\nusage: macos snapshot [-h] output\nmacos snapshot: error: the following arguments are required: output\n"),
  ArgCase(words: ["snapshot", "-h"], want: "HELP usage: macos snapshot [-h] output"),
  ArgCase(words: ["snapshot", "a", "b"], want: "USAGE\nusage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\nmacos: error: unrecognized arguments: b\n"),
  ArgCase(words: ["promote", "-h"], want: "HELP usage: macos promote [-h] --select DOMAIN:KEY snapshot manifest"),
  ArgCase(words: ["promote", "a", "b"], want: "USAGE\nusage: macos promote [-h] --select DOMAIN:KEY snapshot manifest\nmacos promote: error: the following arguments are required: --select\n"),
  ArgCase(words: ["diff", "-h"], want: "HELP usage: macos diff [-h] (--live MANIFEST | --snapshots BEFORE AFTER)"),
  ArgCase(words: ["diff"], want: "USAGE\nusage: macos diff [-h] (--live MANIFEST | --snapshots BEFORE AFTER)\nmacos diff: error: one of the arguments --live --snapshots is required\n"),
  ArgCase(words: ["diff", "--live", "a", "--snapshots", "b", "c"], want: "USAGE\nusage: macos diff [-h] (--live MANIFEST | --snapshots BEFORE AFTER)\nmacos diff: error: argument --snapshots: not allowed with argument --live\n"),
  ArgCase(words: ["diff", "--snapshots", "a"], want: "USAGE\nusage: macos diff [-h] (--live MANIFEST | --snapshots BEFORE AFTER)\nmacos diff: error: argument --snapshots: expected 2 arguments\n"),
  ArgCase(words: ["apply", "-h"], want: "HELP usage: macos apply [-h] [--dry-run] [--backup PATH] [--restart BUNDLE_ID]"),
  ArgCase(words: ["apply"], want: "USAGE\nusage: macos apply [-h] [--dry-run] [--backup PATH] [--restart BUNDLE_ID]\n                   manifest\nmacos apply: error: the following arguments are required: manifest\n"),
  ArgCase(words: ["rollback", "-h"], want: "HELP usage: macos rollback [-h] [--dry-run] [--restart BUNDLE_ID] backup"),
  ArgCase(words: ["apply", "m", "--restart"], want: "USAGE\nusage: macos apply [-h] [--dry-run] [--backup PATH] [--restart BUNDLE_ID]\n                   manifest\nmacos apply: error: argument --restart: expected one argument\n"),
  ArgCase(words: ["apply", "m", "--bogus"], want: "USAGE\nusage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\nmacos: error: unrecognized arguments: --bogus\n"),
  ArgCase(words: ["apply", "promote"], want: "RUN apply promote dry=false backup=- restart="),
  ArgCase(words: ["promote", "a", "b", "--select", "x:y", "extra"], want: "USAGE\nusage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\nmacos: error: unrecognized arguments: extra\n"),
  ArgCase(words: ["--bogus"], want: "USAGE\nusage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\nmacos: error: the following arguments are required: command\n"),
  ArgCase(words: ["lean", "-h"], want: "HELP usage: macos lean [-h]"),
  ArgCase(words: ["snapshot", "-x"], want: "USAGE\nusage: macos snapshot [-h] output\nmacos snapshot: error: the following arguments are required: output\n"),
  ArgCase(words: ["snapshot", "--out=a"], want: "USAGE\nusage: macos snapshot [-h] output\nmacos snapshot: error: the following arguments are required: output\n"),
  ArgCase(words: ["apply", "m", "--dry-run=x"], want: "USAGE\nusage: macos apply [-h] [--dry-run] [--backup PATH] [--restart BUNDLE_ID]\n                   manifest\nmacos apply: error: argument --dry-run: ignored explicit argument 'x'\n"),
  ArgCase(words: ["apply", "m", "--restart", "-x"], want: "USAGE\nusage: macos apply [-h] [--dry-run] [--backup PATH] [--restart BUNDLE_ID]\n                   manifest\nmacos apply: error: argument --restart: expected one argument\n"),
  ArgCase(words: ["diff", "--snapshots", "a", "b", "--live", "c"], want: "USAGE\nusage: macos diff [-h] (--live MANIFEST | --snapshots BEFORE AFTER)\nmacos diff: error: argument --live: not allowed with argument --snapshots\n"),
  ArgCase(words: ["diff", "--live"], want: "USAGE\nusage: macos diff [-h] (--live MANIFEST | --snapshots BEFORE AFTER)\nmacos diff: error: argument --live: expected one argument\n"),
  ArgCase(words: ["diff", "--l=a"], want: "RUN live a"),
  ArgCase(words: ["--he"], want: "HELP usage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ..."),
  ArgCase(words: ["promote", "--select=a:b", "--select", "c:d", "s", "m"], want: "RUN promote s m a:b,c:d"),
  ArgCase(words: ["promote", "s", "--select", "a:b", "m"], want: "RUN promote s m a:b"),
  ArgCase(words: ["rollback", "b", "--dry", "--rest", "x", "--rest=y"], want: "RUN rollback b dry=true restart=x,y"),
  ArgCase(words: ["apply", "--", "-m"], want: "RUN apply -m dry=false backup=- restart="),
  ArgCase(words: ["-x", "apply", "m", "--b", "p", "--d"], want: "USAGE\nusage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\nmacos: error: unrecognized arguments: -x\n"),
  ArgCase(words: ["promote", "s", "m", "--select"], want: "USAGE\nusage: macos promote [-h] --select DOMAIN:KEY snapshot manifest\nmacos promote: error: argument --select: expected one argument\n"),
  ArgCase(words: ["--", "lean", "-h"], want: "HELP usage: macos lean [-h]"),
  ArgCase(words: ["--"], want: "USAGE\nusage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\nmacos: error: the following arguments are required: command\n"),
  ArgCase(words: ["-5"], want: "USAGE\nusage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\nmacos: error: argument command: invalid choice: '-5' (choose from 'snapshot', 'promote', 'diff', 'apply', 'rollback', 'lean')\n"),
  ArgCase(words: ["snapshot", "-5"], want: "RUN snapshot -5"),
  ArgCase(words: ["snapshot", "a b"], want: "RUN snapshot a b"),
  ArgCase(words: ["snapshot", "--help=x"], want: "USAGE\nusage: macos snapshot [-h] output\nmacos snapshot: error: argument -h/--help: ignored explicit argument 'x'\n"),
  ArgCase(words: ["snapshot", "--h"], want: "HELP usage: macos snapshot [-h] output"),
  ArgCase(words: ["apply", "m", "--r", "a"], want: "RUN apply m dry=false backup=- restart=a"),
  ArgCase(words: ["diff", "--s", "a", "b"], want: "RUN snapshots a b"),
  ArgCase(words: ["rollback", "--dry-run", "--dry-run", "x"], want: "RUN rollback x dry=true restart="),
  ArgCase(words: ["--"], want: "USAGE\nusage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\nmacos: error: the following arguments are required: command\n"),
  ArgCase(words: ["-5"], want: "USAGE\nusage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\nmacos: error: argument command: invalid choice: '-5' (choose from 'snapshot', 'promote', 'diff', 'apply', 'rollback', 'lean')\n"),
  ArgCase(words: ["snapshot", "-5"], want: "RUN snapshot -5"),
  ArgCase(words: ["snapshot", "a b"], want: "RUN snapshot a b"),
  ArgCase(words: ["snapshot", "--h"], want: "HELP usage: macos snapshot [-h] output"),
  ArgCase(words: ["apply", "m", "--r", "a"], want: "RUN apply m dry=false backup=- restart=a"),
  ArgCase(words: ["diff", "--s", "a", "b"], want: "RUN snapshots a b"),
  ArgCase(words: ["rollback", "--dry-run", "--dry-run", "x"], want: "RUN rollback x dry=true restart="),
  ArgCase(words: ["--", "snapshot", "out"], want: "RUN snapshot out"),
  ArgCase(words: ["promote", "--select", "a:b", "--select=c:d", "s", "m"], want: "RUN promote s m a:b,c:d"),
  ArgCase(words: ["apply", "m", "--backup", "b", "--restart", "x", "--restart", "y", "--dry-run"], want: "RUN apply m dry=true backup=b restart=x,y"),
  ArgCase(words: ["diff", "--snapshots", "a", "b"], want: "RUN snapshots a b"),
  ArgCase(words: ["diff", "--live", "m"], want: "RUN live m"),
  ArgCase(words: ["-x", "apply", "m", "--b", "p", "--d"], want: "USAGE\nusage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\nmacos: error: unrecognized arguments: -x\n"),
  ArgCase(words: ["snapshot", "--help=x"], want: "USAGE\nusage: macos snapshot [-h] output\nmacos snapshot: error: argument -h/--help: ignored explicit argument 'x'\n"),
]

const SAMPLE_XML = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n<dict>\n\t<key>a</key>\n\t<dict>\n\t\t<key>nested</key>\n\t\t<dict>\n\t\t\t<key>deep</key>\n\t\t\t<array>\n\t\t\t\t<data>\n\t\t\t\teHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4\n\t\t\t\teHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4\n\t\t\t\teHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4\n\t\t\t\teA==\n\t\t\t\t</data>\n\t\t\t</array>\n\t\t</dict>\n\t</dict>\n\t<key>date</key>\n\t<date>2026-12-13T01:02:03Z</date>\n\t<key>empty</key>\n\t<string></string>\n\t<key>z</key>\n\t<array>\n\t\t<true/>\n\t\t<false/>\n\t\t<integer>1</integer>\n\t\t<integer>-5</integer>\n\t\t<real>2.5</real>\n\t\t<string>a&amp;b&lt;c&gt;d</string>\n\t\t<dict>\n\t\t\t<key>k</key>\n\t\t\t<data>\n\t\t\tQUI=\n\t\t\t</data>\n\t\t</dict>\n\t\t<array/>\n\t\t<dict/>\n\t</array>\n</dict>\n</plist>\n"
const DATA_NESTED_XML = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n<dict>\n\t<key>d</key>\n\t<dict>\n\t\t<key>e</key>\n\t\t<array>\n\t\t\t<data>\n\t\t\tAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUm\n\t\t\tJygpKissLS4vMDEyMzQ1Njc4OTo7PD0+P0BBQkNERUZHSElKS0xN\n\t\t\tTk9QUVJTVFVWV1hZWltcXV5fYGFiYw==\n\t\t\t</data>\n\t\t</array>\n\t</dict>\n</dict>\n</plist>\n"
const DATA_ROOT_XML = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n<data>\nAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJygpKissLS4vMDEyMzQ1Njc4\nOTo7\n</data>\n</plist>\n"
const REAL_TEXTS = ["1.0","1.5","1e+16","1e-05","0.1","1.2345678901234568e+17","-0.0","100.0","12345.678","5e-324","1.7976931348623157e+308","0.0001","0.00012","1000000000000000.0","9999999999999998.0","2.5e-07","-3.75","5e-05"]
const REAL_VALUES = [1.0, 1.5, 1e16, 1e-5, 0.1, 123456789012345680.0, -0.0, 100.0, 12345.678, 5e-324, 1.7976931348623157e308, 0.0001, 0.00012, 1e15, 9999999999999998.0, 2.5e-7, -3.75, 0.5e-4]

const DOCUMENT = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<!-- c --><dict><key>a&amp;b</key><string><![CDATA[x<y>&amp;]]></string><key>c</key><string>&#65;&#x1F600;&lt;&gt;&quot;&apos;</string><key>e</key><string/><key/><true/><key>d</key><dict></dict><key>h</key><integer>0x1F</integer><key>i</key><integer> +07 </integer><key>t</key><date>2026-01-02T03:04:05Z</date><key>dd</key><date>2026-01-02T03:04Z</date><key>x</key><data>
  AAEC
 AwQ=
</data><key>r</key><real>1e3</real><key>f</key><false></false><key>attr</key><string note="a>b">v</string><?pi x?></dict>
</plist>
"""

proc loaded(text: Str) -> Result[plist.Value, Error] {
  plist.loads(bytes.from_text(text))
}

proc rejected(label: Str, text: Str, fragment: Str) -> Result[Unit, Error] {
  match loaded(text) {
    Ok(_) => failure(f"{label}: expected the document to be rejected")
    Err(problem) => expect(f"{label}: error {problem.message} lacks {fragment}", fragment in problem.message)
  }
}

proc test_plist_dump_matches_plistlib(ctx: Ctx) -> Result[Unit, Error] {
  let thing = bytes.from_ints([i for i in range(100)])?
  let sample = dct({
    z: plist.Array([yes(), no(), num(1), num(-5), plist.Real(2.5), txt("a&b<c>d"), dct({k: plist.Blob(bytes.from_text("AB"))}), plist.Array([]), dct({})]),
    a: dct({nested: dct({deep: plist.Array([plist.Blob(bytes.from_text(["x" for _ in range(100)].join("")))])})}),
    date: plist.Date("2026-12-13T01:02:03Z"),
    empty: txt(""),
  })
  expect_str("sorted keys, escapes, empties and wrapped data", plist.dumps(sample)?.utf8()?, SAMPLE_XML)?
  expect_str("data wrapped for its nesting depth", plist.dumps(dct({d: dct({e: plist.Array([plist.Blob(thing)])})}))?.utf8()?, DATA_NESTED_XML)?
  expect_str("top-level data wrapped at 76 columns", plist.dumps(plist.Blob(bytes.from_ints([i for i in range(60)])?))?.utf8()?, DATA_ROOT_XML)?
  Ok()
}

proc test_plist_reals_use_python_repr(ctx: Ctx) -> Result[Unit, Error] {
  expect_int("real fixtures", REAL_VALUES.len(), REAL_TEXTS.len())?
  for index in range(REAL_VALUES.len()) {
    let text = plist.dumps(plist.Real(REAL_VALUES[index]))?.utf8()?
    let start = (text.find("<real>") ?? 0) + 6
    let stop = text.find("</real>") ?? 0
    expect_str(f"real {index}", text.byte_slice(start, stop - start), REAL_TEXTS[index])?
  }
  Ok()
}

proc test_plist_dump_escapes_and_refuses_control_characters(ctx: Ctx) -> Result[Unit, Error] {
  let text = plist.dumps(txt("a\r\nb\rc<&>"))?.utf8()?
  expect("carriage returns become newlines", "<string>a\nb\nc&lt;&amp;&gt;</string>" in text)?
  let control = bytes.from_ints([97, 1, 98])?.utf8()?
  match plist.dumps(txt(control)) {
    Ok(_) => failure("a control character was written")?
    Err(problem) => expect("control character error", "control characters" in problem.message)?
  }
  Ok()
}

proc test_plist_load_reads_entities_cdata_and_numbers(ctx: Ctx) -> Result[Unit, Error] {
  let value = loaded(DOCUMENT)?
  let expected = dct({
    "a&b": txt("x<y>&amp;"),
    c: txt("A😀<>\"'"),
    e: txt(""),
    "": yes(),
    d: dct({}),
    h: num(31),
    i: num(7),
    t: plist.Date("2026-01-02T03:04:05Z"),
    dd: plist.Date("2026-01-02T03:04:00Z"),
    x: plist.Blob(bytes.from_ints([0, 1, 2, 3, 4])?),
    r: plist.Real(1000.0),
    f: no(),
    attr: txt("v"),
  })
  expect_value("document", value, expected)?
  expect_value("bare root without plist element", loaded("<plist><array><string>a</string><array/><dict/></array></plist>")?, plist.Array([txt("a"), plist.Array([]), dct({})]))?
  expect_value("byte order mark", loaded("\u{FEFF}<?xml version=\"1.0\"?><plist version=\"1.0\"><string>é</string></plist>")?, txt("é"))?
  Ok()
}

proc test_plist_types_stay_distinct(ctx: Ctx) -> Result[Unit, Error] {
  let value = loaded("<plist><array><integer>1</integer><real>1</real><true/><string>1</string></array></plist>")?
  expect_value("types", value, plist.Array([num(1), plist.Real(1.0), yes(), txt("1")]))?
  expect("integer and real differ", num(1) != plist.Real(1.0))?
  expect("boolean and integer differ", yes() != num(1))?
  expect("string and integer differ", txt("1") != num(1))?
  Ok()
}

proc test_plist_load_rejects_malformed_documents(ctx: Ctx) -> Result[Unit, Error] {
  rejected("not a plist", "just text", "Invalid file")?
  rejected("no root", "<plist></plist>", "no root object")?
  rejected("missing value", "<plist><dict><key>a</key></dict></plist>", "missing value for key 'a'")?
  rejected("unknown entity", "<plist><string>&bogus;</string></plist>", "undefined entity")?
  rejected("bad integer", "<plist><integer>x</integer></plist>", "invalid literal for int()")?
  rejected("integer overflow", "<plist><integer>99999999999999999999</integer></plist>", "out of range")?
  rejected("unknown element", "<plist><foo/></plist>", "unsupported element <foo>")?
  rejected("mismatched tags", "<plist><dict><key>a</key><string>x</string></array></plist>", "mismatched tag")?
  rejected("unclosed leaf", "<plist><string>x</plist>", "mismatched tag")?
  rejected("entity declaration", "<?xml version=\"1.0\"?><!DOCTYPE plist [<!ENTITY x \"y\">]><plist><string>&x;</string></plist>", "entity declarations")?
  rejected("invalid date", "<plist><date>2026-13-01T00:00:00Z</date></plist>", "invalid date")?
  rejected("key outside a dictionary", "<plist><array><key>a</key></array></plist>", "unexpected key")?
  rejected("element missing a key", "<plist><dict><string>a</string></dict></plist>", "unexpected element")?
  Ok()
}

const BINARY_PLIST = [98, 112, 108, 105, 115, 116, 48, 48, 216, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 18, 19, 20, 81, 98, 81, 100, 84, 100, 97, 116, 97, 81, 101, 84, 108, 105, 115, 116, 81, 110, 81, 114, 81, 115, 9, 51, 65, 200, 103, 19, 5, 128, 0, 0, 67, 1, 2, 3, 100, 0, 97, 216, 61, 222, 0, 0, 122, 162, 14, 15, 16, 1, 209, 16, 17, 81, 107, 8, 16, 7, 35, 64, 4, 0, 0, 0, 0, 0, 0, 97, 0, 233, 8, 25, 27, 29, 34, 36, 41, 43, 45, 47, 48, 57, 61, 70, 73, 75, 78, 80, 81, 83, 92, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 95]

proc binary_wanted() -> Result[plist.Value, Error] {
  Ok(dct({
    n: num(7),
    r: plist.Real(2.5),
    b: yes(),
    s: txt("é"),
    e: txt("a\u{1F600}z"),
    d: plist.Date("2026-12-13T01:02:03Z"),
    data: plist.Blob(bytes.from_ints([1, 2, 3])?),
    list: plist.Array([num(1), dct({k: no()})]),
  }))
}

proc test_plist_binary_input_is_decoded_natively(ctx: Ctx) -> Result[Unit, Error] {
  let wanted = binary_wanted()?
  let fixture = bytes.from_ints(BINARY_PLIST)?
  expect("fixture is a binary plist", fixture.starts_with(bytes.from_text("bplist00")))?
  expect_value("binary plist", plist.loads(fixture)?, wanted)?
  let truncated = fixture.slice(0, fixture.len() - 10)
  expect("a truncated binary plist is refused", plist.loads(truncated) is Err(_))?
  let damaged = bytes.concat([fixture.slice(0, 8), bytes.from_ints([255])?, fixture.slice(9)])
  expect("an unknown object marker is refused", plist.loads(damaged) is Err(_))?
  if fp"/usr/bin/plutil".exists()? {
    let source = fp"{ctx.scratch}/binary-source.plist"
    let converted = fp"{ctx.scratch}/binary.plist"
    source.write(plist.dumps(wanted)?)?
    run /usr/bin/plutil -convert binary1 -o $converted $source
    expect("converted file is binary", converted.read_bytes()?.starts_with(bytes.from_text("bplist00")))?
    expect_value("plutil binary plist", plist.loads(converted.read_bytes()?)?, wanted)?
  }
  Ok()
}

proc describe(parsed: macos_args.Parsed) -> Str {
  match parsed {
    macos_args.Run(request) => match request {
      macos_args.TakeSnapshot(found) => f"RUN snapshot {found.output.display()}"
      macos_args.PromoteKeys(found) => f"RUN promote {found.snapshot.display()} {found.manifest.display()} {found.selections.join(",")}"
      macos_args.DiffLive(manifest) => f"RUN live {manifest.display()}"
      macos_args.DiffSnapshots(pair) => f"RUN snapshots {pair.before.display()} {pair.after.display()}"
      macos_args.ApplyManifest(found) => f"RUN apply {found.manifest.display()} dry={found.dry_run} backup={if found.backup == null { "-" } else { (found.backup ?? p"").display() }} restart={found.restart.join(",")}"
      macos_args.RollbackBackup(found) => f"RUN rollback {found.backup.display()} dry={found.dry_run} restart={found.restart.join(",")}"
      macos_args.LeanRequest => "RUN lean"
    }
    macos_args.Help(text) => f"HELP {text.split("\n")[0]}"
    macos_args.Usage(text) => f"USAGE\n{text}"
  }
}

proc test_arguments_match_the_argparse_grammar(ctx: Ctx) -> Result[Unit, Error] {
  for found in ARGUMENT_CASES {
    expect_str(f"macos {found.words.join(" ")}", describe(macos_args.parse(found.words)), found.want)?
  }
  expect_str("no arguments", describe(macos_args.parse([])), "USAGE\nusage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\nmacos: error: the following arguments are required: command\n")?
  Ok()
}

proc test_sensitive_key_names_are_recognised_by_shape(ctx: Ctx) -> Result[Unit, Error] {
  let dropped = ["refreshToken", "client_secret", "Password", "api-key", "Access.Token",
    "primaryEmailAddress", "SerialNumber", "iCloudMigration_1234567890",
    "AccountDSID", "DSID", "x_icloud_1234567890", "x_account_1234567890",
    "x_aoskit_1234567890", "x_migration_1234567890", "x_ICLOUD_123456789012", "icloud_a1234567890b"]
  let kept = ["Tokens", "tokenizer", "PasswordHint", "WindowCount", "build_1234567890",
    "x_icloud_123456789", "x_icloud_1234567890123", "x_icloud_12345678901234", "x_icloud_12 34567890"]
  for key in dropped { expect(key, macos_prefs.sensitive_key_name(key))? }
  for key in kept { expect(key, !macos_prefs.sensitive_key_name(key))? }
  Ok()
}

proc test_phone_numbers_are_redacted_only_when_written_like_phone_numbers(ctx: Ctx) -> Result[Unit, Error] {
  let redacted = macos_prefs.REDACTED
  expect_str("parenthesised", macos_prefs.redact_text("call (555) 555-0100"), f"call {redacted}")?
  expect_str("dashes and spaces", macos_prefs.redact_text("555 555-0100"), redacted)?
  expect_str("country code", macos_prefs.redact_text("+1 555 555 0100"), redacted)?
  expect_str("bare digits", macos_prefs.redact_text("5555550100"), "5555550100")?
  expect_str("one separator", macos_prefs.redact_text("id 5555550100"), "id 5555550100")?
  expect_str("plus without separators", macos_prefs.redact_text("P:+15555550100"), f"P:{redacted}")?
  expect_str("country code and parentheses", macos_prefs.redact_text("1(555)555-0100"), redacted)?
  expect_str("dots", macos_prefs.redact_text("x 555.555.0100 y z"), f"x {redacted} y z")?
  expect_str("two numbers", macos_prefs.redact_text("a (555) 555-0100 b 555-555-0199"), f"a {redacted} b {redacted}")?
  Ok()
}

proc test_phone_matching_respects_digit_boundaries(ctx: Ctx) -> Result[Unit, Error] {
  expect_str("digit before", macos_prefs.redact_text("9 (555) 555-0100"), f"9 {macos_prefs.REDACTED}")?
  expect_str("a digit before the plus does not hide a later number", macos_prefs.redact_text("1+ 1555 555 0100 x"), f"1+ {macos_prefs.REDACTED} x")?
  expect_str("a digit before the parenthesis starts the match after it", macos_prefs.redact_text("91(555) 555-0100"), f"91({macos_prefs.REDACTED}")?
  expect_str("digit after", macos_prefs.redact_text("+1 555 555 01001"), "+1 555 555 01001")?
  expect_str("digits on both sides", macos_prefs.redact_text("(1 555-555-01000 ("), "(1 555-555-01000 (")?
  expect_str("eleven digits starting with one", macos_prefs.redact_text("1 555-555-0100 end"), f"{macos_prefs.REDACTED} end")?
  expect_str("a longer run is not a phone number", macos_prefs.redact_text("12 345-678-90123 x"), "12 345-678-90123 x")?
  expect_str("trailing digit after a match", macos_prefs.redact_text("(555) 555-0100 9"), f"{macos_prefs.REDACTED} 9")?
  expect_str("letter before is allowed", macos_prefs.redact_text("tel(555) 555-0100"), f"tel{macos_prefs.REDACTED}")?
  Ok()
}

proc test_redaction_handles_tokens_and_emails(ctx: Ctx) -> Result[Unit, Error] {
  let jwt = "eyJaaaaaaaaaa.bbbbbbbbbb.cccccccccc"
  expect_str("jwt", macos_prefs.redact_text(f"t={jwt};"), f"t={macos_prefs.REDACTED};")?
  expect_str("short jwt", macos_prefs.redact_text("eyJaaa.bbb.ccc"), "eyJaaa.bbb.ccc")?
  expect_str("email", macos_prefs.redact_text("a.b+c@sub.example.com and x@y"), f"{macos_prefs.REDACTED} and x@y")?
  Ok()
}

proc test_structural_comparisons_distinguish_shape_changes(ctx: Ctx) -> Result[Unit, Error] {
  expect("different lengths", !macos_prefs.values_equal(plist.Array([num(1)]), plist.Array([num(1), num(2)])))?
  expect("different keys", !macos_prefs.values_equal(dct({a: num(1)}), dct({a: num(1), b: num(2)})))?
  let nested = dct({a: plist.Array([num(1), dct({b: yes()})])})
  expect("nested equality", macos_prefs.values_equal(nested, nested))?
  expect("bool is not int", !macos_prefs.values_equal(yes(), num(1)))?
  let leaf = macos_prefs.preference_differences(dct({a: num(1)}), txt("x"), [])
  expect_int("a type change at the root is one change", leaf.len(), 1)?
  expect("reported as changed", leaf[0].mark == macos_prefs.MarkChanged)?
  expect_lines("at the root", leaf[0].trail, [])?
  let managed = macos_prefs.managed_differences({a: dct({b: num(1)})}, {a: num(2)}, [])
  expect_int("managed type change", managed.len(), 1)?
  expect_lines("managed path", managed[0].trail, ["a"])?
  let merged = macos_prefs.merge_preferences({a: num(1)}, {a: dct({b: num(1)})})
  expect_map("a dictionary replaces a scalar", merged, {a: dct({b: num(1)})})?
  Ok()
}

proc test_merge_preserves_unmanaged_values_at_each_dictionary_level(ctx: Ctx) -> Result[Unit, Error] {
  let current: Map[plist.Value] = {managed: dct({enabled: no(), other: num(4)}), unmanaged: txt("keep")}
  let wanted: Map[plist.Value] = {managed: dct({enabled: yes(), new: num(5)})}
  expect_map("merged", macos_prefs.merge_preferences(current, wanted), {managed: dct({enabled: yes(), other: num(4), new: num(5)}), unmanaged: txt("keep")})?
  Ok()
}

proc paths_of(changes: List[macos_prefs.Diff]) -> Str {
  [f"{if change.mark == macos_prefs.MarkAdded { "+" } else if change.mark == macos_prefs.MarkRemoved { "-" } else if change.mark == macos_prefs.MarkChanged { "~" } else { "!" }}{change.trail.join("/")}" for change in changes].join(" ")
}

proc test_diff_tracks_add_remove_nested_and_plist_type_changes(ctx: Ctx) -> Result[Unit, Error] {
  let before = dct({nested: dct({removed: num(1), kept: yes()}), typed: yes()})
  let after = dct({nested: dct({added: num(2), kept: yes()}), typed: num(1)})
  expect_str("differences", paths_of(macos_prefs.preference_differences(before, after, [])), "+nested/added -nested/removed ~typed")?
  Ok()
}

proc test_live_diff_ignores_unmanaged_nested_values(ctx: Ctx) -> Result[Unit, Error] {
  let wanted: Map[plist.Value] = {managed: dct({enabled: yes()})}
  let current: Map[plist.Value] = {managed: dct({enabled: yes(), other: txt("keep")}), extra: num(2)}
  expect_str("differences", paths_of(macos_prefs.managed_differences(wanted, current, [])), "")?
  Ok()
}

type BadSnapshot = {value: Map[plist.Value], fragment: Str}

proc rollback_file(domains_found: Map[plist.Value]) -> Map[plist.Value] {
  {formatVersion: num(1), kind: txt("rollback"), domains: dct(domains_found)}
}

proc drop_map(outcome: Result[Map[plist.Value], Error]) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => Ok()
    Err(problem) => Err(problem)
  }
}

proc drop_rollback(outcome: Result[Map[Map[macos_prefs.Previous]], Error]) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => Ok()
    Err(problem) => Err(problem)
  }
}

proc drop_selection(outcome: Result[macos_prefs.Selection, Error]) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => Ok()
    Err(problem) => Err(problem)
  }
}

proc test_snapshot_and_rollback_shapes_are_checked_field_by_field(ctx: Ctx) -> Result[Unit, Error] {
  let bad_snapshots = [
    BadSnapshot(value: {formatVersion: num(2), user: dct({}), currentHost: dct({})}, fragment: "unsupported snapshot format"),
    BadSnapshot(value: {formatVersion: num(1), user: dct({d: plist.Array([])}), currentHost: dct({})}, fragment: "invalid user preference domain"),
    BadSnapshot(value: {formatVersion: num(1), user: dct({})}, fragment: "snapshot is missing the currentHost domains"),
    BadSnapshot(value: {formatVersion: yes(), user: dct({}), currentHost: dct({})}, fragment: "unsupported snapshot format"),
  ]
  for found in bad_snapshots {
    expect_error("snapshot", drop_map(macos_prefs.validate_snapshot(found.value)), found.fragment)?
  }
  let bad_rollbacks: List[Map[plist.Value]] = [{d: plist.Array([])}, {d: dct({k: plist.Array([])})}]
  for domains_found in bad_rollbacks {
    expect_error("rollback", drop_rollback(macos_prefs.validate_rollback(rollback_file(domains_found))), "rollback")?
  }
  for selection in ["dock", ":key", "dock:"] {
    expect_error(selection, drop_selection(macos_prefs.parse_selection(selection)), "DOMAIN:KEY")?
  }
  let chosen = macos_prefs.parse_selection("com.apple.dock:a:b")?
  expect_str("domain", chosen.domain, "com.apple.dock")?
  expect_str("key", chosen.key, "a:b")?
  Ok()
}


proc test_promote_copies_only_selected_snapshot_keys_and_preserves_types(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "promote")?
  let snapshot_path = fp"{found.work}/snapshot.plist"
  let manifest_path = fp"{found.work}/manifest.plist"
  write_values(snapshot_path, {formatVersion: num(1), user: dct({"com.apple.dock": dct({autohide: yes(), count: num(3)})}), currentHost: dct({})})?
  macos_prefs.promote(snapshot_path, manifest_path, ["com.apple.dock:autohide"])?
  let manifest = macos_prefs.load_plist(manifest_path, "manifest")?
  expect_value("domains", manifest["domains"], dct({"com.apple.dock": dct({autohide: yes()})}))?
  expect_int("manifest mode", mode_of(manifest_path)?, 420)?
  Ok()
}

proc test_promote_adds_to_an_existing_manifest(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "promote-more")?
  let snapshot_path = fp"{found.work}/snapshot.plist"
  let manifest_path = fp"{found.work}/manifest.plist"
  write_values(snapshot_path, {formatVersion: num(1), user: dct({"com.apple.dock": dct({autohide: yes(), tilesize: num(48)})}), currentHost: dct({})})?
  var updated = 0
  for key in ["autohide", "tilesize"] {
    let outcome = run_in(found, ["promote", snapshot_path.display(), manifest_path.display(), "--select", f"com.apple.dock:{key}"])?
    expect_int(f"promote {key}", outcome.code, 0)?
    expect_str(f"promote {key} output", outcome.stdout, f"Updated manifest {manifest_path.display()}\n")?
    updated += 1
  }
  expect_int("both selections reported", updated, 2)?
  let manifest = macos_prefs.load_plist(manifest_path, "manifest")?
  expect_value("domains", manifest["domains"], dct({"com.apple.dock": dct({autohide: yes(), tilesize: num(48)})}))?
  expect_error("missing key", macos_prefs.promote(snapshot_path, manifest_path, ["com.apple.dock:missing"]), "no user preference com.apple.dock:missing")?
  expect_error("selection syntax", macos_prefs.promote(snapshot_path, manifest_path, ["dock"]), "DOMAIN:KEY")?
  Ok()
}

proc drop_lines(outcome: Result[List[Str], Error]) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => Ok()
    Err(problem) => Err(problem)
  }
}

proc test_write_refuses_symlink_destination(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "symlink")?
  let target = fp"{found.work}/target.plist"
  let link = fp"{found.work}/link.plist"
  target.write("original")?
  link.symlink(to: target)?
  expect_error("symlink", macos_prefs.write_plist(link, {value: yes()}, 384, true), "symlink")?
  expect_str("target untouched", target.read_text()?, "original")?
  expect_lines("no stray temporary files", listing(found.work)?, ["link.plist", "target.plist"])?
  let orphan = fp"{found.work}/missing/out.plist"
  expect_error("missing parent", macos_prefs.write_plist(orphan, {value: yes()}, 384, true), "parent directory does not exist")?
  Ok()
}

proc test_write_sets_the_requested_mode_and_replaces_atomically(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "write")?
  let target = fp"{found.work}/out.plist"
  macos_prefs.write_plist(target, {value: yes()}, 384, true)?
  expect_int("private mode", mode_of(target)?, 384)?
  macos_prefs.write_plist(target, {value: no()}, 420, true)?
  expect_int("replaced with the new mode", mode_of(target)?, 420)?
  expect_map("replaced contents", macos_prefs.load_plist(target, "output")?, {value: no()})?
  expect_lines("no stray temporary files", listing(found.work)?, ["out.plist"])?
  Ok()
}

proc test_apply_dry_run_does_not_import(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "dry-run")?
  let manifest_path = fp"{found.work}/manifest.plist"
  manifest_of(manifest_path, {"com.apple.dock": dct({autohide: yes()})})?
  set_domains(found, macos_prefs.ScopeUser, "com.apple.dock")?
  seed(found, macos_prefs.ScopeUser, DOCK, {autohide: no(), other: num(1)})?
  let lines = apply_in(found, manifest_path, true, null, NO_APPS)?
  expect("reported", "would set user com.apple.dock/autohide" in lines)?
  let logged = log_lines(found, "defaults.log")?
  expect("only reads", [line for line in logged if line.starts_with("user import")].is_empty())?
  expect_map("domain untouched", stored(found, DOCK)?, {autohide: no(), other: num(1)})?
  Ok()
}

proc test_apply_merges_and_verifies_imported_domain(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "merge")?
  let manifest_path = fp"{found.work}/manifest.plist"
  manifest_of(manifest_path, {"com.apple.dock": dct({managed: dct({enabled: yes()})})})?
  set_domains(found, macos_prefs.ScopeUser, "com.apple.dock")?
  seed(found, macos_prefs.ScopeUser, DOCK, {managed: dct({enabled: no(), other: num(1)}), unmanaged: num(2)})?
  let lines = apply_in(found, manifest_path, false, null, NO_APPS)?
  expect_lines("reported", lines, ["set user com.apple.dock/managed/enabled"])?
  expect_map("merged", stored(found, DOCK)?, {managed: dct({enabled: yes(), other: num(1)}), unmanaged: num(2)})?
  Ok()
}

proc test_apply_backup_selectively_restores_previous_keys(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "backup")?
  let manifest_path = fp"{found.work}/manifest.plist"
  let backup_path = fp"{found.work}/rollback.plist"
  manifest_of(manifest_path, {"com.apple.dock": dct({added: yes(), managed: num(2)})})?
  set_domains(found, macos_prefs.ScopeUser, "com.apple.dock")?
  seed(found, macos_prefs.ScopeUser, DOCK, {managed: num(1), unmanaged: num(3)})?
  var lines: List[Str] = []
  lines += apply_in(found, manifest_path, false, backup_path, NO_APPS)?
  expect_map("applied", stored(found, DOCK)?, {added: yes(), managed: num(2), unmanaged: num(3)})?
  lines += rollback_in(found, backup_path, false, NO_APPS)?
  lines += apply_in(found, manifest_path, false, null, NO_APPS)?
  lines += apply_in(found, manifest_path, false, null, NO_APPS)?
  lines += rollback_in(found, backup_path, false, NO_APPS)?
  lines += rollback_in(found, backup_path, false, NO_APPS)?
  expect_lines("reports", lines, [
    "set user com.apple.dock/added", "set user com.apple.dock/managed",
    "removed user com.apple.dock/added", "restored user com.apple.dock/managed",
    "set user com.apple.dock/added", "set user com.apple.dock/managed",
    "Managed preferences already match.",
    "removed user com.apple.dock/added", "restored user com.apple.dock/managed",
    "Preferences already match the rollback.",
  ])?
  expect_map("restored", stored(found, DOCK)?, {managed: num(1), unmanaged: num(3)})?
  let saved = macos_prefs.load_plist(backup_path, "rollback")?
  expect_value("saved keys", saved["domains"], dct({"com.apple.dock": dct({added: dct({present: no()}), managed: dct({present: yes(), value: num(1)})})}))?
  expect_int("rollback mode", mode_of(backup_path)?, 384)?
  Ok()
}

proc test_apply_restarts_only_named_running_apps_after_preferences_change(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "restart")?
  let manifest_path = fp"{found.work}/manifest.plist"
  manifest_of(manifest_path, {"com.apple.dock": dct({autohide: yes()})})?
  set_domains(found, macos_prefs.ScopeUser, "com.apple.dock")?
  seed(found, macos_prefs.ScopeUser, DOCK, {autohide: no()})?
  mark(found, "running.running.app")?
  let lines = apply_in(found, manifest_path, false, null, ["running.app", "stopped.app", "running.app"])?
  expect_lines("reports", lines, ["set user com.apple.dock/autohide"])?
  expect_lines("ordering", log_lines(found, "events.log")?, ["quit:running.app", "quit:stopped.app", "import com.apple.dock", "open:running.app"])?
  Ok()
}

proc test_apply_reopens_apps_when_a_domain_write_fails(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "write-fails")?
  let plans = [macos_prefs.Plan(domain: DOCK, values: {autohide: yes()}, diffs: [macos_prefs.Diff(mark: macos_prefs.MarkChanged, trail: ["autohide"])])]
  mark(found, "running.running.app")?
  mark(found, "import-fail.com.apple.dock")?
  expect_error("write failure", drop_lines(update_in(found, plans, ["running.app"], macos_prefs.ActionSet)), "write failed")?
  expect_lines("reopened", log_lines(found, "events.log")?, ["quit:running.app", "open:running.app"])?
  Ok()
}

proc test_a_domain_that_does_not_verify_fails_and_reopens_apps(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "verify")?
  let plans = [macos_prefs.Plan(domain: DOCK, values: {autohide: yes()}, diffs: [
    macos_prefs.Diff(mark: macos_prefs.MarkRemoved, trail: ["old"]),
    macos_prefs.Diff(mark: macos_prefs.MarkChanged, trail: ["autohide"]),
  ])]
  seed(found, macos_prefs.ScopeUser, DOCK, {autohide: no()})?
  mark(found, "running.running.app")?
  mark(found, "import-ignored.com.apple.dock")?
  let first = update_in(found, plans, ["running.app"], macos_prefs.ActionSet)
  match first {
    Ok(_) => failure("an unverified import was accepted")?
    Err(macos_prefs.UpdateError.UpdateFailed {message: message, lines: reported}) => {
      expect_str("message", message, "verification failed after set com.apple.dock")?
      expect_lines("nothing reported", reported, [])?
    }
    Err(problem) => failure(f"unexpected error {problem.message}")?
  }
  expect_lines("events", log_lines(found, "events.log")?, ["quit:running.app", "import com.apple.dock", "open:running.app"])?
  fp"{found.state}/events.log".remove()?
  fp"{found.state}/import-ignored.com.apple.dock".remove()?
  mark(found, "running.a.app")?
  mark(found, "running.b.app")?
  mark(found, "open-fail")?
  let second = update_in(found, plans, ["b.app", "a.app"], macos_prefs.ActionRestored)
  match second {
    Ok(_) => failure("a failed restart was accepted")?
    Err(macos_prefs.UpdateError.UpdateFailed {message: message, lines: reported}) => {
      expect_str("restart message", message, "app restart failed: a.app: could not reopen a.app: denied; b.app: could not reopen b.app: denied")?
      expect_lines("reported before the failure", reported, ["removed user com.apple.dock/old", "restored user com.apple.dock/autohide"])?
    }
    Err(problem) => failure(f"unexpected error {problem.message}")?
  }
  Ok()
}


proc domains_in(found: Fixture, scope: macos_prefs.Scope) -> Result[List[Str], Error] {
  let answer = env (fake_env(found)) {
    let reply = macos_prefs.domains(scope)
    reply
  }?
  answer
}

proc export_in(found: Fixture, domain: Str) -> Result[Map[plist.Value], Error] {
  let answer = env (fake_env(found)) {
    let reply = macos_prefs.export_domain(macos_prefs.ScopeUser, domain)
    reply
  }?
  answer
}

proc quit_in(found: Fixture, bundle_id: Str) -> Result[Bool, Error] {
  let answer = env (fake_env(found)) {
    let reply = macos_prefs.quit_app_if_running(bundle_id)
    reply
  }?
  answer
}

proc open_in(found: Fixture, bundle_id: Str) -> Result[Unit, Error] {
  let answer = env (fake_env(found)) {
    let reply = macos_prefs.open_app(bundle_id)
    reply
  }?
  answer
}

proc drop_bool(outcome: Result[Bool, Error]) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => Ok()
    Err(problem) => Err(problem)
  }
}

proc drop_names(outcome: Result[Map[plist.Value], Error]) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => Ok()
    Err(problem) => Err(problem)
  }
}

proc test_scrub_snapshot_drops_sensitive_domains_and_keys(ctx: Ctx) -> Result[Unit, Error] {
  let snapshot: Map[plist.Value] = {
    formatVersion: num(1),
    capturedAt: txt("t"),
    macOSVersion: txt("27.0.1"),
    macOSBuild: txt("26A434"),
    user: dct({
      "com.apple.dock": dct({autohide: yes(), "persistent-apps": plist.Array([])}),
      "ai.perplexity.macv3": dct({token: txt("secret"), KeyboardShortcuts_toggleVisor: txt("x")}),
      "com.apple.suggestions": dct({UserAccountsPersistedState: plist.Array([txt("x"), txt("person@example.com")])}),
      "com.apple.cmfsyncagent": dct({mail: txt("a@b.example")}),
      TokenBucketRateLimiter: dct({SKDUserDefaultsRoot: dct({})}),
      "io.tailscale.ipn.macsys": dct({"com.tailscale.cached.profiles": plist.Blob(bytes.from_text("data"))}),
    }),
    currentHost: dct({
      "-g": dct({"com.apple.trackpad.scaling": plist.Real(1.5)}),
      "com.apple.imservice.SMS": dct({Accounts: dct({A: dct({DisplayName: txt("+15555550100")})})}),
      "com.apple.sharingd": dct({StreamID: txt("abc"), ok: num(1)}),
      "com.apple.AOSKit.RegInfo": dct({lastComputerName: txt("SERIAL")}),
      "com.apple.controlcenter": dct({Bluetooth: num(2), LastSelectedDisplayUUID: txt("u"), IRServiceToken: plist.Blob(bytes.from_text("t"))}),
    }),
  }
  let cleaned = macos_prefs.scrub_snapshot(snapshot)
  expect_value("user", cleaned["user"], dct({"com.apple.dock": dct({autohide: yes(), "persistent-apps": plist.Array([])})}))?
  expect_value("currentHost", cleaned["currentHost"], dct({"-g": dct({"com.apple.trackpad.scaling": plist.Real(1.5)}), "com.apple.controlcenter": dct({Bluetooth: num(2)})}))?
  expect_value("the version fields survive", cleaned["macOSVersion"], txt("27.0.1"))?
  Ok()
}

proc test_scrub_snapshot_redacts_tokens_emails_and_phone_values(ctx: Ctx) -> Result[Unit, Error] {
  let snapshot: Map[plist.Value] = {
    formatVersion: num(1),
    user: dct({"com.example.app": dct({
      access_token: txt("eyJaaa.bbb.ccc"),
      apiKey: txt("secret"),
      contact: txt("person@example.com"),
      smsLogin: txt("P:+15555550100"),
      name: txt("ok"),
      count: num(3),
    })}),
    currentHost: dct({}),
  }
  let cleaned = macos_prefs.scrub_snapshot(snapshot)
  expect_value("credential keys are dropped with their values", cleaned["user"], dct({"com.example.app": dct({
    contact: txt(macos_prefs.REDACTED),
    smsLogin: txt(f"P:{macos_prefs.REDACTED}"),
    name: txt("ok"),
    count: num(3),
  })}))?
  Ok()
}

proc test_scrub_snapshot_redacts_jwt_in_utf8_blob(ctx: Ctx) -> Result[Unit, Error] {
  let letters_a = ["a" for _ in range(20)].join("")
  let letters_b = ["b" for _ in range(20)].join("")
  let letters_c = ["c" for _ in range(20)].join("")
  let payload = f"{{\"token\":\"eyJ{letters_a}.{letters_b}.{letters_c}\"}}"
  let snapshot: Map[plist.Value] = {formatVersion: num(1), user: dct({"com.example.app": dct({payload: plist.Blob(bytes.from_text(payload))})}), currentHost: dct({})}
  let cleaned = macos_prefs.scrub_snapshot(snapshot)
  let domain = dict_in(cleaned["user"])["com.example.app"]
  let scrubbed = dict_in(domain)["payload"]
  if let plist.Blob(data) = scrubbed {
    let text = data.utf8()?
    expect("the jwt is gone", !("eyJ" in text))?
    expect("the placeholder is present", macos_prefs.REDACTED in text)?
  } else {
    failure("the payload is no longer data")?
  }
  let binary = bytes.from_ints([255, 254, 1])?
  let kept = macos_prefs.scrub_value(plist.Blob(binary))
  expect_value("non-UTF-8 data is untouched", kept, plist.Blob(binary))?
  Ok()
}

pure dict_in(value: plist.Value) -> Map[plist.Value] {
  if let plist.Dict(entries) = value { entries } else { {} }
}

proc test_scrub_cleans_every_scope_even_when_one_is_missing(ctx: Ctx) -> Result[Unit, Error] {
  let snapshot: Map[plist.Value] = {formatVersion: num(1), currentHost: dct({
    "com.apple.sharingd": dct({ok: num(1)}),
    "com.example.app": dct({contact: txt("person@example.com"), DSID: txt("1")}),
  })}
  let cleaned = macos_prefs.scrub_snapshot(snapshot)
  expect("the missing scope stays missing", !("user" in cleaned))?
  expect_value("currentHost", cleaned["currentHost"], dct({"com.example.app": dct({contact: txt(macos_prefs.REDACTED)})}))?
  let odd: Map[plist.Value] = {formatVersion: num(1), user: plist.Array([txt("x")]), currentHost: dct({})}
  expect_value("a non-dictionary scope is left as it was", macos_prefs.scrub_snapshot(odd)["user"], plist.Array([txt("x")]))?
  Ok()
}

proc test_snapshot_command_writes_scrubbed_output(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "snapshot")?
  let output_path = fp"{found.work}/snap.plist"
  set_domains(found, macos_prefs.ScopeUser, "ai.perplexity.macv3, com.apple.dock, NSGlobalDomain")?
  set_domains(found, macos_prefs.ScopeHost, "com.apple.imservice.SMS")?
  seed(found, macos_prefs.ScopeUser, "ai.perplexity.macv3", {token: txt("x")})?
  seed(found, macos_prefs.ScopeUser, DOCK, {autohide: yes()})?
  seed(found, macos_prefs.ScopeHost, "com.apple.imservice.SMS", {Accounts: dct({A: dct({DisplayName: txt("+15555550100")})})})?
  let outcome = run_in(found, ["snapshot", output_path.display()])?
  expect_int("status", outcome.code, 0)?
  expect_str("stdout", outcome.stdout, f"Wrote private snapshot to {output_path.display()}\n")?
  expect_str("stderr", outcome.stderr, "")?
  expect_int("private mode", mode_of(output_path)?, 384)?
  expect_lines("version commands", log_lines(found, "sw_vers.log")?, ["-productVersion", "-buildVersion"])?
  expect_lines("scopes captured in order", log_lines(found, "defaults.log")?, [
    "user domains", "user export -g -", "user export ai.perplexity.macv3 -", "user export com.apple.dock -",
    "host domains", "host export -g -", "host export com.apple.imservice.SMS -",
  ])?
  let saved = macos_prefs.validate_snapshot(macos_prefs.load_plist(output_path, "snapshot")?)?
  expect_value("format", saved["formatVersion"], num(1))?
  expect_value("version", saved["macOSVersion"], txt("27.0.1"))?
  expect_value("build", saved["macOSBuild"], txt("26A434"))?
  if let plist.Date(stamp) = saved["capturedAt"] {
    expect_int("a UTC timestamp", stamp.byte_len(), 20)?
    expect("ends in Z", stamp.ends_with("Z"))?
  } else {
    failure("capturedAt is not a date")?
  }
  expect_value("user", saved["user"], dct({"-g": dct({}), "com.apple.dock": dct({autohide: yes()})}))?
  expect_value("currentHost", saved["currentHost"], dct({"-g": dct({})}))?
  Ok()
}

proc test_snapshot_refuses_when_sw_vers_fails(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "snapshot-fail")?
  let output_path = fp"{found.work}/snap.plist"
  mark(found, "sw_vers-fail")?
  let outcome = run_in(found, ["snapshot", output_path.display()])?
  expect_int("status", outcome.code, 1)?
  expect_str("stderr", outcome.stderr, "macos: Command '['sw_vers', '-productVersion']' returned non-zero exit status 1.\n")?
  expect("nothing written", !output_path.exists()?)?
  expect_lines("no preference was read", log_lines(found, "defaults.log")?, [])?
  Ok()
}

proc test_rollback_dry_run_lists_restores_and_removals_without_writing(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "rollback-dry")?
  let backup_path = fp"{found.work}/rollback.plist"
  write_values(backup_path, {formatVersion: num(1), kind: txt("rollback"), domains: dct({"com.apple.dock": dct({
    added: dct({present: no()}),
    managed: dct({present: yes(), value: num(1)}),
  })})})?
  set_domains(found, macos_prefs.ScopeUser, "com.apple.dock")?
  seed(found, macos_prefs.ScopeUser, DOCK, {added: yes(), managed: num(2)})?
  mark(found, "running.com.apple.dock")?
  let lines = rollback_in(found, backup_path, true, ["com.apple.dock"])?
  expect_lines("reports", lines, ["would remove user com.apple.dock/added", "would restore user com.apple.dock/managed", "would restart com.apple.dock if running"])?
  expect_lines("no import", [line for line in log_lines(found, "defaults.log")? if line.starts_with("user import")], [])?
  expect_lines("no application was asked to quit", log_lines(found, "osascript.log")?, [])?
  expect_map("domain untouched", stored(found, DOCK)?, {added: yes(), managed: num(2)})?
  Ok()
}

proc test_malformed_rollback_files_are_refused_before_any_write(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "bad-rollback")?
  let backup_path = fp"{found.work}/rollback.plist"
  let cases = [
    BadFile(message: "not a rollback", value: {formatVersion: num(1), kind: txt("manifest"), domains: dct({})}),
    BadFile(message: "existed", value: {formatVersion: num(1), kind: txt("rollback"), domains: dct({d: dct({k: dct({present: num(1)})})})}),
    BadFile(message: "saved value", value: {formatVersion: num(1), kind: txt("rollback"), domains: dct({d: dct({k: dct({present: yes()})})})}),
    BadFile(message: "unsupported rollback format", value: {formatVersion: num(2), kind: txt("rollback"), domains: dct({})}),
    BadFile(message: "must be a dictionary", value: {formatVersion: num(1), kind: txt("rollback"), domains: plist.Array([])}),
  ]
  for case in cases {
    write_values(backup_path, case.value)?
    let outcome = run_in(found, ["rollback", backup_path.display()])?
    expect_int(case.message, outcome.code, 1)?
    expect(f"{case.message}: {outcome.stderr}", case.message in outcome.stderr)?
    expect(f"{case.message}: prefix", outcome.stderr.starts_with("macos: "))?
    expect_str(f"{case.message}: stdout", outcome.stdout, "")?
    expect_lines("defaults never ran", log_lines(found, "defaults.log")?, [])?
  }
  Ok()
}

type BadFile = {message: Str, value: Map[plist.Value]}

proc test_malformed_manifests_are_refused(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "bad-manifest")?
  let manifest_path = fp"{found.work}/manifest.plist"
  let cases = [
    BadFile(message: "at least one preference domain", value: {formatVersion: num(1), domains: dct({})}),
    BadFile(message: "unsupported manifest format", value: {formatVersion: yes(), domains: dct({d: dct({})})}),
    BadFile(message: "map names to preference dictionaries", value: {formatVersion: num(1), domains: dct({d: plist.Array([num(1)])})}),
  ]
  for case in cases {
    write_values(manifest_path, case.value)?
    expect_error(case.message, drop_lines(apply_in(found, manifest_path, false, null, NO_APPS)), case.message)?
    expect_lines("defaults never ran", log_lines(found, "defaults.log")?, [])?
  }
  Ok()
}

proc test_defaults_runs_in_the_requested_scope_and_raises_on_failure(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "defaults-scope")?
  fp"{found.state}/domains.host".write("com.b, NSGlobalDomain, com.a\n")?
  expect_lines("domains", domains_in(found, macos_prefs.ScopeHost)?, ["-g", "com.a", "com.b"])?
  mark(found, "export-fail.missing")?
  expect_error("export failure", drop_names(export_in(found, "missing")), "defaults export missing - failed: Domain missing does not exist")?
  fp"{found.state}/user/odd.plist".write(plist.dumps(plist.Array([txt("not"), txt("a"), txt("domain")]))?)?
  expect_error("odd domain", drop_names(export_in(found, "odd")), "non-dictionary domain: odd")?
  expect_lines("calls", log_lines(found, "defaults.log")?, ["host domains", "user export missing -", "user export odd -"])?
  Ok()
}

proc test_live_diff_reports_missing_and_changed_managed_values(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "live-diff")?
  let manifest_path = fp"{found.work}/manifest.plist"
  manifest_of(manifest_path, {
    "-g": dct({AppleInterfaceStyle: txt("Dark")}),
    "com.apple.dock": dct({autohide: yes(), "tile/size~px": num(48)}),
    "com.example.absent": dct({enabled: yes()}),
  })?
  set_domains(found, macos_prefs.ScopeUser, "com.apple.dock")?
  seed(found, macos_prefs.ScopeUser, "-g", {AppleInterfaceStyle: txt("Dark")})?
  seed(found, macos_prefs.ScopeUser, DOCK, {autohide: num(1)})?
  let outcome = run_in(found, ["diff", "--live", manifest_path.display()])?
  expect_int("status", outcome.code, 0)?
  expect_str("report", outcome.stdout, "~ user com.apple.dock/autohide\n! user com.apple.dock/tile~1size~0px\n! user com.example.absent/enabled\n")?
  expect_lines("domains read", log_lines(found, "defaults.log")?, ["user domains", "user export -g -", "user export com.apple.dock -"])?
  seed(found, macos_prefs.ScopeUser, DOCK, {autohide: yes(), "tile/size~px": num(48)})?
  manifest_of(manifest_path, {"-g": dct({AppleInterfaceStyle: txt("Dark")}), "com.apple.dock": dct({autohide: yes(), "tile/size~px": num(48)})})?
  let quiet = run_in(found, ["diff", "--live", manifest_path.display()])?
  expect_str("match", quiet.stdout, "Managed preferences match.\n")?
  Ok()
}

proc test_snapshot_diff_reports_each_scope_and_says_when_nothing_changed(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "snapshot-diff")?
  let before = fp"{found.work}/before.plist"
  let after = fp"{found.work}/after.plist"
  write_values(before, {formatVersion: num(1), user: dct({d: dct({a: num(1)})}), currentHost: dct({h: dct({b: num(1)})})})?
  write_values(after, {formatVersion: num(1), user: dct({d: dct({a: num(2)})}), currentHost: dct({})})?
  expect_lines("changes", macos_prefs.compare_snapshots(before, after)?, ["~ user d/a", "- currentHost h/b"])?
  expect_lines("no changes", macos_prefs.compare_snapshots(before, before)?, ["No preference changes."])?
  let outcome = run_in(found, ["diff", "--snapshots", before.display(), after.display()])?
  expect_int("status", outcome.code, 0)?
  expect_str("stdout", outcome.stdout, "~ user d/a\n- currentHost h/b\n")?
  Ok()
}

proc test_non_macos_hosts_are_refused(ctx: Ctx) -> Result[Unit, Error] {
  let outcome = macos_prefs.run_cli(["diff", "--snapshots", "a", "b"], macos_prefs.Elsewhere)
  expect_int("status", outcome.code, 2)?
  expect_str("stderr", outcome.stderr, "macos requires macOS\n")?
  expect_str("stdout", outcome.stdout, "")?
  let help = macos_prefs.run_cli(["-h"], macos_prefs.Elsewhere)
  expect_int("help works anywhere", help.code, 0)?
  let usage = macos_prefs.run_cli(["bogus"], macos_prefs.Elsewhere)
  expect_int("usage errors come first", usage.code, 2)?
  expect("usage text", usage.stderr.starts_with("usage: macos [-h]"))?
  Ok()
}

proc test_apply_never_overwrites_an_existing_rollback_file(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "keep-rollback")?
  let manifest_path = fp"{found.work}/manifest.plist"
  let backup_path = fp"{found.work}/rollback.plist"
  manifest_of(manifest_path, {"com.apple.dock": dct({autohide: yes()})})?
  backup_path.write("earlier rollback")?
  set_domains(found, macos_prefs.ScopeUser, "com.apple.dock")?
  seed(found, macos_prefs.ScopeUser, DOCK, {autohide: no()})?
  match apply_in(found, manifest_path, false, backup_path, NO_APPS) {
    Ok(_) => failure("an existing rollback file was replaced")?
    Err(_) => {}
  }
  expect_str("rollback untouched", backup_path.read_text()?, "earlier rollback")?
  expect_lines("no temporary files", listing(found.work)?, ["manifest.plist", "rollback.plist"])?
  expect_lines("no import", [line for line in log_lines(found, "defaults.log")? if line.starts_with("user import")], [])?
  expect_map("domain untouched", stored(found, DOCK)?, {autohide: no()})?
  Ok()
}

proc test_apply_dry_run_names_the_backup_and_reports_a_match(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "dry-backup")?
  let manifest_path = fp"{found.work}/manifest.plist"
  manifest_of(manifest_path, {"com.apple.dock": dct({autohide: yes()})})?
  set_domains(found, macos_prefs.ScopeUser, "com.apple.dock")?
  let command = ["apply", manifest_path.display(), "--dry-run", "--backup", "backup.plist", "--restart", "com.apple.dock"]
  seed(found, macos_prefs.ScopeUser, DOCK, {autohide: no()})?
  let changing = run_in(found, command)?
  expect_int("changing status", changing.code, 0)?
  expect_str("changing report", changing.stdout, "would set user com.apple.dock/autohide\nwould save rollback to backup.plist\nwould restart com.apple.dock if running\n")?
  seed(found, macos_prefs.ScopeUser, DOCK, {autohide: yes()})?
  let matching = run_in(found, command)?
  expect_int("matching status", matching.code, 0)?
  expect_str("matching report", matching.stdout, "would save rollback to backup.plist\nManaged preferences already match.\n")?
  Ok()
}

proc test_app_restart_reads_the_applescript_answer(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "applescript")?
  mark(found, "running.com.apple.dock")?
  expect("running", quit_in(found, "com.apple.dock")?)?
  expect("stopped", !quit_in(found, "com.apple.finder")?)?
  expect_lines("argv", log_lines(found, "osascript.log")?, ["-e|com.apple.dock|3", "-e|com.apple.finder|3"])?
  expect("the script quits the application", "tell application id bundleID to quit" in fp"{found.state}/osascript.script".read_text()?)?
  fp"{found.state}/osascript-reply".write("maybe\n")?
  expect_error("unexpected answer", drop_bool(quit_in(found, "com.apple.dock")), "unexpected response while checking com.apple.dock: maybe")?
  mark(found, "osascript-fail")?
  expect_error("failure", drop_bool(quit_in(found, "com.apple.dock")), "could not quit com.apple.dock: not allowed")?
  mark(found, "open-fail")?
  expect_error("reopen failure", open_in(found, "com.apple.dock"), "could not reopen com.apple.dock: denied")?
  expect_lines("open argv", log_lines(found, "open.log")?, ["-b com.apple.dock"])?
  Ok()
}


type Cli = {code: Int, stdout: Str, stderr: Str}

proc launch(ctx: Ctx, found: Fixture, command: Path, words: List[Str]) -> Result[Cli, Error] {
  let answer = env (fake_env(found)) {
    let reply = run.capture --text $command @words
    reply
  }?
  Ok(Cli(code: answer.status.exit_code()?, stdout: answer.stdout, stderr: answer.stderr))
}

proc on_macos() -> Result[Bool, Error] {
  Ok(system.uname()?.sysname == "Darwin")
}

proc launcher_refuses_elsewhere(ctx: Ctx, found: Fixture, launcher: Path, words: List[Str]) -> Result[Unit, Error] {
  let refused = launch(ctx, found, launcher, words)?
  expect_int("status elsewhere", refused.code, 2)?
  expect_str("stderr elsewhere", refused.stderr, "macos requires macOS\n")?
  expect_str("stdout elsewhere", refused.stdout, "")?
  expect("nothing was written elsewhere", !fp"{found.work}/snap.plist".exists()? and !fp"{found.work}/rollback.plist".exists()?)?
  Ok()
}

proc test_launcher_is_executable_and_runs_snapshot_end_to_end(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "launcher-snapshot")?
  let launcher = fp"{ctx.root}/host/macos/macos"
  expect_int("owner permissions", mode_of(launcher)? / 64, 7)?
  let output_path = fp"{found.work}/snap.plist"
  if !on_macos()? { return launcher_refuses_elsewhere(ctx, found, launcher, ["snapshot", output_path.display()]) }
  set_domains(found, macos_prefs.ScopeUser, "com.apple.dock")?
  seed(found, macos_prefs.ScopeUser, DOCK, {autohide: yes()})?
  let outcome = launch(ctx, found, launcher, ["snapshot", output_path.display()])?
  expect_int(f"status ({outcome.stderr})", outcome.code, 0)?
  expect_str("stdout", outcome.stdout, f"Wrote private snapshot to {output_path.display()}\n")?
  expect_int("private mode", mode_of(output_path)?, 384)?
  let saved = macos_prefs.validate_snapshot(macos_prefs.load_plist(output_path, "snapshot")?)?
  expect_value("user", saved["user"], dct({"-g": dct({}), "com.apple.dock": dct({autohide: yes()})}))?
  Ok()
}

proc test_launcher_applies_and_rolls_back_end_to_end(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "launcher-apply")?
  let launcher = fp"{ctx.root}/host/macos/macos"
  let manifest_path = fp"{found.work}/manifest.plist"
  let backup_path = fp"{found.work}/rollback.plist"
  manifest_of(manifest_path, {"com.apple.dock": dct({autohide: yes()})})?
  if !on_macos()? { return launcher_refuses_elsewhere(ctx, found, launcher, ["apply", manifest_path.display(), "--backup", backup_path.display()]) }
  set_domains(found, macos_prefs.ScopeUser, "com.apple.dock")?
  seed(found, macos_prefs.ScopeUser, DOCK, {autohide: no(), other: num(1)})?
  mark(found, "running.com.apple.dock")?
  let applied = launch(ctx, found, launcher, ["apply", manifest_path.display(), "--backup", backup_path.display(), "--restart", "com.apple.dock"])?
  expect_int(f"apply status ({applied.stderr})", applied.code, 0)?
  expect_str("apply stdout", applied.stdout, "set user com.apple.dock/autohide\n")?
  expect_map("applied", stored(found, DOCK)?, {autohide: yes(), other: num(1)})?
  let restored = launch(ctx, found, launcher, ["rollback", backup_path.display(), "--restart", "com.apple.dock"])?
  expect_int(f"rollback status ({restored.stderr})", restored.code, 0)?
  expect_str("rollback stdout", restored.stdout, "restored user com.apple.dock/autohide\n")?
  expect_map("restored", stored(found, DOCK)?, {autohide: no(), other: num(1)})?
  expect_lines("application restarts", [line for line in log_lines(found, "events.log")? if !line.starts_with("import")], ["quit:com.apple.dock", "open:com.apple.dock", "quit:com.apple.dock", "open:com.apple.dock"])?
  let failed = launch(ctx, found, launcher, ["rollback", fp"{found.work}/absent.plist".display()])?
  expect_int("a missing backup is a runtime error", failed.code, 1)?
  expect("error prefix", failed.stderr.starts_with("macos: cannot read rollback "))?
  expect_str("no output", failed.stdout, "")?
  Ok()
}

proc test_launcher_reports_usage_errors_and_help_like_argparse(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "launcher-usage")?
  let launcher = fp"{ctx.root}/host/macos/macos"
  let bogus = launch(ctx, found, launcher, ["bogus"])?
  expect_int("invalid command status", bogus.code, 2)?
  expect_str("invalid command text", bogus.stderr, "usage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\nmacos: error: argument command: invalid choice: 'bogus' (choose from 'snapshot', 'promote', 'diff', 'apply', 'rollback', 'lean')\n")?
  expect_str("invalid command stdout", bogus.stdout, "")?
  let bare = launch(ctx, found, launcher, [])?
  expect_int("no arguments status", bare.code, 2)?
  expect("no arguments text", bare.stderr.ends_with("macos: error: the following arguments are required: command\n"))?
  let help = launch(ctx, found, launcher, ["apply", "-h"])?
  expect_int("help status", help.code, 0)?
  expect("help text", help.stdout.starts_with("usage: macos apply [-h] [--dry-run] [--backup PATH] [--restart BUNDLE_ID]\n"))?
  expect_str("help stderr", help.stderr, "")?
  expect_lines("nothing ran", log_lines(found, "defaults.log")?, [])?
  Ok()
}

proc test_launcher_resolves_the_repository_through_a_symlink(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "launcher-link")?
  let link = fp"{found.work}/macos"
  link.symlink(to: fp"{ctx.root}/host/macos/macos")?
  let outcome = launch(ctx, found, link, ["-h"])?
  expect_int(f"status ({outcome.stderr})", outcome.code, 0)?
  expect("help text", outcome.stdout.starts_with("usage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ..."))?
  Ok()
}

proc test_lean_subcommand_forwards_arguments_and_status(ctx: Ctx) -> Result[Unit, Error] {
  let found = fresh(ctx, "launcher-lean")?
  let launcher = fp"{ctx.root}/host/macos/macos"
  let help = launch(ctx, found, launcher, ["lean", "-h"])?
  expect_int(f"help status ({help.stderr})", help.code, 0)?
  expect("lean help comes from lean", help.stdout.starts_with("usage: macos lean [-h] [--dry-run | --audit | --revert]\n"))?
  let refused = launch(ctx, found, launcher, ["lean", "--audit", "--revert"])?
  expect_int("a lean usage error is status 2", refused.code, 2)?
  expect("the lean parser reports it", "macos lean: error:" in refused.stderr)?
  expect("not the preference parser", !("usage: macos [-h] {snapshot" in refused.stderr))?
  let unknown = launch(ctx, found, launcher, ["lean", "--bogus"])?
  expect_int("an unknown lean option is status 2", unknown.code, 2)?
  expect("the unknown option is named", "--bogus" in unknown.stderr)?
  expect_lines("no preference command ran", log_lines(found, "defaults.log")?, [])?
  Ok()
}

proc run_suite(ctx: Ctx) -> Result[Unit, Error] {
  let here_before = listing(Path("."))?
  test_plist_dump_matches_plistlib(ctx)?
  print "ok: plist dump matches plistlib"
  test_plist_reals_use_python_repr(ctx)?
  print "ok: plist reals use python repr"
  test_plist_dump_escapes_and_refuses_control_characters(ctx)?
  print "ok: plist dump escapes and refuses control characters"
  test_plist_load_reads_entities_cdata_and_numbers(ctx)?
  print "ok: plist load reads entities cdata and numbers"
  test_plist_types_stay_distinct(ctx)?
  print "ok: plist types stay distinct"
  test_plist_load_rejects_malformed_documents(ctx)?
  print "ok: plist load rejects malformed documents"
  test_plist_binary_input_is_decoded_natively(ctx)?
  print "ok: plist binary input is decoded natively"
  test_arguments_match_the_argparse_grammar(ctx)?
  print "ok: arguments match the argparse grammar"
  test_sensitive_key_names_are_recognised_by_shape(ctx)?
  print "ok: sensitive key names are recognised by shape"
  test_phone_numbers_are_redacted_only_when_written_like_phone_numbers(ctx)?
  print "ok: phone numbers are redacted only when written like phone numbers"
  test_phone_matching_respects_digit_boundaries(ctx)?
  print "ok: phone matching respects digit boundaries"
  test_redaction_handles_tokens_and_emails(ctx)?
  print "ok: redaction handles tokens and emails"
  test_structural_comparisons_distinguish_shape_changes(ctx)?
  print "ok: structural comparisons distinguish shape changes"
  test_merge_preserves_unmanaged_values_at_each_dictionary_level(ctx)?
  print "ok: merge preserves unmanaged values at each dictionary level"
  test_diff_tracks_add_remove_nested_and_plist_type_changes(ctx)?
  print "ok: diff tracks add remove nested and plist type changes"
  test_live_diff_ignores_unmanaged_nested_values(ctx)?
  print "ok: live diff ignores unmanaged nested values"
  test_snapshot_and_rollback_shapes_are_checked_field_by_field(ctx)?
  print "ok: snapshot and rollback shapes are checked field by field"
  test_promote_copies_only_selected_snapshot_keys_and_preserves_types(ctx)?
  print "ok: promote copies only selected snapshot keys and preserves types"
  test_promote_adds_to_an_existing_manifest(ctx)?
  print "ok: promote adds to an existing manifest"
  test_write_refuses_symlink_destination(ctx)?
  print "ok: write refuses symlink destination"
  test_write_sets_the_requested_mode_and_replaces_atomically(ctx)?
  print "ok: write sets the requested mode and replaces atomically"
  test_apply_dry_run_does_not_import(ctx)?
  print "ok: apply dry run does not import"
  test_apply_merges_and_verifies_imported_domain(ctx)?
  print "ok: apply merges and verifies imported domain"
  test_apply_backup_selectively_restores_previous_keys(ctx)?
  print "ok: apply backup selectively restores previous keys"
  test_apply_restarts_only_named_running_apps_after_preferences_change(ctx)?
  print "ok: apply restarts only named running apps after preferences change"
  test_apply_reopens_apps_when_a_domain_write_fails(ctx)?
  print "ok: apply reopens apps when a domain write fails"
  test_a_domain_that_does_not_verify_fails_and_reopens_apps(ctx)?
  print "ok: a domain that does not verify fails and reopens apps"
  test_scrub_snapshot_drops_sensitive_domains_and_keys(ctx)?
  print "ok: scrub snapshot drops sensitive domains and keys"
  test_scrub_snapshot_redacts_tokens_emails_and_phone_values(ctx)?
  print "ok: scrub snapshot redacts tokens emails and phone values"
  test_scrub_snapshot_redacts_jwt_in_utf8_blob(ctx)?
  print "ok: scrub snapshot redacts jwt in utf8 blob"
  test_scrub_cleans_every_scope_even_when_one_is_missing(ctx)?
  print "ok: scrub cleans every scope even when one is missing"
  test_snapshot_command_writes_scrubbed_output(ctx)?
  print "ok: snapshot command writes scrubbed output"
  test_snapshot_refuses_when_sw_vers_fails(ctx)?
  print "ok: snapshot refuses when sw vers fails"
  test_rollback_dry_run_lists_restores_and_removals_without_writing(ctx)?
  print "ok: rollback dry run lists restores and removals without writing"
  test_malformed_rollback_files_are_refused_before_any_write(ctx)?
  print "ok: malformed rollback files are refused before any write"
  test_malformed_manifests_are_refused(ctx)?
  print "ok: malformed manifests are refused"
  test_defaults_runs_in_the_requested_scope_and_raises_on_failure(ctx)?
  print "ok: defaults runs in the requested scope and raises on failure"
  test_live_diff_reports_missing_and_changed_managed_values(ctx)?
  print "ok: live diff reports missing and changed managed values"
  test_snapshot_diff_reports_each_scope_and_says_when_nothing_changed(ctx)?
  print "ok: snapshot diff reports each scope and says when nothing changed"
  test_non_macos_hosts_are_refused(ctx)?
  print "ok: non macos hosts are refused"
  test_apply_never_overwrites_an_existing_rollback_file(ctx)?
  print "ok: apply never overwrites an existing rollback file"
  test_apply_dry_run_names_the_backup_and_reports_a_match(ctx)?
  print "ok: apply dry run names the backup and reports a match"
  test_app_restart_reads_the_applescript_answer(ctx)?
  print "ok: app restart reads the applescript answer"
  test_launcher_is_executable_and_runs_snapshot_end_to_end(ctx)?
  print "ok: launcher is executable and runs snapshot end to end"
  test_launcher_applies_and_rolls_back_end_to_end(ctx)?
  print "ok: launcher applies and rolls back end to end"
  test_launcher_reports_usage_errors_and_help_like_argparse(ctx)?
  print "ok: launcher reports usage errors and help like argparse"
  test_launcher_resolves_the_repository_through_a_symlink(ctx)?
  print "ok: launcher resolves the repository through a symlink"
  test_lean_subcommand_forwards_arguments_and_status(ctx)?
  print "ok: lean subcommand forwards arguments and status"
  expect_lines("nothing was left in the working directory", listing(Path("."))?, here_before)?
  print "ok: the working directory is unchanged"
  Ok()
}

match run_suite(Ctx(root: Path(args[0]), scratch: Path(args[1]), search: env.get_or("PATH", "/usr/bin:/bin") ?? "/usr/bin:/bin")) {
  Ok(_) => exit 0
  Err(problem) => {
    eprint f"FAIL: {problem.message}"
    exit 1
  }
}
