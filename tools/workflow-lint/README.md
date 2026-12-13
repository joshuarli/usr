# workflow-lint

Lint GitHub Actions workflows and action metadata using XSH's positioned YAML composer.

```sh
workflow-lint [--profile=correctness|default|strict] [--format=text|json] [--select=id,...] [files ...]
```

With no files, the CLI discovers tracked and untracked non-ignored workflows under
`.github/workflows/` and files named `action.yml` or `action.yaml`. It returns 0
on clean input, 1 for findings, and 2 for usage and source read errors. The
`default` profile adds schema and security rules to `correctness`. The `strict`
profile adds permission and timeout guidance. `--select` filters the chosen
profile. JSON findings report the file, one-based line and column, rule ID,
severity, message, and a `fixable` flag set to false.

The launcher supports macOS ARM64 and Linux musl ARM64 and x86-64. Input files
must be regular UTF-8 files up to 16 MiB. Explicit symlinks are rejected.

The CLI reads `.github/workflows/actions.lock` from the Git root, or from the
current directory outside Git. A mutable reference produces an `unpinned-uses`
finding unless it invokes an action and its workflow lists the dependency's pin
in the lock. Reusable workflow calls still require a full commit SHA.
A malformed
or unsupported lockfile exits 2. Use `gh actions-lock --verify-local --fail-on-warning`
for lock verification. The linter reads the
[v0.0.3 lockfile schema](https://github.com/github/actions-lockfile/blob/main/schema/lockfile-v0.0.3.json).

## Verify

From the repository root:

```sh
mkdir -p .work/tmp
TMPDIR="$PWD/.work/tmp" sh tools/workflow-lint/check.sh parity
TMPDIR="$PWD/.work/tmp" sh tools/workflow-lint/check.sh default
TMPDIR="$PWD/.work/tmp" sh tools/workflow-lint/check.sh --reference
```

The first two checks run in the registry. The last also runs the legacy pinact
CLI offline on the corpus. All three use the installed
workflow-lint launch path and require a runtime with `yaml.compose`.

`sources.jsonl` preserves source bytes and logical paths from pinact's checked-in
corpus and YAML inputs exercised by its lint, expression, security, parser, and
fix tests. Test names in the paths identify the original inputs. The
`fixtures/composer` paths exercise additional YAML composition differences.
The corpus includes usr and repomod workflows, a laputa-systems release
workflow, and examples from actionlint, jactionlint, and zizmor.

`pinact-findings.jsonl` records strict findings with `fixable` normalized to false
and the catalog-only rule removed. YAML syntax findings compare by file, rule ID,
and severity, with one finding per affected file. The paths in `divergences`
use the recorded XSH results in `composer-findings.jsonl`. The check fails on
unlisted differences and compares the finding order as emitted.
