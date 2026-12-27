##! Export cookies from Helium or Safari in Netscape format.

const HELP = """Usage: export-cookies BROWSER HOSTNAME [HOSTNAME ...]
Export matching browser cookies to a Netscape cookie file.
  BROWSER   Required: safari or helium.
  HOSTNAME  One or more hostnames, including subdomains in matches.
  -h, --help  Show this help.
Examples:
  export-cookies safari example.com
  export-cookies helium example.com accounts.example.com
"""
const USAGE = "Usage: export-cookies [safari|helium] hostname [hostname ...]"
const HOSTNAME = rx"^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)*$"
const MAC_EPOCH_DELTA = 978307200
const HELIUM_STORAGE_SERVICE = "Helium Storage Key"
const HELIUM_STORAGE_ACCOUNT = "Helium"
const KEYCHAIN_TIMEOUT = 30s
const DIGITS = "0123456789abcdef"
const REPLACEMENT = "\u{FFFD}"

error Failure = Failed

type Row = {domain: Str, path: Str, secure: Str, expires: Int, name: Str, value: Str}
type Crypto = {tables: Tables, keys: List[Int]}
const POW2 = [1, 2, 4, 8, 16, 32, 64, 128, 256]

pure xor(a: Int, b: Int) -> Int { a.bit_or(b) - a.bit_and(b) }

pure rotl8(value: Int, shift: Int) -> Int {
  let left = value * POW2[shift] % 256
  let right = value / POW2[8 - shift]
  left + right
}

pure gmul(left: Int, right: Int) -> Int {
  var a = left
  var b = right
  var product = 0
  var count = 0
  while count < 8 {
    if b % 2 == 1 { product = xor(product, a) }
    let high = a >= 128
    a = a * 2 % 256
    if high { a = xor(a, 27) }
    b = b / 2
    count += 1
  }
  product
}

pure make_sbox() -> List[Int] {
  var table: List[Int] = [0 for _ in range(256)]
  var p = 1
  var q = 1
  var first = true
  while first or p != 1 {
    first = false
    p = xor(xor(p, p * 2 % 256), if p >= 128 { 27 } else { 0 })
    q = xor(q, q * 2 % 256)
    q = xor(q, q * 4 % 256)
    q = xor(q, q * 16 % 256)
    if q >= 128 { q = xor(q, 9) }
    let mixed = xor(xor(xor(xor(q, rotl8(q, 1)), rotl8(q, 2)), rotl8(q, 3)), rotl8(q, 4))
    table[p] = xor(mixed, 99)
  }
  table[0] = 99
  table
}

type Tables = {sbox: List[Int], inverse: List[Int], m9: List[Int], m11: List[Int], m13: List[Int], m14: List[Int]}

pure make_tables() -> Tables {
  let sbox = make_sbox()
  var inverse = [0 for _ in range(256)]
  for value in range(256) { inverse[sbox[value]] = value }
  Tables(
    sbox: sbox,
    inverse: inverse,
    m9: [gmul(value, 9) for value in range(256)],
    m11: [gmul(value, 11) for value in range(256)],
    m13: [gmul(value, 13) for value in range(256)],
    m14: [gmul(value, 14) for value in range(256)],
  )
}

pure expand_key(key: List[Int], sbox: List[Int]) -> List[Int] {
  let rcon = [1, 2, 4, 8, 16, 32, 64, 128, 27, 54]
  var words = key
  var word = 4
  while word < 44 {
    let base = 4 * (word - 1)
    var temp = [words[base], words[base + 1], words[base + 2], words[base + 3]]
    if word % 4 == 0 {
      temp = [xor(sbox[temp[1]], rcon[word / 4 - 1]), sbox[temp[2]], sbox[temp[3]], sbox[temp[0]]]
    }
    let back = 4 * (word - 4)
    words = words.push(xor(words[back], temp[0]))
    words = words.push(xor(words[back + 1], temp[1]))
    words = words.push(xor(words[back + 2], temp[2]))
    words = words.push(xor(words[back + 3], temp[3]))
    word += 1
  }
  words
}

