##! Pull request auto-merge arming over the shared GitHub client, shared by pr-watch and agent-run accept.

use stdlib.github

## Outcome of one arming attempt.
export enum ArmState: Str { Armed = "armed", AlreadyArmed = "already-armed", Refused = "refused" }

## What one arming attempt observed and did.
export type ArmResult = {
  outcome: ArmState,
  reason: Str?,
  detail: Str?,
  method: Str?,
  head: Str,
  node_id: Str?,
  url: Str?,
}

const ARM_QUERY = r"""query ArmPull($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    autoMergeAllowed
    squashMergeAllowed
    mergeCommitAllowed
    rebaseMergeAllowed
    pullRequest(number: $number) {
      id
      number
      state
      isDraft
      headRefOid
      mergeable
      mergeStateStatus
      url
      autoMergeRequest { enabledAt mergeMethod }
    }
  }
}"""

const ARM_MUTATION = r"""mutation EnablePullRequestAutoMerge($id: ID!, $method: PullRequestMergeMethod!, $head: GitObjectID!) {
  enablePullRequestAutoMerge(input: {pullRequestId: $id, mergeMethod: $method, expectedHeadOid: $head}) {
    pullRequest {
      url
      autoMergeRequest { enabledAt }
    }
  }
}"""

const MERGEABILITY_ATTEMPTS = 3
const MERGEABILITY_SLEEP_MS = 250
const METHODS = ["squash", "merge", "rebase"]
# mergeStateStatus values that mean the pull request cannot merge as it stands.
const BLOCKING_STATE = ["BEHIND", "DIRTY", "CONFLICTING", "DRAFT"]

type Pull = {
  id: Str,
  state: Str,
  draft: Bool,
  head: Str,
  url: Str?,
  mergeable: Str,
  merge_state: Str,
  armed: Bool,
  auto_method: Str?,
}

type Policy = {auto_merge: Bool, squash: Bool, merge: Bool, rebase: Bool}
type Snapshot = {pull: Pull, policy: Policy}

proc member(value: Any, key: Str) -> Any {
  match value.require(Map[Any]) {
    Ok(table) => table.get(key) ?? null
    Err(_) => null
  }
}

