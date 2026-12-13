##! Snapshot, promote, diff, apply and roll back selected macOS user preferences through the defaults tool.

use macos_args
use plist

const FORMAT_VERSION = 1
const GLOBAL_DOMAIN = "-g"
const BLOB_LIMIT = 1000000

## The text that replaces redacted values.
export const REDACTED = "<redacted>"

const DROP_DOMAINS = [
  "ContextStoreAgent",
  "MiniLauncher",
  "MobileMeAccounts",
  "TokenBucketRateLimiter",
  "ai.perplexity.macv3",
  "com.apple.AOSKit.RegInfo",
  "com.apple.AOSPushRelay.TopicInfo",
  "com.apple.AMPLibraryAgent",
  "com.apple.AppleMediaServices",
  "com.apple.AppleMediaServices.notbackedup",
  "com.apple.AOSKit",
  "com.apple.AuthKit",
  "com.apple.AuthKit.AgeRangeSettingsCache",
  "com.apple.AuthKitUI.AKAuthorizationRemoteViewService",
  "com.apple.CallHistorySyncHelper",
  "com.apple.CloudSubscriptionFeatures.cache",
  "com.apple.ManagedClient",
  "com.apple.QuickLookDaemon",
  "com.apple.SafariBookmarksSyncAgent",
  "com.apple.SafariCloudHistoryPushAgent",
  "com.apple.ServicesMenu.Services",
  "com.apple.StocksKitService",
  "com.apple.accountsd",
  "com.apple.accounts.suggestions",
  "com.apple.amp.mediasharingd",
  "com.apple.amsaccountsd",
  "com.apple.amsengagementd",
  "com.apple.appleaccount",
  "com.apple.appleaccount.informationcache",
  "com.apple.appleaccountd",
  "com.apple.appstorecomponentsd",
  "com.apple.appstored",
  "com.apple.assistant.support",
  "com.apple.bird",
  "com.apple.cloud.quota",
  "com.apple.cmfsyncagent",
  "com.apple.commerce.knownclients",
  "com.apple.commcenter.csidata",
  "com.apple.configurationprofiles.user",
  "com.apple.controlcenter.bentoboxes",
  "com.apple.controlcenter.displayablemenuextras",
  "com.apple.facetime.bag",
  "com.apple.facetimemessagestored",
  "com.apple.filevault",
  "com.apple.iCloudNotificationAgent",
  "com.apple.icloud.findmydeviced.findmydevice-user-agent",
  "com.apple.icloud.searchpartyuseragent",
  "com.apple.icloudmailagent",
  "com.apple.identityservicesd",
  "com.apple.ids",
  "com.apple.ids.deviceproperties",
  "com.apple.ids.subservices",
  "com.apple.imessage.bag",
  "com.apple.imservice.SMS",
  "com.apple.imservice.ids.FaceTime",
  "com.apple.imservice.ids.iMessage",
  "com.apple.itunescloud",
  "com.apple.itunescloud.daemon",
  "com.apple.itunescloudd",
  "com.apple.itunesstored",
  "com.apple.messages.nicknames",
  "com.apple.metrickitd",
  "com.apple.networkserviceproxy",
  "com.apple.photos.shareddefaults",
  "com.apple.protectedcloudstorage.protectedcloudkeysyncing",
  "com.apple.rapport",
  "com.apple.security.cloudkeychainproxy3.keysToRegister",
  "com.apple.security.sosaccount",
  "com.apple.seserviced",
  "com.apple.settings.storage",
  "com.apple.sharingd",
  "com.apple.spotlightknowledged.pipeline",
  "com.apple.suggestions",
  "com.apple.systemsettings.extensions",
  "com.apple.xpc.activity2",
  "com.openai.sky.CUAService",
  "io.tailscale.ipn.macsys",
  "systemgroup.com.apple.icloud.searchpartyd.sharedsettings",
]

const DROP_KEYS = [
  "AAAccountFullName",
  "AMSMetricsIdentifierUserRecordName",
  "AppleIDAgentMetaInfo",
  "ArcadeDeviceGUID",
  "ArcadeDeviceID",
  "ArcadePayoutDeviceID",
  "DSID",
  "ICDefaultsKeyAuthServiceClientTokenCache",
  "IRServiceToken",
  "KeyAccountUUID",
  "LastSelectedDisplayUUID",
  "LocalDeviceID",
  "StreamID",
  "SyncBackupPeerIDs",
  "SyncPeerIDs",
  "dsid",
  "familySyncedName",
  "iCloudPhotoLibraryHasBeenEnabledAccountIdentifiers",
  "lastComputerName",
  "lastRegAllTime",
  "pref:200:Machine Preferences",
  "sessionUUID",
  "shared-library-id",
  "shared-library-machine-id",
  "shared-library-name",
]

