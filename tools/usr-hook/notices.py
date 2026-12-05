"""Write or check THIRD-PARTY-NOTICES.txt, the license notices shipped in every usr-hook release archive.

The notices cover what the release binary links: every crate on a normal dependency edge of
`Cargo.lock` for any target, the Rust standard library, and musl for the static Linux builds.
Each crate must offer MIT and ship a LICENSE-MIT file; anything else fails instead of being skipped.

    python3 -I tools/usr-hook/notices.py          # rewrite the notices file
    python3 -I tools/usr-hook/notices.py --check  # exit 1 when it differs from Cargo.lock
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent
MANIFEST = ROOT / "Cargo.toml"
NOTICES = ROOT / "THIRD-PARTY-NOTICES.txt"
MUSL = ROOT / "notices" / "musl-COPYRIGHT"
RULE = "=" * 72
MIT_PERMISSION = """\
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
"""


@dataclass(frozen=True)
class Crate:
    name: str
    version: str
    license: str
    directory: Path


def offers_mit(expression: str) -> bool:
    """True when MIT alone satisfies the SPDX expression: a top-level OR alternative, or the whole expression."""
    return "MIT" in (part.strip("() ") for part in re.split(r"\s+OR\s+", expression)) and " AND " not in expression


def render(crates: list[Crate], musl: str) -> str:
    sections = [
        "usr-hook includes the following third-party software. Each crate is used\n"
        "under its MIT license option; the full license text follows each name.",
        "Rust standard library (Apache-2.0 OR MIT, used under MIT)\n"
        "Copyright: The Rust Project Developers (see https://thanks.rust-lang.org)\n\n" + MIT_PERMISSION,
    ]
    for crate in sorted(crates, key=lambda crate: (crate.name, crate.version)):
        if not offers_mit(crate.license):
            raise ValueError(f"{crate.name} {crate.version} does not offer MIT alone: {crate.license}")
        path = crate.directory / "LICENSE-MIT"
        try:
            text = path.read_text()
        except OSError as error:
            raise ValueError(f"{crate.name} {crate.version} has no readable LICENSE-MIT: {error}") from error
        sections.append(f"{crate.name} {crate.version} ({crate.license}, used under MIT)\n\n{text.strip()}\n")
    sections.append("musl libc (MIT), statically linked into the Linux builds\n\n" + musl.strip() + "\n")
    return ("\n" + RULE + "\n\n").join(section.rstrip("\n") + "\n" for section in sections)


def cargo(*args: str) -> str:
    return subprocess.run(["cargo", *args, "--locked", "--manifest-path", str(MANIFEST)],
                          capture_output=True, text=True, check=True).stdout


def linked_crates() -> list[Crate]:
    """Crates on a normal dependency edge for any target, excluding usr-hook itself."""
    tree = cargo("tree", "--target", "all", "-e", "normal,no-proc-macro", "--prefix", "none", "--format", "{p}")
    linked = {tuple(line.split()[:2]) for line in tree.splitlines() if line}
    metadata = json.loads(cargo("metadata", "--format-version", "1"))
    crates = []
    for package in metadata["packages"]:
        if package["source"] is None:
            continue
        if (package["name"], f"v{package['version']}") not in linked:
            continue
        crates.append(Crate(package["name"], package["version"], package["license"] or "",
                            Path(package["manifest_path"]).parent))
    return crates


def main(argv: list[str]) -> int:
    if argv not in ([], ["--check"]):
        print("usage: notices.py [--check]", file=sys.stderr)
        return 2
    try:
        text = render(linked_crates(), MUSL.read_text())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"notices: {error}", file=sys.stderr)
        return 1
    if argv == ["--check"]:
        current = NOTICES.read_text() if NOTICES.exists() else None
        if current != text:
            print(f"notices: {NOTICES.name} is stale; run python3 -I tools/usr-hook/notices.py", file=sys.stderr)
            return 1
        return 0
    fd, staged = tempfile.mkstemp(prefix=f".{NOTICES.name}.", dir=NOTICES.parent)
    try:
        with os.fdopen(fd, "w") as stream:
            stream.write(text)
        os.replace(staged, NOTICES)
    finally:
        if os.path.exists(staged):
            os.unlink(staged)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
