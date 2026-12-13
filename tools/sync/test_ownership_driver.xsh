##! Print sync_ownership's fingerprint of a path for test_xsh_ownership.py: `KIND PATH`, where kind DX counts every `__pycache__`; null when the path is absent or not of the kind.

use sync_ownership

let digest = if args[0] == "DX" {
  sync_ownership.exact_fingerprint(Path(args[1]), "D")?
} else {
  sync_ownership.fingerprint(Path(args[1]), args[0])?
}
print (digest ?? "null")