const DROP_KEY_SUBSTRINGS = [
  "accountidentifier", "appleid", "bootsessionuuid", "dsid", "fullname",
  "phonenumber", "phone_number", "primaryemail", "serialnumber",
]
const DROP_KEY_SUFFIXES = ["Token", "token", "Secret", "secret", "Password", "password", "Credential", "credential"]
const DROP_KEY_EXACT_CASEFOLD = [
  "apikey", "api_key", "accesstoken", "access_token",
  "refreshtoken", "refresh_token", "bearertoken", "bearer_token",
]
const ID_KEY_TAGS = ["icloud", "account", "dsid", "aoskit", "migration"]

const EMAIL_RE = rx"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"
const JWT_RE = rx"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"

const QUIT_SCRIPT = """on run argv
set bundleID to item 1 of argv
if application id bundleID is running then
    tell application id bundleID to quit
    return "running"
end if
return "stopped"
end run"""

## The defaults scope a preference is read from.
export enum Scope { ScopeUser, ScopeHost }

## How a preference path differs between two values.
export enum Mark { MarkAdded, MarkRemoved, MarkChanged, MarkUnmanaged }

## The verb that update_domains reports for changed paths.
export enum Action { ActionSet, ActionRestored }

## The host a command runs on.
export enum Platform { Darwin, Elsewhere }

enum Label {
  LabelDiff(Mark),
  LabelApplied(Action),
  LabelRemoved,
  LabelWouldSet,
  LabelWouldRestore,
  LabelWouldRemove,
}

enum Answer { AppRunning, AppStopped }

## One preference path that differs.
export type Diff = {mark: Mark, trail: List[Str]}

## The merged contents to import for a domain and the paths that change.
export type Plan = {domain: Str, values: Map[plist.Value], diffs: List[Diff]}

## What a saved rollback recorded for one key.
export type Previous = {present: Bool, saved: plist.Value?}

## The captured result of a command line: exit status and the two output streams.
export type Outcome = {code: Int, stdout: Str, stderr: Str}

type Span = {start: Int, end: Int}

type Phase = {lines: List[Str], stopped: List[Str], failure: Str?}

## A DOMAIN:KEY pair chosen for promotion.
export type Selection = {domain: Str, key: Str}

## An update that failed after writing some output; lines holds what was reported before the failure.
export error UpdateError = UpdateFailed(message: Str, lines: List[Str])

pure scope_name(scope: Scope) -> Str {
  match scope {
    ScopeUser => "user"
    ScopeHost => "currentHost"
  }
}

pure mark_symbol(mark: Mark) -> Str {
  match mark {
    MarkAdded => "+"
    MarkRemoved => "-"
    MarkChanged => "~"
    MarkUnmanaged => "!"
  }
}

pure action_word(action: Action) -> Str {
  match action {
    ActionSet => "set"
    ActionRestored => "restored"
  }
}

pure label_text(label: Label) -> Str {
  match label {
    LabelDiff(mark) => mark_symbol(mark)
    LabelApplied(action) => action_word(action)
    LabelRemoved => "removed"
    LabelWouldSet => "would set"
    LabelWouldRestore => "would restore"
    LabelWouldRemove => "would remove"
  }
}

pure lookup(entries: Map[plist.Value], key: Str) -> plist.Value? {
  match entries.get(key) {
    Ok(found) => found
    Err(_) => null
  }
}

pure dict_of(value: plist.Value?) -> Map[plist.Value]? {
  if value == null { return null }
  if let plist.Dict(entries) = value ?? plist.Flag(false) { entries } else { null }
}

pure flag_of(value: plist.Value?) -> Bool? {
  if value == null { return null }
  if let plist.Flag(state) = value ?? plist.Flag(false) { state } else { null }
}

pure unique(items: List[Str]) -> List[Str] {
  var seen: List[Str] = []
  for item in items {
    if !(item in seen) { seen += [item] }
  }
  seen
}

pure merge_keys(left: List[Str], right: List[Str]) -> List[Str] {
  unique(left + right) |> sort()
}

proc run_defaults(scope: Scope, arguments: List[Str], input: Bytes?) -> Result[Bytes, Error] {
  let argv = (if scope == ScopeHost { ["-currentHost"] } else { [] }) + arguments
  let result = if input == null {
    run.capture --bytes defaults @argv
  } else {
    let staging = fs.tempdir()?
    let stdin_path = fp"{staging.host_path()?.display()}/input.plist"
    stdin_path.write(input ?? b"", 384)?
    run.capture --bytes defaults @argv < $stdin_path
  }
  if !result.status.ok {
    let detail = (result.stderr.utf8() ?? "").trim()
    fail f"defaults {arguments.join(" ")} failed: {detail}"
  }
  Ok(result.stdout)
}

