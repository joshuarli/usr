# Hillclimb score comparison

Use the pinned usr runtime from the root of this checkout. The example uses the Darwin arm64 row of bootstrap/xsh-runtime.lock. Substitute the matching locked triple on Linux.

```sh
sh bootstrap/xsh-run aarch64-apple-darwin bootstrap/xsh-runtime.lock tools/hillclimb/test.xsh
sh bootstrap/xsh-run aarch64-apple-darwin bootstrap/xsh-runtime.lock tools/hillclimb/compare.xsh -- accepted.json "$base" candidate.json "$head" --qualify
```

A trusted coordinator supplies two exact Git revisions and two independently generated reports. The project adapter must run from an immutable checkout, verify artifact contents, detect fallback execution and compare the actual effects. Never accept a report from the candidate. This command compares evidence. It cannot establish that a process ran, grant a review or move a branch.

## Version 1

Each report has integer `version` 1, a 40-character Git `subject`, SHA-256 digests `evaluator` and `corpus`, and a nonempty `cases` array. Use lowercase hex. Each row has the following fields.

| Field | Contract |
| --- | --- |
| profile, id | Unique pair of portable names using letters, digits, dot, slash, underscore or hyphen |
| reference, expected | Fixed SHA-256 of canonical oracle evidence and expected status |
| artifact, observed | Corresponding candidate digest and status. Empty strings when unobserved |
| applicable | Boolean. False exactly for reviewed exclusions |
| outcome | native, unsupported, incorrect, blocked, delegated, untested, excluded or reference_failure |
| reason | Required for every result except native. Exclusion reasons are frozen |

For native results the adapter hashes the same canonical observable fields on both sides. Retain full raw artifacts separately. A new reference, applicability, case set, evaluator or corpus requires an independently reviewed baseline. Compare IDs within each profile even when two profiles share a case name.

The JSON delta lists gained and remaining IDs and counts required and native cases. A lost native case or invalid comparison fails before emitting a delta. Ordinary comparison permits unchanged coverage. Require a nonempty gained list for a score increase. With `--qualify`, incomplete coverage emits the delta and exits 1. Full campaign closure still requires target coverage, independent review and the owner checkpoint.
