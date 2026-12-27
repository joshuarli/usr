use xsh_test

let source = p".".resolve()?
const LAUNCHER = "dotfiles/darwin/.local/bin/export-cookies"
const SECRET = "test-secret"
const SIMPLE = "636f6f6b000000010000005900000000010000000c0000004d000000000000000000000000000000300000003c0000004400000046000000000000000000000000000000000000006578616d706c652e636f6d0073657373696f6e002f0073656372657400"
const FULL = "636f6f6b000000020000014b0000005100000000040000001800000069000000af000000030100005100000000000000010000000000000030000000460000004b0000004d0000000000608093dcc44100000000000000002e6163636f756e74732e6578616d706c652e636f6d0073657373002f006162630046000000000000000000000000000000300000003f0000004100000043000000000000000000000000000000000000006e6f746578616d706c652e636f6d0078002f006e6f0054000000000000000500000000000000300000003c0000003e0000004100000000000000002059c000000000000000004578616d706c652e434f4d0062002f7000636166c3a920626164fffe20656e6420e2820048000000000000000000000000000000300000003c0000003e000000400000000000000065cdcd4100000000000000006578616d706c652e636f6d0061002f007461696cf09f980000000000010000000c0000004500000000000000000000000000000030000000400000004200000044000000000000000000164000000000000000007777772e6578616d706c652e636f6d007a002f0000"
const GOOD = "763130a37209202f9ea312c661d1c320927fa7"
const HOSTED = "7631308eb6fe0ae800d240902bed23fba515b8a79cf665177d6a78fe2cc6f98f3c8e36513a95e19725b81b44a0601b8dc67224"
const SCHEMA = "CREATE TABLE cookies (host_key TEXT, path TEXT, is_secure INTEGER, expires_utc INTEGER, name TEXT, value TEXT, encrypted_value BLOB);"
const HEADER = "# Netscape HTTP Cookie File\n"
const SAFARI_SIMPLE_OUTPUT = "# Netscape HTTP Cookie File\nexample.com\tFALSE\t/\tFALSE\t0\tsession\tsecret\n"

type Rig = {root: Path, home: Path, out: Path, stubs: Path}

proc xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

pure hex_value(code: Int) -> Int { if code >= 97 { code - 87 } else { code - 48 } }

pure hex_bytes(text: Str) -> Result[Bytes, Error] {
  bytes.from_ints([hex_value(text.byte_at(index * 2) ?? 48) * 16 + hex_value(text.byte_at(index * 2 + 1) ?? 48) for index in range(text.byte_len() / 2)])
}

proc sh_in(dir: Path, script: Str) -> Result[xsh_test.Run, Error] {
  let result = xsh_test.exec(["sh", "-c", "set -eu; " + script], dir, limit: 60s)?
  xsh_test.same_int(f"{script}: {result.err}", result.code, 0)?
  Ok(result)
}

proc security_stub(rig: Rig, body: Str) -> Result[Unit, Error] {
  xsh_test.write_exec(fp"{rig.stubs}/security", f"#!/bin/sh\n{body}\n")
}

proc make_rig(scratch: Path) -> Result[Rig, Error] {
  let rig = Rig(root: scratch, home: fp"{scratch}/home", out: fp"{scratch}/out", stubs: fp"{scratch}/stubs")
  rig.home.mkdir(parents: true)?
  rig.out.mkdir(parents: true)?
  rig.stubs.mkdir(parents: true)?
  let sums = process.which("sha256sum")?
  let _ = sh_in(scratch, f"ln -s '{sums.display()}' '{rig.stubs}/sha256sum'")?
  security_stub(rig, f"printf '%s\\n' '{SECRET}'")?
  Ok(rig)
}

pure helium_dir(rig: Rig) -> Path { fp"{rig.home}/Library/Application Support/net.imput.helium" }

proc helium_db(rig: Rig, profile: Str, rows: Str) -> Result[Unit, Error] {
  let directory = fp"{helium_dir(rig)}/{profile}"
  directory.mkdir(parents: true)?
  let _ = sh_in(rig.root, f"sqlite3 '{directory}/Cookies' \"{SCHEMA} {rows}\"")?
  Ok()
}

