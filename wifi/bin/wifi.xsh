const INTERFACE = "en0"
const SERVICE = "Wi-Fi"
const LABEL = "com.josh.wifi-profile"
const REFUSED_WAIT_MS = 600000
const SUMMARY_FIELDS = [
  ["META_DATE", "date"], ["WIFI_SSID", "ssid"], ["LINK_PHY", "link"],
  ["LINK_CHANNEL", "channel"], ["LINK_WIDTH", "width"], ["LINK_SIGNAL_DBM", "signal"],
  ["LINK_NOISE_DBM", "noise"], ["LINK_SNR_DB", "snr"], ["LINK_TX_RATE_MBPS", "phy"],
  ["LINK_MCS", "mcs"], ["IF_ERRORS_IN", "rx_err"], ["IF_ERRORS_OUT", "tx_err"],
  ["AP_COUNT_5GHZ", "ap_5g"], ["AP_COUNT_24GHZ", "ap_2g"], ["AP_COUNT_6GHZ", "ap_6g"],
  ["CLEANEST_24GHZ", "clean_2g"], ["CLEANEST_5GHZ_BLOCK", "clean_5g"],
  ["GW_PING_AVG_MS", "gw_avg_ms"], ["GW_PING_STDDEV_MS", "gw_sd_ms"],
  ["INET_PING_AVG_MS", "inet_avg_ms"], ["INET_PING_STDDEV_MS", "inet_sd_ms"],
  ["GW_PING_LOSS_PCT", "gw_loss"], ["INET_PING_LOSS_PCT", "inet_loss"],
  ["DNS_SYSTEM_MS", "dns_system"], ["DNS_ROUTER_MS", "dns_router"],
  ["DNS_CLOUDFLARE_MS", "dns_cf"], ["NQ_DL_MBPS", "down_mbps"],
  ["NQ_UL_MBPS", "up_mbps"], ["NQ_IDLE_MS", "idle_ms"],
  ["NQ_LOADED_MS", "loaded_ms"], ["NQ_RPM", "rpm"], ["NQ_ECN", "ecn"], ["NQ_L4S", "l4s"]
]

enum Subcommand: Str { Bench = "bench", Summary = "summary", Compare = "compare", Profile = "profile" }
enum Action: Str { Detect = "detect", ListProfiles = "list", Scaffold = "scaffold", Apply = "apply", Install = "install", Uninstall = "uninstall" }
enum Band: Str { Two = "2GHz", Five = "5GHz", Six = "6GHz" }
error WifiError = UserMessage | AlreadyReported
type Detection = {ssid: Str?, source: Str}
type ProfileOptions = {ssid: Str = "", dry_run: Bool = false, force: Bool = false, quiet: Bool = false, interval: Int = 15}
type ProfileCommand = {action: Action, options: ProfileOptions}
type Proxy = {host: Str = "", port: Int = 0}
type ProfileConfig = {ssid: Str = "", dns: List[Str] = [], web_proxy: Proxy?, secure_web_proxy: Proxy?, notes: Str = ""}
type Metric = {key: Str, value: Str}
type PingStats = {avg: Str, max: Str, stddev: Str, loss: Str}
type Refusal = {at: Int, ssid: Str, profile: Str}
type Attempt = {ok: Bool, text: Str}
type Scan = {channels: Map[Int, Int], total: Int, cleanest: Str}

proc attempt(argv: List[Str]) -> Result[Attempt, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let output = fp"{scratch.host_path()?}/output"
  output.write("")?
  let status = process.run(process.command_argv(argv[0], argv, stdout: output, stderr: output, stdout_append: true, stderr_append: true))?
  Ok(Attempt(ok: (status.exit_code() ?? 1) == 0, text: output.read_text()?))
}

proc command(argv: List[Str]) -> Result[Str, Error] {
  Ok(attempt(argv)?.text)
}

pure first(pattern: Regex, text: Str, bucket: Int = 1) -> Str {
  let found = pattern.captures(text)
  if found.len() > bucket { found[bucket].trim() } else { "NA" }
}

proc gateway() -> Result[Str, Error] {
  Ok(first(rx"gateway:\s*(\S+)", command(["route", "-n", "get", "default"])?))
}