pure add_round_key(state: List[Int], keys: List[Int], round: Int) -> List[Int] {
  [xor(state[index], keys[16 * round + index]) for index in range(16)]
}

pure inverse_mix_columns(state: List[Int], tables: Tables) -> List[Int] {
  var mixed: List[Int] = []
  for column in range(4) {
    let a0 = state[4 * column]
    let a1 = state[4 * column + 1]
    let a2 = state[4 * column + 2]
    let a3 = state[4 * column + 3]
    mixed = mixed.push(xor(xor(tables.m14[a0], tables.m11[a1]), xor(tables.m13[a2], tables.m9[a3])))
    mixed = mixed.push(xor(xor(tables.m9[a0], tables.m14[a1]), xor(tables.m11[a2], tables.m13[a3])))
    mixed = mixed.push(xor(xor(tables.m13[a0], tables.m9[a1]), xor(tables.m14[a2], tables.m11[a3])))
    mixed = mixed.push(xor(xor(tables.m11[a0], tables.m13[a1]), xor(tables.m9[a2], tables.m14[a3])))
  }
  mixed
}

pure decrypt_block(block: List[Int], keys: List[Int], tables: Tables) -> List[Int] {
  var state = add_round_key(block, keys, 10)
  var round = 9
  while round >= 0 {
    let shifted = [state[index % 4 + 4 * ((index / 4 + 4 - index % 4) % 4)] for index in range(16)]
    let substituted = [tables.inverse[value] for value in shifted]
    state = add_round_key(substituted, keys, round)
    if round > 0 { state = inverse_mix_columns(state, tables) }
    round -= 1
  }
  state
}

pure aes_128_cbc_decrypt(cipher: Crypto, iv: List[Int], data: List[Int]) -> List[Int]? {
  if iv.len() != 16 or data.len() == 0 or data.len() % 16 != 0 { return null }
  var plain: List[Int] = []
  var previous = iv
  var offset = 0
  while offset < data.len() {
    let block = data[offset..offset + 16]
    let opened = decrypt_block(block, cipher.keys, cipher.tables)
    plain = plain + [xor(opened[index], previous[index]) for index in range(16)]
    previous = block
    offset += 16
  }
  let pad = plain[plain.len() - 1]
  if pad < 1 or pad > 16 or pad > plain.len() { return null }
  for index in range(plain.len() - pad, plain.len()) {
    if plain[index] != pad { return null }
  }
  plain[0..plain.len() - pad]
}

pure hex_value(code: Int) -> Int { if code >= 97 { code - 87 } else if code >= 65 { code - 55 } else { code - 48 } }

pure hex_ints(text: Str) -> List[Int] {
  [hex_value(text.byte_at(index * 2) ?? 48) * 16 + hex_value(text.byte_at(index * 2 + 1) ?? 48) for index in range(text.byte_len() / 2)]
}

pure ints_of(data: Bytes) -> List[Int] {
  [data.byte_at(index) ?? 0 for index in range(data.len())]
}

pure sha1_ints(data: Bytes) -> List[Int] { hex_ints(data.sha1().hex()) }

pure pbkdf2_sha1(secret: Bytes, salt: Bytes, iterations: Int, length: Int) -> Result[List[Int], Error] {
  let key = if secret.len() > 64 { bytes.from_ints(sha1_ints(secret))? } else { secret }
  let padded = ints_of(key) + [0 for _ in range(64 - key.len())]
  let inner = bytes.from_ints([xor(value, 54) for value in padded])?
  let outer = bytes.from_ints([xor(value, 92) for value in padded])?
  var current = sha1_ints(bytes.concat([outer, bytes.from_ints(sha1_ints(bytes.concat([inner, salt, bytes.from_ints([0, 0, 0, 1])?])))?]))
  var total = current
  var round = 1
  while round < iterations {
    let digest = sha1_ints(bytes.concat([inner, bytes.from_ints(current)?]))
    current = sha1_ints(bytes.concat([outer, bytes.from_ints(digest)?]))
    total = [xor(total[index], current[index]) for index in range(20)]
    round += 1
  }
  Ok(total[0..length])
}