## The defaults domains of a scope, with the global domain first.
export proc domains(scope: Scope) -> Result[List[Str], Error] {
  let output = run_defaults(scope, ["domains"], null)?.utf8()?
  var found: List[Str] = []
  for item in output.split(",") {
    let name = item.trim()
    if !name.is_empty() and name != "NSGlobalDomain" and name != GLOBAL_DOMAIN { found += [name] }
  }
  Ok([GLOBAL_DOMAIN] + (unique(found) |> sort()))
}

## Export one defaults domain as a dictionary.
export proc export_domain(scope: Scope, domain: Str) -> Result[Map[plist.Value], Error] {
  let content = run_defaults(scope, ["export", domain, "-"], null)?
  match plist.loads(content)? {
    plist.Dict(entries) => Ok(entries)
    else => { fail f"defaults exported a non-dictionary domain: {domain}" }
  }
}

proc capture_scope(scope: Scope) -> Result[plist.Value, Error] {
  var captured: Map[plist.Value] = {}
  for domain in domains(scope)? {
    captured = captured.set(domain, plist.Dict(export_domain(scope, domain)?))
  }
  Ok(plist.Dict(captured))
}

pure lower_ascii_key(key: Str) -> Str {
  key.lower().replace("-", with: "_").replace(".", with: "_")
}

## Whether a preference key names a credential, token or personal identifier.
export pure sensitive_key(key: Str) -> Bool {
  if key in DROP_KEYS { return true }
  let folded = lower_ascii_key(key)
  if folded in DROP_KEY_EXACT_CASEFOLD { return true }
  for part in DROP_KEY_SUBSTRINGS {
    if part in folded { return true }
  }
  for suffix in DROP_KEY_SUFFIXES {
    if key.ends_with(suffix) { return true }
  }
  false
}

pure digit_at(text: Str, index: Int) -> Bool {
  let byte = text.byte_at(index) ?? 0
  byte >= 48 and byte <= 57
}

pure digits_at(text: Str, index: Int, count: Int) -> Bool {
  for offset in range(count) {
    if !digit_at(text, index + offset) { return false }
  }
  true
}

pure separator_at(text: Str, index: Int) -> Bool {
  let byte = text.byte_at(index) ?? 0
  byte == 45 or byte == 46 or byte == 32
}

pure byte_is(text: Str, index: Int, expected: Int) -> Bool {
  (text.byte_at(index) ?? -1) == expected
}

pure phone_tail(text: Str, start: Int) -> Int {
  var at = start
  if byte_is(text, at, 40) { at += 1 }
  if !digits_at(text, at, 3) { return -1 }
  at += 3
  if byte_is(text, at, 41) { at += 1 }
  if separator_at(text, at) { at += 1 }
  if !digits_at(text, at, 3) { return -1 }
  at += 3
  if separator_at(text, at) { at += 1 }
  if !digits_at(text, at, 4) { return -1 }
  at += 4
  if digit_at(text, at) { return -1 }
  at
}

pure phone_end(text: Str, start: Int) -> Int {
  var at = start
  if byte_is(text, at, 43) { at += 1 }
  if byte_is(text, at, 49) {
    at += 1
    if separator_at(text, at) { at += 1 }
    let end = phone_tail(text, at)
    if end >= 0 { return end }
  }
  phone_tail(text, start)
}

pure phone_spans(text: Str) -> List[Span] {
  var spans: List[Span] = []
  var at = 0
  let length = text.byte_len()
  while at < length {
    let byte = text.byte_at(at) ?? 0
    let starts = (byte >= 48 and byte <= 57) or byte == 43 or byte == 40
    if starts and !digit_at(text, at - 1) {
      let end = phone_end(text, at)
      if end >= 0 {
        spans += [Span(start: at, end: end)]
        at = end
        continue
      }
    }
    at += 1
  }
  spans
}

pure redact_phones(text: Str) -> Str {
  var parts: List[Str] = []
  var last = 0
  for span in phone_spans(text) {
    parts += [text.byte_slice(last, span.start - last), REDACTED]
    last = span.end
  }
  parts += [text.byte_slice(last)]
  parts.join("")
}

pure phone_context(text: Str) -> Bool {
  "+" in text or "(" in text or text.split("-").len() + text.split(" ").len() - 2 >= 2
}

## Redact JWTs, e-mail addresses and phone-like numbers in a string.
export pure redact_text(text: Str) -> Str {
  var changed = EMAIL_RE.replace(JWT_RE.replace(text, with: REDACTED), with: REDACTED)
  if !phone_spans(text).is_empty() and phone_context(text) { changed = redact_phones(changed) }
  changed
}

pure scrub_blob(value: Bytes) -> Bytes {
  if value.len() > BLOB_LIMIT { return value }
  match value.utf8() {
    Ok(text) => {
      let redacted = redact_text(text)
      if redacted == text { value } else { bytes.from_text(redacted) }
    }
    Err(_) => value
  }
}