proc detect_ssid() -> Result[Detection, Error] {
  let override = env.get("WIFI_SSID") ?? ""
  if override != "" { return Ok(Detection(ssid: override.trim(), source: "WIFI_SSID env")) }
  let text = command(["networksetup", "-getairportnetwork", INTERFACE])?
  if "not associated" in text.lower() { return Ok(Detection(ssid: null, source: "networksetup: not associated")) }
  let found = rx"Current Wi-Fi Network:\s*(.+)".captures(text)
  if found.len() > 1 { return Ok(Detection(ssid: found[1].trim(), source: "networksetup")) }
  Ok(Detection(ssid: null, source: "no SSID source"))
}

pure slug(value: Str) -> Str {
  let replaced = rx"[^a-z0-9]+".replace(value.lower(), with: "-")
  let words = rx"^-|-$".replace(replaced, with: "")
  if words == "" { f"ssid-{bytes.from_text(value).hex()}" } else { words }
}

pure profile_file(root: Path, ssid: Str) -> Path {
  fp"{root}/profiles/{slug(ssid)}.json"
}

pure rstrip(text: Str) -> Str {
  rx"\s+$".replace(text, with: "")
}

proc log_line(raw: Path, text: Str) -> Result[Unit, Error] {
  run printf "%s\n" ${rstrip(text)} >> $raw
  Ok()
}

proc section(raw: Path, title: Str) -> Result[Unit, Error] {
  log_line(raw, f"\n===== {title} =====")?
  print f"-> {title}"
  Ok()
}

proc capture(raw: Path, argv: List[Str]) -> Result[Str, Error] {
  let text = command(argv)?
  log_line(raw, text)?
  Ok(text)
}

pure after_first(text: Str, marker: Str) -> Str {
  let parts = text.split(marker)
  if parts.len() == 1 { text } else { parts[1..parts.len()].join(marker) }
}

pure band_name(band: Band) -> Str {
  match band {
    Two => "2GHz"
    Five => "5GHz"
    Six => "6GHz"
  }
}

pure block_5g(channel: Int) -> Str {
  for pair in [[36, 48], [52, 64], [100, 112], [116, 128], [132, 144], [149, 161]] {
    if channel >= pair[0] and channel <= pair[1] { return f"{pair[0]}-{pair[1]}" }
  }
  "other"
}

pure ping_stats(text: Str) -> PingStats {
  let window = rx"round-trip[^=]*=\s*([0-9.]+)/([0-9.]+)/([0-9.]+)/([0-9.]+)"
  PingStats(avg: first(window, text, 2), max: first(window, text, 3), stddev: first(window, text, 4),
            loss: first(rx"([0-9.]+)% packet loss", text))
}

pure scan_band(band: Band, channels: List[Int]) -> Scan {
  var counts: Map[Int, Int] = {}
  var blocks: Map[Str, Int] = {}
  var ordered: List[Str] = []
  for channel in channels {
    counts[channel] = (counts.get(channel) ?? 0) + 1
    let bucket = match band {
      Two => if channel in [1, 6, 11] { f"{channel}" } else { "" }
      Five => block_5g(channel)
      Six => ""
    }
    if bucket != "" {
      if bucket not in blocks { ordered = ordered.push(bucket) }
      blocks[bucket] = (blocks.get(bucket) ?? 0) + 1
    }
  }
  var cleanest = "NA"
  var lowest = channels.len() + 1
  for bucket in ordered {
    let count = blocks.get(bucket) ?? 0
    if count < lowest {
      lowest = count
      cleanest = bucket
    }
  }
  Scan(channels: counts, total: channels.len(), cleanest: cleanest)
}

