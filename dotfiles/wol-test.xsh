use xsh_test

type Target = {broadcast_address: Str?, interface: Str?}

type WolModule = module {
  export pure parse_mac(mac: Str) -> Result[Bytes, Error]
  export pure format_mac(mac: Bytes) -> Str
  export pure create_magic_packet(mac: Bytes) -> Bytes
  export pure target_from_positionals(from_file: Bool, positionals: List[Str]) -> Target
  export proc send_magic_packet(packet: Bytes, broadcast_address: Str? = null, interface: Str? = null) -> Result[Unit, Error]
}

let source = p".".resolve()?
let tool = fp"{source}/src/wol.xsh"
let xsh = applet.current_exe()?
let wol = module.load(tool)?.require(WolModule)?
const MAC = "00:11:22:33:44:55"
const WANT_HEX = "001122334455"

proc run_wol(argv: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([xsh.display(), tool.display(), "--"] + argv, source, limit: 30s)
}

proc loopback_interface() -> Result[Str, Error] {
  let uname = system.uname()?
  Ok(if uname.sysname == "Linux" { "lo" } else { "lo0" })
}

proc check_target(label: Str, target: Target, broadcast: Str?, interface: Str?) -> Result[Unit, Error] {
  xsh_test.same(f"{label} broadcast", target.broadcast_address ?? "<none>", broadcast ?? "<none>")?
  xsh_test.same(f"{label} interface", target.interface ?? "<none>", interface ?? "<none>")
}

proc parse_mac_formats_and_invalid() -> Result[Unit, Error] {
  for text in ["00:11:22:33:44:55", "00-11-22-33-44-55", "001122334455", "0011.2233.4455", " 00:11:22:33:44:55\n"] {
    match wol.parse_mac(text) {
      Ok(mac) => {
        xsh_test.same(f"parse_mac {json.encode(text)?}", mac.hex(), WANT_HEX)?
        xsh_test.same(f"format_mac {text}", wol.format_mac(mac), MAC)?
      }
      Err(failure) => return Err(xsh_test.TestError.Failed(f"parse_mac rejected {json.encode(text)?}: {failure.message}"))
    }
  }
  match wol.parse_mac("AA:BB:CC:DD:EE:FF") {
    Ok(mac) => {
      xsh_test.same("uppercase mac bytes", mac.hex(), "aabbccddeeff")?
      xsh_test.same("uppercase mac format", wol.format_mac(mac), "aa:bb:cc:dd:ee:ff")?
    }
    Err(failure) => return Err(xsh_test.TestError.Failed(f"parse_mac rejected uppercase: {failure.message}"))
  }
  for text in ["00:11:22:33:44", "00:11:22:33:44:55:66", "zz:11:22:33:44:55", "00112233445", "", "00-11-22-33-44", "0011.2233.445", "00:11:22:33:44:100"] {
    xsh_test.expect(wol.parse_mac(text) is Err(_), f"parse_mac accepted invalid {json.encode(text)?}")?
  }
  Ok()
}

proc magic_packet_shape() -> Result[Unit, Error] {
  let packet = wol.create_magic_packet(b"\x00\x11\x22\x33\x44\x55")
  let hex = packet.hex()
  xsh_test.same_int("packet length", packet.len(), 102)?
  xsh_test.same("packet header", hex.byte_slice(0, length: 12), "ffffffffffff")?
  xsh_test.same("packet body", hex.byte_slice(12, length: 192), WANT_HEX.repeat(16)?)
}

proc file_formats_send_all_macs() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let root = scratch.host_path()?
  let macs = fp"{root}/macs.txt"
  macs.write("001122334455\n0011.2233.4466\n\n00:11:22:33:44:77\n00-11-22-33-44-88\nAA-BB-CC-DD-EE-FF\n")?
  let result = run_wol(["-f", macs.display(), "127.0.0.1"])?
  xsh_test.same_int(f"file exit ({result.err})", result.code, 0)?
  xsh_test.same("file stderr", result.err, "")?
  xsh_test.same("file stdout", result.out, f"""Parsing file name: {macs.display()} . Invalid MAC addresses will be discarded.
Magic packet sent to 00:11:22:33:44:55...
Magic packet sent to 00:11:22:33:44:66...
Magic packet sent to 00:11:22:33:44:77...
Magic packet sent to 00:11:22:33:44:88...
Magic packet sent to aa:bb:cc:dd:ee:ff...
""")
}

