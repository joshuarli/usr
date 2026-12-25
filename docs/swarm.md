# swarm

`swarm` forks a [boxes](https://github.com/joshuarli/iac/blob/master/boxes/README.md) environment once for each task and starts an agent for each fork. The agents run on this machine. Their only tools act inside the forks, so in a container nothing they do to files, Git or processes reaches this machine. [What is proven and what is trusted](#what-is-proven-and-what-is-trusted) says how far that goes.

```sh
swarm run --boxes xsh --host threadripper --tier worker parser.md lexer.md
swarm wait .work/tmp/swarm/ID-xsh --timeout 3600
swarm fetch .work/tmp/swarm/ID-xsh xsh-1 --into ~/repos/xsh
```

`swarm -h` lists every command and option.

## What a run does

1. It refuses a native environment unless it is named with `--native` instead of `--boxes`. A native environment isolates nothing: its commands run as you.
2. It refuses a workspace that is not a Git repository or has uncommitted changes, because a fork would carry them into every agent's result.
3. It writes `swarm.json`, runs `boxes --operation ID fork --count`, and adds the names of the forks before any agent starts. If it is killed in between, `swarm status` prints the `boxes` command that names the forks: boxes answers a repeated ID with the first result.
4. In each fork it starts the branch `swarm/ENV-ID`. If the fork has no Git identity, it gets `ENV@swarm.invalid`.
5. It starts one detached Claude Code lane for each fork through [agent-run](agent-run.md) with `--only-mcp`. The agent starts in an empty directory outside any repository, because Claude Code tells its model the working directory and the state of the repository around it. The log that `swarm status` names grows while the agent works. If the machine has no room for a fork (boxes exits 75), the task is not started. `--wait SECONDS` tries such starts again for that long, counted for all tasks together, and `swarm run` returns only then.

`swarm status` and `swarm wait` report each agent's state, branch, commits, changed files and uncommitted files. They read `swarm.json` and the lanes' records, so they work after the shell that started the run is gone. What they say about commits and files is what the environment says. Only `swarm fetch` checks it.

An agent that ended well has the state `succeeded` only if its branch has a commit. Without one it is `no-commits`, and `no-results` if its environment cannot be read, for example because it is gone. `swarm wait` exits with 0 only if every agent succeeded.

Nothing is removed, whether an agent succeeds, fails or is stopped. Remove a fork with `boxes rm ENV`.

## The agent's tools

`swarm serve` is an MCP server with the tools `run`, `git`, `read`, `write`, `edit`, `list` and `search`. Each call is a command that `boxes exec ENV` runs inside.

- **Paths.** A path is an argument of a program inside. This machine never opens a path of the workspace, so a link, a hook or a Git setting that code inside planted has nothing here to act on.
- **Contents.** File contents go through standard input, and names and patterns through arguments. None of them becomes part of a shell script.
- **Variables.** `boxes` is started with only the few variables that it needs, such as `PATH` and `HOME`. Model credentials stay with the agent's process. A native environment sees those few, and a container none of them.
- **Output.** boxes passes on at most 1 MiB of a command's output, and as much of its errors, and ends the command once it prints more. The rest is dropped inside the environment: the container engine also serves others and must not carry what nobody reads. If boxes sends more all the same, it is cut off here at the same size. One answer holds at most 32 KiB, errors included. Control characters other than newline and tab are spelled out in it, such as `\u001b`, because a person may read the log in a terminal.
- **Time.** boxes ends a command after 120 seconds unless the agent asks for another limit, at most an hour. If boxes does not end, it is ended here 20 seconds later.
- **Background.** When a command ends or a limit ends it, boxes ends every process that it started. In a container the command runs in a container of its own, which shares the environment's files, `/tmp` and network, so that every process in it ends, also one that leaves its session and drops its variables, as `env -i setsid` does. In a native environment boxes ends the command's process group and session and every process below it. A process that starts a session of its own and whose parent has already exited runs on there.
- **boxes.** These limits need `boxes exec --timeout` and `--max-output`, from boxes 0.4.0. swarm uses the boxes on `PATH`, or else `~/repos/iac/bin/boxes`, and with `--host` the boxes of that host, which must have the same version.

Claude Code was chosen because it can refuse all of its own tools, a test can prove that without a model, and agent-run already runs it detached with a log and a record. Pi has the same switch but no agent-run harness, and the Pi setup here needs its extensions. FX has permission modes instead of a switch.

## Bringing work back

`swarm fetch` lets Git inside make a bundle of the branch. The bundle goes into a new repository first, and is checked there. It is refused unless all of this is true:

- It holds that branch alone, with at least one commit, and descends from the commit the run started at.
- Its objects pass Git's checks, which refuse names that some file system takes for `.git`.
- It adds and changes only files and directories. Submodules are refused, because they name other repositories to fetch from.
- It adds and changes no symbolic link. Links that the repository already had can stay or go.
- It adds and changes no `.gitattributes` or `.lfsconfig`, at any depth. They choose which programs of your settings Git runs at a checkout, and where Git LFS connects.
- It adds and changes nothing at or below the place where a working tree of the repository finds its hooks, if that lies in a working tree. That is `core.hooksPath` or `.git/hooks`. If a hook there is a link, this also holds for what it leads to, and for every link on the way. Your own settings are read for this, in each working tree.
- No directory that it changes holds a file `HEAD`, in any case, because that can make the directory a bare repository, and Git would obey the settings in it. The same holds if the file lies there in one of your working trees, for example in a bare repository that Git ignores.
- In no directory that it changes are two names equal when case and invisible characters are ignored, as macOS ignores them. No name there has a letter in pieces, such as `e` and a separate accent. XSH has no Unicode normalization, so other names that only normalization makes equal are not recognized. None of them equals a name of ASCII letters.

A branch that needs one of these, such as a new link, has to be brought over by hand.

Every commit is checked, not only the last. Only then is the branch fetched into the repository that `--into` names. Nothing is checked out. The commits are still the work of an agent: read them before you check them out, build or run them.

**`git checkout` silently overwrites files that Git ignores.** If the branch adds a file such as `.env`, a checkout replaces your own `.env` without a word. `git diff --stat main...BRANCH` shows what a branch adds. A new worktree avoids the question.

A small bundle can stand for endless work, so what is done with it here is limited. A refusal names the limit.

| Limit | Value | Reason |
| --- | --- | --- |
| Bundle | 64 MiB | It is read into memory here |
| Objects | 100,000 | Read from the bundle's header, before Git unpacks it |
| One object | 64 MiB | No more than a whole bundle |
| Directory lists and commits together | 16 MiB | They are read into memory here |
| Files together | 512 MiB | What the added and changed files take if every commit is checked out in turn. Each counts at every place and in every commit. The files that the repository already had are not counted |
| Commits | 1,000 | How often the checks repeat |
| Files and directories added or changed | 100,000 | Counted in the same way, because a tree can repeat itself |
| A path | 1,024 bytes | The longest that macOS allows |
| Output of one Git command | 64 MiB | It is read into memory here |
| Time | 300 seconds for the whole fetch | 1,000 commits with ten changes each took 4 seconds |
| One allocation of Git | 128 MiB | Git reserves what an object claims, so this stops a false size |
| Git's memory as a whole | 4 GiB | Only where `ulimit -v` works, which macOS does not have |

On macOS only each single allocation is limited, not their sum. Git here runs with one thread and a delta cache of 16 MiB. The checks themselves took up to 412 MB of memory here, for 1,000 commits with ten changed directories each.

Git starts with an environment made from nothing except `HOME`. A `GIT_DIR`, the user's `~/.gitconfig` and the system's settings have no effect, except for the commands that look for your working trees and their hooks. The settings of the `--into` repository itself apply, because they are yours.

## What is proven and what is trusted

The tests show, for containers:

- Links, hooks, Git settings and file names that code inside plants reach nothing on the host through the tools.
- None of the host's variables is inside.
- A task that names a file or directory of this machine with `@` and its path does not bring its contents or a listing to the model.
- Claude Code refuses its own tools, runs no hook of the user's settings, and tells its model neither the repository it was started from nor a path of this machine. This was shown for the installed version, with a scripted model.
- `swarm fetch` refuses each kind of bundle named above.

The design trusts, without proof:

- **Claude Code's own switch.** Its process runs here, as you, with your model credential. Only its flags keep its tools away. A new version can change what they mean. agent-run fails a lane whose tool list shows any other tool.
- **Managed settings and account connectors.** Settings that an organization manages for the account still apply, including hooks. Whether connectors of the account stay off was not tested with a real account, only that such a tool fails the lane if it is listed.
- **Git on this machine.** It parses bundles that an agent made. The limits bound what it uses, but a flaw in its parser would be reached. So would one in its checkout, once you check the branch out.
- **Your own hooks, filters and settings.** A branch cannot bring or change a hook or an attribute. But a program that you set up yourself, and that reads or runs files of the working tree, gets the branch's files after a checkout. Husky is an example: its hooks in `.husky/_` run the files in `.husky`. So are `include.path`, `core.fsmonitor`, `hook.NAME.command` and a filter command that point into the working tree. Attributes that the repository already has apply to files that the branch adds.
- **boxes, the container engine and the kernel,** which separate the environment from its host.

## Limits

- Containers need boxes on a Linux host. From a Mac, use `--host`.
- A fork needs a filesystem that can clone files, such as XFS with reflink or APFS. Threadripper's ext4 cannot: pass `--full-copy`, which copies every byte of the environment for each task.
- An environment has network access if its container has. An agent can send out what the environment holds.
- Text that the model itself writes is in the log as Claude Code wrote it. Only the tools' answers have their control characters spelled out. File names and commit messages in a fetched branch can hold them too.
- `agent-run` has no command that stops a lane. End its tmux session, which `agent-run status` names.

## Tests

```sh
TMPDIR="$PWD/.work/tmp" sh tools/swarm/tests/test.sh
TMPDIR="$PWD/.work/tmp" sh tools/swarm/tests/test.sh attacks HOST
```

The first needs no model, network or container. Directories stand in for environments and a script for the agent. Its first part, `untrusted`, has a stand-in for boxes that ignores every limit and sends hostile bundles, lists and streams. The second part also runs the installed Claude Code against a server that plays the model and asks for each of Claude Code's own tools. This is skipped, with a message, where `~/.local/bin/claude` or `node` is missing.

The second makes a container environment on HOST, and removes it at the end. It tries attacks planted by code inside in two ways: with the agent's tools, where they must not reach the host, and with the host's own programs on the workspace, where they must. Then it runs a whole swarm. Its largest file is 64 MiB. It is not part of `make test`.
