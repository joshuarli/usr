##! Alpine guest argv, checkpoint provenance, typing and screenshots on top of
##! Buildlib's shared vm module. Headless, native-accelerated where available.

use vmlib.vm

## A fresh, zero-filled UEFI variable store: 64 MiB for aarch64 virt and the
## template size for x86_64 q35, so no stale boot entries override `-boot
## order`. The template is never written.
export proc prepare_vars_store(firmware: vm.Firmware, work: Path) -> Result[Path, Error] {
  let dest = fp"{work}/vars.fd"
  let count = if "x86_64" in firmware.code.display() {
    firmware.vars.metadata()?.size / 1024
  } else {
    65536
  }
  let out = "of=" + dest.display()
  let blocks = f"count={count}"
  let made = run.capture --text dd if=/dev/zero $out bs=1024 $blocks status=none?
  if !made.status.ok { return Err(vm.VmError.HostUnsupported("could not synthesize the UEFI vars store")) }
  dest
}

## The full QEMU argv for one boot: install disk, share drive, serial console
## socket and log, QMP socket, headless display. NIC describes the network
## card; extra devices and drives go last.
export proc qemu_command_argv(
  config: vm.QemuConfig,
  firmware: vm.Firmware,
  vars_store: Path,
  disk: Path,
  share: Path,
  serial_socket: Path,
  console_log: Path,
  qmp_socket: Path,
  nic: Str,
  extra: List[Str],
) -> Result[List[Str], Error] {
  let target = config.target
  let cpu = if target.arch == "x86_64" and !("+invtsc" in target.cpu) { f"{target.cpu},+invtsc" } else { target.cpu }
  let serial = vm.console_argv(serial_socket, console_log)?
  [
    config.qemu.display(),
    "-M", target.machine,
    @target.machine_args,
    "-cpu", cpu,
    "-m", "4096",
    "-smp", "4",
    "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={vm.qemu_option_value(firmware.code.display())}",
    "-drive", f"if=pflash,format=raw,unit=1,file={vm.qemu_option_value(vars_store.display())}",
    "-drive", f"file={disk},if=virtio",
    "-drive", f"file=fat:ro:{share},format=raw,if=virtio,readonly=on",
    "-nic", nic,
    "-display", "none",
    @serial,
    "-qmp", f"unix:{vm.qemu_option_value(qmp_socket.display())},server=on,wait=off",
  ].extend(extra)
}

## Why a checkpoint manifest or image could not be trusted.
export error CheckpointError = Invalid(message: Str)

pure invalid(message: Str) -> Error {
  CheckpointError.Invalid(message)
}

## The manifest file beside a checkpoint image.
export const MANIFEST = "manifest"
## The reproducibility level this journey's checkpoints claim: same packages,
## files and probe results, not necessarily the same image bytes.
export const CHECKPOINT_LEVEL = "functional"

## A checkpoint image and the manifest that admits it. IMAGE is the
## content-addressed filename below the checkpoint directory; KEY is the
## digest of every input that shaped the image.
export type Checkpoint = {
  name: Str,
  image: Path,
  sha256: Str,
  head: Str,
  arch: Str,
  key: Str,
  level: Str,
  inputs: Map[Str],
}

## The checkpoint key: a digest over the stage, architecture and every input
## digest, so changed inputs never reuse a stale image.
export pure checkpoint_key(name: Str, arch: Str, inputs: Map[Str]) -> Result[Str, Error] {
  if !rx"^[a-z][a-z0-9-]*$".matches(name) { return Err(invalid(f"invalid checkpoint name: {name}")) }
  if arch != "x86_64" and arch != "aarch64" { return Err(invalid(f"invalid checkpoint architecture: {arch}")) }
  var text = f"name {name}\narch {arch}\n"
  for key in (inputs.keys() |> sort) {
    let value = inputs.get(key) ?? ""
    if !rx"^[a-z0-9][a-z0-9._/-]*$".matches(key) { return Err(invalid(f"invalid checkpoint input name: {key}")) }
    if !rx"^[0-9a-f]{64}$".matches(value) { return Err(invalid(f"checkpoint input {key} is not a SHA-256: {value}")) }
    text += f"{key} {value}\n"
  }
  Ok(bytes.from_text(text).sha256().hex())
}