proc wifi_link(raw: Path) -> Result[List[Metric], Error] {
  section(raw, "STEP 1: Wi-Fi link & RF congestion")?
  let profiler = capture(raw, ["system_profiler", "SPAirPortDataType"])?
  let current = after_first(profiler, "Current Network Information:").split("Other Local Wi-Fi Networks:")[0]
  let channel = first(rx"Channel:\s*(.+)", current)
  let signal = first(rx"Signal / Noise:\s*(-?\d+) dBm", current)
  let noise = first(rx"Signal / Noise:.*/\s*(-?\d+) dBm", current)
  let ratio = try { signal.parse_int()? - noise.parse_int()? }
  let snr = match ratio { Ok(number) => f"{number}"; Err(_) => "NA" }
  let errors = capture(raw, ["netstat", "-i", "-I", INTERFACE])?
  let rows = [rx"\S+".find(line) for line in errors.split("\n") if line.trim().starts_with(INTERFACE)]
  let row = if rows.len() > 0 { rows[0] } else { [] }
  var metrics = [
    Metric(key: "LINK_PHY", value: first(rx"PHY Mode:\s*(.+)", current)),
    Metric(key: "LINK_BAND", value: first(rx"\((\d+GHz)", channel)),
    Metric(key: "LINK_CHANNEL", value: first(rx"^(\d+)", channel)),
    Metric(key: "LINK_WIDTH", value: first(rx",\s*(\d+MHz)", channel)),
    Metric(key: "LINK_SIGNAL_DBM", value: signal), Metric(key: "LINK_NOISE_DBM", value: noise),
    Metric(key: "LINK_SNR_DB", value: snr),
    Metric(key: "LINK_TX_RATE_MBPS", value: first(rx"Transmit Rate:\s*(\d+)", current)),
    Metric(key: "LINK_MCS", value: first(rx"MCS Index:\s*(\d+)", current)),
    Metric(key: "IF_ERRORS_IN", value: if row.len() > 5 { row[5].text } else { "NA" }),
    Metric(key: "IF_ERRORS_OUT", value: if row.len() > 7 { row[7].text } else { "NA" }),
    Metric(key: "IF_COLLISIONS", value: if row.len() > 8 { row[8].text } else { "NA" })
  ]
  section(raw, "STEP 1b: competing AP scan")?
  let others = after_first(profiler, "Other Local Wi-Fi Networks:").split("awdl0:")[0]
  let pattern = rx"Channel: (\d+) \((2GHz|5GHz|6GHz)"
  let hits = [pattern.captures(item.text) for item in pattern.find(others)]
  var blocks: Map[Str, Int] = {}
  var totals: Map[Int] = {}
  var cleanest: Map[Str] = {}
  let bands: List[Band] = [.Two, .Five, .Six]
  for band in bands {
    let name = band_name(band)
    let channels = [hit[1].parse_int()? for hit in hits if hit[2] == name]
    let scan = scan_band(band, channels)
    log_line(raw, f"{name} APs: {scan.total}")?
    var counts: List[Str] = []
    for {key: ch, value: count} in scan.channels {
      counts = counts.push(f"ch{ch}={count}")
      if band == .Five {
        let block = block_5g(ch)
        blocks[block] = (blocks.get(block) ?? 0) + count
      }
    }
    log_line(raw, f"  {counts.join(", ")}")?
    totals[name] = scan.total
    cleanest[name] = scan.cleanest
  }
  let block_counts = [f"{key}={value}" for {key, value} in blocks]
  log_line(raw, f"5GHz 80MHz blocks: {block_counts.join(", ")}")?
  metrics = metrics.extend([
    Metric(key: "AP_COUNT_5GHZ", value: f"{totals.get("5GHz") ?? 0}"),
    Metric(key: "AP_COUNT_24GHZ", value: f"{totals.get("2GHz") ?? 0}"),
    Metric(key: "AP_COUNT_6GHZ", value: f"{totals.get("6GHz") ?? 0}"),
    Metric(key: "CLEANEST_24GHZ", value: cleanest.get("2GHz") ?? "NA"),
    Metric(key: "CLEANEST_5GHZ_BLOCK", value: cleanest.get("5GHz") ?? "NA")
  ])
  Ok(metrics)
}

proc latency(raw: Path, gw: Str) -> Result[List[Metric], Error] {
  section(raw, "STEP 2: hop-by-hop latency (idle)")?
  var metrics: List[Metric] = []
  for hop in [{key: "GW", address: gw}, {key: "INET", address: "1.1.1.1"}] {
    let stats = ping_stats(capture(raw, ["ping", "-c", "30", hop.address])?)
    metrics = metrics.extend([
      Metric(key: f"{hop.key}_PING_AVG_MS", value: stats.avg),
      Metric(key: f"{hop.key}_PING_MAX_MS", value: stats.max),
      Metric(key: f"{hop.key}_PING_STDDEV_MS", value: stats.stddev),
      Metric(key: f"{hop.key}_PING_LOSS_PCT", value: stats.loss)
    ])
  }
  let address = rx"(?m)^[ \t]*inet6[ \t]+(\S+)"
  let v6 = address.find(command(["ifconfig", INTERFACE])?)
  var ipv6 = "SKIPPED"
  for hit in v6 {
    if !address.captures(hit.text)[1].starts_with("fe80") {
      ipv6 = ping_stats(capture(raw, ["ping6", "-c", "30", "2606:4700:4700::1111"])?).avg
      break
    }
  }
  if ipv6 == "SKIPPED" { log_line(raw, f"IPv6 skipped: no global IPv6 address on {INTERFACE}.")? }
  let _ = capture(raw, ["traceroute", "-m", "5", "-w", "2", "-q", "2", "1.1.1.1"])?
  Ok(metrics.push(Metric(key: "V6_PING_AVG_MS", value: ipv6)))
}

