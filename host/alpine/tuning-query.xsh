##! Reads one JSON request from stdin and returns one JSON response. Exit 4 indicates unsafe input.

use tuning

error QueryError = UnknownOperation

type CpuRequest = {arch: Str, text: Str}
type CpuFacts = {arch: Str, flags: List[Str], hypervisor: Bool, stable_tsc: Bool, required: List[Str]}
type ModulesRequest = {text: Str, wanted: List[Str]}
type SysctlRequest = {text: Str}
type SysctlSource = {key: Str, source: Str}
type SysctlDriftRequest = {text: Str, live: Map[Str]}
type OptionsRequest = {arch: Str, flags: List[Str], text: Str, key: Str}
type OptionsUpdate = {missing: List[Str], content: Str}
type MenuRequest = {arch: Str, flags: List[Str], text: Str, microcode: List[Str]}
type CmdlineRequest = {arch: Str, flags: List[Str], text: Str}

pure processor_from(arch: Str, flags: List[Str]) -> tuning.Cpu {
  tuning.Cpu(arch: arch, flags: flags.to_set(), hypervisor: "hypervisor" in flags)
}

proc query(operation: Str, request: Any) -> Result[Str, Error] {
  match operation {
    "cpuinfo" => {
      let data = request.require(CpuRequest)?
      let processor = tuning.parse_cpuinfo(data.arch, data.text)
      json.encode(CpuFacts(
        arch: processor.arch, flags: processor.flags.to_list(), hypervisor: processor.hypervisor,
        stable_tsc: tuning.stable_tsc(processor), required: tuning.required_options(processor)
      ))
    }
    "modules" => {
      let data = request.require(ModulesRequest)?
      json.encode(tuning.modules_missing(data.text, data.wanted))
    }
    "sysctl-sources" => {
      let data = request.require(SysctlRequest)?
      let wanted = tuning.parse_sysctl(data.text)?
      json.encode([SysctlSource(key: key, source: tuning.sysctl_path(key)) for key in wanted.keys])
    }
    "sysctl-drift" => {
      let data = request.require(SysctlDriftRequest)?
      json.encode(tuning.sysctl_drift(tuning.parse_sysctl(data.text)?, data.live))
    }
    "boot-options" => {
      let data = request.require(OptionsRequest)?
      let processor = processor_from(data.arch, data.flags)
      let options = tuning.parse_options(data.text, data.key, processor)?
      json.encode(OptionsUpdate(missing: tuning.missing(options, processor), content: tuning.with_required(options, processor)))
    }
    "boot-menu" => {
      let data = request.require(MenuRequest)?
      json.encode(tuning.boot_config_stale(data.text, processor_from(data.arch, data.flags), data.microcode))
    }
    "cmdline" => {
      let data = request.require(CmdlineRequest)?
      json.encode(tuning.cmdline_missing(data.text, processor_from(data.arch, data.flags)))
    }
    else => Err(QueryError.UnknownOperation(f"unknown tuning operation: {operation}"))
  }
}

proc main() -> Result[Str, Error] {
  query(args.get(0) ?? "", json.decode(io.stdin_text()?)?)
}

match main() {
  Ok(response) => {
    print $response
    exit 0
  }
  Err(failure) => {
    eprint f"{failure.message}"
    exit if failure is tuning.OptionsError.Unsafe { 4 } else { 1 }
  }
}