proc safari_file(rig: Rig, hex: Str) -> Result[Path, Error] {
  let directory = fp"{rig.home}/Library/Cookies"
  directory.mkdir(parents: true)?
  let file = fp"{directory}/Cookies.binarycookies"
  file.write(hex_bytes(hex)?)?
  Ok(file)
}

proc run_tool(rig: Rig, argv: List[Str], mask: Str = "077") -> Result[xsh_test.Run, Error] {
  var overlay = xsh_test.single("PATH", f"{rig.stubs}:/usr/bin:/bin")
  overlay["HOME"] = rig.home.display()
  overlay["SYNC_XSH_CACHE"] = xsh_cache()
  let wrapper = f"umask {mask}; exec sh \"$0\" \"$@\""
  xsh_test.exec(["sh", "-c", wrapper, f"{source}/{LAUNCHER}"] + argv, rig.out, overlay: overlay, limit: 120s)
}

proc exported(rig: Rig, name: Str) -> Result[Str, Error] {
  fp"{rig.out}/{name}".read_text()
}

proc mode_of(rig: Rig, name: Str) -> Result[Str, Error] {
  Ok(sh_in(rig.out, f"stat -f %Lp '{name}'")?.out.trim())
}

proc help_and_bare_invocation_agree(rig: Rig) -> Result[Unit, Error] {
  var outputs: List[Str] = []
  for argv in [[], ["-h"], ["--help"]] {
    let result = run_tool(rig, argv)?
    xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
    xsh_test.has("examples", result.out, "\nExamples:\n  export-cookies ")?
    xsh_test.has("help flag", result.out, "--help")?
    let parts = result.out.split("Examples:\n")
    for line in parts[1].split("\n") {
      for word in line.split(" ") {
        if word.starts_with("-") { xsh_test.has("option", parts[0], word)? }
      }
    }
    outputs = outputs.push(result.out)
  }
  xsh_test.same("bare equals -h", outputs[0], outputs[1])?
  xsh_test.same("-h equals --help", outputs[1], outputs[2])?
  xsh_test.same("no output files", sh_in(rig.out, "ls | wc -l")?.out.trim(), "0")
}