proc vpn_and_proxies(raw: Path) -> Result[Unit, Error] {
  section(raw, "STEP 2b: VPN / proxies / hogs / Wi-Fi events")?
  let _ = capture(raw, ["scutil", "--nc", "list"])?
  if process.which("tailscale") is Ok(_) {
    let _ = capture(raw, ["tailscale", "status"])?
  }
  if command(["ifconfig", "utun4"])?.trim() != "" {
    let _ = capture(raw, ["netstat", "-i", "-I", "utun4"])?
  }
  let _ = capture(raw, ["networksetup", "-getwebproxy", SERVICE])?
  let _ = capture(raw, ["networksetup", "-getsecurewebproxy", SERVICE])?
  let predicate = "eventMessage CONTAINS \"roam\" OR eventMessage CONTAINS \"disconnect\" OR eventMessage CONTAINS \"AirPort\" OR eventMessage CONTAINS \"Wi-Fi\""
  let logs = rstrip(command(["log", "show", "--last", "30m", "--style", "compact", "--predicate", predicate])?).split("\n")
  let start = if logs.len() > 40 { logs.len() - 40 } else { 0 }
  log_line(raw, logs[start..logs.len()].join("\n"))?
  Ok()
}

proc dns_latency(raw: Path, gw: Str) -> Result[List[Metric], Error] {
  section(raw, "STEP 3: DNS latency")?
  let _ = capture(raw, ["scutil", "--dns"])?
  let nonce = command(["date", "+%s"])?.trim()
  let flags = ["+noall", "+stats", "+time=2", "+tries=1"]
  let system_dns = capture(raw, ["dig"].extend(flags).extend([f"b{nonce}.example.com", "A"]))?
  let pattern = rx"Query time: (\d+) msec"
  var metrics = [Metric(key: "DNS_SYSTEM_MS", value: first(pattern, system_dns))]
  for endpoint in [
    {name: "TAILSCALE", server: "100.100.100.100"}, {name: "ROUTER", server: gw},
    {name: "CLOUDFLARE", server: "1.1.1.1"}, {name: "GOOGLE", server: "8.8.8.8"}
  ] {
    let result = capture(raw, ["dig", f"@{endpoint.server}"].extend(flags).extend([f"b{nonce}.{endpoint.name.lower()}.example.com", "A"]))?
    metrics = metrics.push(Metric(key: f"DNS_{endpoint.name}_MS", value: first(pattern, result)))
  }
  Ok(metrics)
}

proc throughput(raw: Path) -> Result[List[Metric], Error] {
  section(raw, "STEP 4: throughput & bufferbloat (alone)")?
  let nq = capture(raw, ["networkQuality", "-v"])?
  let responsiveness = rx"Responsiveness:.*\(([\d.]+) milliseconds \| (\d+) RPM"
  let congestion = rx"ECN (\w+):.*L4S (\w+)"
  Ok([
    Metric(key: "NQ_DL_MBPS", value: first(rx"Downlink capacity:\s*([\d.]+)", nq)),
    Metric(key: "NQ_UL_MBPS", value: first(rx"Uplink capacity:\s*([\d.]+)", nq)),
    Metric(key: "NQ_IDLE_MS", value: first(rx"Idle Latency:\s*([\d.]+) milliseconds", nq)),
    Metric(key: "NQ_LOADED_MS", value: first(responsiveness, nq)),
    Metric(key: "NQ_RPM", value: first(responsiveness, nq, 2)),
    Metric(key: "NQ_ECN", value: first(congestion, nq)),
    Metric(key: "NQ_L4S", value: first(congestion, nq, 2))
  ])
}

