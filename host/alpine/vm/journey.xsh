##! What the Alpine VM journey consumes and how it is asked to run: the files each stage digests, its options, and the rule that CI always runs the fresh install.

## Why the journey was asked for something it cannot do.
export error JourneyError = Usage(message: Str)

## The stages that publish a checkpoint, in the order they run.
export enum Stage: Str { Installed = "installed", Server = "server", Desktop = "desktop" }

## Where a run starts: from the ISO, from the newest checkpoint that matches the inputs, or from one stage.
export enum Start { Fresh, Newest, From(Stage) }

## A checkpoint to export, by key, and the directory to export it to.
export type Handoff = {checkpoint: Str, directory: Str}

## What a command line asks for.
export enum Request { Run(Start), Resolve, Prune(Int?), Export(Handoff) }

## How many checkpoints of each stage and architecture a prune keeps unless told otherwise.
export const DEFAULT_KEEP = 2

## What the command line accepts.
export const USAGE = "usage: vm.sh [--from installed|server|desktop] [--fresh]\n       vm.sh resolve\n       vm.sh prune [--keep N]\n       vm.sh export KEY DIRECTORY"

## The name a stage's checkpoint carries.
export pure stage_name(stage: Stage) -> Str {
  if stage == .Installed { "installed" } else if stage == .Server { "server" } else { "desktop" }
}

pure usage(message: Str) -> Error {
  JourneyError.Usage(f"{message}\n{USAGE}")
}

pure stage_of(text: Str) -> Result[Stage, Error] {
  match text {
    "installed" => Ok(.Installed)
    "server" => Ok(.Server)
    "desktop" => Ok(.Desktop)
    else => Err(usage(f"--from must be installed, server or desktop, not {text}"))
  }
}

## Read the command line. CI is true on a CI runner, where cached journeys must never replace the fresh install and
## provisioning: a run there is always fresh and --from is refused.
export pure parse_options(words: List[Str], ci: Bool) -> Result[Request, Error] {
  if words.len() > 0 and words[0] == "prune" {
    if words.len() == 1 { return Ok(Prune(null)) }
    if words.len() != 3 or words[1] != "--keep" { return Err(usage("prune takes only --keep N")) }
    let keep = words[2].parse_int() ?? 0
    if keep < 1 { return Err(usage(f"--keep must be a number of at least 1, not {words[2]}")) }
    return Ok(Prune(keep))
  }
  if words.len() > 0 and words[0] == "resolve" {
    if words.len() != 1 { return Err(usage("resolve takes no arguments")) }
    return Ok(Resolve)
  }
  if words.len() > 0 and words[0] == "export" {
    if words.len() != 3 { return Err(usage("export takes a checkpoint key and a directory")) }
    return Ok(Export(Handoff(checkpoint: words[1], directory: words[2])))
  }
  var from: Stage? = null
  var fresh = false
  var index = 0
  while index < words.len() {
    let word = words[index]
    if word == "--from" {
      if from != null or index + 1 >= words.len() { return Err(usage("--from takes one stage")) }
      from = stage_of(words[index + 1])?
      index += 2
    } else if word == "--fresh" {
      if fresh { return Err(usage("--fresh was given twice")) }
      fresh = true
      index += 1
    } else {
      return Err(usage(f"unknown argument: {word}"))
    }
  }
  if fresh and from != null { return Err(usage("--fresh and --from cannot be combined")) }
  if ci and from != null { return Err(usage("--from reuses a checkpoint, and CI must always run the fresh install and provisioning")) }
  if ci or fresh { return Ok(Run(Fresh)) }
  if let stage = from { return Ok(Run(From(stage))) }
  Ok(Run(Newest))
}