pure sign32(value: Int) -> Int { if value >= 2147483648 { value - 4294967296 } else { value } }

pure continuation(data: Bytes, index: Int, low: Int, high: Int) -> Bool {
  let byte = data.byte_at(index) ?? -1
  byte >= low and byte <= high
}

pure sequence_length(data: Bytes, at: Int) -> Int {
  let lead = data.byte_at(at) ?? 0
  if lead < 128 { return 1 }
  if lead >= 194 and lead <= 223 { return if continuation(data, at + 1, 128, 191) { 2 } else { 1 } }
  if lead >= 224 and lead <= 239 {
    let low = if lead == 224 { 160 } else { 128 }
    let high = if lead == 237 { 159 } else { 191 }
    if !continuation(data, at + 1, low, high) { return 1 }
    return if continuation(data, at + 2, 128, 191) { 3 } else { 2 }
  }
  if lead >= 240 and lead <= 244 {
    let low = if lead == 240 { 144 } else { 128 }
    let high = if lead == 244 { 143 } else { 191 }
    if !continuation(data, at + 1, low, high) { return 1 }
    if !continuation(data, at + 2, 128, 191) { return 2 }
    return if continuation(data, at + 3, 128, 191) { 4 } else { 3 }
  }
  1
}

pure is_complete_sequence(data: Bytes, at: Int, length: Int) -> Bool {
  let lead = data.byte_at(at) ?? 0
  if lead < 128 { return true }
  if lead >= 194 and lead <= 223 { return length == 2 }
  if lead >= 224 and lead <= 239 { return length == 3 }
  if lead >= 240 and lead <= 244 { return length == 4 }
  false
}

proc lossy_text(data: Bytes) -> Result[Str, Error] {
  match data.utf8() {
    Ok(text) => { return Ok(text) }
    Err(_) => {}
  }
  var text = ""
  var start = 0
  var at = 0
  while at < data.len() {
    let length = sequence_length(data, at)
    if is_complete_sequence(data, at, length) {
      at += length
    } else {
      if at > start { text = text + data.slice(start, at - start).utf8()? }
      text = text + REPLACEMENT
      at += length
      start = at
    }
  }
  if at > start { text = text + data.slice(start, at - start).utf8()? }
  Ok(text)
}

proc c_string(data: Bytes, record: Int, size: Int, offset: Int) -> Result[Str, Error] {
  let at = record + offset
  if offset < 0 or at >= record + size { return Ok("") }
  var end = at
  while end < record + size and (data.byte_at(end) ?? 0) != 0 { end += 1 }
  if end >= record + size { return Ok("") }
  lossy_text(data.slice(at, end - at))
}