proc bench(root: Path, label: Str) -> Result[Unit, Error] {
  let dir = fp"{root}/results/{label}"
  dir.mkdir(parents: true)?
  let raw = fp"{dir}/raw.log"
  raw.write("")?
  let gw = gateway()?
  let detected = detect_ssid()?
  let ssid = detected.ssid ?? "UNKNOWN"
  let selected = if ssid == "" or detected.ssid == null { "unknown" } else { slug(ssid) }
  let stamp = command(["date", "-u", "+%Y-%m-%dT%H:%M:%SZ"])?.trim()
  let host = command(["hostname"])?.trim()
  let version = command(["sw_vers", "-productVersion"])?.trim()
  section(raw, "META")?
  log_line(raw, f"label={label}\ndate={stamp}\nhost={host}\nmacOS={version}\nwifi_interface={INTERFACE}\ngateway={gw}\nssid={ssid}\nssid_source={detected.source}")?
  let meta = [
    Metric(key: "META_DATE", value: stamp), Metric(key: "GATEWAY", value: gw),
    Metric(key: "WIFI_SSID", value: ssid), Metric(key: "WIFI_PROFILE", value: selected)
  ]
  let link = wifi_link(raw)?
  let packets = latency(raw, gw)?
  vpn_and_proxies(raw)?
  let dns_metrics = dns_latency(raw, gw)?
  let quality = throughput(raw)?
  let metrics = meta.extend(link).extend(packets).extend(dns_metrics).extend(quality)
  let output = fp"{dir}/metrics.env"
  output.write([f"{m.key}={m.value}\n" for m in metrics].join(""))?
  print f"Raw:    {raw}"
  print f"Metrics:{output}"
  Ok()
}

proc load_metrics(root: Path, label: Str) -> Result[Map[Str], Error] {
  let metrics = fp"{root}/results/{label}/metrics.env"
  if !metrics.exists()? { return Err(WifiError.UserMessage(f"No metrics for {label}. Run: wifi bench {label}")) }
  var values: Map[Str] = {}
  for line in metrics.read_text()?.split("\n") {
    let parts = line.split("=")
    if parts.len() > 1 { values[parts[0]] = parts[1..parts.len()].join("=") }
  }
  Ok(values)
}

proc summary(root: Path, label: Str) -> Result[Unit, Error] {
  let m = load_metrics(root, label)?
  print f"=== {label} ({m.get("META_DATE") ?? "?"}) ==="
  for row in SUMMARY_FIELDS {
    let title = row[1] + ":"
    print f"{title:<18} {m.get(row[0]) ?? "-"}"
  }
  print f"raw: {root}/results/{label}/raw.log"
  Ok()
}

pure delta(before: Str, after: Str) -> Str {
  let value = try { after.parse_float()? - before.parse_float()? }
  match value {
    Ok(change) => if change >= 0.0 { f"+{change.format(2)}" } else { change.format(2) }
    Err(_) => "-"
  }
}

proc compare(root: Path, before: Str, after: Str) -> Result[Unit, Error] {
  let old = load_metrics(root, before)?
  let new = load_metrics(root, after)?
  print "METRIC                             BEFORE          AFTER     CHANGE"
  print "-------------------------- -------------- -------------- ----------"
  for row in SUMMARY_FIELDS[1..SUMMARY_FIELDS.len()] {
    let key = row[0]
    let b = old.get(key) ?? "-"
    let a = new.get(key) ?? "-"
    let change = delta(b, a)
    print f"{key:<26} {b:>14} {a:>14} {change:>10}"
  }
  Ok()
}

proc profile_detect(root: Path) -> Result[Unit, Error] {
  let detected = detect_ssid()?
  let ssid = detected.ssid ?? ""
  let gw = gateway()?
  let shown = if ssid == "" { "UNKNOWN" } else { ssid }
  let selected = if ssid == "" { "none" } else { profile_file(root, ssid).display() }
  print f"SSID:    {shown}"
  print f"Source:  {detected.source}"
  print f"Gateway: {gw}"
  print f"Profile: {selected}"
  if ssid == "" { print "Hint: grant Location Services to your terminal, or set WIFI_SSID." }
  Ok()
}

proc profile_list(root: Path) -> Result[Unit, Error] {
  let paths = fp"{root}/profiles".glob("*.json")?
  if paths.len() == 0 { print "(no profiles yet)" }
  for file in paths { print (file.name()) }
  Ok()
}

