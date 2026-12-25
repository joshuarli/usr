##! The text argparse printed for the Python experiment tool: usage lines, help pages, the version and the owned-tool footer.

## The top-level help page.
export const MAIN_HELP = r"""usage: experiment [-h] [--version]
                  {init,run,baseline,status,context,report} ...

Run candidate-versus-accepted experiments with durable evidence.

positional arguments:
  {init,run,baseline,status,context,report}
    init                create an experiment definition and establish its
                        accepted revision
    run                 snapshot the candidate, measure both sides, and record
                        the decision
    baseline            deliberately move the accepted revision to a committed
                        contract
    status              show accepted revision, attempts and pending operation
    context             print a factual continuation brief
    report              print the experiment report

options:
  -h, --help            show this help message and exit
  --version             show program's version number and exit

Examples:
  experiment init experiments/workload.json
  experiment run --definition experiments/workload.json --hypothesis "remove a second parse"
  experiment baseline --definition experiments/workload.json --revision HEAD
  experiment status --definition experiments/workload.json --json
  experiment context --definition experiments/workload.json
  experiment report --definition experiments/workload.json

Ctrl-C stops after the current evaluation; a second signal forces exit. Durable state is retained.

Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""

## The top-level usage lines.
export const MAIN_USAGE = r"""usage: experiment [-h] [--version]
                  {init,run,baseline,status,context,report} ...
"""

## The init command help page.
export const INIT_HELP = r"""usage: experiment init [-h] [--id ID] [path]

Accept an existing definition or write a template, then pin the experiment-
owned accepted ref to HEAD when the contract is committed.

positional arguments:
  path        definition path (default: experiment.json)

options:
  -h, --help  show this help message and exit
  --id ID     experiment id for a new template (default: definition file stem)

experiment init experiments/workload.json
"""

## The init command usage lines.
export const INIT_USAGE = r"""usage: experiment init [-h] [--id ID] [path]
"""

## The run command help page.
export const RUN_HELP = r"""usage: experiment run [-h] --hypothesis HYPOTHESIS [--definition DEFINITION]
                      [--json]

Snapshot the working tree on top of HEAD, which must be the accepted revision
or descend from it, alternate accepted and candidate measurements, validate
the frozen contract and record the decision.

options:
  -h, --help            show this help message and exit
  --hypothesis HYPOTHESIS
                        one-line hypothesis for this attempt
  --definition DEFINITION
                        definition path (default: experiment.json)
  --json                print the full result as JSON

experiment run --definition experiments/workload.json --hypothesis 'remove a
second parse' --json
"""

## The run command usage lines.
export const RUN_USAGE = r"""usage: experiment run [-h] --hypothesis HYPOTHESIS [--definition DEFINITION]
                      [--json]
"""

## The baseline command help page.
export const BASELINE_HELP = r"""usage: experiment baseline [-h] [--definition DEFINITION]
                           [--revision REVISION]

Verify the contract at a revision and move the experiment-owned accepted ref
to it with an expected-old check.

options:
  -h, --help            show this help message and exit
  --definition DEFINITION
                        definition path (default: experiment.json)
  --revision REVISION   committed revision to establish as the baseline
                        (default: HEAD)

experiment baseline --definition experiments/workload.json --revision HEAD
"""

## The baseline command usage lines.
export const BASELINE_USAGE = r"""usage: experiment baseline [-h] [--definition DEFINITION]
                           [--revision REVISION]
"""

## The status command help page.
export const STATUS_HELP = r"""usage: experiment status [-h] [--definition DEFINITION] [--json]

Read the durable experiment state without changing it.

options:
  -h, --help            show this help message and exit
  --definition DEFINITION
                        definition path (default: experiment.json)
  --json                print JSON

experiment status --definition experiments/workload.json --json
"""

## The status command usage lines.
export const STATUS_USAGE = r"""usage: experiment status [-h] [--definition DEFINITION] [--json]
"""

## The context command help page.
export const CONTEXT_HELP = r"""usage: experiment context [-h] [--definition DEFINITION]

Print the objective, accepted revision, recent attempts, retained candidates
and next command.

options:
  -h, --help            show this help message and exit
  --definition DEFINITION
                        definition path (default: experiment.json)

experiment context --definition experiments/workload.json
"""

## The context command usage lines.
export const CONTEXT_USAGE = r"""usage: experiment context [-h] [--definition DEFINITION]
"""

## The report command help page.
export const REPORT_HELP = r"""usage: experiment report [-h] [--definition DEFINITION] [--json]

Render the recorded attempts and decisions.

options:
  -h, --help            show this help message and exit
  --definition DEFINITION
                        definition path (default: experiment.json)
  --json                print JSON

experiment report --definition experiments/workload.json --json
"""

## The report command usage lines.
export const REPORT_USAGE = r"""usage: experiment report [-h] [--definition DEFINITION] [--json]
"""

const VERSION = "experiment 1 (source tree)\n"
const FOOTER = r"""
Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""

## The text of --version; the maintainer footer follows it on a terminal.
export pure version_text(terminal: Bool) -> Str {
  if terminal { VERSION + "\n" + FOOTER } else { VERSION }
}
