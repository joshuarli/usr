use xsh_test

let source = p".".resolve()?
let cache = xsh_cache()
const AIRPORT = "Current Wi-Fi Network: Tea & Vessel 5G"
const STAMP = "2026-12-13T22:00:00Z"
const EXPECTED_METRICS = """META_DATE=2026-12-13T22:00:00Z
GATEWAY=192.168.1.1
WIFI_SSID=Tea & Vessel 5G
WIFI_PROFILE=tea-vessel-5g
LINK_PHY=802.11ax
LINK_BAND=5GHz
LINK_CHANNEL=149
LINK_WIDTH=80MHz
LINK_SIGNAL_DBM=-55
LINK_NOISE_DBM=-92
LINK_SNR_DB=37
LINK_TX_RATE_MBPS=1201
LINK_MCS=9
IF_ERRORS_IN=12
IF_ERRORS_OUT=3
IF_COLLISIONS=0
AP_COUNT_5GHZ=4
AP_COUNT_24GHZ=3
AP_COUNT_6GHZ=1
CLEANEST_24GHZ=1
CLEANEST_5GHZ_BLOCK=149-161
GW_PING_AVG_MS=2.300
GW_PING_MAX_MS=9.900
GW_PING_STDDEV_MS=1.100
GW_PING_LOSS_PCT=0.0
INET_PING_AVG_MS=2.300
INET_PING_MAX_MS=9.900
INET_PING_STDDEV_MS=1.100
INET_PING_LOSS_PCT=0.0
V6_PING_AVG_MS=12.300
DNS_SYSTEM_MS=17
DNS_TAILSCALE_MS=17
DNS_ROUTER_MS=17
DNS_CLOUDFLARE_MS=17
DNS_GOOGLE_MS=17
NQ_DL_MBPS=456.789
NQ_UL_MBPS=23.456
NQ_IDLE_MS=15.250
NQ_LOADED_MS=234.5
NQ_RPM=256
NQ_ECN=enabled
NQ_L4S=enabled
"""
const SYSTEM_PROFILER = r"""Wi-Fi:

      Software Versions:
          CoreWLAN: 16.0 (1657)
      Interfaces:
        en0:
          Card Type: Wi-Fi  (0x14E4, 0x4387)
          Status: Connected
          Current Network Information:
            Tea & Vessel 5G:
              PHY Mode: 802.11ax
              Channel: 149 (5GHz, 80MHz)
              Country Code: US
              Network Type: Infrastructure
              Security: WPA2 Personal
              Signal / Noise: -55 dBm / -92 dBm
              Transmit Rate: 1201
              MCS Index: 9
          Other Local Wi-Fi Networks:
            Neighbor A:
              PHY Mode: 802.11n
              Channel: 6 (2GHz, 20MHz)
            Neighbor B:
              PHY Mode: 802.11n
              Channel: 6 (2GHz, 20MHz)
            Neighbor C:
              PHY Mode: 802.11n
              Channel: 1 (2GHz, 20MHz)
            Neighbor D:
              Channel: 36 (5GHz, 80MHz)
            Neighbor E:
              Channel: 40 (5GHz, 80MHz)
            Neighbor F:
              Channel: 157 (5GHz, 80MHz)
            Neighbor G:
              Channel: 5 (6GHz, 160MHz)
            Neighbor H:
              Channel: 100 (5GHz, 80MHz)
        awdl0:
          Status: Inactive
"""

type Rig = {root: Path, home: Path, stubs: Path, tools: Path, log: Path}

proc xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

proc stub(rig: Rig, name: Str, body: Str) -> Result[Unit, Error] {
  xsh_test.write_exec(fp"{rig.stubs}/{name}", f"#!/bin/sh\n{body}\n")
}

