# Vertical slice research contract (coordinator-owned)

A slice answers: "how do I legitimately suppress this feature, and what
does it take with it?" — not "what does this binary do".

Output: `tools/debloat-mac/catalog/slice-<name>.json` — an array of
catalog entries for every component in the slice, PLUS a `slice` metadata
object as the FIRST element:

```json
{
  "slice": "apple-intelligence",
  "feature": "Apple Intelligence",
  "build": "27.2.1-26B131",
  "configuration": [
    {"control": "preference", "domain": "com.apple.assistant", "key": "...",
     "semantics": "what the key does", "scope": "user|system", "evidence": "documented|inferred", "persistence": "survives reboot|unknown"},
    {"control": "restriction", "key": "allowAppleIntelligence", "semantics": "...", "evidence": "...", "persistence": "..."},
    {"control": "launchctl", "label": "com.apple.intelligenceplatform...", "semantics": "...", "evidence": "..."}
  ],
  "userspace": ["ids of catalog entries in this slice"],
  "assets": ["MobileAsset types / downloadable families, if any"],
  "limitations": ["what cannot be suppressed and why"],
  "status": "research-only"
}
```

Rules:
- `configuration` entries are facts about controls, not wishes.
  Preference existence alone is NOT evidence of a functional switch —
  record `semantics` only if you verified the key or know it from
  documented behavior; otherwise mark `inferred` and say so.
- Every userspace entry follows the normal shard schema (SHARDS.md).
  Default disposition `unknown`; necessity may be `optional` for
  feature-only components when evidence supports it; control
  `supported`/`experimental` REQUIRES a mechanism.
- Security floor: BlastDoor / Airlock / sandboxed boundary services
  are never optional/suppressible.
- Read-only host inspection only. No mutation. No SIP bypass, no
  file deletion, no plist editing.
- Report: control count by type, userspace count, and the strongest
  suppression path you found (or "none established").