proc requested_ssid(options: ProfileOptions) -> Result[Str, Error] {
  if options.ssid != "" { return Ok(options.ssid) }
  Ok(detect_ssid()?.ssid ?? "")
}

proc scaffold_text(ssid: Str) -> Result[Str, Error] {
  let proxy = "{\n    \"host\": \"\",\n    \"port\": 0\n  }"
  Ok(f"{{\n  \"ssid\": {json.encode(ssid)?},\n  \"dns\": [],\n  \"web_proxy\": {proxy},\n  \"secure_web_proxy\": {proxy},\n  \"notes\": \"\"\n}}")
}

proc scaffold(root: Path, options: ProfileOptions) -> Result[Unit, Error] {
  let ssid = requested_ssid(options)?
  if ssid == "" { return Err(WifiError.UserMessage("No SSID detected. Use --ssid NAME.")) }
  let destination = profile_file(root, ssid)
  if destination.exists()? and !options.force {
    return Err(WifiError.UserMessage(f"Profile already exists: {destination}"))
  }
  destination.write(scaffold_text(ssid)? + "\n")?
  print f"Wrote {destination}"
  Ok()
}

proc reported_before(state: Path, message: Str) -> Result[Bool, Error] {
  let last = fp"{state}/problem"
  Ok(last.exists()? and last.read_text()? == message)
}

# The LaunchAgent runs this every few seconds, so a problem that lasts is logged once.
proc apply_quietly(root: Path, state: Path, options: ProfileOptions) -> Result[Unit, Error] {
  match apply_profile(root, state, options) {
    Ok(_) => Ok()
    Err(WifiError.AlreadyReported) => Err(WifiError.AlreadyReported())
    Err(failure) => {
      if reported_before(state, failure.message)? { return Err(WifiError.AlreadyReported()) }
      state.mkdir(parents: true)?
      fp"{state}/problem".write(failure.message)?
      Err(failure)
    }
  }
}

proc forget(file: Path) -> Result[Unit, Error] {
  if file.exists()? { file.unlink()? }
  Ok()
}

proc last_refusal(state: Path) -> Result[Refusal?, Error] {
  let file = fp"{state}/refused"
  if !file.exists()? { return Ok(null) }
  guard let value = json.decode(file.read_text()?) else { return Ok(null) }
  match value.require(Refusal) {
    Ok(refusal) => Ok(refusal)
    Err(_) => Ok(null)
  }
}

# Asking again every few seconds would flush the DNS cache each time, so the agent leaves a refused profile alone for a while.
proc refused_lately(state: Path, ssid: Str, profile: Str) -> Result[Bool, Error] {
  guard let refusal = last_refusal(state)? else { return Ok(false) }
  let age = time.now() - refusal.at
  Ok(refusal.ssid == ssid and refusal.profile == profile and age >= 0 and age < REFUSED_WAIT_MS)
}