proc stub_all(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "route", "printf '   route to: default\\ndestination: default\\n    gateway: 192.168.1.1\\n  interface: en0\\n'")?
  stub(rig, "networksetup", r"""case "$1" in
-getairportnetwork) printf '%s\n' "$STUB_AIRPORT" ;;
-getwebproxy|-getsecurewebproxy) printf 'Enabled: No\nServer: \nPort: 0\n' ;;
*) printf 'networksetup %s\n' "$*" >> "$STUB_LOG" ;;
esac""")?
  stub(rig, "system_profiler", f"cat <<'EOF'\n{SYSTEM_PROFILER}EOF")?
  stub(rig, "netstat", r"""printf 'Name       Mtu   Network       Address            Ipkts Ierrs     Opkts Oerrs  Coll\n'
printf 'en0        1500  <Link#14>   aa:bb:cc:dd:ee:ff  1234567    12   987654     3     0\n'
printf 'en0        1500  192.168.1     192.168.1.20      1234567     -   987654     -     -\n'""")?
  stub(rig, "ping", r"""printf 'PING %s\n' "$4"
printf '30 packets transmitted, 30 packets received, 0.0%% packet loss\n'
printf 'round-trip min/avg/max/stddev = 1.200/2.300/9.900/1.100 ms\n'""")?
  stub(rig, "ping6", r"""printf '30 packets transmitted, 29 packets received, 3.3%% packet loss\n'
printf 'round-trip min/avg/max/stddev = 10.200/12.300/19.900/1.500 ms\n'""")?
  stub(rig, "ifconfig", r"""[ "$1" = utun4 ] && exit 0
printf 'en0: flags=8863<UP> mtu 1500\n\tinet6 fe80::1%%en0 prefixlen 64 scopeid 0xe\n\tinet 192.168.1.20 netmask 0xffffff00\n\tinet6 2001:db8::5 prefixlen 64 autoconf secured\n'""")?
  stub(rig, "traceroute", "printf 'traceroute to 1.1.1.1\\n 1  192.168.1.1  1.0 ms\\n'")?
  stub(rig, "scutil", "printf 'scutil %s\\n' \"$*\"")?
  stub(rig, "log", "i=1; while [ \"$i\" -le 55 ]; do printf 'log line %s\\n' \"$i\"; i=$((i + 1)); done")?
  stub(rig, "dig", "printf ';; Query time: 17 msec\\n'")?
  stub(rig, "networkQuality", r"""printf 'Uplink capacity: 23.456 Mbps\nDownlink capacity: 456.789 Mbps\n'
printf 'Responsiveness: Medium (234.5 milliseconds | 256 RPM)\nIdle Latency: 15.250 milliseconds\n'
printf 'ECN enabled: true  L4S enabled: false\n'""")?
  stub(rig, "hostname", "printf 'testhost\\n'")?
  stub(rig, "sw_vers", "printf '15.4\\n'")?
  stub(rig, "date", r"""case "$*" in
"-u +%Y-%m-%dT%H:%M:%SZ") printf '2026-12-13T22:00:00Z\n' ;;
"+%s") printf '1700000000\n' ;;
esac""")?
  stub(rig, "launchctl", "printf 'launchctl %s\\n' \"$*\" >> \"$STUB_LOG\"")?
  stub(rig, "dscacheutil", "printf 'dscacheutil %s\\n' \"$*\" >> \"$STUB_LOG\"")
}

proc make_rig(scratch: Path) -> Result[Rig, Error] {
  let rig = Rig(root: fp"{scratch}/tree", home: fp"{scratch}/home", stubs: fp"{scratch}/stubs", tools: fp"{scratch}/tools", log: fp"{scratch}/stub.log")
  fp"{rig.root}/wifi".mkdir(parents: true)?
  rig.stubs.mkdir(parents: true)?
  fp"{rig.home}/Library/LaunchAgents".mkdir(parents: true)?
  rig.log.write("")?
  let copied = xsh_test.exec(["sh", "-c", f"cp -R '{source}/wifi/bin' '{rig.root}/wifi/bin' && mkdir '{rig.root}/wifi/results' '{rig.root}/wifi/profiles' && ln -s '{source}/bootstrap' '{rig.root}/bootstrap'"], source)?
  xsh_test.same_int(copied.err, copied.code, 0)?
  let sums = process.which("sha256sum")?
  fp"{rig.tools}".mkdir(parents: true)?
  let linked = xsh_test.exec(["ln", "-s", sums.display(), f"{rig.tools}/sha256sum"], source)?
  xsh_test.same_int(linked.err, linked.code, 0)?
  stub_all(rig)?
  Ok(rig)
}

proc wifi(rig: Rig, argv: List[Str], airport: Str = AIRPORT, ssid: Str = "") -> Result[xsh_test.Run, Error] {
  var overlay = xsh_test.single("HOME", rig.home.display())
  overlay["PATH"] = f"{rig.stubs}:{rig.tools}:/usr/bin:/bin"
  overlay["STUB_LOG"] = rig.log.display()
  overlay["STUB_AIRPORT"] = airport
  overlay["SYNC_XSH_CACHE"] = cache
  if ssid != "" { overlay["WIFI_SSID"] = ssid }
  xsh_test.exec(["sh", f"{rig.root}/wifi/bin/wifi"] + argv, rig.root, overlay: overlay, drop: if ssid == "" { ["WIFI_SSID"] } else { [] }, limit: 60s)
}

