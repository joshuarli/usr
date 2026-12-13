##! Rule identifiers and the finding protocol shared by the CLI and parity check.

## Rule IDs use their CLI and JSON spellings.
export enum Rule: Str {
  YamlSyntax = "yaml-syntax",
  DuplicateKey = "duplicate-key",
  InvalidType = "invalid-type",
  MissingKey = "missing-key",
  UnknownKey = "unknown-key",
  InvalidJobId = "invalid-job-id",
  InvalidNeeds = "invalid-needs",
  NeedsCycle = "needs-cycle",
  InvalidEvent = "invalid-event",
  InvalidEventFilter = "invalid-event-filter",
  InvalidCron = "invalid-cron",
  InvalidMatrix = "invalid-matrix",
  InvalidPermissions = "invalid-permissions",
  InvalidUses = "invalid-uses",
  UnpinnedUses = "unpinned-uses",
  ExpressionSyntax = "expression-syntax",
  InvalidExpression = "invalid-expression",
  UndefinedProperty = "undefined-property",
  TemplateInjection = "template-injection",
  CheckoutCredentials = "checkout-credentials",
  ExcessivePermissions = "excessive-permissions",
  MissingPermissions = "missing-permissions",
  SuggestPermissions = "suggest-permissions",
  SuggestTimeout = "suggest-timeout",
  DangerousTrigger = "dangerous-trigger",
  CredentialExposure = "credential-exposure",
  DeprecatedCommand = "deprecated-command",
}

## Finding severities use their JSON spellings.
export enum Severity: Str { Erroneous = "error", Warning = "warning" }
## A profile enables a fixed set of rules.
export enum Profile: Str { Correctness = "correctness", Default = "default", Strict = "strict" }
## Output formats accepted by the CLI.
export enum OutputFormat: Str { Text = "text", Json = "json" }

## The stable JSON finding fields.
export type Finding = {filepath: Str, line: Int, column: Int, id: Rule, severity: Severity, message: Str, fixable: Bool}
## Source coordinates are one-based.
export type Position = {line: Int, column: Int}
## A finding before it is associated with a file.
export type Diagnostic = {line: Int, column: Int, id: Rule, severity: Severity, message: Str}

## Add a rule's severity and source position to a diagnostic.
export pure report(at: Position, id: Rule, message: Str) -> Diagnostic {
  let severity: Severity = match id {
    CheckoutCredentials | MissingPermissions | SuggestPermissions | SuggestTimeout => .Warning
    else => .Erroneous
  }
  Diagnostic(line: at.line, column: at.column, id: id, severity: severity, message: message)
}

## Test whether the selected profile includes a rule.
export pure enabled(profile: Profile, rule: Rule) -> Bool {
  match rule {
    YamlSyntax | DuplicateKey | InvalidType | MissingKey | InvalidJobId | InvalidNeeds => true
    NeedsCycle | InvalidEventFilter | InvalidUses | UnpinnedUses | ExpressionSyntax | UndefinedProperty | TemplateInjection => true
    UnknownKey | InvalidEvent | InvalidCron | InvalidMatrix | InvalidPermissions | InvalidExpression => profile != .Correctness
    CheckoutCredentials | ExcessivePermissions | DangerousTrigger | CredentialExposure | DeprecatedCommand => profile != .Correctness
    MissingPermissions | SuggestPermissions | SuggestTimeout => profile == .Strict
  }
}
