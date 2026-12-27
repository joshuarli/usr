##! Wake-on-LAN CLI: parse MAC lists, build magic packets, and send them over UDP.

const IPV4_ADDR_LEN = 15
const DEFAULT_BROADCAST = "255.255.255.255"
const WOL_PORT = 9
const MAGIC_HEADER = b"\xff\xff\xff\xff\xff\xff"

error WolError = InvalidMac(message: Str) | UnreadableFile(filename: Str) | NoValidMacs | InvalidPacket(message: Str) | InvalidBroadcast(message: Str) | BindInterface(message: Str) | SendFailed(message: Str)

## Broadcast address and interface chosen from positional CLI arguments.
export type Target = {broadcast_address: Str?, interface: Str?}

type Options = {file_name: Str?, positionals: List[Str], help: Bool = false}

pure hex_digit(code: Int) -> Int? {
  if code >= 48 and code <= 57 { return code - 48 }
  if code >= 65 and code <= 70 { return code - 55 }
  if code >= 97 and code <= 102 { return code - 87 }
  null
}

pure parse_hex_byte(part: Str) -> Result[Int, Error] {
  let text = part.trim()
  if text.is_empty() { return Err(WolError.InvalidMac(f"Invalid MAC address part: {part}")) }
  var value = 0
  for index in range(text.byte_len()) {
    let code = text.byte_at(index) ?? -1
    guard let digit = hex_digit(code) else {
      return Err(WolError.InvalidMac(f"Invalid MAC address part: {part}"))
    }
    value = value * 16 + digit
  }
  if value > 255 { return Err(WolError.InvalidMac(f"Invalid MAC address part: {part}")) }
  Ok(value)
}

## Parses a MAC address in colon, dash, dotted, or compact hexadecimal form into six bytes.
export pure parse_mac(mac: Str) -> Result[Bytes, Error] {
  let text = mac.trim()
  var parts: List[Str] = []
  if ":" in text {
    parts = text.split(":")
  } else if "-" in text {
    parts = text.split("-")
  } else {
    let compact = text.replace(".", with: "")
    if compact.byte_len() != 12 { return Err(WolError.InvalidMac(f"Invalid MAC address: {mac}")) }
    parts = [compact.byte_slice(pair * 2, length: 2) for pair in range(6)]
  }
  if parts.len() != 6 { return Err(WolError.InvalidMac(f"Invalid MAC address: {mac}")) }
  var values: List[Int] = []
  for part in parts {
    match parse_hex_byte(part) {
      Ok(value) => values += [value]
      Err(_) => { return Err(WolError.InvalidMac(f"Invalid MAC address: {mac}")) }
    }
  }
  match bytes.from_ints(values) {
    Ok(mac_bytes) => Ok(mac_bytes)
    Err(_) => Err(WolError.InvalidMac(f"Invalid MAC address: {mac}"))
  }
}

## Formats six MAC bytes as lowercase two-digit hexadecimal pairs separated by colons.
export pure format_mac(mac: Bytes) -> Str {
  let hex = mac.hex()
  [hex.byte_slice(pair * 2, length: 2) for pair in range(mac.len())].join(":")
}

## Builds a Wake-on-LAN magic packet: six 0xff bytes followed by sixteen copies of the MAC.
export pure create_magic_packet(mac: Bytes) -> Bytes {
  let repeated = mac.repeat(16)?
  bytes.concat([MAGIC_HEADER, repeated])
}

pure is_ipv4(address: Str) -> Bool {
  let parts = address.split(".")
  if parts.len() != 4 { return false }
  for part in parts {
    if part.is_empty() { return false }
    for index in range(part.byte_len()) {
      let code = part.byte_at(index) ?? -1
      if code < 48 or code > 57 { return false }
    }
    let value = part.parse_int() ?? -1
    if value < 0 or value > 255 { return false }
  }
  true
}

## Chooses broadcast address and interface from positional arguments for file or MAC mode.
export pure target_from_positionals(from_file: Bool, positionals: List[Str]) -> Target {
  var broadcast_address: Str? = null
  var interface: Str? = null
  if from_file {
    var index = 0
    if index < positionals.len() {
      if is_ipv4(positionals[index]) and positionals[index].count_chars() <= IPV4_ADDR_LEN {
        broadcast_address = positionals[index]
        index += 1
      }
    }
    if index < positionals.len() {
      interface = positionals[index]
    }
  } else {
    if positionals.len() > 1 {
      if is_ipv4(positionals[1]) and positionals[1].count_chars() <= IPV4_ADDR_LEN {
        broadcast_address = positionals[1]
      }
    }
    if positionals.len() > 2 {
      interface = positionals[2]
    }
  }
  Target(broadcast_address: broadcast_address, interface: interface)
}

# Names a word that target_from_positionals would ignore, so a packet never goes somewhere else unnoticed.
pure unused_word(from_file: Bool, positionals: List[Str]) -> Str? {
  let rest = if from_file { positionals } else { positionals[1..] }
  if rest.is_empty() { return null }
  let address_first = is_ipv4(rest[0])
  if !address_first and !from_file { return f"Not a broadcast address: {rest[0]}" }
  let used = if address_first { 2 } else { 1 }
  if rest.len() > used { f"Unexpected argument: {rest[used]}" } else { null }
}