proc succeeds(label: Str, result: xsh_test.Run) -> Result[Unit, Error] {
  xsh_test.same_int(f"{label} exit ({result.err})", result.code, 0)?
  xsh_test.same(f"{label} stderr", result.err, "")
}

proc fails(label: Str, result: xsh_test.Run, code: Int, message: Str) -> Result[Unit, Error] {
  xsh_test.same_int(f"{label} exit", result.code, code)?
  xsh_test.same(f"{label} stdout", result.out, "")?
  xsh_test.has(f"{label} stderr", result.err, message)
}

proc log_of(rig: Rig) -> Result[Str, Error] {
  rig.log.read_text()
}

proc bench_records_every_metric_in_order(rig: Rig) -> Result[Unit, Error] {
  let result = wifi(rig, ["bench", "T1"])?
  succeeds("bench", result)?
  let directory = fp"{rig.root}/wifi/results/T1"
  xsh_test.same("progress", result.out, f"""-> META
-> STEP 1: Wi-Fi link & RF congestion
-> STEP 1b: competing AP scan
-> STEP 2: hop-by-hop latency (idle)
-> STEP 2b: VPN / proxies / hogs / Wi-Fi events
-> STEP 3: DNS latency
-> STEP 4: throughput & bufferbloat (alone)
Raw:    {directory}/raw.log
Metrics:{directory}/metrics.env
""")?
  xsh_test.same("metrics.env", fp"{directory}/metrics.env".read_text()?, EXPECTED_METRICS)
}

proc bench_raw_log_keeps_sections_scan_lines_and_the_last_forty_events(rig: Rig) -> Result[Unit, Error] {
  succeeds("bench", wifi(rig, ["bench", "T2"])?)?
  let raw = fp"{rig.root}/wifi/results/T2/raw.log".read_text()?
  xsh_test.expect(raw.starts_with("\n===== META =====\nlabel=T2\ndate=2026-12-13T22:00:00Z\nhost=testhost\nmacOS=15.4\nwifi_interface=en0\ngateway=192.168.1.1\nssid=Tea & Vessel 5G\nssid_source=networksetup\n\n===== STEP 1: Wi-Fi link & RF congestion =====\n"), f"raw.log header: {json.encode(raw[0..300])?}")?
  for needle in ["\n===== STEP 1b: competing AP scan =====\n2GHz APs: 3\n  ch1=1, ch6=2\n5GHz APs: 4\n  ch36=1, ch40=1, ch100=1, ch157=1\n6GHz APs: 1\n  ch5=1\n5GHz 80MHz blocks: 100-112=1, 149-161=1, 36-48=2\n",
                 "\n===== STEP 2: hop-by-hop latency (idle) =====\n",
                 "\n===== STEP 2b: VPN / proxies / hogs / Wi-Fi events =====\n", "\n===== STEP 3: DNS latency =====\n",
                 "\n===== STEP 4: throughput & bufferbloat (alone) =====\n", "scutil --nc list", "scutil --dns", "Enabled: No",
                 "log line 16\nlog line 17\n", "log line 55\n"] {
    xsh_test.has("raw.log", raw, needle)?
  }
  xsh_test.lacks("raw.log", raw, "log line 15\n")?
  xsh_test.lacks("raw.log", raw, "IPv6 skipped")?
  xsh_test.lacks("raw.log", raw, "tailscale")
}

proc bench_skips_ipv6_without_a_global_address_and_uses_the_env_ssid(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "ifconfig", r"""[ "$1" = utun4 ] && exit 0
printf 'en0: flags=8863<UP> mtu 1500\n\tinet6 fe80::1%%en0 prefixlen 64 scopeid 0xe\n'""")?
  succeeds("bench", wifi(rig, ["bench", "T3"], airport: "You are not associated with an AirPort network.", ssid: "  Office Net  ")?)?
  let metrics = fp"{rig.root}/wifi/results/T3/metrics.env".read_text()?
  xsh_test.has("metrics", metrics, "WIFI_SSID=Office Net\nWIFI_PROFILE=office-net\n")?
  xsh_test.has("metrics", metrics, "V6_PING_AVG_MS=SKIPPED\n")?
  let raw = fp"{rig.root}/wifi/results/T3/raw.log".read_text()?
  xsh_test.has("raw.log", raw, "ssid=Office Net\nssid_source=WIFI_SSID env\n")?
  xsh_test.has("raw.log", raw, "IPv6 skipped: no global IPv6 address on en0.\n")
}

