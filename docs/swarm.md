# swarm

`swarm` forks a [boxes](https://github.com/joshuarli/boxes) environment once for each task and starts an agent for each fork. The agents run on this machine. Their only tools act inside the forks, so in a container nothing they do to files, Git or processes reaches this machine.

```sh
swarm run --boxes xsh --host threadripper --tier worker parser.md lexer.md
swarm wait .work/tmp/swarm/ID-xsh --timeout 3600
swarm fetch .work/tmp/swarm/ID-xsh xsh-1 --into ~/repos/xsh
```

`swarm -h` lists every command and option.

## What a run does

1. It refuses a native environment unless it is named with `--native` instead of `--boxes`. A native environment isolates nothing: its commands run as you.
2. It refuses a workspace that is not a Git repository or has uncommitted changes, because a fork would carry them into every agent's result.
3. It runs `boxes fork --count`, and writes the names of the forks to `swarm.json` before anything starts.
4. In each fork it starts the branch `swarm/ENV-ID`. If the fork has no Git identity, it gets `ENV@swarm.invalid`.
5. It starts one detached Claude Code lane for each fork through [agent-run](agent-run.md) with `--only-mcp`. The log that `swarm status` names grows while the agent works.

`swarm status` and `swarm wait` report each agent's state, branch, commits, changed files and uncommitted files. They read `swarm.json` and the lanes' records, so they work after the shell that started the run is gone.

Nothing is removed, whether an agent succeeds, fails or is stopped. Remove a fork with `boxes rm ENV`.

## The agent's tools

`swarm serve` is an MCP server with the tools `run`, `git`, `read`, `write`, `edit`, `list` and `search`. Each call is a command that `boxes exec ENV` runs inside.

- **Paths.** A path is an argument of a program inside. This machine never opens a path of the workspace, so a link, a hook or a Git setting that code inside planted has nothing here to act on.
- **Contents.** File contents go through standard input, and names and patterns through arguments. None of them becomes part of a shell script.
- **Variables.** `boxes` is started with only the few variables that it needs, such as `PATH` and `HOME`. Model credentials stay with the agent's process. A native environment sees those few, and a container none of them.
- **Output.** A command's output is cut inside the environment, at 1 MiB, and the rest is dropped there. The container engine also serves others and must not carry what nobody reads. One answer holds at most 32 KiB.
- **Time.** A command is ended inside after 120 seconds unless the agent asks for another limit, at most an hour. What it left in the background ends with it.

Claude Code was chosen because it can refuse all of its own tools, a test can prove that without a model, and agent-run already runs it detached with a log and a record. Pi has the same switch but no agent-run harness, and the Pi setup here needs its extensions. FX has permission modes instead of a switch.

## Bringing work back

`swarm fetch` lets Git inside make a bundle of the branch, at most 64 MiB. The bundle goes into a new repository first, which none of the user's Git settings reach. There it must:

- hold that branch alone, and descend from the commit the run started at;
- pass Git's object checks, which refuse names such as `.git` in a tree;
- add or change no symbolic link that leads out of the repository or into `.git`.

Only then is the branch fetched into the repository that `--into` names. Nothing is checked out. The commits are still the work of an agent: read them before you build or run them.

## Limits

- Containers need boxes on a Linux host. From a Mac, use `--host`.
- Code in a container that takes over the tools' own process can still send more through the engine than the limit. Boxes is then cut off here after 1 MiB, but only the engine can bound what it holds.
- An environment has network access if its container has. An agent can send out what the environment holds.
- Settings that an organization manages for the Claude account still apply, including hooks.
- `agent-run` has no command that stops a lane. End its tmux session, which `agent-run status` names.

## Tests

```sh
TMPDIR="$PWD/.work/tmp" sh tools/swarm/tests/test.sh
TMPDIR="$PWD/.work/tmp" sh tools/swarm/tests/test.sh attacks HOST
```

The first needs no model, network or container. Directories stand in for environments and a script for the agent. It also runs the installed Claude Code against a server that plays the model and asks for each of Claude Code's own tools. That part is skipped, with a message, where `~/.local/bin/claude` or `node` is missing.

The second makes a container environment on HOST, and removes it at the end. It tries attacks planted by code inside in two ways: with the agent's tools, where they must not reach the host, and with the host's own programs on the workspace, where they must. Then it runs a whole swarm. Its largest file is 64 MiB. It is not part of `make test`.