pure has_identifier_run(key: Str) -> Bool {
  var run_length = 0
  for index in range(key.byte_len() + 1) {
    if digit_at(key, index) {
      run_length += 1
    } else {
      if run_length >= 10 and run_length <= 12 { return true }
      run_length = 0
    }
  }
  false
}

## Whether a dictionary entry with this key is dropped from a snapshot.
export pure sensitive_key_name(key: Str) -> Bool {
  if sensitive_key(key) { return true }
  if has_identifier_run(key) {
    let folded = key.lower()
    for tag in ID_KEY_TAGS {
      if tag in folded { return true }
    }
  }
  false
}

## Redact sensitive strings and drop sensitive keys throughout a preference value.
export pure scrub_value(value: plist.Value) -> plist.Value {
  match value {
    plist.Dict(entries) => {
      var cleaned: Map[plist.Value] = {}
      for {key, value: child} in entries {
        if !sensitive_key_name(key) { cleaned = cleaned.set(key, scrub_value(child)) }
      }
      plist.Dict(cleaned)
    }
    plist.Array(items) => plist.Array([scrub_value(item) for item in items])
    plist.Text(text) => plist.Text(redact_text(text))
    plist.Blob(data) => plist.Blob(scrub_blob(data))
    else => value
  }
}

## Drop sensitive domains and keys from both scopes of a snapshot.
export pure scrub_snapshot(value: Map[plist.Value]) -> Map[plist.Value] {
  var cleaned = value
  for scope in [ScopeUser, ScopeHost] {
    let name = scope_name(scope)
    let found = dict_of(lookup(value, name))
    if found != null {
      var kept: Map[plist.Value] = {}
      for {key: domain, value: settings} in found ?? {} {
        if !(domain in DROP_DOMAINS) { kept = kept.set(domain, scrub_value(settings)) }
      }
      cleaned = cleaned.set(name, plist.Dict(kept))
    }
  }
  cleaned
}

proc sw_vers(flag: Str) -> Result[Str, Error] {
  let result = run.capture --text sw_vers $flag
  if !result.status.ok {
    fail f"Command '['sw_vers', '{flag}']' returned non-zero exit status {result.status.exit_code() ?? 1}."
  }
  Ok(result.stdout.trim())
}

## Capture and scrub the user and current-host preferences of this Mac.
export proc snapshot() -> Result[Map[plist.Value], Error] {
  let version = sw_vers("-productVersion")?
  let build = sw_vers("-buildVersion")?
  let user_domains = capture_scope(ScopeUser)?
  let current_host = capture_scope(ScopeHost)?
  let captured_at = time.format(time.now() * 1000000, "%Y-%m-%dT%H:%M:%SZ", true)?
  Ok(scrub_snapshot({
    formatVersion: plist.Integer(FORMAT_VERSION),
    capturedAt: plist.Date(captured_at),
    macOSVersion: plist.Text(version),
    macOSBuild: plist.Text(build),
    user: user_domains,
    currentHost: current_host,
  }))
}

proc read_plist_file(target: Path) -> Result[plist.Value, Error] {
  plist.loads(target.read_bytes()?)
}

## Read a property list file that must hold a dictionary.
export proc load_plist(target: Path, description: Str) -> Result[Map[plist.Value], Error] {
  let loaded = read_plist_file(target)
  match loaded {
    Err(failure) => { fail f"cannot read {description} {target.display()}: {failure.message}" }
    Ok(plist.Dict(entries)) => Ok(entries)
    Ok(_) => { fail f"{description} must contain a plist dictionary: {target.display()}" }
  }
}

proc is_directory(target: Path) -> Bool {
  match fs.stat(target, true) {
    Ok(info) => info.kind == "dir"
    Err(_) => false
  }
}

proc stage_plist(target: Path, content: Bytes, mode: Int, replace: Bool) -> Result[Unit, Error] {
  let temporary = fs.temp_sibling(target)?
  errdefer { let _ = temporary.remove() }
  temporary.write(content, mode)?
  temporary.chmod(mode)?
  fs.fsync(temporary)?
  if replace {
    temporary.rename(to: target, overwrite: true)?
  } else {
    fs.link(temporary, target)?
    temporary.remove()?
  }
  Ok()
}

## Write a dictionary as an XML property list: never through a symlink, atomically, and without replacing an existing file when replace is false.
export proc write_plist(target: Path, value: Map[plist.Value], mode: Int, replace: Bool) -> Result[Unit, Error] {
  if target.is_symlink() ?? false { fail f"refusing to replace symlink: {target.display()}" }
  let parent = if target.parent().display().is_empty() { p"." } else { target.parent() }
  if !is_directory(parent) { fail f"parent directory does not exist: {parent.display()}" }
  stage_plist(target, plist.dumps(plist.Dict(value))?, mode, replace)
}