## Provisioning files and package lists the server stage consumes, which the desktop stage builds on.
export const SERVER_FILES = [
  "host/setup.sh",
  "host/alpine/install.sh",
  "host/alpine/xfs-root.sh",
  "host/alpine/xfs-root.xsh",
  "host/alpine/xfs_stage.xsh",
  "host/alpine/xfs_files.xsh",
  "host/alpine/xfs_layout.xsh",
  "host/alpine/continue.sh",
  "host/alpine/continue.xsh",
  "host/alpine/continue_state.xsh",
  "host/alpine/verify.sh",
  "host/alpine/provision.sh",
  "host/alpine/provision.xsh",
  "host/alpine/prov_cli.xsh",
  "host/alpine/prov_sys.xsh",
  "host/alpine/prov_tasks.xsh",
  "host/alpine/prov_ctrs.xsh",
  "host/alpine/dag.xsh",
  "host/alpine/tuning.xsh",
  "host/alpine/packages.txt",
  "host/alpine/tools-server.txt",
  "host/alpine/config/clang.cfg",
  "host/alpine/config/lid-close",
  "host/alpine/config/power-policy.start",
  "host/alpine/config/profile.sh",
  "host/alpine/config/sudo",
  "host/alpine/config/sysctl.conf",
  "host/alpine/services/ctrs",
  "host/alpine/services/experimental-cgroup",
]
## What only the desktop stage consumes.
export const DESKTOP_FILES = [
  "host/alpine/packages-desktop.txt",
  "host/alpine/build/dwl.sh",
  "host/alpine/build/fetch.sh",
  "host/alpine/build/ghostty.sh",
  "host/alpine/build/helium.sh",
  "host/alpine/config/dwl-relative-tags.patch",
  "host/alpine/config/dwl.h",
  "host/alpine/config/home-session",
  "host/alpine/config/udev.conf",
  "host/alpine/config/volume",
  "host/alpine/services/home-runtime",
]
## The sync tool and the pinned runtime the guest bootstraps from.
export const SYNC_FILES = [
  "sync",
  "bootstrap/xsh-run",
  "bootstrap/xsh-library-run",
  "bootstrap/xsh-runtime.lock",
  "bootstrap/xsh-library.lock",
  "tools/sync",
  "harnesses.json",
]
## The dotfiles the guest links.
export const DOTFILE_FILES = ["dotfiles"]
## The code that drives the guest and builds the checkpoints: a change to it can change an image.
export const DRIVER_FILES = [
  "host/alpine/vm/module.lock",
  "host/alpine/vm/guest.xsh",
  "host/alpine/vm/vm_qemu.xsh",
  "host/alpine/vm/checkpoint.xsh",
  "host/alpine/vm/journey.xsh",
  "host/alpine/vm/resolve.xsh",
  "host/alpine/vm/record.sh",
  "host/alpine/vm/offline-curl.sh",
  "host/alpine/tests/vm.xsh",
]
## What steers resolution beside the sync tool and the architecture's package list: a change resolves the inputs anew.
export const RESOLVE_FILES = [
  "host/alpine/vm/resolve.xsh",
  "host/alpine/vm/record.sh",
  "host/alpine/vm/offline-curl.sh",
  "host/alpine/vm/guest.xsh",
  "host/alpine/prov_ctrs.xsh",
  "host/alpine/packages.txt",
  "host/alpine/packages-desktop.txt",
  "host/alpine/build",
]
## Files that are digested apart from the lists above: the installer answers.
export const ANSWERS_FILE = "host/alpine/vm/answers"
## The CI workflow that runs the fresh journey whenever one of these changes.
export const WORKFLOW = ".github/workflows/alpine-vm.yml"
## What that workflow runs, which is not an input of an image but must trigger it.
export const CI_FILES = ["host/alpine/tests/vm.sh", "host/alpine/tests/vm-host.xsh",
  "host/alpine/tests/continue-vm.sh", "host/alpine/tests/continue-vm.xsh", "host/alpine/tests/continue-vm-guest.sh"]

## The architecture's own package list.
export pure arch_packages(arch: Str) -> Str {
  f"host/alpine/packages-{arch}.txt"
}

## Every path whose change can change a checkpoint, for either architecture. CI must run the fresh journey on a change to any of them.
export pure watched_paths() -> List[Str] {
  SERVER_FILES + DESKTOP_FILES + SYNC_FILES + DOTFILE_FILES + DRIVER_FILES + [ANSWERS_FILE, arch_packages("x86_64"), arch_packages("aarch64"), WORKFLOW] + CI_FILES
}
