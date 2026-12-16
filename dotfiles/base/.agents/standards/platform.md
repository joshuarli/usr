+++
name = "platform"
summary = "Honor the supported targets declared by the project; trim only outside that contract."

[[trigger]]
paths = ["*", "!*.md", "!*.txt", "!*.rst", "!*.svg", "!*.snap", "!*.lock", "!*.lock.json", "!fixtures/", "!tests/fixtures/"]
content = [
  '\bcfg!?\((.*\b)?(windows|unix|target_os|target_family|target_arch|target_env|target_pointer_width|target_endian|target_vendor)\b',
  '\bbuiltin\.(os|cpu)\.',
  '\bsys\.platform\b|\bplatform\.(system|machine)\(|\bos\.name\s*[=!]=|\bprocess\.(platform|arch)\b|\bruntime\.GOOS\b|\b#if\s+os\(',
  '\b(win32|win64|windows-(msvc|gnu)|pc-windows|mingw|cygwin|msys2?)\b|\.(exe|dll|msi|ps1|bat|cmd)\b',
  '\b(i[3-6]86|x86_64-apple-darwin|armv[67]|arm-unknown|thumbv|riscv(32|64)|powerpc|ppc64|s390x|mips|loongarch|sparc|freebsd|netbsd|openbsd|dragonfly|illumos|solaris|android|ios)\b',
  '\b(x86_64|aarch64)-unknown-linux-gnu\b|\bmanylinux\w*|\bmusllinux\w*|\bmacosx_\d+_\d+_\w+',
  '\bruns-on:|\btarget-cpu\b|\bMACOSX_DEPLOYMENT_TARGET\b|\bmacos-version-min\b|\b(--platform|platforms):?\s*\S*linux/',
  '\b(supportedArchitectures|required-environments|environments)\s*[=:]',
]

[examples]
match = [
  { path = "src/fs.rs", text = "#[cfg(windows)]\nfn sep() -> char { '\\\\' }\n" },
  { path = "tools/run.py", text = "if sys.platform == 'win32':\n    pass\n" },
  { path = "src/os.zig", text = "if (builtin.os.tag == .windows) {}\n" },
  { path = ".github/workflows/ci.yml", text = "    runs-on: ubuntu-26.04-arm\n" },
  { path = "Makefile", text = "TARGETS := x86_64-unknown-linux-musl aarch64-unknown-linux-gnu\n" },
  { path = "pyproject.toml", text = "[tool.uv]\nenvironments = [\"sys_platform == 'linux'\"]\n" },
]
skip = [
  "README.md",
  { path = "src/parse.rs", text = "fn parse(line: &str) -> usize { line.len() }\n" },
  { path = "Cargo.lock", text = "name = \"windows-sys\"\n" },
  { path = "docs/platform.md", text = "#[cfg(windows)]\n" },
]
+++

# Platform

The repository owns its supported targets, directly or by adopting a shared
policy. Do not infer support or exclusion from the current host or an
unrelated project. If the scope is unclear, preserve existing behavior and
clarify it before trimming.

## Code

- Name supported OS, architecture, libc, deployment and CPU floors, relevant
  filesystems and compile-only targets. Distinguish CI hosts from targets.
- Trim code only for explicitly excluded targets. Unsupported builds fail
  clearly rather than compiling stubs. Don't widen or narrow support through a
  matrix, artifact, dependency or installer edit by accident.
- Check dependencies on each affected supported target. A lockfile entry alone
  is not evidence a target uses it. Scope platform resolution where supported.
- Exercise the filesystem guarantees the project needs: case sensitivity,
  timestamps, executable bits, links, ownership and metadata. Query page size.
- Build for the declared CPU floor. Test both baseline and runtime-dispatched
  paths. Distinguish native, compile-only and emulated evidence.

## Adoption

Make the accepted targets one project-owned contract. Remove code and jobs
only for excluded targets, verify the built and distributed artifacts on the
supported floor, and report which claims remain unverified.