proc summary_and_compare_render_recorded_metrics(rig: Rig) -> Result[Unit, Error] {
  let results = fp"{rig.root}/wifi/results"
  fp"{results}/BEFORE".mkdir(parents: true)?
  fp"{results}/AFTER".mkdir(parents: true)?
  fp"{results}/BEFORE/metrics.env".write("META_DATE=2026-01-01T00:00:00Z\nWIFI_SSID=Home=Net\nGW_PING_AVG_MS=2.500\nNQ_RPM=100\nNQ_ECN=enabled\nignored line\nDNS_SYSTEM_MS=20\n")?
  fp"{results}/AFTER/metrics.env".write("META_DATE=2026-02-02T00:00:00Z\nGW_PING_AVG_MS=1.000\nNQ_RPM=250\nNQ_ECN=disabled\nDNS_SYSTEM_MS=20\n")?
  let summary = wifi(rig, ["summary"])?
  succeeds("summary", summary)?
  let lines = summary.out.split("\n")
  xsh_test.same("summary header", lines[0], "=== BEFORE (2026-01-01T00:00:00Z) ===")?
  xsh_test.same("summary date", lines[1], "date:              2026-01-01T00:00:00Z")?
  xsh_test.same("summary ssid keeps =", lines[2], "ssid:              Home=Net")?
  xsh_test.same("summary missing", lines[3], "link:              -")?
  xsh_test.has("summary", summary.out, "gw_avg_ms:         2.500\n")?
  xsh_test.has("summary", summary.out, "rpm:               100\n")?
  xsh_test.has("summary", summary.out, f"raw: {rig.root}/wifi/results/BEFORE/raw.log\n")?
  xsh_test.same_int("summary lines", lines.len(), 36)?
  let compared = wifi(rig, ["compare"])?
  succeeds("compare", compared)?
  let table = compared.out.split("\n")
  xsh_test.same("compare title", table[0], "METRIC                             BEFORE          AFTER     CHANGE")?
  xsh_test.same("compare rule", table[1], "-------------------------- -------------- -------------- ----------")?
  xsh_test.has("compare", compared.out, "\nGW_PING_AVG_MS                      2.500          1.000      -1.50\n")?
  xsh_test.has("compare", compared.out, "\nNQ_RPM                                100            250    +150.00\n")?
  xsh_test.has("compare", compared.out, "\nNQ_ECN                            enabled       disabled          -\n")?
  xsh_test.has("compare", compared.out, "\nDNS_SYSTEM_MS                          20             20      +0.00\n")?
  xsh_test.has("compare", compared.out, "\nLINK_PHY                                -              -          -\n")?
  xsh_test.lacks("compare", compared.out, "META_DATE")?
  let named = wifi(rig, ["compare", "AFTER", "BEFORE"])?
  succeeds("compare swapped", named)?
  xsh_test.has("compare swapped", named.out, "\nGW_PING_AVG_MS                      1.000          2.500      +1.50\n")
}

proc missing_metrics_fail_with_the_bench_command(rig: Rig) -> Result[Unit, Error] {
  fails("summary", wifi(rig, ["summary", "NOPE"])?, 1, "No metrics for NOPE. Run: wifi bench NOPE\n")?
  fails("compare", wifi(rig, ["compare", "NOPE", "ALSO"])?, 1, "No metrics for NOPE. Run: wifi bench NOPE\n")
}

proc detect_reports_the_ssid_gateway_and_profile_path(rig: Rig) -> Result[Unit, Error] {
  let found = wifi(rig, ["profile", "detect"])?
  succeeds("detect", found)?
  xsh_test.same("detect", found.out, f"SSID:    Tea & Vessel 5G\nSource:  networksetup\nGateway: 192.168.1.1\nProfile: {rig.root}/wifi/profiles/tea-vessel-5g.json\n")?
  let unknown = wifi(rig, ["profile", "detect"], airport: "You are not associated with an AirPort network.")?
  succeeds("detect unassociated", unknown)?
  xsh_test.same("detect unassociated", unknown.out, "SSID:    UNKNOWN\nSource:  networksetup: not associated\nGateway: 192.168.1.1\nProfile: none\nHint: grant Location Services to your terminal, or set WIFI_SSID.\n")?
  let other = wifi(rig, ["profile", "detect"], airport: "unexpected output")?
  xsh_test.has("detect no source", other.out, "Source:  no SSID source\n")?
  let override = wifi(rig, ["profile", "detect"], ssid: "Cafe 5G")?
  xsh_test.has("detect override", override.out, "SSID:    Cafe 5G\nSource:  WIFI_SSID env\n")
}