proc apply_profile(root: Path, state: Path, options: ProfileOptions) -> Result[Unit, Error] {
  let ssid = requested_ssid(options)?
  if let refusal = last_refusal(state)? {
    if refusal.ssid != ssid and !options.dry_run { forget(fp"{state}/refused")? }
  }
  if ssid == "" {
    return Err(WifiError.UserMessage("No SSID detected; refusing to change settings. Set WIFI_SSID or use --ssid."))
  }
  let file = profile_file(root, ssid)
  if !file.exists()? {
    return Err(WifiError.UserMessage(f"No profile for {ssid} ({file}). Run: wifi profile scaffold --ssid {shlex.quote(ssid)}"))
  }
  let text = file.read_text()?
  let config = json.decode(text)?.require(ProfileConfig)?
  if config.ssid != "" and config.ssid != ssid {
    return Err(WifiError.UserMessage(f"{file} is for {config.ssid}, not {ssid}; no settings changed"))
  }
  let name = slug(ssid)
  let applied = fp"{state}/current"
  if !options.force and applied.exists()? and applied.read_text()?.trim() == name {
    if !options.dry_run { forget(fp"{state}/problem")? }
    if !options.quiet { print f"Already applied: {name}" }
    return Ok()
  }
  if options.quiet and !options.force and refused_lately(state, ssid, text)? { return Err(WifiError.AlreadyReported()) }
  let servers = if config.dns.len() == 0 { ["empty"] } else { config.dns }
  var commands = [["networksetup", "-setdnsservers", SERVICE].extend(servers)]
  for proxy in [
    {cfg: config.web_proxy ?? Proxy(), setter: "-setwebproxy", toggle: "-setwebproxystate"},
    {cfg: config.secure_web_proxy ?? Proxy(), setter: "-setsecurewebproxy", toggle: "-setsecurewebproxystate"}
  ] {
    let argv = if proxy.cfg.host != "" and proxy.cfg.port != 0 {
      ["networksetup", proxy.setter, SERVICE, proxy.cfg.host, f"{proxy.cfg.port}"]
    } else {
      ["networksetup", proxy.toggle, SERVICE, "off"]
    }
    commands = commands.push(argv)
  }
  commands = commands.push(["dscacheutil", "-flushcache"])
  # Until every setting is in, no network counts as applied, not even the one before this.
  if !options.dry_run and applied.exists()? { applied.write("")? }
  var refused: List[Str] = []
  var output: List[Str] = []
  for argv in commands {
    let shown = argv.join(" ")
    output += [shown]
    if !options.dry_run {
      let result = attempt(argv)?
      let answer = result.text.trim()
      if answer != "" { output += [answer] }
      if argv[0] == "networksetup" and (!result.ok or "** Error" in answer) {
        refused += [if answer == "" { shown } else { f"{shown}: {answer.split("\n").join(" ")}" }]
      }
    }
  }
  let failure = if refused.len() > 0 { f"Profile {name} was not fully applied: {refused.join("; ")}" } else { "" }
  if failure == "" or !options.quiet or !reported_before(state, failure)? { print (output.join("\n")) }
  if failure != "" {
    state.mkdir(parents: true)?
    fp"{state}/refused".write(json.encode(Refusal(at: time.now(), ssid: ssid, profile: text))?)?
    return Err(WifiError.UserMessage(failure))
  }
  if !options.dry_run {
    state.mkdir(parents: true)?
    applied.write(name + "\n")?
    forget(fp"{state}/problem")?
    forget(fp"{state}/refused")?
    if !options.quiet { print f"Applied profile {name}" }
  }
  print "Note: Tailscale MagicDNS (order 100000) still outranks Wi-Fi DNS (200000) while connected."
  Ok()
}

pure xml(value: Str) -> Str {
  value.replace("&", with: "&amp;").replace("<", with: "&lt;").replace(">", with: "&gt;")
}

proc launch_agent(root: Path, state: Path, agent: Path, install: Bool, interval: Int) -> Result[Unit, Error] {
  let uid = command(["id", "-u"])?.trim()
  let domain = f"gui/{uid}"
  let file = agent.display()
  if !install {
    if agent.exists()? {
      let _ = command(["launchctl", "bootout", domain, file])?
      agent.unlink()?
    }
    print "Uninstalled LaunchAgent"
    return Ok()
  }
  let detected = detect_ssid()?
  state.mkdir(parents: true)?
  let launcher = xml(fp"{root}/bin/wifi".display())
  let out = xml(fp"{state}/launchd.log".display())
  let err = xml(fp"{state}/launchd.err".display())
  let plist = f"""
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
      <key>Label</key><string>{LABEL}</string>
      <key>ProgramArguments</key><array>
        <string>{launcher}</string>
        <string>profile</string><string>apply</string><string>--quiet</string>
      </array>
      <key>StartInterval</key><integer>{interval}</integer>
      <key>RunAtLoad</key><true/>
      <key>ProcessType</key><string>Background</string>
      <key>StandardOutPath</key><string>{out}</string>
      <key>StandardErrorPath</key><string>{err}</string>
    </dict></plist>
    """
  agent.parent().mkdir(parents: true)?
  agent.write(plist + "\n")?
  let _ = command(["launchctl", "bootout", domain, file])?
  let loaded = attempt(["launchctl", "bootstrap", domain, file])?
  if !loaded.ok { return Err(WifiError.UserMessage(f"Wrote {agent}, but launchctl did not load it: {loaded.text.trim()}")) }
  let ssid = detected.ssid ?? ""
  let selected = if ssid == "" { "unknown" } else { slug(ssid) }
  print f"Installed {agent} (every {interval}s)"
  print f"Current profile: {selected}"
  Ok()
}

