+++
name = "platform"
summary = "Fleet software supports exactly Linux 7+ on amd64 (x86-64-v3 with ADX, AES-NI and PCLMULQDQ) and arm64 (Armv8-A with crypto) with musl, and macOS 27+ on arm64, on ext4, xfs, apfs and exfat; everything else is excluded and trimmed, not tolerated."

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

The fleet supports a closed set of platforms. Code for anything outside it is dead weight: it costs build time, dependencies, review and tests, and it hides the real contract. Trim it instead of keeping it working.

## Supported set

| Dimension | Supported | Notes |
| --- | --- | --- |
| Linux | kernel 7.0 or newer, `x86_64` and `aarch64` | Targets `x86_64-unknown-linux-musl` and `aarch64-unknown-linux-musl` |
| macOS | 27.0 or newer, Apple silicon only | Target `aarch64-apple-darwin`, deployment target 27.0, Xcode 27 SDK |
| libc | musl on Linux, the system libc on macOS | Nothing links glibc. A glibc host, such as a hosted Ubuntu runner, is supported only for running static musl binaries |
| CPU floor | x86-64-v3 plus ADX, AES-NI and PCLMULQDQ (Intel Broadwell, AMD Zen 1 and newer); Armv8-A with the crypto extension | Set by the fleet TLS stack: Graviola requires exactly these. Newer instructions are selected at run time over this floor |
| Word size and byte order | 64-bit, little-endian | Delete 32-bit and big-endian paths |
| Page size | 4 KiB, 16 KiB and 64 KiB | Query the page size; never hardcode 4096 |
| Filesystems | ext4, xfs, apfs, exfat | Also tmpfs, overlayfs, virtiofs and 9p, which hosts, containers and VMs put under every program |
| Userland | BusyBox, GNU coreutils on glibc runners, macOS BSD userland | `portability` owns the shared-command rules |
| Service managers | OpenRC on Linux, launchd on macOS | systemd units are excluded |
| Toolchains and runtimes | the versions pinned in `fleet/policy/` of `laputa-systems/stuff` | Those pins are the floor; do not restate them in a repository |
| Web UIs | the current stable Safari, Chromium and Firefox on supported OSes | No polyfills or fallbacks for older engines |

Compile-only targets are not hosts: `wasm32` builds for Cloudflare Workers and browsers, and LLVM's BPF and WebAssembly backends. Name each one where it is built. Nothing else is supported for running.

BSD is incidental. Keep code that BSD shares with macOS through POSIX, but write no BSD-only code, run no BSD CI and publish no BSD artifacts. Every other platform is excluded, including Windows, WSL as a target, Intel macOS, x86_64 CPUs or emulators below that floor (Haswell, and Rosetta, which lacks AVX2, so amd64 builds do not run under emulation on Apple silicon), Armv8 cores without the crypto extension, iOS, Android, 32-bit and big-endian CPUs, RISC-V, glibc-linked Linux builds, NTFS, FAT32, btrfs, ZFS, NFS and SMB.

## Code

### Trim, do not guard

- Delete code that exists only for an excluded platform: `cfg(windows)` and `target_os` branches for other OSes, `sys.platform == 'win32'` and `process.platform === 'win32'` checks, `.exe` suffixing, drive letters, `\` separators, CRLF writers, and big-endian or 32-bit arithmetic paths. Collapse the remaining branch.
- Name the supported targets once, at compile or configure time. An excluded target fails to build with a message naming the supported set; it does not compile with stubs. `os-boundaries` owns how a per-OS mechanism sits behind one contract.
- Do not add an excluded target to a build matrix, release matrix, runner list, OCI platform list, wheel tag, npm platform package, Homebrew-style formula or installer.

### Dependencies

- Cargo resolves every target into `Cargo.lock`, so excluded-platform crates such as `windows-sys` in the lockfile are not a finding. A dependency is a finding when `cargo tree --target <triple>` for a supported triple pulls it in, or when a feature enabled only for an excluded platform is turned on.
- Restrict resolution where the ecosystem allows it: uv `[tool.uv] environments` to Linux and macOS; pnpm `supportedArchitectures` to `linux` and `darwin` with `x64` and `arm64`, and `musl` for libc; and `--platform` lists of `linux/amd64` and `linux/arm64` for OCI.
- Prefer a dependency that does not drag in excluded-platform code. When choosing between two, the one with fewer excluded-platform features wins at equal quality.

### Filesystems

- APFS and exfat are usually case-insensitive. Two paths that differ only by case are the same file. Tests must not pass only because of it, as a `lib`/`LIB` mutant does.
- User data and checkouts must work on exfat. Committed trees contain no symlinks and no names that exfat rejects (`"*/:<>?\|`, control characters, names over 255 bytes). Committed scripts run through their interpreter (`sh script.sh`, `python3 tool.py`), never through an executable bit. Build trees and state stores may require ext4, xfs or apfs, and they say so at startup with a clear error.
- exfat has no hard links, no Unix permissions, no xattrs and no owner. Code that reads or writes user data does not depend on them, and it detects their absence instead of failing obscurely.
- Timestamp resolution differs: exfat keeps 10 ms. Never compare times more finely than the filesystem keeps.

### CPU and memory

- Build for the floor: `-march=x86-64-v3 -madx -maes -mpclmul` (Rust: `-C target-cpu=x86-64-v3 -C target-feature=+adx,+aes,+pclmulqdq`) and `-march=armv8-a+crypto`, and `apple-m1` on macOS. Faster paths for newer instructions are chosen at run time and tested against the floor path. Do not build above the floor without a run-time check.
- Use the OS page size (`sysconf(_SC_PAGESIZE)`, `rustix::param::page_size`, `std.heap.pageSize()`) for mappings, guards and alignment.

**The test:** would this line build, run, or be downloaded on any platform outside the supported set? If so, it goes.

Test on the floor: musl on Linux amd64 and arm64, and macOS arm64, on a case-insensitive volume where filesystem behavior matters. Hosted runners `ubuntu-26.04`, `ubuntu-26.04-arm` and `xcode-27` cover the three targets.

## Adoption

Apply these only when bringing a whole repository up to this standard with `/standardize`, not at the completion gate.

- Remove excluded-platform code, workflow jobs, release targets, installers and documentation claims. Replace "works on Windows" notes with the supported set.
- Run `cargo tree --target` for each supported triple and drop dependencies or features only an excluded platform needed. Add the uv, pnpm and OCI restrictions above.
- Move committed symlinks to generated ones, rename case-colliding or exfat-invalid files, and invoke committed scripts through their interpreter.

**Report:** platform code and targets removed, dependencies dropped, resolution restrictions added, and filesystem or CPU-floor issues found and fixed.
