"""Install the pinned Pi runtime for one target and print its release directory.

Run by the buildlib Python (the CI script's `bootstrap/buildlib-run`), because
`pi_release` imports `buildlib.archive`:

    sh bootstrap/buildlib-run -- -P -s tools/code-mode/ci_pi_install.py PREFIX TARGET CACHE

TARGET is a runtime.pin.json target: darwin-arm64, linux-x64 or linux-arm64. The install
is pi_release.install: archive size and sha256 are checked against the pin, and the
provenance digest against the pin too.
"""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "sync"))
import pi_release


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print("usage: ci_pi_install.py PREFIX TARGET CACHE", file=sys.stderr)
        return 2
    prefix, target, cache = argv
    print(pi_release.install(Path(prefix), pi_release.load_pin(), target, Path(cache)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