proc parse_binary_cookies(data: Bytes) -> Result[List[Row], Error] {
  var rows: List[Row] = []
  if data.len() < 8 or data.slice(0, 4) != b"cook" { return Ok(rows) }
  let pages = bytes.unpack_be(data, 4, 4)?
  let sizes_end = 8 + pages * 4
  if sizes_end > data.len() { return Ok(rows) }
  var pos = sizes_end
  for page in range(pages) {
    let page_size = bytes.unpack_be(data, 4, 8 + page * 4)?
    let page_start = pos
    let page_end = pos + page_size
    if page_size < 8 or page_end > data.len() { break }
    let count = bytes.unpack_le(data, 4, pos + 4)?
    var offsets: List[Int] = []
    var index = 0
    while index < count {
      let at = pos + 8 + index * 4
      if at + 4 > page_end { break }
      offsets = offsets.push(bytes.unpack_le(data, 4, at)?)
      index += 1
    }
    for offset in offsets {
      let record = page_start + offset
      if record + 48 > page_end { continue }
      let size = bytes.unpack_le(data, 4, record)?
      if size < 48 or record + size > page_end { continue }
      let flags = bytes.unpack_le(data, 4, record + 8)?
      let domain_at = sign32(bytes.unpack_le(data, 4, record + 16)?)
      let name_at = sign32(bytes.unpack_le(data, 4, record + 20)?)
      let path_at = sign32(bytes.unpack_le(data, 4, record + 24)?)
      let value_at = sign32(bytes.unpack_le(data, 4, record + 28)?)
      let expiry = bytes.unpack_float(data, record + 32, "binary64", "little")?
      var expires = 0
      if expiry != 0.0 {
        let whole = if expiry > 0.0 { expiry.floor()? } else { expiry.ceil()? }
        if whole != 0 { expires = whole + MAC_EPOCH_DELTA }
      }
      rows = rows.push(Row(
        domain: c_string(data, record, size, domain_at)?,
        path: c_string(data, record, size, path_at)?,
        secure: if flags.bit_and(1) == 1 { "TRUE" } else { "FALSE" },
        expires: expires,
        name: c_string(data, record, size, name_at)?,
        value: c_string(data, record, size, value_at)?,
      ))
    }
    pos = page_end
  }
  Ok(rows)
}

pure host_matches(cookie_host: Str, hostname: Str) -> Bool {
  var host = cookie_host.lower()
  while host.starts_with(".") { host = host[1..] }
  host == hostname or host.ends_with("." + hostname)
}

pure matches_any(cookie_host: Str, hostnames: List[Str]) -> Bool {
  for hostname in hostnames {
    if host_matches(cookie_host, hostname) { return true }
  }
  false
}

proc home_path(relative: Str) -> Path {
  fp"{env.get("HOME") ?? ""}/{relative}"
}

proc is_regular_file(candidate: Path) -> Bool {
  match candidate.exists() {
    Ok(found) => { if !found { return false } }
    Err(_) => { return false }
  }
  match candidate.is_dir() {
    Ok(directory) => !directory
    Err(_) => false
  }
}

proc find_safari_cookies() -> Path? {
  for relative in ["Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies", "Library/Cookies/Cookies.binarycookies"] {
    let candidate = home_path(relative)
    if is_regular_file(candidate) { return candidate }
  }
  eprint "Safari cookies file not found"
  null
}

proc query_safari(source: Path, hostnames: List[Str]) -> Result[List[Row], Error] {
  let data = match source.read_bytes() {
    Ok(content) => content
    Err(failure) => {
      if failure is PermissionDenied {
        eprint "Cannot read Safari cookies — grant Full Disk Access to Terminal in System Settings > Privacy & Security > Full Disk Access"
        return Ok([])
      }
      return Err(failure)
    }
  }
  let rows = parse_binary_cookies(data)?
  Ok([row for row in rows if matches_any(row.domain, hostnames)])
}

pure member(value: Any, key: Str) -> Any {
  match value.require(Map[Any]) {
    Ok(table) => table.get(key) ?? null
    Err(_) => null
  }
}