proc scaffold_and_list_manage_profile_files(rig: Rig) -> Result[Unit, Error] {
  let empty = wifi(rig, ["profile", "list"])?
  succeeds("list empty", empty)?
  xsh_test.same("list empty", empty.out, "(no profiles yet)\n")?
  let wrote = wifi(rig, ["profile", "scaffold"])?
  succeeds("scaffold", wrote)?
  let file = fp"{rig.root}/wifi/profiles/tea-vessel-5g.json"
  xsh_test.same("scaffold output", wrote.out, f"Wrote {file}\n")?
  xsh_test.same("scaffold file", file.read_text()?, "{\n  \"ssid\": \"Tea & Vessel 5G\",\n  \"dns\": [],\n  \"web_proxy\": {\n    \"host\": \"\",\n    \"port\": 0\n  },\n  \"secure_web_proxy\": {\n    \"host\": \"\",\n    \"port\": 0\n  },\n  \"notes\": \"\"\n}\n")?
  fails("scaffold twice", wifi(rig, ["profile", "scaffold"])?, 1, f"Profile already exists: {file}\n")?
  succeeds("scaffold force", wifi(rig, ["profile", "scaffold", "--force", "--ssid", "Guest-Net"])?)?
  let listed = wifi(rig, ["profile", "list"])?
  xsh_test.same("list", listed.out, "guest-net.json\ntea-vessel-5g.json\n")?
  fails("scaffold without ssid", wifi(rig, ["profile", "scaffold"], airport: "You are not associated with an AirPort network.")?, 1, "No SSID detected. Use --ssid NAME.\n")
}

proc apply_writes_dns_and_proxies_once_per_network(rig: Rig) -> Result[Unit, Error] {
  let file = fp"{rig.root}/wifi/profiles/tea-vessel-5g.json"
  file.write("{\"ssid\": \"Tea & Vessel 5G\", \"dns\": [\"1.1.1.1\", \"9.9.9.9\"], \"web_proxy\": {\"host\": \"proxy.lan\", \"port\": 3128}, \"secure_web_proxy\": {\"host\": \"\", \"port\": 0}, \"notes\": \"x\"}\n")?
  let dry = wifi(rig, ["profile", "apply", "--dry-run"])?
  succeeds("dry run", dry)?
  let commands = "networksetup -setdnsservers Wi-Fi 1.1.1.1 9.9.9.9\nnetworksetup -setwebproxy Wi-Fi proxy.lan 3128\nnetworksetup -setsecurewebproxystate Wi-Fi off\ndscacheutil -flushcache\n"
  let note = "Note: Tailscale MagicDNS (order 100000) still outranks Wi-Fi DNS (200000) while connected.\n"
  xsh_test.same("dry run output", dry.out, commands + note)?
  xsh_test.same("dry run effects", log_of(rig)?, "")?
  xsh_test.expect(!fp"{rig.home}/.local/state/wifi-profiles/current".exists()?, "dry run recorded state")?
  let applied = wifi(rig, ["profile", "apply"])?
  succeeds("apply", applied)?
  xsh_test.same("apply output", applied.out, commands + "Applied profile tea-vessel-5g\n" + note)?
  xsh_test.same("apply effects", log_of(rig)?, commands)?
  xsh_test.same("state", fp"{rig.home}/.local/state/wifi-profiles/current".read_text()?, "tea-vessel-5g\n")?
  rig.log.write("")?
  let again = wifi(rig, ["profile", "apply"])?
  succeeds("apply again", again)?
  xsh_test.same("apply again output", again.out, "Already applied: tea-vessel-5g\n")?
  xsh_test.same("apply again effects", log_of(rig)?, "")?
  let quiet = wifi(rig, ["profile", "apply", "--quiet"])?
  succeeds("apply quiet", quiet)?
  xsh_test.same("apply quiet output", quiet.out, "")?
  let forced = wifi(rig, ["profile", "apply", "--force", "--quiet"])?
  succeeds("apply forced", forced)?
  xsh_test.same("forced output", forced.out, commands + note)?
  xsh_test.same("forced effects", log_of(rig)?, commands)
}