proc text_of(value: Any) -> Str? {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

proc text_field(value: Any, key: Str) -> Str {
  text_of(member(value, key)) ?? ""
}

proc flag_field(value: Any, key: Str) -> Bool {
  match member(value, key).require(Bool) {
    Ok(flag) => flag
    Err(_) => false
  }
}

proc first_error(envelope: Map[Any]) -> Str? {
  var found: Str? = null
  if let Ok(items) = (envelope.get("errors") ?? null).require(List[Any]) {
    for item in items {
      if found == null { found = text_of(member(item, "message")) }
    }
  }
  found
}

proc armed_url_of(envelope: Map[Any]) -> Str? {
  match json.get(envelope, ["data", "enablePullRequestAutoMerge", "pullRequest", "url"]) {
    Ok(value) => text_of(value)
    Err(_) => null
  }
}

proc armed_at_of(envelope: Map[Any]) -> Any {
  match json.get(envelope, ["data", "enablePullRequestAutoMerge", "pullRequest", "autoMergeRequest"]) {
    Ok(value) => value
    Err(_) => null
  }
}

proc decode_snapshot(body: Str) -> Result[Snapshot, Error] {
  let decoded = json.decode(body)?
  let envelope = decoded.require(Map[Any])?
  let repo = json.get(envelope, ["data", "repository"])?.require(Map[Any])?
  let pull = json.get(envelope, ["data", "repository", "pullRequest"])?.require(Map[Any])?
  let armed = member(pull, "autoMergeRequest")
  Ok(Snapshot(
    pull: Pull(
      id: text_field(pull, "id"),
      state: text_field(pull, "state"),
      draft: flag_field(pull, "isDraft"),
      head: text_field(pull, "headRefOid"),
      url: text_of(member(pull, "url")),
      mergeable: text_field(pull, "mergeable"),
      merge_state: text_field(pull, "mergeStateStatus"),
      armed: armed != null,
      auto_method: if armed == null { null } else { text_of(member(armed, "mergeMethod"))?.lower() },
    ),
    policy: Policy(
      auto_merge: flag_field(repo, "autoMergeAllowed"),
      squash: flag_field(repo, "squashMergeAllowed"),
      merge: flag_field(repo, "mergeCommitAllowed"),
      rebase: flag_field(repo, "rebaseMergeAllowed"),
    ),
  ))
}

proc read_snapshot(client: github.Client, owner: Str, name: Str, number: Int) -> Result[Snapshot, Error] {
  let response = github.graphql(client, ARM_QUERY, {owner: owner, name: name, number: number})?
  decode_snapshot(response.body)
}

proc allowed(policy: Policy, method: Str) -> Bool {
  if method == "squash" { return policy.squash }
  if method == "merge" { return policy.merge }
  if method == "rebase" { return policy.rebase }
  false
}

pure choose_method(policy: Policy) -> Str? {
  if policy.squash { return "squash" }
  if policy.merge { return "merge" }
  if policy.rebase { return "rebase" }
  null
}

pure refused(pull: Pull, reason: Str, detail: Str?, method: Str?) -> ArmResult {
  ArmResult(outcome: .Refused, reason: reason, detail: detail, method: method, head: pull.head, node_id: if pull.id == "" { null } else { pull.id }, url: pull.url)
}

pure already_armed(pull: Pull) -> ArmResult {
  ArmResult(outcome: .AlreadyArmed, reason: null, detail: null, method: pull.auto_method, head: pull.head, node_id: if pull.id == "" { null } else { pull.id }, url: pull.url)
}

pure precheck(pull: Pull, expected: github.QualifiedHead) -> ArmResult? {
  if pull.state != "OPEN" { return refused(pull, "closed", pull.state, null) }
  if pull.draft { return refused(pull, "draft", null, null) }
  if pull.head != expected.oid { return refused(pull, "head_changed", pull.head, null) }
  if pull.armed { return already_armed(pull) }
  null
}

proc mutate(client: github.Client, owner: Str, name: Str, number: Int, expected: github.QualifiedHead, pull: Pull, method: Str) -> Result[ArmResult, Error] {
  let body = json.encode({query: ARM_MUTATION, variables: {id: pull.id, method: method.upper(), head: expected.oid}})?
  let headers: List[github.Header] = [{name: "Content-Type", value: "application/json"}]
  var detail: Str? = null
  match github.request(client, "POST", "graphql", body, headers: headers) {
    Ok(reply) => {
      if reply.status >= 200 and reply.status < 300 {
        match json.decode(reply.body) {
          Ok(decoded) => {
            match decoded.require(Map[Any]) {
              Ok(envelope) => {
                if let failure = first_error(envelope) {
                  detail = failure
                } else if armed_at_of(envelope) != null {
                  return Ok(ArmResult(outcome: .Armed, reason: null, detail: null, method: method, head: pull.head, node_id: pull.id, url: if let found = armed_url_of(envelope) { found } else { pull.url }))
                } else {
                  detail = "GitHub returned no auto-merge request"
                }
              }
              Err(failure) => { detail = failure.message }
            }
          }
          Err(failure) => { detail = failure.message }
        }
      } else {
        detail = f"GitHub returned HTTP {reply.status}"
      }
    }
    Err(failure) => { detail = failure.message }
  }
  # A concurrent arm or an ambiguous reply: the pull request is the truth.
  match read_snapshot(client, owner, name, number) {
    Ok(current) => {
      if let early = precheck(current.pull, expected) { return Ok(early) }
    }
    Err(_) => {}
  }
  Ok(refused(pull, "mutation_refused", detail, method))
}

## Arm auto-merge for one pull request at its qualified head, defaulting to
## squash, else merge, else rebase from the repository's allowed methods.
## The mutation and its eligibility checks live here so that swapping to github.arm
## when the pinned runtime exposes it is a one-line change.
export proc arm_pull(client: github.Client, owner: Str, name: Str, number: Int, expected: github.QualifiedHead, method: Str?) -> Result[ArmResult, Error] {
  let snapshot = read_snapshot(client, owner, name, number)?
  let first = snapshot.pull
  let policy = snapshot.policy
  guard first.id != "" and first.head != "" else {
    return Err(github.GithubError.Permanent("GitHub returned an incomplete pull request"))
  }
  if let early = precheck(first, expected) { return Ok(early) }
  if !policy.auto_merge {
    return Ok(refused(first, "auto_merge_disabled", f"auto-merge is disabled on {owner}/{name}", null))
  }
  var picked = ""
  if let requested = method {
    let wanted = requested.lower()
    if wanted not in METHODS {
      return Ok(refused(first, "unsupported_method", requested, null))
    }
    if !allowed(policy, wanted) {
      return Ok(refused(first, "merge_method_not_allowed", wanted, null))
    }
    picked = wanted
  } else {
    let chosen = choose_method(policy)
    if chosen == null { return Ok(refused(first, "merge_method_not_allowed", null, null)) }
    picked = chosen ?? ""
  }
  var current = snapshot
  var attempts = 1
  while current.pull.mergeable == "UNKNOWN" and attempts < MERGEABILITY_ATTEMPTS {
    time.sleep(MERGEABILITY_SLEEP_MS * 1ms)
    current = read_snapshot(client, owner, name, number)?
    if let early = precheck(current.pull, expected) { return Ok(early) }
    attempts += 1
  }
  let pull = current.pull
  if pull.mergeable == "UNKNOWN" {
    return Ok(refused(pull, "mergeability_unknown", pull.mergeable, picked))
  }
  if pull.mergeable == "CONFLICTING" or pull.mergeable != "MERGEABLE" or pull.merge_state in BLOCKING_STATE {
    let detail = if pull.mergeable != "MERGEABLE" { pull.mergeable } else { pull.merge_state }
    return Ok(refused(pull, "conflicting", detail, picked))
  }
  mutate(client, owner, name, number, expected, pull, picked)
}