## Sends one magic packet to UDP port 9 through a broadcast-enabled socket.
export proc send_magic_packet(packet: Bytes, broadcast_address: Str? = null, interface: Str? = null) -> Result[Unit, Error] {
  if packet.len() == 0 { return Err(WolError.InvalidPacket("Invalid packet.")) }
  if broadcast_address != null {
    let explicit = broadcast_address ?? ""
    if !explicit.is_empty() and explicit.count_chars() > IPV4_ADDR_LEN {
      return Err(WolError.InvalidBroadcast("Invalid broadcast address."))
    }
  }
  let given = broadcast_address ?? ""
  let target = if given.is_empty() { DEFAULT_BROADCAST } else { given }
  let iface = interface ?? ""
  let bound = if iface.is_empty() {
    net.udp_bind("0.0.0.0", 0, broadcast: true)
  } else {
    net.udp_bind("0.0.0.0", 0, interface: iface, broadcast: true)
  }
  let socket = match bound {
    Ok(socket) => socket
    Err(failure) => {
      return Err(WolError.BindInterface(failure.message), cause: failure) when !iface.is_empty()
      return Err(WolError.SendFailed(failure.message), cause: failure)
    }
  }
  let sent = socket.send_to(packet, target, WOL_PORT)
  let _ = socket.close()
  match sent {
    Ok(_) => Ok(())
    Err(failure) => Err(WolError.SendFailed(failure.message), cause: failure)
  }
}

proc get_mac_addresses_from_file(filename: Str) -> Result[List[Bytes], Error] {
  let content = match Path(filename).read_text() {
    Ok(text) => text
    Err(_) => {
      eprint f"Could not open file {filename}"
      return Err(WolError.UnreadableFile(filename))
    }
  }
  var macs: List[Bytes] = []
  for line in content.lines() {
    let trimmed = line.trim()
    if trimmed.is_empty() { continue }
    match parse_mac(trimmed) {
      Ok(mac) => macs += [mac]
      Err(_) => eprint f"Invalid MAC address format in file: {filename}"
    }
  }
  if macs.len() == 0 {
    eprint "No valid MAC addresses found in file"
    return Err(WolError.NoValidMacs())
  }
  Ok(macs)
}

proc parse_cli_args(argv: List[Str]) -> Result[Options, Str] {
  var file_name: Str? = null
  var positionals: List[Str] = []
  var index = 0
  var options = true
  while index < argv.len() {
    let word = argv[index]
    if options and word == "--" {
      options = false
      index += 1
      continue
    }
    if options and word in ["-h", "--help"] { return Ok(Options(file_name: null, positionals: [], help: true)) }
    if options and word == "-f" {
      if index + 1 >= argv.len() { return Err("error: argument -f: expected one argument") }
      file_name = argv[index + 1]
      index += 2
      continue
    }
    if options and word.starts_with("-f") and word.byte_len() > 2 {
      file_name = word.byte_slice(2)
      index += 1
      continue
    }
    if options and word.starts_with("-") and word != "-" {
      return Err(f"error: unrecognized arguments: {word}")
    }
    positionals += [word]
    index += 1
  }
  Ok(Options(file_name: file_name, positionals: positionals))
}

proc usage(program: Str) -> Str {
  f"Usage:\n{program} [<mac address> | -f macs-list.txt] [<broadcast address>] [<interface>]"
}

proc report_send_failure(failure: Error) -> Int {
  match failure {
    WolError.InvalidPacket {message} => { eprint $message }
    WolError.InvalidBroadcast {message} => { eprint $message }
    WolError.BindInterface {message} => { eprint f"Failed to bind interface: '{message}'." }
    WolError.SendFailed {message} => { eprint f"Failed to send magic packet: '{message}'." }
    else => { eprint f"Failed to send magic packet: '{failure.message}'." }
  }
  eprint "Failed to send magic packet."
  1
}

proc run_cli(program: Str, argv: List[Str]) -> Int {
  let parsed = match parse_cli_args(argv) {
    Ok(options) => options
    Err(message) => {
      let name = Path(program).name()
      eprint f"usage: {name} [-f FILE_NAME] [args ...]"
      eprint f"{name}: {message}"
      return 2
    }
  }
  if parsed.help {
    print usage(program)
    return 0
  }
  if parsed.file_name == null and parsed.positionals.len() == 0 {
    eprint usage(program)
    return 1
  }
  if let problem = unused_word(parsed.file_name != null, parsed.positionals) {
    eprint $problem
    eprint usage(program)
    return 2
  }
  var mac_addresses: List[Bytes] = []
  var target = Target(broadcast_address: null, interface: null)
  if let filename = parsed.file_name {
    print f"Parsing file name: {filename} . Invalid MAC addresses will be discarded."
    let macs = match get_mac_addresses_from_file(filename) {
      Ok(macs) => macs
      Err(_) => { return 1 }
    }
    mac_addresses = macs
    target = target_from_positionals(true, parsed.positionals)
  } else {
    let positionals = parsed.positionals
    match parse_mac(positionals[0]) {
      Ok(mac) => mac_addresses = [mac]
      Err(_) => {
        eprint "Invalid mac address. Please specify a valid mac address in the format xx:xx:xx:xx:xx:xx"
        return 1
      }
    }
    target = target_from_positionals(false, positionals)
  }
  for mac in mac_addresses {
    let packet = create_magic_packet(mac)
    match send_magic_packet(packet, target.broadcast_address, target.interface) {
      Ok(_) => print f"Magic packet sent to {format_mac(mac)}..."
      Err(failure) => { return report_send_failure(failure) }
    }
  }
  0
}

proc main(...argv: List[Str]) {
  let program = match process.script_path() {
    Ok(path) => path.display()
    Err(_) => "wol"
  }
  exit run_cli(program, argv)
}
