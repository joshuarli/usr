##! Closed GitHub Actions syntax vocabularies used by the structural rules.
## Workflow root keys.
export const WORKFLOW_KEYS = ["name", "run-name", "on", "permissions", "env", "defaults", "concurrency", "jobs"]
## Action metadata root keys.
export const ACTION_KEYS = ["name", "description", "author", "inputs", "outputs", "runs", "branding"]
## Workflow job keys.
export const JOB_KEYS = [
  "name", "needs", "permissions", "runs-on", "environment", "concurrency", "outputs", "env",
  "defaults", "if", "steps", "strategy", "services", "uses", "with", "secrets", "timeout-minutes",
  "continue-on-error", "container",
]
## Workflow step keys.
export const STEP_KEYS = [
  "id", "name", "if", "uses", "run", "with", "env", "shell", "working-directory",
  "continue-on-error", "timeout-minutes",
]
## Keys under action metadata runs.
export const RUNS_KEYS = ["using", "main", "image", "steps", "pre", "post", "pre-if"]
## Recognized token permission scopes.
export const PERMISSION_SCOPES = [
  "actions", "attestations", "checks", "contents", "deployments", "discussions", "id-token",
  "issues", "models", "packages", "pages", "pull-requests", "repository-projects",
  "security-events", "statuses",
]
## Recognized workflow triggers.
export const EVENTS = [
  "branch_protection_rule", "check_run", "check_suite", "create", "delete", "deployment",
  "deployment_status", "discussion", "discussion_comment", "fork", "gollum", "issue_comment",
  "issues", "label", "merge_group", "milestone", "page_build", "project", "project_card",
  "project_column", "public", "pull_request", "pull_request_review", "pull_request_review_comment",
  "pull_request_target", "push", "registry_package", "release", "repository_dispatch", "schedule",
  "status", "watch", "workflow_call", "workflow_dispatch", "workflow_run",
]
## Filters whose entries must be scalar.
export const PATH_FILTERS = ["branches", "branches-ignore", "tags", "tags-ignore", "paths", "paths-ignore"]
const TYPE_EVENTS = [
  "branch_protection_rule", "check_run", "check_suite", "discussion", "discussion_comment",
  "issue_comment", "issues", "label", "merge_group", "milestone", "project", "project_card",
  "project_column", "pull_request_review", "pull_request_review_comment", "registry_package",
  "release", "repository_dispatch", "watch",
]

## Recognized filters for a trigger event.
export pure filters(event: Str) -> List[Str] {
  if event in TYPE_EVENTS { return ["types"] }
  if event in ["pull_request", "pull_request_target"] {
    return ["branches", "branches-ignore", "paths", "paths-ignore", "types"]
  }
  match event {
    "push" => PATH_FILTERS
    "workflow_run" => ["branches", "branches-ignore", "workflows", "types"]
    else => []
  }
}