proc file_missing_and_invalid_diagnostics() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let root = scratch.host_path()?
  let missing = fp"{root}/missing.txt"
  let absent = run_wol(["-f", missing.display(), "127.0.0.1"])?
  xsh_test.same_int("missing file exit", absent.code, 1)?
  xsh_test.same("missing file stdout", absent.out, f"Parsing file name: {missing.display()} . Invalid MAC addresses will be discarded.\n")?
  xsh_test.same("missing file stderr", absent.err, f"Could not open file {missing.display()}\n")?

  let invalid = fp"{root}/invalid.txt"
  invalid.write("\nnot-a-mac\n")?
  let none = run_wol(["-f", invalid.display(), "127.0.0.1"])?
  xsh_test.same_int("no valid exit", none.code, 1)?
  xsh_test.same("no valid stdout", none.out, f"Parsing file name: {invalid.display()} . Invalid MAC addresses will be discarded.\n")?
  xsh_test.same("no valid stderr", none.err, f"Invalid MAC address format in file: {invalid.display()}\nNo valid MAC addresses found in file\n")?

  let mixed = fp"{root}/mixed.txt"
  mixed.write("bogus\n001122334455\nnot-a-mac\n")?
  let partial = run_wol(["-f", mixed.display(), "127.0.0.1"])?
  xsh_test.same_int(f"mixed exit ({partial.err})", partial.code, 0)?
  xsh_test.same("mixed stdout", partial.out, f"""Parsing file name: {mixed.display()} . Invalid MAC addresses will be discarded.
Magic packet sent to 00:11:22:33:44:55...
""")?
  xsh_test.same("mixed stderr", partial.err, f"Invalid MAC address format in file: {mixed.display()}\nInvalid MAC address format in file: {mixed.display()}\n")
}

proc cli_no_arguments_and_invalid_mac() -> Result[Unit, Error] {
  let none = run_wol([])?
  xsh_test.same_int("no arguments exit", none.code, 1)?
  xsh_test.same("no arguments stdout", none.out, "")?
  xsh_test.same("no arguments usage", none.err, f"Usage:\n{tool.display()} [<mac address> | -f macs-list.txt] [<broadcast address>] [<interface>]\n")?
  for mac in ["bogus", "00:11:22:33:44", "zz:11:22:33:44:55", ""] {
    let result = run_wol([mac])?
    xsh_test.same_int(f"invalid mac {json.encode(mac)?} exit", result.code, 1)?
    xsh_test.same(f"invalid mac {json.encode(mac)?} stdout", result.out, "")?
    xsh_test.same(f"invalid mac {json.encode(mac)?} stderr", result.err, "Invalid mac address. Please specify a valid mac address in the format xx:xx:xx:xx:xx:xx\n")?
  }
  Ok()
}

proc cli_help_and_words_it_cannot_use() -> Result[Unit, Error] {
  let help = run_wol(["--help"])?
  xsh_test.same_int("help exit", help.code, 0)?
  xsh_test.has("help stdout", help.out, "[<broadcast address>] [<interface>]")?
  for {argv, message} in [
    {argv: [MAC, "en0"], message: "Not a broadcast address: en0"},
    {argv: [MAC, "192.168.1.300"], message: "Not a broadcast address: 192.168.1.300"},
    {argv: [MAC, "127.0.0.1", "lo", "more"], message: "Unexpected argument: more"},
  ] {
    let refused = run_wol(argv)?
    xsh_test.same_int(f"{message} exit", refused.code, 2)?
    xsh_test.same(f"{message} stdout", refused.out, "")?
    xsh_test.has(f"{message} stderr", refused.err, message)?
  }
  Ok()
}

proc send_success_and_interface_binding() -> Result[Unit, Error] {
  let direct = run_wol([MAC, "127.0.0.1"])?
  xsh_test.same_int(f"loopback exit ({direct.err})", direct.code, 0)?
  xsh_test.same("loopback stdout", direct.out, f"Magic packet sent to {MAC}...\n")?
  xsh_test.same("loopback stderr", direct.err, "")?

  let packet = wol.create_magic_packet(b"\x00\x11\x22\x33\x44\x55")
  xsh_test.expect(wol.send_magic_packet(packet, "127.0.0.1", null) is Ok(_), "direct loopback send failed")?

  let iface = loopback_interface()?
  let bound = run_wol([MAC, "127.0.0.1", iface])?
  xsh_test.same_int(f"interface exit ({bound.err})", bound.code, 0)?
  xsh_test.same("interface stdout", bound.out, f"Magic packet sent to {MAC}...\n")?
  xsh_test.same("interface stderr", bound.err, "")?
  xsh_test.expect(wol.send_magic_packet(packet, "127.0.0.1", iface) is Ok(_), f"direct send through {iface} failed")?

  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let macs = fp"{scratch.host_path()?}/macs.txt"
  macs.write("001122334455\n")?
  let file_bound = run_wol(["-f", macs.display(), "127.0.0.1", iface])?
  xsh_test.same_int(f"file interface exit ({file_bound.err})", file_bound.code, 0)?
  xsh_test.has("file interface stdout", file_bound.out, f"Magic packet sent to {MAC}...")?
  xsh_test.same("file interface stderr", file_bound.err, "")
}

