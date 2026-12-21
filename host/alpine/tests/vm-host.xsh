##! Prepare a GitHub-hosted Ubuntu runner for the Alpine VM journey: QEMU, UEFI firmware under the names the journey looks up, and a writable /dev/kvm.
##! The journey needs hardware acceleration: without /dev/kvm it fails here instead of running for hours under emulation.
##! Resolving its inputs runs sync in an unprivileged user namespace, which Ubuntu's AppArmor policy refuses unless it is allowed.

error HostError = Unsuitable(message: Str)

const SHARE = "/usr/share/qemu"
const OVMF = "/usr/share/OVMF"

proc install_firmware(name: Str, source: Str) -> Result[Unit, Error] {
  if !fp"{SHARE}/{name}".exists()? { run sudo cp $source fp"{SHARE}/{name}" }
  if !fp"{SHARE}/{name}".is_file()? { return Err(HostError.Unsuitable(f"no UEFI firmware named {name} below {SHARE}")) }
  Ok()
}

proc main() -> Result[Unit, Error] {
  run sudo apt-get update -qq
  run sudo apt-get install -y --no-install-recommends qemu-system-x86 qemu-utils ovmf unzip curl e2fsprogs
  run sudo mkdir -p $SHARE
  install_firmware("edk2-x86_64-code.fd", f"{OVMF}/OVMF_CODE_4M.fd")?
  install_firmware("edk2-i386-vars.fd", f"{OVMF}/OVMF_VARS_4M.fd")?
  if !fp"/dev/kvm".exists()? { return Err(HostError.Unsuitable("this runner has no /dev/kvm, so the journey cannot run here")) }
  run sudo chmod a+rw /dev/kvm
  if fp"/proc/sys/kernel/apparmor_restrict_unprivileged_userns".exists()? { run sudo sysctl -q -w kernel.apparmor_restrict_unprivileged_userns=0 }
  Ok()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"vm-host: {failure.message}"
    exit 1
  }
}