proc helium_includes_each_requested_hostname_and_subdomains(rig: Rig) -> Result[Unit, Error] {
  helium_db(rig, "Default", "INSERT INTO cookies VALUES ('example.com', '/', 0, 0, 'root', '1', x''), ('accounts.example.com', '/', 1, 0, 'session', '2', x''), ('other.test', '/', 0, 0, 'ignored', '3', x''), ('notexample.com', '/', 0, 0, 'suffix', '4', x'');")?
  security_stub(rig, "exit 1")?
  let result = run_tool(rig, ["Helium", "example.com", "other.test", "EXAMPLE.com"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("output", exported(rig, "cookies.txt")?, HEADER + "accounts.example.com\tFALSE\t/\tTRUE\t0\tsession\t2\nexample.com\tFALSE\t/\tFALSE\t0\troot\t1\nother.test\tFALSE\t/\tFALSE\t0\tignored\t3\n")?
  xsh_test.same("mode", mode_of(rig, "cookies.txt")?, "600")
}

proc helium_converts_the_expiry_to_unix_time(rig: Rig) -> Result[Unit, Error] {
  helium_db(rig, "Default", "INSERT INTO cookies VALUES ('example.com', '/a', 1, 13300000000000000, 'dated', 'x', x''), ('example.com', '/b', 0, 0, 'forever', 'y', x'');")?
  let result = run_tool(rig, ["helium", "example.com"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("output", exported(rig, "cookies-example.com.txt")?, HEADER + "example.com\tFALSE\t/a\tTRUE\t1655526400\tdated\tx\nexample.com\tFALSE\t/b\tFALSE\t0\tforever\ty\n")
}

proc a_v10_value_is_decrypted(rig: Rig) -> Result[Unit, Error] {
  helium_db(rig, "Default", f"INSERT INTO cookies VALUES ('example.com', '/', 0, 0, 'enc', '', x'{GOOD}');")?
  let result = run_tool(rig, ["helium", "example.com"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("output", exported(rig, "cookies-example.com.txt")?, HEADER + "example.com\tFALSE\t/\tFALSE\t0\tenc\tsecret-cookie\n")
}

proc the_current_host_hash_is_stripped(rig: Rig) -> Result[Unit, Error] {
  helium_db(rig, "Default", f"INSERT INTO cookies VALUES ('newsletter.semianalysis.com', '/', 0, 0, 'hosted', '', x'{HOSTED}'), ('other.semianalysis.com', '/', 0, 0, 'foreign', '', x'{HOSTED}');")?
  let result = run_tool(rig, ["helium", "semianalysis.com"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  let text = exported(rig, "cookies-semianalysis.com.txt")?
  xsh_test.has("stripped", text, "newsletter.semianalysis.com\tFALSE\t/\tFALSE\t0\thosted\tsecret-cookie\n")?
  xsh_test.lacks("foreign host hash is not stripped", text, "foreign\tsecret-cookie")?
  xsh_test.has("foreign warning", result.err, "Warning: skipping undecryptable Helium cookie foreign for other.semianalysis.com\n")
}

proc undecryptable_values_are_skipped_with_a_warning(rig: Rig) -> Result[Unit, Error] {
  let truncated = GOOD[0..GOOD.byte_len() - 2]
  helium_db(rig, "Default", f"INSERT INTO cookies VALUES ('example.com', '/', 0, 0, 'good', '', x'{GOOD}'), ('example.com', '/', 0, 0, 'unsupported', '', x'763230{GOOD[6..]}'), ('example.com', '/', 0, 0, 'truncated', '', x'{truncated}'), ('example.com', '/', 0, 0, 'bare', '', x'7631'), ('example.com', '/', 0, 0, 'wrongkey', '', x'7631305fbb806e79f3776dfb604ca7ae450fe1270260f95ffd734bcf8e5ea5225978da373605f2ee4199d21edb37585dfe0bc7');")?
  let result = run_tool(rig, ["helium", "example.com"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("output", exported(rig, "cookies-example.com.txt")?, HEADER + "example.com\tFALSE\t/\tFALSE\t0\tgood\tsecret-cookie\n")?
  for name in ["unsupported", "truncated", "bare", "wrongkey"] {
    xsh_test.has(name, result.err, f"Warning: skipping undecryptable Helium cookie {name} for example.com\n")?
  }
  let all_bad = run_tool(rig, ["helium", "nothing.test"])?
  xsh_test.same_int("no matching rows", all_bad.code, 1)?
  xsh_test.same("no matching rows message", all_bad.err, "No cookies found\n")
}

proc keychain_failures_stop_the_export(rig: Rig) -> Result[Unit, Error] {
  helium_db(rig, "Default", f"INSERT INTO cookies VALUES ('example.com', '/', 0, 0, 'enc', '', x'{GOOD}');")?
  security_stub(rig, "exit 44")?
  let denied = run_tool(rig, ["helium", "example.com"])?
  xsh_test.same_int("denied exit", denied.code, 1)?
  xsh_test.same("denied message", denied.err, "error: could not read Helium Storage Key from Keychain; allow Terminal when macOS asks\n")?
  security_stub(rig, "printf '\\n'")?
  let empty = run_tool(rig, ["helium", "example.com"])?
  xsh_test.same_int("empty exit", empty.code, 1)?
  xsh_test.same("empty message", empty.err, "error: Helium Storage Key entry is empty\n")?
  xsh_test.same("nothing written", sh_in(rig.out, "ls | wc -l")?.out.trim(), "0")?
  security_stub(rig, f"printf '%s\\n' \"$*\" > '{rig.root}/security.log'; printf 'test-secret'")?
  let asked = run_tool(rig, ["helium", "example.com"])?
  xsh_test.same_int("asked exit", asked.code, 0)?
  xsh_test.same("keychain query", fp"{rig.root}/security.log".read_text()?, "find-generic-password -s Helium Storage Key -a Helium -w\n")
}

proc local_state_selects_the_profile(rig: Rig) -> Result[Unit, Error] {
  helium_db(rig, "Default", "INSERT INTO cookies VALUES ('example.com', '/', 0, 0, 'default', '1', x'');")?
  helium_db(rig, "Profile 1", "INSERT INTO cookies VALUES ('example.com', '/', 0, 0, 'second', '2', x'');")?
  fp"{helium_dir(rig)}/Local State".write("{\"profile\": {\"last_used\": \"Profile 1\"}}")?
  let chosen = run_tool(rig, ["helium", "example.com"])?
  xsh_test.same_int(f"exit ({chosen.err})", chosen.code, 0)?
  xsh_test.same("profile 1", exported(rig, "cookies-example.com.txt")?, HEADER + "example.com\tFALSE\t/\tFALSE\t0\tsecond\t2\n")?
  fp"{helium_dir(rig)}/Local State".write("{not json")?
  let fallback = run_tool(rig, ["helium", "example.com"])?
  xsh_test.same_int("fallback exit", fallback.code, 0)?
  xsh_test.same("default", exported(rig, "cookies-example.com.txt")?, HEADER + "example.com\tFALSE\t/\tFALSE\t0\tdefault\t1\n")?
  fp"{helium_dir(rig)}/Local State".write("{\"profile\": {\"last_used\": \"Profile 9\"}}")?
  let missing = run_tool(rig, ["helium", "example.com"])?
  xsh_test.same_int("missing exit", missing.code, 1)?
  xsh_test.same("missing message", missing.err, f"Chrome cookies DB not found: {helium_dir(rig)}/Profile 9/Cookies\nNo cookies found\n")
}

proc host_matching_needs_a_label_boundary(rig: Rig) -> Result[Unit, Error] {
  let _ = safari_file(rig, FULL)?
  let result = run_tool(rig, ["safari", "xample.com"])?
  xsh_test.same_int("suffix without a boundary exit", result.code, 1)?
  xsh_test.same("suffix message", result.err, "No cookies found\n")?
  let accounts = run_tool(rig, ["safari", "accounts.example.com"])?
  xsh_test.same_int(f"exit ({accounts.err})", accounts.code, 0)?
  xsh_test.same("leading dot matches", exported(rig, "cookies-accounts.example.com.txt")?, HEADER + ".accounts.example.com\tTRUE\t/\tTRUE\t1678307200\tsess\tabc\n")
}

proc the_safari_parser_reads_every_page_and_decodes_lossily(rig: Rig) -> Result[Unit, Error] {
  let _ = safari_file(rig, FULL)?
  let result = run_tool(rig, ["safari", "example.com"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("output", exported(rig, "cookies-example.com.txt")?, HEADER + ".accounts.example.com\tTRUE\t/\tTRUE\t1678307200\tsess\tabc\nExample.COM\tFALSE\t/p\tTRUE\t978307100\tb\tcafé bad\u{FFFD}\u{FFFD} end \u{FFFD}\nexample.com\tFALSE\t/\tFALSE\t1978307200\ta\ttail\u{FFFD}\nwww.example.com\tFALSE\t/\tFALSE\t978307205\tz\t\n")
}

proc malformed_safari_files_yield_no_cookies(rig: Rig) -> Result[Unit, Error] {
  let cases = ["", "636f6f6b", "62616462616462616462", "636f6f6b000000ff", SIMPLE[0..60], "636f6f6b000000010000ffff" + SIMPLE[24..]]
  for hex in cases {
    let _ = safari_file(rig, hex)?
    let result = run_tool(rig, ["safari", "example.com"])?
    xsh_test.same_int(f"exit for {hex}: {result.err}", result.code, 1)?
    xsh_test.same(f"message for {hex}", result.err, "No cookies found\n")?
  }
  Ok()
}

proc safari_prefers_the_container_file_and_reports_a_missing_one(rig: Rig) -> Result[Unit, Error] {
  let missing = run_tool(rig, ["safari", "example.com"])?
  xsh_test.same_int("missing exit", missing.code, 1)?
  xsh_test.same("missing message", missing.err, "Safari cookies file not found\nNo cookies found\n")?
  let _ = safari_file(rig, FULL)?
  let container = fp"{rig.home}/Library/Containers/com.apple.Safari/Data/Library/Cookies"
  container.mkdir(parents: true)?
  fp"{container}/Cookies.binarycookies".write(hex_bytes(SIMPLE)?)?
  let result = run_tool(rig, ["safari", "example.com"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("container file", exported(rig, "cookies-example.com.txt")?, SAFARI_SIMPLE_OUTPUT)
}

proc an_unreadable_safari_file_points_at_full_disk_access(rig: Rig) -> Result[Unit, Error] {
  let file = safari_file(rig, SIMPLE)?
  file.chmod(0)?
  let result = run_tool(rig, ["safari", "example.com"])?
  file.chmod(420)?
  xsh_test.same_int("exit", result.code, 1)?
  xsh_test.same("message", result.err, "Cannot read Safari cookies — grant Full Disk Access to Terminal in System Settings > Privacy & Security > Full Disk Access\nNo cookies found\n")
}

proc the_export_is_private_under_a_permissive_umask(rig: Rig) -> Result[Unit, Error] {
  let _ = safari_file(rig, SIMPLE)?
  let result = run_tool(rig, ["safari", "example.com"], mask: "022")?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("mode", mode_of(rig, "cookies-example.com.txt")?, "600")?
  xsh_test.same("content", exported(rig, "cookies-example.com.txt")?, SAFARI_SIMPLE_OUTPUT)
}

proc the_export_restricts_and_truncates_an_existing_file(rig: Rig) -> Result[Unit, Error] {
  let _ = safari_file(rig, SIMPLE)?
  let existing = fp"{rig.out}/cookies-example.com.txt"
  existing.write("old contents that must be removed old contents that must be removed old contents that must be removed old contents that must be removed")?
  existing.chmod(420)?
  let result = run_tool(rig, ["safari", "example.com"], mask: "022")?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("mode", mode_of(rig, "cookies-example.com.txt")?, "600")?
  xsh_test.same("content", exported(rig, "cookies-example.com.txt")?, SAFARI_SIMPLE_OUTPUT)
}

proc symlink_targets_are_refused(rig: Rig) -> Result[Unit, Error] {
  let _ = safari_file(rig, SIMPLE)?
  for existing in [true, false] {
    let target = fp"{rig.root}/target.txt"
    let link = fp"{rig.out}/cookies-example.com.txt"
    let _ = sh_in(rig.root, f"rm -f '{target}' '{link}'")?
    if existing { target.write("keep this")? }
    let _ = sh_in(rig.root, f"ln -s '{target}' '{link}'")?
    let result = run_tool(rig, ["safari", "example.com"])?
    xsh_test.same_int(f"exit with existing={existing}", result.code, 1)?
    xsh_test.has("message", result.err, "refusing to write through a symbolic link: cookies-example.com.txt")?
    xsh_test.expect(link.is_symlink()?, "the link was replaced")?
    if existing {
      xsh_test.same("target kept", target.read_text()?, "keep this")?
    } else {
      xsh_test.expect(!target.exists()?, "the target was created")?
    }
  }
  Ok()
}

proc bad_arguments_are_rejected(rig: Rig) -> Result[Unit, Error] {
  let _ = safari_file(rig, SIMPLE)?
  let usage = "Usage: export-cookies [safari|helium] hostname [hostname ...]\n"
  for argv in [["safari"], ["firefox", "example.com"], ["example.com", "safari"]] {
    let result = run_tool(rig, argv)?
    xsh_test.same_int(f"exit for {json.encode(argv)?}", result.code, 1)?
    xsh_test.same("usage", result.err, usage)?
  }
  for hostname in ["bad_host", "-bad.com", "bad-.com", "a..b", "exa mple.com", "bad.com/path", ".bad.com", "bad.com."] {
    let result = run_tool(rig, ["safari", "example.com", hostname])?
    xsh_test.same_int(f"exit for {hostname}", result.code, 1)?
    xsh_test.same(f"message for {hostname}", result.err, f"Invalid hostname: {hostname}\n")?
  }
  xsh_test.same("nothing written", sh_in(rig.out, "ls | wc -l")?.out.trim(), "0")
}

proc duplicate_hostnames_collapse_into_one_file(rig: Rig) -> Result[Unit, Error] {
  let _ = safari_file(rig, SIMPLE)?
  let result = run_tool(rig, ["SAFARI", "Example.com", "example.COM"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("single host file", exported(rig, "cookies-example.com.txt")?, SAFARI_SIMPLE_OUTPUT)?
  let many = run_tool(rig, ["safari", "example.com", "other.test"])?
  xsh_test.same_int("many exit", many.code, 0)?
  xsh_test.same("many hosts file", exported(rig, "cookies.txt")?, SAFARI_SIMPLE_OUTPUT)
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = make_rig(scratch.host_path()?)?
  match name {
    "help-and-bare-invocation-agree" => help_and_bare_invocation_agree(rig)
    "helium-includes-each-requested-hostname-and-subdomains" => helium_includes_each_requested_hostname_and_subdomains(rig)
    "helium-converts-the-expiry-to-unix-time" => helium_converts_the_expiry_to_unix_time(rig)
    "a-v10-value-is-decrypted" => a_v10_value_is_decrypted(rig)
    "the-current-host-hash-is-stripped" => the_current_host_hash_is_stripped(rig)
    "undecryptable-values-are-skipped-with-a-warning" => undecryptable_values_are_skipped_with_a_warning(rig)
    "keychain-failures-stop-the-export" => keychain_failures_stop_the_export(rig)
    "local-state-selects-the-profile" => local_state_selects_the_profile(rig)
    "host-matching-needs-a-label-boundary" => host_matching_needs_a_label_boundary(rig)
    "the-safari-parser-reads-every-page-and-decodes-lossily" => the_safari_parser_reads_every_page_and_decodes_lossily(rig)
    "malformed-safari-files-yield-no-cookies" => malformed_safari_files_yield_no_cookies(rig)
    "safari-prefers-the-container-file-and-reports-a-missing-one" => safari_prefers_the_container_file_and_reports_a_missing_one(rig)
    "an-unreadable-safari-file-points-at-full-disk-access" => an_unreadable_safari_file_points_at_full_disk_access(rig)
    "the-export-is-private-under-a-permissive-umask" => the_export_is_private_under_a_permissive_umask(rig)
    "the-export-restricts-and-truncates-an-existing-file" => the_export_restricts_and_truncates_an_existing_file(rig)
    "symlink-targets-are-refused" => symlink_targets_are_refused(rig)
    "bad-arguments-are-rejected" => bad_arguments_are_rejected(rig)
    "duplicate-hostnames-collapse-into-one-file" => duplicate_hostnames_collapse_into_one_file(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let platform = run.text uname -s
if platform.trim() != "Darwin" {
  print "SKIP export-cookies reads macOS browser stores"
  exit 0
}
let cases = if args.len() > 0 { args } else {[
  "help-and-bare-invocation-agree",
  "helium-includes-each-requested-hostname-and-subdomains",
  "helium-converts-the-expiry-to-unix-time",
  "a-v10-value-is-decrypted",
  "the-current-host-hash-is-stripped",
  "undecryptable-values-are-skipped-with-a-warning",
  "keychain-failures-stop-the-export",
  "local-state-selects-the-profile",
  "host-matching-needs-a-label-boundary",
  "the-safari-parser-reads-every-page-and-decodes-lossily",
  "malformed-safari-files-yield-no-cookies",
  "safari-prefers-the-container-file-and-reports-a-missing-one",
  "an-unreadable-safari-file-points-at-full-disk-access",
  "the-export-is-private-under-a-permissive-umask",
  "the-export-restricts-and-truncates-an-existing-file",
  "symlink-targets-are-refused",
  "bad-arguments-are-rejected",
  "duplicate-hostnames-collapse-into-one-file",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