proc apply_resets_empty_dns_and_both_proxies_and_reports_missing_profiles(rig: Rig) -> Result[Unit, Error] {
  succeeds("scaffold", wifi(rig, ["profile", "scaffold"])?)?
  let applied = wifi(rig, ["profile", "apply", "--force"])?
  succeeds("apply", applied)?
  xsh_test.same("effects", log_of(rig)?, "networksetup -setdnsservers Wi-Fi empty\nnetworksetup -setwebproxystate Wi-Fi off\nnetworksetup -setsecurewebproxystate Wi-Fi off\ndscacheutil -flushcache\n")?
  let missing = wifi(rig, ["profile", "apply", "--ssid", "Nowhere"])?
  fails("missing profile", missing, 1, f"No profile for Nowhere ({rig.root}/wifi/profiles/nowhere.json). Run: wifi profile scaffold --ssid Nowhere\n")?
  fails("unknown ssid", wifi(rig, ["profile", "apply"], airport: "You are not associated with an AirPort network.")?, 1, "No SSID detected; refusing to change settings. Set WIFI_SSID or use --ssid.\n")
}

proc install_writes_and_loads_the_launch_agent_and_uninstall_removes_it(rig: Rig) -> Result[Unit, Error] {
  let installed = wifi(rig, ["profile", "install", "--interval", "30"])?
  succeeds("install", installed)?
  let agent = fp"{rig.home}/Library/LaunchAgents/com.josh.wifi-profile.plist"
  xsh_test.same("install output", installed.out, f"Installed {agent} (every 30s)\nCurrent profile: tea-vessel-5g\n")?
  let plist = agent.read_text()?
  for needle in ["<key>Label</key><string>com.josh.wifi-profile</string>", f"<string>{rig.root}/wifi/bin/wifi</string>",
                 "<string>profile</string><string>apply</string><string>--quiet</string>", "<key>StartInterval</key><integer>30</integer>",
                 "<key>RunAtLoad</key><true/>", f"<string>{rig.home}/.local/state/wifi-profiles/launchd.log</string>",
                 f"<string>{rig.home}/.local/state/wifi-profiles/launchd.err</string>"] {
    xsh_test.has("plist", plist, needle)?
  }
  let uid = xsh_test.exec(["id", "-u"], source)?.out.trim()
  xsh_test.same("launchctl", log_of(rig)?, f"launchctl bootout gui/{uid} {agent}\nlaunchctl bootstrap gui/{uid} {agent}\n")?
  rig.log.write("")?
  let removed = wifi(rig, ["profile", "uninstall"])?
  succeeds("uninstall", removed)?
  xsh_test.same("uninstall output", removed.out, "Uninstalled LaunchAgent\n")?
  xsh_test.expect(!agent.exists()?, "the agent file remains")?
  xsh_test.same("uninstall launchctl", log_of(rig)?, f"launchctl bootout gui/{uid} {agent}\n")?
  rig.log.write("")?
  let again = wifi(rig, ["profile", "uninstall"])?
  xsh_test.same("uninstall twice", again.out, "Uninstalled LaunchAgent\n")?
  xsh_test.same("uninstall twice launchctl", log_of(rig)?, "")
}

proc refused_settings_are_not_recorded_as_applied(rig: Rig) -> Result[Unit, Error] {
  succeeds("scaffold", wifi(rig, ["profile", "scaffold"])?)?
  succeeds("scaffold home", wifi(rig, ["profile", "scaffold", "--ssid", "Home"])?)?
  succeeds("apply home", wifi(rig, ["profile", "apply"], ssid: "Home")?)?
  stub(rig, "networksetup", r"""case "$1" in
-getairportnetwork) printf '%s\n' "$STUB_AIRPORT" ;;
-setdnsservers) printf '** Error: Command requires admin privileges.\n'; exit 14 ;;
esac""")?
  let refused = wifi(rig, ["profile", "apply"])?
  xsh_test.same_int("refused exit", refused.code, 1)?
  xsh_test.lacks("refused stdout", refused.out, "Applied profile")?
  xsh_test.has("refused stderr", refused.err, "Profile tea-vessel-5g was not fully applied: networksetup -setdnsservers Wi-Fi empty: ** Error: Command requires admin privileges.\n")?
  stub_all(rig)?
  let back = wifi(rig, ["profile", "apply"], ssid: "Home")?
  succeeds("back home", back)?
  xsh_test.has("back home stdout", back.out, "Applied profile home\n")?
  let applied = wifi(rig, ["profile", "apply"])?
  succeeds("retry", applied)?
  xsh_test.has("retry stdout", applied.out, "Applied profile tea-vessel-5g\n")
}

