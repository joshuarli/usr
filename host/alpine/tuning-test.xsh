use tuning

error TestError = Failed

const GRUB = "GRUB_CMDLINE_LINUX_DEFAULT"
const EXT = "default_kernel_opts"
const LISA = "GRUB_TIMEOUT=2\nGRUB_CMDLINE_LINUX_DEFAULT=\"modules=sd-mod,usb-storage,ext4,nvme quiet rootfstype=ext4\"\nGRUB_DISABLE_RECOVERY=true\n"

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(TestError.Failed(detail)) when !condition
  Ok()
}

proc refuses(text: Str, label: Str) -> Result[Unit, Error] {
  let required = tuning.required_options(tuning.parse_cpuinfo("x86_64", "flags: fpu constant_tsc nonstop_tsc"), false)
  match tuning.parse_options(text, GRUB, required) {
    Err(failure) => expect(label in failure.message, f"expected {label} in: {failure.message}")
    Ok(_) => Err(TestError.Failed(f"accepted unsafe boot options: {text}"))
  }
}

pure menu(options: Str, microcode: Str) -> Str {
  "menuentry 'Alpine' {\n  linux /vmlinuz-stable root=UUID=x ro quiet " + options + "\n  initrd " + microcode + "/initramfs-stable\n}\n"
}

proc boot_options() -> Result[Unit, Error] {
  let ryzen = tuning.required_options(tuning.parse_cpuinfo("x86_64", "flags: fpu constant_tsc nonstop_tsc"), false)
  let no_invariant = tuning.required_options(tuning.parse_cpuinfo("x86_64", "flags: fpu constant_tsc"), false)
  let arm = tuning.required_options(tuning.parse_cpuinfo("aarch64", "Features: fp asimd"), false)
  let nowatchdog = ["tsc=nowatchdog"]

  expect(tuning.missing(tuning.parse_options(LISA, GRUB, ryzen)?, ryzen) == nowatchdog, "GRUB stable TSC needs nowatchdog")?
  for words in ["quiet rootfstype=ext4", ""] {
    let options = tuning.parse_options(f"{EXT}=\"{words}\"\n", EXT, ryzen)?
    expect(tuning.missing(options, ryzen) == nowatchdog, "extlinux stable TSC needs nowatchdog")?
  }
  for words in ["quiet tsc=nowatchdog", "tsc=reliable quiet", "tsc=nowatchdog,recalibrate", "clocksource=tsc tsc=nowatchdog"] {
    let options = tuning.parse_options(f"{GRUB}=\"{words}\"\n", GRUB, ryzen)?
    expect(tuning.missing(options, ryzen) == [], f"existing watchdog opt-out was ignored: {words}")?
  }
  expect(tuning.missing(tuning.parse_options(LISA, GRUB, no_invariant)?, no_invariant) == [], "non-invariant TSC requires no options")?
  expect(tuning.missing(tuning.parse_options(LISA, GRUB, arm)?, arm) == [], "Arm requires no TSC options")?
  expect(tuning.missing(tuning.parse_options(f"{GRUB}=\"clocksource=hpet\"\n", GRUB, arm)?, arm) == [], "Arm accepts a different clocksource")?

  refuses("#GRUB_CMDLINE_LINUX_DEFAULT=\"quiet\"\n", "not set")?
  refuses("GRUB_CMDLINE_LINUX=\"quiet\"\n", "not set")?
  refuses(f"{GRUB}=\"quiet\"\n{GRUB}=\"splash\"\n", "more than once")?
  refuses(f"{GRUB}='quiet'\n", "double-quoted")?
  refuses(f"{GRUB}=quiet\n", "double-quoted")?
  refuses(f"{GRUB}=\"tsc=unstable\"\n", "nowatchdog")?
  refuses(f"{GRUB}=\"clocksource=hpet\"\n", "another clocksource")?
  refuses(f"{GRUB}=\"notsc\"\n", "disables")?

  let rewritten = tuning.with_required(tuning.parse_options(LISA, GRUB, ryzen)?, ryzen)
  expect(rewritten == LISA.replace("rootfstype=ext4\"", with: "rootfstype=ext4 tsc=nowatchdog\""), "rewrite appends only the missing option")?
  expect(tuning.missing(tuning.parse_options(rewritten, GRUB, ryzen)?, ryzen) == [], "rewritten GRUB options meet policy")?
  expect(tuning.with_required(tuning.parse_options(f"{EXT}=\"\"\n", EXT, ryzen)?, ryzen) == f"{EXT}=\"tsc=nowatchdog\"\n", "rewrite of empty extlinux options")?
  print "ok: Alpine kernel defaults enforce TSC policy"

  expect(tuning.boot_config_stale(menu("", ""), ryzen, ["amd-ucode.img"]) == ["tsc=nowatchdog", "amd-ucode.img"], "boot menu reports missing option and microcode")?
  expect(tuning.boot_config_stale(menu("tsc=nowatchdog", "/amd-ucode.img /intel-ucode.img "), ryzen, ["amd-ucode.img", "intel-ucode.img"]) == [], "regenerated boot menu is current")?
  expect(tuning.boot_config_stale(menu("", ""), arm, []) == [], "Arm boot menu needs no changes")?
  expect(tuning.cmdline_missing("BOOT_IMAGE=/boot/vmlinuz-stable quiet", ryzen) == nowatchdog, "running cmdline lacks nowatchdog")?
  expect(tuning.cmdline_missing("quiet tsc=nowatchdog\n", ryzen) == [], "running cmdline keeps the TSC")?
  print "ok: Alpine generated boot menu and running cmdline freshness"

  let discard = tuning.required_options(tuning.parse_cpuinfo("aarch64", "Features: fp asimd"), true)
  expect(discard == ["rootflags=ro,discard"], "a disk that takes discards needs the root flag")?
  expect("rootfstype=ext4 rootflags=ro,discard\"" in tuning.with_required(tuning.parse_options(LISA, GRUB, discard)?, discard), "the root flag is appended")?
  for words in ["quiet rootflags=discard", "rootflags=ro,discard,logbsize=256k"] {
    let options = tuning.parse_options(f"{GRUB}=\"{words}\"\n", GRUB, discard)?
    expect(tuning.missing(options, discard) == [], f"an existing discard flag was ignored: {words}")?
  }
  match tuning.parse_options(f"{GRUB}=\"rootflags=ro,logbsize=256k\"\n", GRUB, discard) {
    Err(failure) => expect("merge discard into it" in failure.message, failure.message)?
    Ok(_) => return Err(TestError.Failed("accepted root flags without discard"))
  }
  expect(tuning.missing(tuning.parse_options(f"{GRUB}=\"rootflags=ro\"\n", GRUB, arm)?, arm) == [], "a disk without discard keeps its root flags")?
  expect(tuning.cmdline_missing("root=UUID=x rootflags=ro,discard quiet", discard) == [], "the running cmdline has the root flag")?
  let mounts = "1 1 0:2 / / rw - rootfs rootfs rw\n25 1 259:3 / / rw,relatime - xfs /dev/nvme0n1p3 rw\n30 25 8:1 / /boot rw - vfat /dev/sda1 rw\n"
  expect(tuning.root_device(mounts) == "259:3" and tuning.root_device("") == "", "the last mount at / names the device")?
  print "ok: Alpine root discard follows the disk"
  Ok()
}

