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
  let processor = tuning.parse_cpuinfo("x86_64", "flags: fpu constant_tsc nonstop_tsc")
  match tuning.parse_options(text, GRUB, processor) {
    Err(failure) => expect(label in failure.message, f"expected {label} in: {failure.message}")
    Ok(_) => Err(TestError.Failed(f"accepted unsafe boot options: {text}"))
  }
}

pure menu(options: Str, microcode: Str) -> Str {
  "menuentry 'Alpine' {\n  linux /vmlinuz-stable root=UUID=x ro quiet " + options + "\n  initrd " + microcode + "/initramfs-stable\n}\n"
}

proc boot_options() -> Result[Unit, Error] {
  let ryzen = tuning.parse_cpuinfo("x86_64", "flags: fpu constant_tsc nonstop_tsc")
  let no_invariant = tuning.parse_cpuinfo("x86_64", "flags: fpu constant_tsc")
  let arm = tuning.parse_cpuinfo("aarch64", "Features: fp asimd")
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