pure format_supported(value: Map[plist.Value]) -> Bool {
  lookup(value, "formatVersion") == plist.Integer(FORMAT_VERSION)
}

## Check a snapshot's format version and that both scopes hold dictionaries of dictionaries.
export proc validate_snapshot(value: Map[plist.Value]) -> Result[Map[plist.Value], Error] {
  if !format_supported(value) { fail "unsupported snapshot format" }
  for scope in [ScopeUser, ScopeHost] {
    let name = scope_name(scope)
    let found = dict_of(lookup(value, name))
    if found == null { fail f"snapshot is missing the {name} domains" }
    for {key: _, value: settings} in found ?? {} {
      if dict_of(settings) == null { fail f"invalid {name} preference domain" }
    }
  }
  Ok(value)
}

## Check a manifest and return its preference domains.
export proc validate_manifest(value: Map[plist.Value]) -> Result[Map[Map[plist.Value]], Error] {
  if !format_supported(value) { fail "unsupported manifest format" }
  let selected = dict_of(lookup(value, "domains"))
  if selected == null or (selected ?? {}).is_empty() { fail "manifest must contain at least one preference domain" }
  var domains_found: Map[Map[plist.Value]] = {}
  for {key: domain, value: settings} in selected ?? {} {
    let entries = dict_of(settings)
    if entries == null { fail "manifest domains must map names to preference dictionaries" }
    domains_found = domains_found.set(domain, entries ?? {})
  }
  let _ = plist.dumps(plist.Dict(value))?
  Ok(domains_found)
}

proc validate_previous(previous: plist.Value?) -> Result[Previous, Error] {
  let entries = dict_of(previous)
  if entries == null { fail "invalid rollback preference" }
  let found = entries ?? {}
  let present = lookup(found, "present")
  let state = flag_of(present)
  if state == null { fail "rollback preference must record whether its key existed" }
  let flag = state ?? false
  if flag and !("value" in found) { fail "rollback preference is missing its saved value" }
  Ok(Previous(present: flag, saved: lookup(found, "value")))
}

## Check a rollback file and return the saved keys per domain.
export proc validate_rollback(value: Map[plist.Value]) -> Result[Map[Map[Previous]], Error] {
  if !format_supported(value) { fail "unsupported rollback format" }
  if lookup(value, "kind") != plist.Text("rollback") { fail "file is not a rollback" }
  let saved = dict_of(lookup(value, "domains"))
  if saved == null { fail "rollback domains must be a dictionary" }
  var result: Map[Map[Previous]] = {}
  for {key: domain, value: keys} in saved ?? {} {
    let key_entries = dict_of(keys)
    if key_entries == null { fail "rollback domains must map names to preference dictionaries" }
    var restored: Map[Previous] = {}
    for {key: name, value: previous} in key_entries ?? {} {
      restored = restored.set(name, validate_previous(previous)?)
    }
    result = result.set(domain, restored)
  }
  let _ = plist.dumps(plist.Dict(value))?
  Ok(result)
}

## Split DOMAIN:KEY at its first colon.
export proc parse_selection(selection: Str) -> Result[Selection, Error] {
  let colon = selection.find(":")
  if colon == null or colon == 0 or colon == selection.byte_len() - 1 {
    fail f"selection must be DOMAIN:KEY: {selection}"
  }
  let at = colon ?? 0
  Ok(Selection(domain: selection.byte_slice(0, at), key: selection.byte_slice(at + 1)))
}

pure with_domain(selected: Map[plist.Value], domain: Str, key: Str, value: plist.Value) -> Map[plist.Value] {
  let existing = dict_of(lookup(selected, domain)) ?? {}
  selected.set(domain, plist.Dict(existing.set(key, value)))
}

## Copy selected user preferences from a snapshot into a manifest, creating the manifest or adding to it.
export proc promote(snapshot_path: Path, manifest_path: Path, selections: List[Str]) -> Result[Unit, Error] {
  let captured = validate_snapshot(load_plist(snapshot_path, "snapshot")?)?
  var manifest: Map[plist.Value] = {formatVersion: plist.Integer(FORMAT_VERSION), domains: plist.Dict({})}
  if manifest_path.exists()? {
    manifest = load_plist(manifest_path, "manifest")?
    let _ = validate_manifest(manifest)?
  }
  var selected = dict_of(lookup(manifest, "domains")) ?? {}
  let user_domains = dict_of(lookup(captured, "user")) ?? {}
  for raw_selection in selections {
    let choice = parse_selection(raw_selection)?
    let settings = dict_of(lookup(user_domains, choice.domain)) ?? {}
    let value = lookup(settings, choice.key)
    if value == null { fail f"snapshot has no user preference {choice.domain}:{choice.key}" }
    selected = with_domain(selected, choice.domain, choice.key, value ?? plist.Flag(false))
  }
  manifest = manifest.set("domains", plist.Dict(selected))
  let _ = validate_manifest(manifest)?
  write_plist(manifest_path, manifest, 420, true)
}