## Render a checkpoint manifest. The image filename is the image digest and
## the key must match the inputs, so a manifest cannot drift from either.
export pure render_provenance(checkpoint: Checkpoint) -> Result[Str, Error] {
  if !rx"^[0-9a-f]{64}$".matches(checkpoint.sha256) { return Err(invalid(f"checkpoint image digest is not a SHA-256: {checkpoint.sha256}")) }
  if checkpoint.image.display() != f"{checkpoint.sha256}.qcow2" { return Err(invalid(f"checkpoint image must be named by its digest: {checkpoint.image}")) }
  if !rx"^[0-9a-f]{40}$".matches(checkpoint.head) { return Err(invalid(f"checkpoint usr commit is not a 40-hex revision: {checkpoint.head}")) }
  if checkpoint.level != CHECKPOINT_LEVEL { return Err(invalid(f"checkpoint level must be {CHECKPOINT_LEVEL}: {checkpoint.level}")) }
  let expected = checkpoint_key(checkpoint.name, checkpoint.arch, checkpoint.inputs)?
  if checkpoint.key != expected { return Err(invalid(f"checkpoint key {checkpoint.key} does not match its inputs ({expected})")) }
  var text = f"""name={checkpoint.name}
image={checkpoint.image.display()}
sha256={checkpoint.sha256}
head={checkpoint.head}
arch={checkpoint.arch}
key={checkpoint.key}
level={checkpoint.level}
"""
  for key in (checkpoint.inputs.keys() |> sort) {
    text += f"input.{key}={checkpoint.inputs.get(key) ?? ""}\n"
  }
  Ok(text)
}

## Write the checkpoint provenance next to the image.
export proc write_provenance(checkpoint: Checkpoint, file: Path) -> Result[Unit, Error] {
  file.write(render_provenance(checkpoint)?)?
  Ok()
}

## Parse and validate checkpoint provenance written by write_provenance.
export pure parse_provenance(text: Str) -> Result[Checkpoint, Error] {
  var fields: Map[Str] = {}
  for line in text.lines() {
    if line.trim() == "" { continue }
    let parts = line.split("=", maxsplit: 1)
    if parts.len() != 2 or parts[0] == "" { return Err(invalid(f"manifest line is not key=value: {line}")) }
    if parts[0] in fields { return Err(invalid(f"manifest repeats field {parts[0]}")) }
    fields[parts[0]] = parts[1]
  }
  let required = ["name", "image", "sha256", "head", "arch", "key", "level"]
  for name in required {
    if name not in fields { return Err(invalid(f"manifest is missing {name}")) }
  }
  var inputs: Map[Str] = {}
  for field in fields {
    if field.key in required { continue }
    if !field.key.starts_with("input.") { return Err(invalid(f"manifest has unknown field {field.key}")) }
    let name = field.key[6..field.key.byte_len()]
    if name == "" { return Err(invalid("manifest has an empty input name")) }
    inputs[name] = field.value
  }
  let name = fields.get("name") ?? ""
  let arch = fields.get("arch") ?? ""
  let sha256 = fields.get("sha256") ?? ""
  let head = fields.get("head") ?? ""
  let key = fields.get("key") ?? ""
  let level = fields.get("level") ?? ""
  let image = fields.get("image") ?? ""
  if !rx"^[0-9a-f]{64}$".matches(sha256) { return Err(invalid(f"manifest image digest is not a SHA-256: {sha256}")) }
  if image != f"{sha256}.qcow2" { return Err(invalid(f"manifest image is not named by its digest: {image}")) }
  if !rx"^[0-9a-f]{40}$".matches(head) { return Err(invalid(f"manifest usr commit is not a 40-hex revision: {head}")) }
  if level != CHECKPOINT_LEVEL { return Err(invalid(f"manifest level must be {CHECKPOINT_LEVEL}: {level}")) }
  if !rx"^[0-9a-f]{64}$".matches(key) { return Err(invalid(f"manifest key is not a SHA-256: {key}")) }
  let computed = checkpoint_key(name, arch, inputs)?
  if computed != key { return Err(invalid(f"manifest key {key} does not match its inputs ({computed})")) }
  Ok(Checkpoint(name:, image: fp"{image}", sha256:, head:, arch:, key:, level:, inputs:))
}

## Read checkpoint provenance written by write_provenance.
export proc read_provenance(file: Path) -> Result[Checkpoint, Error] {
  parse_provenance(file.read_text()?)
}