pure text_of(value: Any) -> Str? {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

pure int_of(value: Any) -> Int? {
  match value.require(Int) {
    Ok(number) => number
    Err(_) => null
  }
}

type Captured = {code: Int, out: Str}

proc capture_secret() -> Result[Captured, Error] {
  let arguments = ["find-generic-password", "-s", HELIUM_STORAGE_SERVICE, "-a", HELIUM_STORAGE_ACCOUNT, "-w"]
  let result = run.capture --text --timeout=KEYCHAIN_TIMEOUT security @arguments
  Ok(Captured(code: result.status.exit_code()?, out: result.stdout))
}

proc keychain_secret() -> Result[Str, Error] {
  let result = match capture_secret() {
    Ok(captured) => captured
    Err(failure) => {
      if "timed out" in failure.message {
        return Err(Failure.Failed("timed out reading Helium Storage Key from Keychain; allow Terminal when macOS asks"))
      }
      return Err(Failure.Failed("could not read Helium Storage Key from Keychain; allow Terminal when macOS asks"))
    }
  }
  if result.code != 0 {
    return Err(Failure.Failed("could not read Helium Storage Key from Keychain; allow Terminal when macOS asks"))
  }
  var secret = result.out
  while secret.ends_with("\n") { secret = secret[0..secret.byte_len() - 1] }
  if secret == "" { return Err(Failure.Failed("Helium Storage Key entry is empty")) }
  Ok(secret)
}

proc chrome_crypto() -> Result[Crypto, Error] {
  let secret = keychain_secret()?
  let key = pbkdf2_sha1(bytes.from_text(secret), bytes.from_text("saltysalt"), 1003, 16)?
  let tables = make_tables()
  Ok(Crypto(tables: tables, keys: expand_key(key, tables.sbox)))
}

proc ensure_crypto(current: Crypto?) -> Result[Crypto, Error] {
  guard let ready = current else { return chrome_crypto() }
  Ok(ready)
}

pure decrypt_chrome_value(cipher: Crypto, encrypted: List[Int], host_key: Str) -> Str? {
  if encrypted.len() < 3 { return null }
  let prefix = encrypted[0..3]
  if prefix != [118, 49, 48] and prefix != [118, 49, 49] { return null }
  guard let opened = aes_128_cbc_decrypt(cipher, [32 for _ in range(16)], encrypted[3..]) else { return null }
  let host_hash = hex_ints(bytes.from_text(host_key).sha256().hex())
  let plain = if opened.len() >= 32 and opened[0..32] == host_hash { opened[32..] } else { opened }
  match bytes.from_ints(plain) {
    Ok(raw) => match raw.utf8() {
      Ok(text) => text
      Err(_) => null
    }
    Err(_) => null
  }
}

proc find_chrome_cookies() -> Path? {
  let base = home_path("Library/Application Support/net.imput.helium")
  var profile = "Default"
  match fp"{base}/Local State".read_text() {
    Ok(text) => {
      match json.decode(text) {
        Ok(state) => { profile = text_of(member(member(state, "profile"), "last_used")) ?? "Default" }
        Err(_) => {}
      }
    }
    Err(_) => {}
  }
  let database = fp"{base}/{profile}/Cookies"
  if is_regular_file(database) { return database }
  eprint f"Chrome cookies DB not found: {database}"
  null
}

pure sql_conditions(hostnames: List[Str]) -> Str {
  [f"(lower(host_key) = '{hostname}' OR lower(host_key) LIKE '%.{hostname}')" for hostname in hostnames].join(" OR ")
}

proc query_chrome(database: Path, hostnames: List[Str]) -> Result[List[Row], Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let copy = fp"{scratch.host_path()?}/cookies.sqlite"
  let _ = fs.copy_file(database, copy)?
  let query = f"SELECT host_key AS host, path AS path, CASE WHEN is_secure THEN 'TRUE' ELSE 'FALSE' END AS secure, CASE WHEN expires_utc = 0 THEN 0 ELSE CAST(expires_utc / 1000000 - 11644473600 AS INTEGER) END AS expires, name AS name, value AS value, hex(encrypted_value) AS encrypted FROM cookies WHERE {sql_conditions(hostnames)} ORDER BY host_key, name"
  let arguments = ["-json", copy.display(), query]
  let result = run.capture --text sqlite3 @arguments
  let code = result.status.exit_code()?
  if code != 0 { return Err(Failure.Failed(f"sqlite3 failed: {result.stderr.trim()}")) }
  var items: List[Any] = []
  if result.stdout.trim() != "" {
    let decoded = json.decode(result.stdout)?
    items = match decoded.require(List[Any]) {
      Ok(list) => list
      Err(_) => { return Err(Failure.Failed("sqlite3 returned unexpected output")) }
    }
  }
  var rows: List[Row] = []
  var derived: Crypto? = null
  for item in items {
    let host = text_of(member(item, "host")) ?? ""
    let name = text_of(member(item, "name")) ?? ""
    var value = text_of(member(item, "value")) ?? ""
    let encrypted = text_of(member(item, "encrypted")) ?? ""
    if value == "" and encrypted != "" {
      let active = ensure_crypto(derived)?
      derived = active
      guard let text = decrypt_chrome_value(active, hex_ints(encrypted), host) else {
        eprint f"Warning: skipping undecryptable Helium cookie {name} for {host}"
        continue
      }
      value = text
    }
    rows = rows.push(Row(
      domain: host,
      path: text_of(member(item, "path")) ?? "",
      secure: text_of(member(item, "secure")) ?? "FALSE",
      expires: int_of(member(item, "expires")) ?? 0,
      name: name,
      value: value,
    ))
  }
  Ok(rows)
}

proc write_export(name: Str, rows: List[Row]) -> Result[Unit, Error] {
  let target = fp"{name}"
  match target.is_symlink() {
    Ok(true) => { return Err(Failure.Failed(f"refusing to write through a symbolic link: {name}")) }
    else => {}
  }
  var lines = ["# Netscape HTTP Cookie File"]
  for row in rows {
    # Only a domain with a leading dot covers its subdomains; yt-dlp refuses the whole file when the two disagree.
    let subdomains = if row.domain.starts_with(".") { "TRUE" } else { "FALSE" }
    lines = lines.push(f"{row.domain}\t{subdomains}\t{row.path}\t{row.secure}\t{row.expires}\t{row.name}\t{row.value}")
  }
  target.write(lines.join("\n") + "\n", 384)
}

proc helium_rows(hostnames: List[Str]) -> Result[List[Row], Error] {
  guard let database = find_chrome_cookies() else { return Ok([]) }
  query_chrome(database, hostnames)
}

proc safari_rows(hostnames: List[Str]) -> Result[List[Row], Error] {
  guard let source = find_safari_cookies() else { return Ok([]) }
  query_safari(source, hostnames)
}

proc export_cookies(target: Str, hostnames: List[Str]) -> Result[Int, Error] {
  var rows: List[Row] = []
  if target == "helium" { rows = helium_rows(hostnames)? } else { rows = safari_rows(hostnames)? }
  if rows.len() == 0 {
    eprint "No cookies found"
    return Ok(1)
  }
  let ordered = [row for row in rows |> sort-by { |row| {domain: row.domain, name: row.name} }]
  let output = if hostnames.len() == 1 { f"cookies-{hostnames[0]}.txt" } else { "cookies.txt" }
  write_export(output, ordered)?
  Ok(0)
}

proc run_cli(argv: List[Str]) -> Int {
  if argv.len() == 0 or argv[0] == "-h" or argv[0] == "--help" {
    match io.write_stdout(HELP) {
      Ok(_) => { return 0 }
      Err(_) => { return 1 }
    }
  }
  let words = [word.lower() for word in argv]
  if words.len() < 2 or (words[0] != "safari" and words[0] != "helium") {
    eprint $USAGE
    return 1
  }
  var hostnames: List[Str] = []
  for hostname in words[1..] {
    if !HOSTNAME.matches(hostname) {
      eprint f"Invalid hostname: {hostname}"
      return 1
    }
    if !(hostname in hostnames) { hostnames = hostnames.push(hostname) }
  }
  match export_cookies(words[0], hostnames) {
    Ok(code) => code
    Err(failure) => {
      eprint f"error: {failure.message}"
      1
    }
  }
}

exit run_cli(args)
