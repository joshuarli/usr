# instabox setup

`tools/instabox/setup` converges this host's instabox setup to one state, and is safe to rerun: each run checks first and changes only what differs.

```sh
tools/instabox/setup            # install or refresh, then converge
tools/instabox/setup --check    # change nothing; exit 1 naming each drift
tools/instabox/setup --dry-run  # print what would change
```

The launcher resolves the `usr` root from its own path, so it also runs by absolute path from another checkout (`~/usr/tools/instabox/setup` from `~/repos/laputa-systems/stuff`). Machine and Secret state is org-level, never repo-level; the script assumes no repo layout beyond its own pinned XSH runtime. Local development only; CI uses `INSTABOX_API_KEY`.

## What converges

1. The instabox CLI and agent skills, through `npx instabox@latest` (the skills step alone when the CLI is already present).
2. A sign-in. With `INSTABOX_API_KEY` set, that key is the sign-in. Otherwise the script needs an existing session, or `--login`, which runs the device-code installer and relays the page and code. Without either it exits 3 and changes nothing past the skills step.
3. One machine (default name `work`, default template and plan size), created with `--no-vault --secrets none` only when missing. An existing machine in another org is refused. A stopped machine is started; nothing is ever deleted, resized, or recreated.
4. The org Secret `GH_TOKEN`, limited to exactly `api.github.com` and `github.com`, read from `gh auth token` into the CLI's standard input and never printed, logged, or written to a file. New machines keep the legacy Vault off; the Secret is selected on the machine while keeping any names already selected, then pushed.
5. Verification from inside the machine: the `GH_TOKEN` placeholder is present, and `gh api user` returns the same login as local `gh`.

`--skip-secret` omits steps 4 and the in-box check. `--machine NAME` and `--org ORG` override the defaults; the org otherwise resolves from the sign-in.

Secrets only cover credentials a client sends in an HTTPS header to the listed hosts. A database URL, a signing key, or a token for another API needs its own Secret (or its own setup on the box): add it with `instabox secrets set NAME --org ORG --host HOST`, entering the value at the hidden prompt, then select it on the machine. Git over HTTPS on the box needs a credential helper such as `gh auth setup-git`, so git receives the placeholder.

## Working in a box

The installed InstaBox agent skills cover the CLI. These host and fleet conventions keep a box useful for build and test work:

- Work under `/data`. The root disk is small and often nearly full; `/data` is the persistent disk and `/data/home` is `HOME`. Clone repositories and keep toolchains, caches and `TMPDIR` under `/data` before building.
- The free plan has one machine. Reuse an existing stopped box when it has what you need, and stop it when done; reserve `rm` and one-shot `run` for boxes you can discard.
- `exec` stops a command after 60 seconds by default and 600 seconds at most. Pass `--timeout` for long builds and tests, or use `exec --background` with `jobs wait` and `jobs logs -f`. The box's own runtime cap and idle pause still apply.
- Clone or push the revision being tested and copy only needed files with `push`, `pull` or `cp`. `GH_TOKEN` is an org Secret for HTTPS headers; git in the box still needs `gh auth setup-git` to use its placeholder.
- Use InstaBox for disposable cloud Linux proof or work needing sudo. Use [boxes](https://github.com/joshuarli/iac/blob/master/boxes/README.md) for owned local or SSH environments, detached jobs, copies, and agent swarms.

## Development

`dotfiles/instabox-test.xsh` drives the launcher against fake `instabox`, `gh`, and `npx` binaries: help and usage, a converged check, applying twice, dry-run, drift repair, keeping an existing selection, and the sign-in requirement.

```sh
TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh instabox
```

`--check` and `--dry-run` prove the local script logic against fakes only.
They do not prove live service behavior; run `tools/instabox/setup --check`
for that.