proc the_agent_leaves_a_refused_profile_alone_for_a_while(rig: Rig) -> Result[Unit, Error] {
  let agent = ["profile", "apply", "--quiet"]
  let tried = "networksetup -setdnsservers Wi-Fi empty\n"
  succeeds("scaffold", wifi(rig, ["profile", "scaffold"])?)?
  succeeds("scaffold home", wifi(rig, ["profile", "scaffold", "--ssid", "Home"])?)?
  stub(rig, "networksetup", r"""printf 'networksetup %s\n' "$*" >> "$STUB_LOG"
[ "$1" = -getairportnetwork ] && { printf '%s\n' "$STUB_AIRPORT"; exit; }
[ "$WIFI_SSID" = Home ] || { printf '** Error: Command requires admin privileges.\n'; exit 14; }""")?
  let first = wifi(rig, agent)?
  xsh_test.has("first", first.err, "was not fully applied")?
  xsh_test.has("first effects", log_of(rig)?, tried)?
  rig.log.write("")?
  let waiting = wifi(rig, agent)?
  xsh_test.same_int("waiting exit", waiting.code, 1)?
  xsh_test.same("waiting output", waiting.out + waiting.err, "")?
  xsh_test.same("waiting effects", log_of(rig)?, "networksetup -getairportnetwork en0\n")?
  let _ = wifi(rig, ["profile", "apply"])?
  xsh_test.has("by hand", log_of(rig)?, tried)?
  let refused = fp"{rig.home}/.local/state/wifi-profiles/refused"
  let noted = refused.read_text()?
  rig.log.write("")?
  refused.write(rx"""(?:"at": *)[0-9]+""".replace(noted, with: "\"at\":1"))?
  let later = wifi(rig, agent)?
  xsh_test.same_int("later exit", later.code, 1)?
  xsh_test.same("later output", later.out + later.err, "")?
  xsh_test.has("later effects", log_of(rig)?, tried)?
  let file = fp"{rig.root}/wifi/profiles/tea-vessel-5g.json"
  file.write(file.read_text()? + "\n")?
  rig.log.write("")?
  let _ = wifi(rig, agent)?
  xsh_test.has("a changed profile", log_of(rig)?, tried)?
  succeeds("home", wifi(rig, agent, ssid: "Home")?)?
  rig.log.write("")?
  let returned = wifi(rig, agent)?
  xsh_test.has("a second visit", returned.err, "was not fully applied")?
  xsh_test.has("a second visit's effects", log_of(rig)?, tried)
}

proc the_agent_logs_a_problem_once_per_visit(rig: Rig) -> Result[Unit, Error] {
  let agent = ["profile", "apply", "--quiet"]
  succeeds("scaffold", wifi(rig, ["profile", "scaffold", "--ssid", "Home"])?)?
  succeeds("home", wifi(rig, agent, ssid: "Home")?)?
  for visit in ["first", "second"] {
    xsh_test.has(f"{visit} visit", wifi(rig, agent, ssid: "Cafe")?.err, "No profile for Cafe")?
    let again = wifi(rig, agent, ssid: "Cafe")?
    xsh_test.same_int(f"{visit} visit repeat exit", again.code, 1)?
    xsh_test.same(f"{visit} visit repeat", again.out + again.err, "")?
    # Home still counts as applied here, so nothing is set again.
    succeeds("back home", wifi(rig, agent, ssid: "Home")?)?
  }
  Ok()
}

proc networks_with_similar_names_keep_their_own_settings(rig: Rig) -> Result[Unit, Error] {
  succeeds("scaffold", wifi(rig, ["profile", "scaffold", "--ssid", "Home 5G"])?)?
  fails("other network", wifi(rig, ["profile", "apply", "--ssid", "Home-5G"])?, 1, "home-5g.json is for Home 5G, not Home-5G; no settings changed\n")?
  succeeds("scaffold kanji", wifi(rig, ["profile", "scaffold", "--ssid", "咖啡"])?)?
  fails("other kanji network", wifi(rig, ["profile", "apply", "--ssid", "喫茶店"])?, 1, "No profile for 喫茶店")?
  xsh_test.same("list", wifi(rig, ["profile", "list"])?.out, "home-5g.json\nssid-e59296e595a1.json\n")?
  xsh_test.same("effects", log_of(rig)?, "")
}

proc install_reports_an_agent_that_does_not_load(rig: Rig) -> Result[Unit, Error] {
  let gone = xsh_test.exec(["rmdir", f"{rig.home}/Library/LaunchAgents"], source)?
  xsh_test.same_int(gone.err, gone.code, 0)?
  succeeds("install without the folder", wifi(rig, ["profile", "install"])?)?
  stub(rig, "launchctl", "[ \"$1\" = bootout ] && exit 0\nprintf 'Bootstrap failed: 5: Input/output error\\n'\nexit 5")?
  fails("install", wifi(rig, ["profile", "install"])?, 1, "launchctl did not load it: Bootstrap failed: 5: Input/output error\n")
}