## Merge wanted values over current ones, keeping unmanaged keys at every dictionary level.
export pure merge_preferences(current: Map[plist.Value], wanted: Map[plist.Value]) -> Map[plist.Value] {
  var merged = current
  for {key, value} in wanted {
    let existing = dict_of(lookup(current, key))
    let incoming = dict_of(value)
    if existing != null and incoming != null {
      merged = merged.set(key, plist.Dict(merge_preferences(existing ?? {}, incoming ?? {})))
    } else {
      merged = merged.set(key, value)
    }
  }
  merged
}

## Whether two preference values have the same plist type and contents.
export pure values_equal(left: plist.Value, right: plist.Value) -> Bool {
  left == right
}

pure leaf_difference(before: plist.Value, after: plist.Value, prefix: List[Str]) -> List[Diff] {
  if values_equal(before, after) { [] } else { [Diff(mark: MarkChanged, trail: prefix)] }
}

proc dict_differences(before: Map[plist.Value], after: Map[plist.Value], prefix: List[Str]) -> List[Diff] {
  var paths: List[Diff] = []
  for key in merge_keys(before.keys(), after.keys()) {
    let trail = prefix + [key]
    if !(key in before) {
      paths += [Diff(mark: MarkAdded, trail: trail)]
    } else if !(key in after) {
      paths += [Diff(mark: MarkRemoved, trail: trail)]
    } else {
      let nested: List[Diff] = preference_differences(lookup(before, key) ?? plist.Flag(false), lookup(after, key) ?? plist.Flag(false), trail)
      paths += nested
    }
  }
  paths
}

## Paths at which two preference values differ: added, removed or changed.
export proc preference_differences(before: plist.Value, after: plist.Value, prefix: List[Str]) -> List[Diff] {
  let old = dict_of(before)
  let new = dict_of(after)
  if old != null and new != null { dict_differences(old ?? {}, new ?? {}, prefix) } else { leaf_difference(before, after, prefix) }
}

## Paths where a managed preference is missing from, or differs from, the current values.
export proc managed_differences(wanted: Map[plist.Value], current: Map[plist.Value], prefix: List[Str]) -> List[Diff] {
  var paths: List[Diff] = []
  for {key, value} in wanted {
    let trail = prefix + [key]
    let live = lookup(current, key)
    let wanted_dict = dict_of(value)
    let live_dict = dict_of(live)
    if live == null {
      paths += [Diff(mark: MarkUnmanaged, trail: trail)]
    } else if wanted_dict != null and live_dict != null {
      let nested: List[Diff] = managed_differences(wanted_dict ?? {}, live_dict ?? {}, trail)
      paths += nested
    } else if !values_equal(value, live ?? plist.Flag(false)) {
      paths += [Diff(mark: MarkChanged, trail: trail)]
    }
  }
  paths
}

pure show_change(label: Label, scope: Scope, domain: Str, trail: List[Str]) -> Str {
  let encoded = [part.replace("~", with: "~0").replace("/", with: "~1") for part in trail].join("/")
  f"{label_text(label)} {scope_name(scope)} {domain}/{encoded}"
}

pure answer_of(text: Str) -> Answer? {
  match text {
    "running" => AppRunning
    "stopped" => AppStopped
    else => null
  }
}

## Quit an application if it is running, reporting whether it was.
export proc quit_app_if_running(bundle_id: Str) -> Result[Bool, Error] {
  let result = run.capture --text osascript -e $QUIT_SCRIPT $bundle_id
  if !result.status.ok { fail f"could not quit {bundle_id}: {result.stderr.trim()}" }
  let reply = result.stdout.trim()
  let answer = answer_of(reply)
  if answer == null { fail f"unexpected response while checking {bundle_id}: {reply}" }
  Ok(answer == AppRunning)
}

## Reopen an application by bundle identifier.
export proc open_app(bundle_id: Str) -> Result[Unit, Error] {
  let result = run.capture --text open -b $bundle_id
  if !result.status.ok { fail f"could not reopen {bundle_id}: {result.stderr.trim()}" }
  Ok()
}

proc import_plan(plan: Plan, action: Action) -> Result[List[Str], Error] {
  let content = plist.dumps(plist.Dict(plan.values))?
  let _ = run_defaults(ScopeUser, ["import", plan.domain, "-"], content)?
  let actual = export_domain(ScopeUser, plan.domain)?
  if !values_equal(plist.Dict(actual), plist.Dict(plan.values)) {
    fail f"verification failed after {action_word(action)} {plan.domain}"
  }
  var lines: List[Str] = []
  for change in plan.diffs {
    let label = if change.mark == MarkRemoved { LabelRemoved } else { LabelApplied(action) }
    lines += [show_change(label, ScopeUser, plan.domain, change.trail)]
  }
  Ok(lines)
}