proc send_failures_and_unknown_interface() -> Result[Unit, Error] {
  match wol.send_magic_packet(b"", null, null) {
    Ok(_) => return Err(xsh_test.TestError.Failed("empty packet accepted"))
    Err(failure) => xsh_test.same("empty packet message", failure.message, "Invalid packet.")?
  }
  match wol.send_magic_packet(b"pkt", "255.255.255.2555", null) {
    Ok(_) => return Err(xsh_test.TestError.Failed("overlong broadcast accepted"))
    Err(failure) => xsh_test.same("overlong broadcast message", failure.message, "Invalid broadcast address.")?
  }
  xsh_test.expect(wol.send_magic_packet(b"pkt", "999.999.999.999", null) is Err(_), "unresolvable broadcast accepted")?

  let unknown = run_wol([MAC, "127.0.0.1", "wol-absent0"])?
  xsh_test.same_int("unknown interface exit", unknown.code, 1)?
  xsh_test.same("unknown interface stdout", unknown.out, "")?
  xsh_test.has("unknown interface message", unknown.err, "Failed to bind interface:")?
  xsh_test.has("unknown interface main message", unknown.err, "Failed to send magic packet.")?

  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let macs = fp"{scratch.host_path()?}/macs.txt"
  macs.write("001122334455\n")?
  let file_unknown = run_wol(["-f", macs.display(), "wol-absent0"])?
  xsh_test.same_int("file unknown interface exit", file_unknown.code, 1)?
  xsh_test.has("file unknown interface stdout", file_unknown.out, "Parsing file name:")?
  xsh_test.lacks("file unknown interface no send", file_unknown.out, "Magic packet sent")?
  xsh_test.has("file unknown interface message", file_unknown.err, "Failed to bind interface:")?
  xsh_test.has("file unknown interface main message", file_unknown.err, "Failed to send magic packet.")
}

proc positional_target_selection() -> Result[Unit, Error] {
  check_target("mac only", wol.target_from_positionals(false, [MAC]), null, null)?
  check_target("mac broadcast interface", wol.target_from_positionals(false, [MAC, "127.0.0.1", "en0"]), "127.0.0.1", "en0")?
  check_target("mac non-ip second", wol.target_from_positionals(false, [MAC, "en0"]), null, null)?
  check_target("mac overlong second", wol.target_from_positionals(false, [MAC, "255.255.255.2555"]), null, null)?
  check_target("mac interface only position", wol.target_from_positionals(false, [MAC, "en0", "lo0"]), null, "lo0")?
  check_target("file non-ip interface", wol.target_from_positionals(true, ["en0"]), null, "en0")?
  check_target("file broadcast", wol.target_from_positionals(true, ["127.0.0.1"]), "127.0.0.1", null)?
  check_target("file broadcast interface", wol.target_from_positionals(true, ["127.0.0.1", "en0"]), "127.0.0.1", "en0")?
  check_target("file non-ip first ignores second", wol.target_from_positionals(true, ["en0", "127.0.0.1"]), null, "en0")?
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "parse-mac-formats-and-invalid" => parse_mac_formats_and_invalid()
    "magic-packet-shape" => magic_packet_shape()
    "file-formats-send-all-macs" => file_formats_send_all_macs()
    "file-missing-and-invalid-diagnostics" => file_missing_and_invalid_diagnostics()
    "cli-no-arguments-and-invalid-mac" => cli_no_arguments_and_invalid_mac()
    "cli-help-and-words-it-cannot-use" => cli_help_and_words_it_cannot_use()
    "send-success-and-interface-binding" => send_success_and_interface_binding()
    "send-failures-and-unknown-interface" => send_failures_and_unknown_interface()
    "positional-target-selection" => positional_target_selection()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "parse-mac-formats-and-invalid", "magic-packet-shape", "file-formats-send-all-macs",
  "file-missing-and-invalid-diagnostics", "cli-no-arguments-and-invalid-mac", "cli-help-and-words-it-cannot-use",
  "send-success-and-interface-binding", "send-failures-and-unknown-interface",
  "positional-target-selection",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
