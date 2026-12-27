# XFX/XD durable-lane fixture

Offline namespace fixture and test for the opt-in usr durable XD lane that
[the XD-01/XD-02 rows](../../docs/verification/xfx-xd-retirement-2026-12-26.md)
record: the bridge's `xd-run`/`xd-drive` entrypoint selects the XFX `xd_driver`
behind `xfx-worker` through usr's existing claims, leases, session records,
owner receipts and host admission, with no second coordinator or daemon.

`run.sh [NAMESPACE]` builds a disposable namespace under `<repo>/.work/tmp/`
and runs `fixture.xsh`. It needs the XFX and XD source checkouts
(`XFX_SRC`, default `~/repos/xfx`; `XD_SRC`, default
`~/repos/laputa-systems/xd`) because the pinned XFX archive does not carry
`integrations/xd`; the XFX XMCP module tree is found via `XFX_MODULES` or
the installed payload/dev cache. `test.sh` skips with a diagnostic when the
checkouts are absent, so the offline suite stays green elsewhere; it runs
`test.xsh` under the repository's pinned XSH runtime otherwise.

The fixture drives the real bridge CLI in a copied checkout with a scratch
HOME, repository and lane worktree, a scripted loopback upstream behind the
bridge's `xfx_provider_proxy.xsh` and a fake `opencode` auth command. It proves:

- with `xfx-worker` off (the defaults), `xd-run` refuses with the opt-in
  message and creates no store, session record or lease;
- with `xfx-worker` and `xfx` enabled, `xd-run` admits a session on the
  opencode-go XFX route, claims the worktree lease, writes the `xd` session
  record and receipt, runs the real `xd_driver` on the explicit canonical
  store (`$XDG_STATE_HOME/xd/fleet.sqlite`), records `done`/`completed` with
  the generation, and releases the lease;
- a second `xd-run` while the held drive call owns the lease is refused
  `Worktree already has active worker` without a new session record, and
  `xd-drive` on that session while its owner is live is refused;
- `cancel` refuses an XD lane (the XD store owns cancellation);
- `xd-drive` reopens the store for a new owner generation without submitting
  the turn again, and refuses a different store;
- `xd.xsh observe STORE --jsonl` reports the durable task read-only with no
  ownership taken;
- the outer HOME, production bridge journal and source checkout stay
  unchanged.

Requirements: run from the usr repository with `TMPDIR="$PWD/.work/tmp"`
(the test wrapper sets it). It never edits the source checkout or changes usr
defaults.
