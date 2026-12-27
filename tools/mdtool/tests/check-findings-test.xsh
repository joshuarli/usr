##! Composite check contract with supplied findings and no repository access.
use check_findings as check

let sample = {code: "L001", severity: "error", file: "AGENTS.md", line: 5, col: 1, message: "missing", target: "a.md"}
let dup = {code: "T004", severity: "warn", file: "AGENTS.md", line: 5, col: 1, message: "missing", target: "a.md"}
let other = {code: "T004", severity: "warn", file: "AGENTS.md", line: 6, col: 1, message: "missing", target: "a.md"}
let relative = {code: "P001", severity: "warn", file: "src/read.rs", line: 2, col: 1, message: "pointer", target: "a.md"}
let outside = {code: "P001", severity: "warn", file: "src/read.rs", line: 3, col: 1, message: "pointer", target: "b.md"}
let combined = check.combine({links: [sample], refs: [], consumers: [], pointers: [relative, outside], dups: [], router: [dup, other]}, ["a.md"], ["a.md"], ["a.md"])
assert combined == [sample, relative, other]
let managed = check.managed_skills("[[skills]]\nname = \"remote\"\nsource = \"owner/repo\"\n[[skills]]\nname = \"local\"\nsource = \"path:tools\"\n")
assert managed == [{prefix: ".agents/skills/remote/", source: "owner/repo"}]
assert [f.message for f in check.finish([], [], ["a.md", "ctx.md"], ["a.md"], [], [], [])] == ["file is missing or unreadable", "context file is missing or unreadable; analysis may be incomplete"]
print "mdtool composite findings passed"