proc cpu_flags() -> Result[Unit, Error] {
  let text = "processor\t: 0\nflags\t\t: fpu tsc constant_tsc nonstop_tsc hypervisor\n\nprocessor\t: 1\nflags\t: fpu\n"
  let processor = tuning.parse_cpuinfo("x86_64", text)
  expect(tuning.stable_tsc(processor), "stable TSC is detected in the first processor's flags")?
  expect(processor.hypervisor, "hypervisor is detected in the first processor's flags")?
  expect(!tuning.stable_tsc(tuning.parse_cpuinfo("aarch64", "Features\t: fp asimd\n")), "Arm has no x86 invariant TSC")?
  print "ok: Alpine CPU flags and hypervisor detection"
  Ok()
}

proc sysctl_config(here: Path) -> Result[Unit, Error] {
  let shipped = tuning.parse_sysctl(fp"{here}/config/sysctl.conf".read_text()?)?
  expect(shipped.values.get("net.ipv4.tcp_congestion_control")? == "bbr", "shipped sysctl selects BBR")?
  expect(shipped.values.get("net.core.default_qdisc")? == "fq", "shipped sysctl selects fq")?
  expect(tuning.sysctl_path("net.core.rmem_max") == "/proc/sys/net/core/rmem_max", "sysctl procfs path")?

  let wanted = tuning.parse_sysctl("vm.swappiness=10\nnet.ipv4.tcp_congestion_control=bbr\n")?
  expect(tuning.sysctl_drift(wanted, {"vm.swappiness": "10\n", "net.ipv4.tcp_congestion_control": "bbr\n"}) == [], "live sysctl values match after whitespace normalization")?
  expect(tuning.sysctl_drift(wanted, {"vm.swappiness": "60\n"}) == ["vm.swappiness=60, want 10", "net.ipv4.tcp_congestion_control is unavailable"], "sysctl drift includes changed and unavailable keys")?
  expect(tuning.parse_sysctl("vm.swappiness 10\n") is Err(_), "malformed sysctl assignment is rejected")?
  expect(tuning.modules_missing("af_packet\ntun\n# tcp_bbr\n", ["tun", "tcp_bbr"]) == ["tcp_bbr"], "commented-out modules are missing")?
  print "ok: Alpine sysctl configuration, drift and kernel modules"
  Ok()
}

proc suite() -> Result[Unit, Error] {
  boot_options()?
  cpu_flags()?
  sysctl_config(Path(args[0]))
}

match suite() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"FAIL: {failure.message}"
    exit 1
  }
}