## Admit a checkpoint directory only when its manifest is well formed and its
## image still hashes to the digest the manifest names. A checkpoint that
## fails this is refused, never booted.
export proc checked_checkpoint(dir: Path) -> Result[Checkpoint, Error] {
  let manifest = fp"{dir}/{MANIFEST}"
  if !manifest.exists()? { return Err(invalid(f"{dir} has no {MANIFEST}")) }
  let checkpoint = read_provenance(manifest)?
  if dir.name() != checkpoint.key {
    return Err(invalid(f"{dir} is not named by checkpoint key {checkpoint.key}"))
  }
  let image = fp"{dir}/{checkpoint.image}"
  if !image.exists()? { return Err(invalid(f"checkpoint {checkpoint.name} image is missing: {image}")) }
  let actual = hash.digest_file(image, "sha256")?.hex()
  if actual != checkpoint.sha256 {
    return Err(invalid(f"checkpoint {checkpoint.name} image {image} has SHA-256 {actual}, not the manifest's {checkpoint.sha256}"))
  }
  Ok(checkpoint)
}

## QMP key code for one character of typed text; `shift` for uppercase.
export pure qcode_of(ch: Str) -> Result[Str, Error] {
  match ch {
    "a" => Ok("a"), "b" => Ok("b"), "c" => Ok("c"), "d" => Ok("d"), "e" => Ok("e"),
    "f" => Ok("f"), "g" => Ok("g"), "h" => Ok("h"), "i" => Ok("i"), "j" => Ok("j"),
    "k" => Ok("k"), "l" => Ok("l"), "m" => Ok("m"), "n" => Ok("n"), "o" => Ok("o"),
    "p" => Ok("p"), "q" => Ok("q"), "r" => Ok("r"), "s" => Ok("s"), "t" => Ok("t"),
    "u" => Ok("u"), "v" => Ok("v"), "w" => Ok("w"), "x" => Ok("x"), "y" => Ok("y"),
    "z" => Ok("z"), "1" => Ok("1"), "2" => Ok("2"), "3" => Ok("3"), "4" => Ok("4"),
    "5" => Ok("5"), "6" => Ok("6"), "7" => Ok("7"), "8" => Ok("8"), "9" => Ok("9"),
    "0" => Ok("0"), "-" => Ok("minus"), "=" => Ok("equal"), "[" => Ok("bracket_left"),
    "]" => Ok("bracket_right"), "\\" => Ok("backslash"), ";" => Ok("semicolon"),
    "'" => Ok("apostrophe"), "," => Ok("comma"), "." => Ok("dot"), "/" => Ok("slash"),
    " " => Ok("spc"), "\t" => Ok("tab"), "\n" => Ok("ret"),
    else => Err(vm.QmpError.Protocol(f"no qcode for character {ch}")),
  }
}

pure lower_of(ch: Str) -> Str {
  match ch {
    "A" => "a", "B" => "b", "C" => "c", "D" => "d", "E" => "e", "F" => "f",
    "G" => "g", "H" => "h", "I" => "i", "J" => "j", "K" => "k", "L" => "l",
    "M" => "m", "N" => "n", "O" => "o", "P" => "p", "Q" => "q", "R" => "r",
    "S" => "s", "T" => "t", "U" => "u", "V" => "v", "W" => "w", "X" => "x",
    "Y" => "y", "Z" => "z", else => "",
  }
}

## Steps to type one string on the guest keyboard with QMP send-key, holding
## shift for capitals. input-send-event needs a bound guest input device and
## silently drops keys on some guests.
export proc type_steps(text: Str) -> Result[List[vm.QmpStep], Error] {
  var steps: List[vm.QmpStep] = []
  for index in range(text.count_chars()) {
    let ch = text[index..index + 1]
    let lower = lower_of(ch)
    let shifted = lower != ""
    let code = qcode_of(if shifted { lower } else { ch })?
    let keys = if shifted { [{type: "qcode", data: "shift"}, {type: "qcode", data: code}] } else { [{type: "qcode", data: code}] }
    steps += [.QmpExecute("send-key", json.encode({keys: keys})?, vm.QmpMutation)]
    steps += [.QmpDelay(120)]
  }
  Ok(steps)
}

## Capture a guest screenshot through QMP.
export proc screendump(socket: Path, output: Path, timeout_ms: Int = 30000) -> Result[Unit, Error] {
  vm.qmp_run(socket, [.QmpExecute("screendump", json.encode({filename: output.display()})?, vm.QmpReadOnly)], timeout_ms)
}
