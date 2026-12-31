##! Predicates for tty1 keyboard readiness in the disposable graphical journey.

## The exact text expected after the interactive shell's prompt.
export enum Screen { Prompt, Probe, Recovery }

## Harmless text typed and cleared before submitting a command.
export const PROBE = "Hzqvready"
## Recovery command submitted only after its entire input is observed.
export const RECOVERY = "HOME_DESKTOP=dwl home-session"

## Match the last screen contents, after folding console row padding.
export pure screen_filter(screen: Screen) -> Str {
  let suffix = match screen {
    Prompt => ""
    Probe => " " + PROBE
    Recovery => " " + RECOVERY
  }
  "tr -s ' \\n' ' ' | grep -q ' [$]" + suffix + " *$'"
}

pure shell_path(path: Path) -> Str {
  "'" + path.display().replace("'", with: "'\\''") + "'"
}

## Check only cells before the hardware cursor, excluding visible editor suggestions.
export pure cursor_check(screen: Path, attributes: Path, expected: Screen) -> Str {
  let display = shell_path(screen)
  let cursor = shell_path(attributes)
  let filter = screen_filter(expected)
  f"od -An -tu1 -N4 {cursor} | {{ read -r rows cols x y || exit 1; [ \"$rows\" -gt 0 ] && [ \"$cols\" -gt 0 ] && [ \"$x\" -lt \"$cols\" ] && [ \"$y\" -lt \"$rows\" ] || exit 1; dd if={display} bs=1 count=\"$((y * cols + x))\" 2>/dev/null | {filter}; }}"
}

## Match the termios modes used by ish's raw editor or the canonical sh prompt.
export pure mode_filter(raw: Bool) -> Str {
  let canonical = if raw { "-icanon" } else { "icanon" }
  let echo_mode = if raw { "-echo" } else { "echo" }
  "tr ';\\n' '  ' | awk '{for (i=1;i<=NF;i++) {if ($i==\"" + canonical + "\") c=1; if ($i==\"" + echo_mode + "\") e=1}} END {exit !(c && e)}'"
}