proc import_phase(plans: List[Plan], restart_apps: List[Str], action: Action) -> Phase {
  var lines: List[Str] = []
  var stopped: List[Str] = []
  var failure: Str? = null
  for bundle_id in unique(restart_apps) {
    if failure == null {
      match quit_app_if_running(bundle_id) {
        Ok(was_running) => {
          if was_running { stopped += [bundle_id] }
        }
        Err(problem) => failure = problem.message
      }
    }
  }
  for plan in plans {
    if failure == null {
      match import_plan(plan, action) {
        Ok(reported) => lines += reported
        Err(problem) => failure = problem.message
      }
    }
  }
  Phase(lines: lines, stopped: stopped, failure: failure)
}

## Import merged domains, verify each by exporting it again, and reopen the applications that were quit.
export proc update_domains(plans: List[Plan], restart_apps: List[Str], action: Action) -> Result[List[Str], Error] {
  let phase = import_phase(plans, restart_apps, action)
  var restart_failures: List[Str] = []
  for index in range(phase.stopped.len()) {
    let bundle_id = phase.stopped[phase.stopped.len() - 1 - index]
    match open_app(bundle_id) {
      Ok(_) => {}
      Err(problem) => restart_failures += [f"{bundle_id}: {problem.message}"]
    }
  }
  let restarted = restart_failures.join("; ")
  if phase.failure != null {
    let message = if restart_failures.is_empty() { phase.failure ?? "" } else { f"{phase.failure ?? ""}; app restart failed: {restarted}" }
    return Err(UpdateError.UpdateFailed(message: message, lines: phase.lines))
  }
  if !restart_failures.is_empty() {
    return Err(UpdateError.UpdateFailed(message: f"app restart failed: {restarted}", lines: phase.lines))
  }
  Ok(phase.lines)
}

pure snapshot_domains(value: Map[plist.Value], scope: Scope) -> Map[plist.Value] {
  dict_of(lookup(value, scope_name(scope))) ?? {}
}

## Report the preference differences between two snapshots.
export proc compare_snapshots(before_path: Path, after_path: Path) -> Result[List[Str], Error] {
  let before = validate_snapshot(load_plist(before_path, "snapshot")?)?
  let after = validate_snapshot(load_plist(after_path, "snapshot")?)?
  var lines: List[Str] = []
  for scope in [ScopeUser, ScopeHost] {
    let old_domains = snapshot_domains(before, scope)
    let new_domains = snapshot_domains(after, scope)
    for domain in merge_keys(old_domains.keys(), new_domains.keys()) {
      let old = lookup(old_domains, domain) ?? plist.Dict({})
      let new = lookup(new_domains, domain) ?? plist.Dict({})
      for change in preference_differences(old, new, []) {
        lines += [show_change(LabelDiff(change.mark), scope, domain, change.trail)]
      }
    }
  }
  if lines.is_empty() { lines = ["No preference changes."] }
  Ok(lines)
}

proc read_live_domain(domain: Str, known: List[Str]) -> Result[Map[plist.Value], Error] {
  if domain != GLOBAL_DOMAIN and !(domain in known) { return Ok({}) }
  export_domain(ScopeUser, domain)
}

## Report where the managed preferences of a manifest differ from the live ones.
export proc compare_live(manifest_path: Path) -> Result[List[Str], Error] {
  let manifest = validate_manifest(load_plist(manifest_path, "manifest")?)?
  let known = domains(ScopeUser)?
  var lines: List[Str] = []
  for {key: domain, value: wanted} in manifest {
    let current = read_live_domain(domain, known)?
    for change in managed_differences(wanted, current, []) {
      lines += [show_change(LabelDiff(change.mark), ScopeUser, domain, change.trail)]
    }
  }
  if lines.is_empty() { lines = ["Managed preferences match."] }
  Ok(lines)
}

pure restart_notices(plans: List[Plan], restart_apps: List[Str]) -> List[Str] {
  if plans.is_empty() { return [] }
  [f"would restart {bundle_id} if running" for bundle_id in unique(restart_apps)]
}

