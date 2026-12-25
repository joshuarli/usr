##! The shell and Git command guard decisions the bridge shares with Pi.

const GIT_COMMAND = rx"(?:^|(?<=[\x0a\x0d\x{2028}\x{2029}])|[;&|(\x0a][\x09-\x0d \x{00a0}\x{1680}\x{2000}-\x{200a}\x{2028}\x{2029}\x{202f}\x{205f}\x{3000}\x{feff}]*|\b(?:sudo|env)[\x09-\x0d \x{00a0}\x{1680}\x{2000}-\x{200a}\x{2028}\x{2029}\x{202f}\x{205f}\x{3000}\x{feff}]+)git(?=[\x09-\x0d \x{00a0}\x{1680}\x{2000}-\x{200a}\x{2028}\x{2029}\x{202f}\x{205f}\x{3000}\x{feff}]|$)"
const NO_VERIFY = rx"(?:^|(?<=[\x0a\x0d\x{2028}\x{2029}])|[\x09-\x0d \x{00a0}\x{1680}\x{2000}-\x{200a}\x{2028}\x{2029}\x{202f}\x{205f}\x{3000}\x{feff}])--no-verify(?=[\x09-\x0d \x{00a0}\x{1680}\x{2000}-\x{200a}\x{2028}\x{2029}\x{202f}\x{205f}\x{3000}\x{feff}]|$)"
const JS_WHITESPACE_ONLY = rx"^[\x09-\x0d \x{00a0}\x{1680}\x{2000}-\x{200a}\x{2028}\x{2029}\x{202f}\x{205f}\x{3000}\x{feff}]*$"
const NO_VERIFY_REASON = "Git hook bypass (--no-verify) is not allowed; fix the hook failure instead."
const GIT_BLOCK_REASON = "Git command blocked"
const HOOK_TIMEOUT = 5s
const HOOK_OUTPUT_LIMIT = 1048576

const EMULATION_PREFIX = "__usr_agent_cmd="
const EMULATION_SUFFIX = r"""; if [ -n "${ZSH_VERSION-}" ]; then emulate sh -c "unset __usr_agent_cmd; $__usr_agent_cmd"; else eval "unset __usr_agent_cmd; $__usr_agent_cmd"; fi"""
const QUOTED = rx"^'(?:[^']|'\\'')*'$"

error GuardError = Unrecognized

type GitResult = {block: Bool, reason: Str?}

pure git_result(command: Str) -> GitResult {
  if !GIT_COMMAND.matches(command) { return GitResult(block: false, reason: null) }
  if NO_VERIFY.matches(command) {
    return GitResult(block: true, reason: NO_VERIFY_REASON)
  }
  GitResult(block: false, reason: null)
}

## The command a worker wrote, without the sh emulation that `usr-hook shellrule` wraps it in; the rules cannot see through that quoting.
export pure agent_command(text: Str) -> Result[Str, Error] {
  var command = text.trim()
  while command.starts_with(EMULATION_PREFIX) {
    let quoted = if command.ends_with(EMULATION_SUFFIX) { command[EMULATION_PREFIX.count_chars()..command.count_chars() - EMULATION_SUFFIX.count_chars()] } else { "" }
    return Err(GuardError.Unrecognized("unrecognized shell emulation wrapper")) when !QUOTED.matches(quoted)
    command = quoted[1..quoted.count_chars() - 1].replace("'\\''", with: "'").trim()
  }
  Ok(command)
}

## Returns the reason to block a shell command as Pi's shell-rule.js does, or null to allow it.
export proc shell_rule(command: Str) -> Result[Str?, Error] {
  let home = env.get("HOME") ?? ""
  let hook = if home == "" { p".local/bin/usr-hook" } else { fp"{home}/.local/bin/usr-hook" }
  let event = json.encode({tool_name: "bash", tool_input: {command: command}}, field_order: ["tool_name", "tool_input"])?
  let captured = match process.capture(process.command_argv(hook, [hook.display(), "shellrule"], stdin: bytes.from_text(event),
                                                         timeout: HOOK_TIMEOUT, accept: [0]), max_output: HOOK_OUTPUT_LIMIT) {
    Ok(value) => value
    Err(_) => { return Ok(null) }
  }
  let output = captured.stdout.decode_lossy()
  return Ok(null) when JS_WHITESPACE_ONLY.matches(output)
  let parsed = json.decode(output)?
  if parsed == null { fail "shell rule hook returned null" }
  let decision: Any = if parsed is Map[Any] { parsed.get("hookSpecificOutput") ?? null } else { null }
  if decision is Map[Any] {
    let permission = (decision.get("permissionDecision") ?? null).require(Str) ?? ""
    if permission == "deny" {
      let missing_reason = decision.get("permissionDecisionReason") ?? null
      if missing_reason == null { return Ok(null) }
      let reason = missing_reason.require(Str) ?? { |_| fail "shell rule hook returned a non-string reason" }
      return Ok(reason)
    }
  }
  Ok(null)
}

## Returns the reason to block a Git command as Pi's git-execution-guard.js does, or null to allow it.
export proc git_rule(command: Str) -> Result[Str?, Error] {
  let result = git_result(command)
  if result.block { Ok(result.reason ?? GIT_BLOCK_REASON) } else { Ok(null) }
}
