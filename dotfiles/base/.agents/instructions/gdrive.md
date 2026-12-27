# Google Drive transfers

Copy files to or from Google Drive, or move them to its trash, with `gdrive`. Do not use rclone, a new OAuth client, browser automation or a mounted drive. `gdrive --help` is the complete reference.

- Run `gdrive auth status --json` first. Exit 4 means nobody has signed in on this host: report that and stop. Only the owner runs `gdrive login`.
- A signed-in profile is not permission to use it. Use the profile and `drive://` alias the task or repository names, pass `--profile` explicitly, and never bind another alias to get around a missing one.
- Give each upload a new name, such as a timestamp or content hash, and leave earlier ones in place. Use `--overwrite` or `sync` only when the task calls for replacing files.
- Remove only what the task names or what you created yourself in it: `gdrive rm` for a file or folder, `gdrive rb` for a whole root. Both move to Drive's trash, which Drive purges after 30 days. Check the target with `--dryrun` first.
- Take the result from the JSON receipt: `outcome` `verified` with the object `id` and `sha256`. Exit 7 means run the same command again; for other codes read the [contract](https://github.com/joshuarli/gdrive/blob/master/docs/cli-contract.md).
- Keep the only local copy until an upload is verified. Upload a database from a snapshot, never from its live files.
- Never print, copy or commit anything under `~/.config/gdrive` or `~/.local/state/gdrive`.

For a defect in gdrive, follow [owned-tool maintenance](owned-tools.md).
