##! Alpine guest argv, typing and screenshots on top of
##! Buildlib's shared vm module. Headless, native-accelerated where available.

use vmlib.vm

## A fresh, zero-filled UEFI variable store: 64 MiB for aarch64 virt and the
## template size for x86_64 q35, so no stale boot entries override `-boot
## order`. The template is never written. A BIOS machine has no firmware here and
## gets no store.
export proc prepare_vars_store(firmware: vm.Firmware?, work: Path) -> Result[Path, Error] {
  let dest = fp"{work}/vars.fd"
  guard let found = firmware else { return Ok(dest) }
  let count = if "x86_64" in found.code.display() {
    found.vars.metadata()?.size / 1024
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
## socket and log, QMP socket, headless display. Without FIRMWARE the machine
## starts from its BIOS. The target's block device "ide-hd" puts the install disk
## on the machine's own disk controller, and every other one on virtio. NIC
## describes the network card; extra devices and drives go last.
export proc qemu_command_argv(
  config: vm.QemuConfig,
  firmware: vm.Firmware?,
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
  let cpu = if target.arch == "x86_64" and target.cpu in ["host", "max"] { f"{target.cpu},+invtsc" } else { target.cpu }
  let disk_bus = if target.block_device == "ide-hd" { "ide" } else { "virtio" }
  let serial = vm.console_argv(serial_socket, console_log)?
  let uefi = if let found = firmware {
    ["-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={vm.qemu_option_value(found.code.display())}",
     "-drive", f"if=pflash,format=raw,unit=1,file={vm.qemu_option_value(vars_store.display())}"]
  } else { [] }
  [
    config.qemu.display(),
    "-M", target.machine,
    @target.machine_args,
    "-cpu", cpu,
    "-m", "4096",
    "-smp", "4",
    @uefi,
    "-drive", f"file={disk},if={disk_bus}",
    "-drive", f"file=fat:ro:{share},format=raw,if=virtio,readonly=on",
    "-nic", nic,
    "-display", "none",
    @serial,
    "-qmp", f"unix:{vm.qemu_option_value(qmp_socket.display())},server=on,wait=off",
  ].extend(extra)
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
    let shifted = lower != "" or ch == "_"
    let code = qcode_of(if ch == "_" { "-" } else if shifted { lower } else { ch })?
    let keys = if shifted { [{type: "qcode", data: "shift"}, {type: "qcode", data: code}] } else { [{type: "qcode", data: code}] }
    steps += [.QmpExecute("send-key", json.encode({keys: keys})?, vm.QmpMutation)]
    steps += [.QmpDelay(120)]
  }
  Ok(steps)
}

## The text expected after the interactive shell's prompt.
export enum TtyScreen { Prompt, Probe, Recovery }

## Harmless shifted input typed and cleared before submitting a command.
export const TTY_PROBE = "Hzqvready"
## Recovery command submitted only after its entire input is observed.
export const TTY_RECOVERY = "HOME_DESKTOP=dwl home-session"

## Match the last screen contents, after folding console row padding.
export pure tty_screen_filter(screen: TtyScreen) -> Str {
  let suffix = match screen {
    Prompt => ""
    Probe => " " + TTY_PROBE
    Recovery => " " + TTY_RECOVERY
  }
  "tr -s ' \\n' ' ' | grep -q ' [$]" + suffix + " *$'"
}

pure shell_path(path: Path) -> Str {
  "'" + path.display().replace("'", with: "'\\''") + "'"
}

## Check only cells before the hardware cursor, excluding visible editor suggestions.
export pure tty_cursor_check(screen: Path, attributes: Path, expected: TtyScreen) -> Str {
  let display = shell_path(screen)
  let cursor = shell_path(attributes)
  let filter = tty_screen_filter(expected)
  f"od -An -tu1 -N4 {cursor} | {{ read -r rows cols x y || exit 1; [ \"$rows\" -gt 0 ] && [ \"$cols\" -gt 0 ] && [ \"$x\" -lt \"$cols\" ] && [ \"$y\" -lt \"$rows\" ] || exit 1; dd if={display} bs=1 count=\"$((y * cols + x))\" 2>/dev/null | {filter}; }}"
}

## Match ish's raw editor or either interactive mode used by sh.
export pure tty_mode_filter(ish: Bool) -> Str {
  let ready = if ish { "raw && mute" } else { "(raw && mute) || (canonical && echo)" }
  "tr ';\\n' '  ' | awk '{for (i=1;i<=NF;i++) {if ($i==\"-icanon\") raw=1; if ($i==\"-echo\") mute=1; if ($i==\"icanon\") canonical=1; if ($i==\"echo\") echo=1}} END {exit !(" + ready + ")}'"
}

## Capture a guest screenshot through QMP.
export proc screendump(socket: Path, output: Path, timeout_ms: Int = 30000) -> Result[Unit, Error] {
  vm.qmp_run(socket, [.QmpExecute("screendump", json.encode({filename: output.display()})?, vm.QmpReadOnly)], timeout_ms)
}