proc help_and_usage_errors_use_distinct_exit_codes(rig: Rig) -> Result[Unit, Error] {
  let help = wifi(rig, ["--help"])?
  succeeds("help", help)?
  xsh_test.has("help", help.out, "{bench,summary,compare,profile}")?
  let sub = wifi(rig, ["bench", "-h"])?
  succeeds("bench help", sub)?
  xsh_test.has("bench help", sub.out, "usage: wifi bench")?
  for argv in [[], ["nothing"], ["bench"], ["bench", "a", "b"], ["summary", "a", "b"], ["compare", "a", "b", "c"], ["profile"], ["profile", "bogus"], ["profile", "apply", "extra"], ["profile", "apply", "--interval"], ["profile", "install", "--interval", "0"], ["profile", "install", "--interval", "soon"]] {
    let result = wifi(rig, argv)?
    xsh_test.same_int(f"{json.encode(argv)?} exit", result.code, 2)?
    xsh_test.same(f"{json.encode(argv)?} stdout", result.out, "")?
    xsh_test.has(f"{json.encode(argv)?} stderr", result.err, "usage: wifi")?
  }
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = make_rig(scratch.host_path()?)?
  match name {
    "bench-records-every-metric-in-order" => bench_records_every_metric_in_order(rig)
    "bench-raw-log-keeps-sections-scan-lines-and-the-last-forty-events" => bench_raw_log_keeps_sections_scan_lines_and_the_last_forty_events(rig)
    "bench-skips-ipv6-without-a-global-address-and-uses-the-env-ssid" => bench_skips_ipv6_without_a_global_address_and_uses_the_env_ssid(rig)
    "summary-and-compare-render-recorded-metrics" => summary_and_compare_render_recorded_metrics(rig)
    "missing-metrics-fail-with-the-bench-command" => missing_metrics_fail_with_the_bench_command(rig)
    "detect-reports-the-ssid-gateway-and-profile-path" => detect_reports_the_ssid_gateway_and_profile_path(rig)
    "scaffold-and-list-manage-profile-files" => scaffold_and_list_manage_profile_files(rig)
    "apply-writes-dns-and-proxies-once-per-network" => apply_writes_dns_and_proxies_once_per_network(rig)
    "apply-resets-empty-dns-and-both-proxies-and-reports-missing-profiles" => apply_resets_empty_dns_and_both_proxies_and_reports_missing_profiles(rig)
    "install-writes-and-loads-the-launch-agent-and-uninstall-removes-it" => install_writes_and_loads_the_launch_agent_and_uninstall_removes_it(rig)
    "refused-settings-are-not-recorded-as-applied" => refused_settings_are_not_recorded_as_applied(rig)
    "the-agent-leaves-a-refused-profile-alone-for-a-while" => the_agent_leaves_a_refused_profile_alone_for_a_while(rig)
    "the-agent-logs-a-problem-once-per-visit" => the_agent_logs_a_problem_once_per_visit(rig)
    "networks-with-similar-names-keep-their-own-settings" => networks_with_similar_names_keep_their_own_settings(rig)
    "install-reports-an-agent-that-does-not-load" => install_reports_an_agent_that_does_not_load(rig)
    "help-and-usage-errors-use-distinct-exit-codes" => help_and_usage_errors_use_distinct_exit_codes(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "bench-records-every-metric-in-order",
  "bench-raw-log-keeps-sections-scan-lines-and-the-last-forty-events",
  "bench-skips-ipv6-without-a-global-address-and-uses-the-env-ssid",
  "summary-and-compare-render-recorded-metrics",
  "missing-metrics-fail-with-the-bench-command",
  "detect-reports-the-ssid-gateway-and-profile-path",
  "scaffold-and-list-manage-profile-files",
  "apply-writes-dns-and-proxies-once-per-network",
  "apply-resets-empty-dns-and-both-proxies-and-reports-missing-profiles",
  "install-writes-and-loads-the-launch-agent-and-uninstall-removes-it",
  "refused-settings-are-not-recorded-as-applied",
  "the-agent-leaves-a-refused-profile-alone-for-a-while",
  "the-agent-logs-a-problem-once-per-visit",
  "networks-with-similar-names-keep-their-own-settings",
  "install-reports-an-agent-that-does-not-load",
  "help-and-usage-errors-use-distinct-exit-codes",
]}
let platform = run.text uname -s
if platform.trim() != "Darwin" {
  print "SKIP the wifi tool drives macOS commands"
  exit 0
}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
