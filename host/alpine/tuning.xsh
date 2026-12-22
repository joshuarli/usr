##! Pure kernel command-line, sysctl and bootloader policy.

## Configuration that cannot safely be changed automatically.
export error OptionsError = Unsafe

## The architecture and flags of the first processor in /proc/cpuinfo.
export type Cpu = {arch: Str, flags: Set[Str], hypervisor: Bool}

## The parsed bootloader defaults with the source line preserved for a rewrite.
export type Options = {lines: List[Str], index: Int, key: Str, words: List[Str]}

## Sysctl assignments and their source order.
export type Sysctl = {values: Map[Str], keys: List[Str]}

## Reads the first flags or Features line, common to all processors on the host.
export pure parse_cpuinfo(arch: Str, text: Str) -> Cpu {
  var flags: Set[Str] = [].to_set()
  for line in text.lines() {
    let parts = line.split(":", 1)
    if parts.len() == 2 and parts[0].trim() in ["flags", "Features"] {
      flags = parts[1].fields().to_set()
      break
    }
  }
  Cpu(arch: arch, flags: flags, hypervisor: "hypervisor" in flags)
}

## Reports whether the x86 TSC ticks at a constant rate and through idle states.
export pure stable_tsc(processor: Cpu) -> Bool {
  processor.arch == "x86_64" and "constant_tsc" in processor.flags and "nonstop_tsc" in processor.flags
}

pure keeps_tsc(word: Str) -> Bool {
  if !word.starts_with("tsc=") { return false }
  let flags = word.byte_slice(4).split(",")
  "nowatchdog" in flags or "reliable" in flags
}

const TSC = "tsc=nowatchdog"
# Alpine's initramfs mounts the root with exactly these flags, and with "ro" when there are none.
const DISCARD = "rootflags=ro,discard"

pure discards(word: Str) -> Bool {
  word.starts_with("rootflags=") and "discard" in word.byte_slice(10).split(",")
}

## Lists the required flags for the processor and for a root disk that takes discards.
export pure required_options(processor: Cpu, root_discard: Bool) -> List[Str] {
  (if stable_tsc(processor) { [TSC] } else { [] }) + (if root_discard { [DISCARD] } else { [] })
}

pure satisfied(words: List[Str], option: Str) -> Bool {
  for word in words {
    if word == option or (option == TSC and keeps_tsc(word)) or (option == DISCARD and discards(word)) { return true }
  }
  false
}

pure conflicts(words: List[Str], required: List[Str]) -> List[Str] {
  var found: List[Str] = []
  for word in words {
    if DISCARD in required and word.starts_with("rootflags=") and !discards(word) {
      found += [f"{word} is set without discard; merge discard into it"]
    }
    if TSC not in required { continue }
    if word == "notsc" {
      found += ["notsc disables the TSC"]
    } else if word.starts_with("clocksource=") and word != "clocksource=tsc" {
      found += [f"{word} selects another clocksource"]
    } else if word.starts_with("tsc=") and !keeps_tsc(word) {
      found += [f"{word} is set without nowatchdog or reliable; merge nowatchdog into it"]
    }
  }
  found
}

## Lists required flags that the defaults do not currently provide.
export pure missing(options: Options, required: List[Str]) -> List[Str] {
  [option for option in required if !satisfied(options.words, option)]
}

## Appends the missing flags while keeping all unrelated defaults.
export pure with_required(options: Options, required: List[Str]) -> Str {
  let words = (options.words + missing(options, required)).join(" ")
  var output = ""
  for i in range(options.lines.len()) {
    let line = if i == options.index { f"{options.key}=\"{words}\"" } else { options.lines[i] }
    output += f"{line}\n"
  }
  output
}

## Refuses ambiguous assignments and conflicts with the required flags.
export pure parse_options(text: Str, key: Str, required: List[Str]) -> Result[Options, OptionsError] {
  let lines = text.lines()
  let prefix = f"{key}="
  let hits = [i for i in range(lines.len()) if lines[i].starts_with(prefix)]
  if hits.is_empty() { return Err(OptionsError.Unsafe(f"{key} is not set")) }
  if hits.len() > 1 { return Err(OptionsError.Unsafe(f"{key} is set more than once")) }
  let index = hits[0]
  let value = lines[index].byte_slice(prefix.byte_len())
  let size = value.byte_len()
  if size < 2 or !value.starts_with("\"") or !value.ends_with("\"") or "\"" in value.byte_slice(1, length: size - 2) {
    return Err(OptionsError.Unsafe(f"{key} must be a double-quoted string"))
  }
  let words = value.byte_slice(1, length: size - 2).fields()
  let problems = conflicts(words, required)
  if !problems.is_empty() { return Err(OptionsError.Unsafe(problems.join("; "))) }
  Ok(Options(lines: lines, index: index, key: key, words: words))
}

## Lists required flags absent from the running command line.
export pure cmdline_missing(cmdline: Str, required: List[Str]) -> List[Str] {
  let words = cmdline.fields()
  [option for option in required if !satisfied(words, option)]
}

## Lists missing kernel flags and installed microcode absent from the boot menu.
export pure boot_config_stale(generated: Str, required: List[Str], microcode: List[Str]) -> List[Str] {
  var lacking = cmdline_missing(generated, required)
  let words = generated.fields()
  for image in microcode {
    if [word for word in words if word == image or word.ends_with(f"/{image}")].is_empty() {
      lacking += [image]
    }
  }
  lacking
}

## The device number of the filesystem mounted at /, as /sys/dev/block names it, or "" when mountinfo has none.
export pure root_device(mountinfo: Str) -> Str {
  var found = ""
  for line in mountinfo.lines() {
    let fields = line.fields()
    if fields.len() > 4 and fields[4] == "/" { found = fields[2] }
  }
  found
}

## Reads sysctl assignments and normalizes whitespace. Later assignments win.
export pure parse_sysctl(text: Str) -> Result[Sysctl, OptionsError] {
  var values: Map[Str] = {}
  var keys: List[Str] = []
  for raw in text.lines() {
    let line = raw.split("#")[0].trim()
    if line == "" { continue }
    let parts = line.split("=", 1)
    if parts.len() != 2 { return Err(OptionsError.Unsafe(f"not a sysctl assignment: {raw}")) }
    let key = parts[0].trim()
    if !(key in values) { keys += [key] }
    values = values.set(key, parts[1].fields().join(" "))
  }
  Ok(Sysctl(values: values, keys: keys))
}

## Maps a dotted sysctl key to its procfs path.
export pure sysctl_path(key: Str) -> Str {
  f"/proc/sys/{key.replace(".", with: "/")}"
}

## Reports missing and nonmatching values in configuration order.
export pure sysctl_drift(wanted: Sysctl, read: Map[Str]) -> List[Str] {
  var drift: List[Str] = []
  for key in wanted.keys {
    let value = wanted.values.get(key) ?? ""
    if !(key in read) {
      drift += [f"{key} is unavailable"]
    } else {
      let actual = (read.get(key) ?? "").fields().join(" ")
      if actual != value { drift += [f"{key}={actual}, want {value}"] }
    }
  }
  drift
}

## Reports required modules that have no uncommented entry.
export pure modules_missing(text: Str, wanted: List[Str]) -> List[Str] {
  let present = [line.split("#")[0].trim() for line in text.lines()].to_set()
  [name for name in wanted if !(name in present)]
}