proc profile(root: Path, action: Action, options: ProfileOptions) -> Result[Unit, Error] {
  let home = Path(env.get("HOME")?)
  let state = fp"{home}/.local/state/wifi-profiles"
  let agent = fp"{home}/Library/LaunchAgents/{LABEL}.plist"
  match action {
    Detect => profile_detect(root)
    ListProfiles => profile_list(root)
    Scaffold => scaffold(root, options)
    Apply => if options.quiet { apply_quietly(root, state, options) } else { apply_profile(root, state, options) }
    Install => launch_agent(root, state, agent, true, options.interval)
    Uninstall => launch_agent(root, state, agent, false, options.interval)
  }
}

pure parse_profile(argv: List[Str]) -> Result[ProfileCommand, Error] {
  var options = ProfileOptions()
  var action: Action? = null
  var index = 0
  while index < argv.len() {
    let word = argv[index]
    index += 1
    let parts = word.split("=")
    match parts[0] {
      "--dry-run" => { options = {...options, dry_run: true} }
      "--force" => { options = {...options, force: true} }
      "--quiet" => { options = {...options, quiet: true} }
      "--ssid" | "--interval" => {
        let value = if parts.len() > 1 {
          parts[1..parts.len()].join("=")
        } else {
          if index >= argv.len() { return Err(WifiError.UserMessage(f"{word}: expected one argument")) }
          index += 1
          argv[index - 1]
        }
        if parts[0] == "--ssid" {
          options = {...options, ssid: value}
        } else {
          let seconds = value.parse_int() ?? 0
          if seconds < 1 { return Err(WifiError.UserMessage(f"--interval: expected a whole number of seconds, not {value}")) }
          options = {...options, interval: seconds}
        }
      }
      else => {
        if action != null { return Err(WifiError.UserMessage(f"unrecognized argument: {word}")) }
        action = word.require(Action)?
      }
    }
  }
  if action == null { return Err(WifiError.UserMessage("a profile action is required")) }
  Ok(ProfileCommand(action: action, options: options))
}

pure usage(cmd: Subcommand?) -> Str {
  if cmd == null { return "usage: wifi [-h] {bench,summary,compare,profile} …\nSequential Wi-Fi/network benchmark and SSID profiles" }
  match cmd {
    Bench => "usage: wifi bench [-h] label"
    Summary => "usage: wifi summary [-h] [label]"
    Compare => "usage: wifi compare [-h] [before] [after]"
    Profile => "usage: wifi profile [-h] [--ssid SSID] [--dry-run] [--force] [--quiet] [--interval SECONDS] {detect,list,scaffold,apply,install,uninstall}"
  }
}

proc execute(root: Path, cmd: Subcommand, argv: List[Str]) -> Result[Unit, Error] {
  match cmd {
    Bench => bench(root, argv[0])
    Summary => summary(root, if argv.len() == 0 { "BEFORE" } else { argv[0] })
    Compare => compare(root, if argv.len() == 0 { "BEFORE" } else { argv[0] }, if argv.len() < 2 { "AFTER" } else { argv[1] })
    Profile => Err(WifiError.UserMessage("expected a benchmark command"))
  }
}

proc report(result: Result[Unit, Error]) -> Int {
  match result {
    Ok(_) => 0
    Err(WifiError.AlreadyReported) => 1
    Err(failure) => {
      eprint (failure.message)
      1
    }
  }
}

proc run_cli(root: Path, argv: List[Str]) -> Int {
  let first_arg = if argv.len() == 0 { "" } else { argv[0] }
  if first_arg in ["-h", "--help"] {
    print (usage(null))
    return 0
  }
  let cmd = match first_arg.require(Subcommand) {
    Ok(value) => value
    Err(_) => {
      eprint (usage(null))
      return 2
    }
  }
  let rest = argv[1..argv.len()]
  if "-h" in rest or "--help" in rest {
    print (usage(cmd))
    return 0
  }
  if cmd == .Profile {
    match parse_profile(rest) {
      Ok(request) => return report(profile(root, request.action, request.options))
      Err(failure) => {
        eprint (usage(cmd))
        eprint (failure.message)
        return 2
      }
    }
  }
  let valid = match cmd {
    Bench => rest.len() == 1
    Summary => rest.len() <= 1
    Compare => rest.len() <= 2
    Profile => false
  }
  if !valid {
    eprint (usage(cmd))
    return 2
  }
  report(execute(root, cmd, rest))
}

exit 2 when args.len() == 0
exit run_cli(Path(args[0]).resolve()?, args[1..args.len()])
