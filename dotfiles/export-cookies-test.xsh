use xsh_test

let source = p".".resolve()?
let script = fp"{source}/dotfiles/darwin/.local/bin/export-cookies.py"
let cipher = "5fbb806e79f3776dfb604ca7ae450fe1270260f95ffd734bcf8e5ea5225978da373605f2ee4199d21edb37585dfe0bc7"
let key = "000102030405060708090a0b0c0d0e0f"
let adapter = r"""
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("export_cookies", sys.argv[1])
assert spec is not None and spec.loader is not None
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
try:
    value = module.decrypt_chrome_value(b"v10" + bytes.fromhex(sys.argv[2]), bytes.fromhex(sys.argv[3]), "example.com")
except ValueError as failure:
    print(type(failure).__name__)
    sys.exit(1)
print(value, end="")
"""

proc decrypt(ciphertext: Str, secret: Str) -> Result[xsh_test.Run, Error] {
  let python = process.which("python3")?
  xsh_test.exec([python.display(), "-I", "-B", "-c", adapter, script.display(), ciphertext, secret], source)
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "v10-value-strips-host-hash" => {
      let result = decrypt(cipher, key)?
      xsh_test.same_int("decrypt exit", result.code, 0)?
      xsh_test.same("decrypted value", result.out, "session=abc123")
    }
    "wrong-key-is-rejected" => {
      let result = decrypt(cipher, "01010101010101010101010101010101")?
      xsh_test.same_int("wrong key exit", result.code, 1)?
      xsh_test.expect(result.out.trim() in ["ValueError", "UnicodeDecodeError"], result.out + result.err)
    }
    "truncated-ciphertext-is-rejected" => {
      let result = decrypt(cipher[0..cipher.byte_len() - 2], key)?
      xsh_test.same_int("truncated ciphertext exit", result.code, 1)?
      xsh_test.expect(result.out.trim() in ["ValueError", "UnicodeDecodeError"], result.out + result.err)
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let platform = run.text uname -s
if platform.trim() != "Darwin" {
  print "SKIP CommonCrypto is macOS-only"
  exit 0
}
let cases = if args.len() > 0 { args } else {[
  "v10-value-strips-host-hash", "wrong-key-is-rejected", "truncated-ciphertext-is-rejected",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