## Merge a manifest into the live preferences, optionally saving a rollback first; a dry run only reports.
export proc apply_manifest(manifest_path: Path, dry_run: Bool, backup_path: Path?, restart_apps: List[Str]) -> Result[List[Str], Error] {
  let manifest = validate_manifest(load_plist(manifest_path, "manifest")?)?
  let known = domains(ScopeUser)?
  var plans: List[Plan] = []
  var previous_values: Map[plist.Value] = {}
  for {key: domain, value: wanted} in manifest {
    let current = read_live_domain(domain, known)?
    let merged = merge_preferences(current, wanted)
    let diffs = preference_differences(plist.Dict(current), plist.Dict(merged), [])
    if !diffs.is_empty() {
      plans += [Plan(domain: domain, values: merged, diffs: diffs)]
      var saved: Map[plist.Value] = {}
      for managed in managed_differences(wanted, current, []) {
        let name = managed.trail[0]
        let old = lookup(current, name)
        saved = saved.set(name, if old == null { plist.Dict({present: plist.Flag(false)}) } else { plist.Dict({present: plist.Flag(true), value: old ?? plist.Flag(false)}) })
      }
      previous_values = previous_values.set(domain, plist.Dict(saved))
    }
  }
  var lines: List[Str] = []
  if dry_run {
    for plan in plans {
      for change in plan.diffs { lines += [show_change(LabelWouldSet, ScopeUser, plan.domain, change.trail)] }
    }
    if backup_path != null { lines += [f"would save rollback to {(backup_path ?? p"").display()}"] }
    lines += restart_notices(plans, restart_apps)
    if plans.is_empty() { lines += ["Managed preferences already match."] }
    return Ok(lines)
  }
  if backup_path != null {
    write_plist(backup_path ?? p"", {
      formatVersion: plist.Integer(FORMAT_VERSION),
      kind: plist.Text("rollback"),
      domains: plist.Dict(previous_values),
    }, 384, false)?
  }
  lines = update_domains(plans, restart_apps, ActionSet)?
  if plans.is_empty() { lines += ["Managed preferences already match."] }
  Ok(lines)
}

## Restore the keys saved by apply --backup, reporting only what would change in a dry run.
export proc rollback(backup_path: Path, dry_run: Bool, restart_apps: List[Str]) -> Result[List[Str], Error] {
  let saved = validate_rollback(load_plist(backup_path, "rollback")?)?
  let known = domains(ScopeUser)?
  var plans: List[Plan] = []
  for {key: domain, value: keys} in saved {
    let current = read_live_domain(domain, known)?
    var restored = current
    for {key: name, value: previous} in keys {
      if previous.present { restored = restored.set(name, previous.saved ?? plist.Flag(false)) } else { restored = restored.remove(name) }
    }
    let diffs = preference_differences(plist.Dict(current), plist.Dict(restored), [])
    if !diffs.is_empty() { plans += [Plan(domain: domain, values: restored, diffs: diffs)] }
  }
  var lines: List[Str] = []
  if dry_run {
    for plan in plans {
      for change in plan.diffs {
        lines += [show_change(if change.mark == MarkRemoved { LabelWouldRemove } else { LabelWouldRestore }, ScopeUser, plan.domain, change.trail)]
      }
    }
    lines += restart_notices(plans, restart_apps)
    if plans.is_empty() { lines += ["Preferences already match the rollback."] }
    return Ok(lines)
  }
  lines = update_domains(plans, restart_apps, ActionRestored)?
  if plans.is_empty() { lines += ["Preferences already match the rollback."] }
  Ok(lines)
}

proc execute(request: macos_args.Request) -> Result[List[Str], Error] {
  match request {
    macos_args.TakeSnapshot(found) => {
      write_plist(found.output, snapshot()?, 384, true)?
      Ok([f"Wrote private snapshot to {found.output.display()}"])
    }
    macos_args.PromoteKeys(found) => {
      promote(found.snapshot, found.manifest, found.selections)?
      Ok([f"Updated manifest {found.manifest.display()}"])
    }
    macos_args.DiffLive(manifest) => compare_live(manifest)
    macos_args.DiffSnapshots(pair) => compare_snapshots(pair.before, pair.after)
    macos_args.ApplyManifest(found) => apply_manifest(found.manifest, found.dry_run, found.backup, found.restart)
    macos_args.RollbackBackup(found) => rollback(found.backup, found.dry_run, found.restart)
    macos_args.LeanRequest => Ok([])
  }
}

pure lines_text(lines: List[Str]) -> Str {
  lines.join("\n") + (if lines.is_empty() { "" } else { "\n" })
}

## Run the preference commands of macos and return the exit status and output instead of printing it.
export proc run_cli(argv: List[Str], platform: Platform) -> Outcome {
  match macos_args.parse(argv) {
    macos_args.Help(text) => Outcome(code: 0, stdout: text, stderr: "")
    macos_args.Usage(text) => Outcome(code: 2, stdout: "", stderr: text)
    macos_args.Run(request) => {
      if platform != Darwin { return Outcome(code: 2, stdout: "", stderr: "macos requires macOS\n") }
      match execute(request) {
        Ok(lines) => Outcome(code: 0, stdout: lines_text(lines), stderr: "")
        Err(UpdateError.UpdateFailed {message: message, lines: reported}) => Outcome(code: 1, stdout: lines_text(reported), stderr: f"macos: {message}\n")
        Err(problem) => Outcome(code: 1, stdout: "", stderr: f"macos: {problem.message}\n")
      }
    }
  }
}
