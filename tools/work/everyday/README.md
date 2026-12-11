# Everyday work fixture

This is an opt-in Linux x86-64 experiment for a detached, disposable Git
worktree. The launcher checks the worktree boundary and its inert local
`origin`. The author supplies the title or ticket ID.

```text
$ work capture 'A title is enough'
?? tickets/WRK-1039226069008123200173167172156052072.json
$ work triage
WRK-1                                      ready       Confirm the inert fixture input
WRK-1039226069008123200173167172156052072    untriaged   A title is enough
$ work close WRK-1
 M tickets/WRK-1.json
```

The excerpt shows the harness's Git status checks and formats the triage
JSON as rows. The full replay prints the actual command JSON. The harness
commits the captured fixture between the two diff checks to isolate the
one-file close.

Capture infers the repository from the fixture checkout and allocates a
random ID with a collision check under the local writer lock. The captured
file contains its version, reference, title and open lifecycle. It leaves
campaign, owner, priority override, scope, and gates absent. Flat triage
shows an unscoped ticket as `untriaged`. The scoped ticket can be ready for
the known fixture check. This view supplies no dispatch authority.

Close runs the fixed `linux-fixture` predicate against the checked-out
fixture input and compares it with the committed blob. It supplies the
registered scope, target and tool identity, source revision and input hash
to the existing acceptance evaluator. The validated receipt is stored inside
the same closed ticket. The registered check is part of the fixture tool and
works from the pre-existing committed input. Authors do not create a check
definition, paste evidence, or type hashes.

Both actions publish one record atomically. Close rechecks the exact old
ticket fingerprint, the input bytes and the detached revision while holding
the local writer lock. The lock is in the disposable Git administrative
directory. It coordinates cooperating calls in that worktree. It provides
no lease or compare-and-swap guarantee against external editors.

## Compatibility boundary

The [flat-queue design](https://github.com/laputa-systems/stuff/blob/cfe3be793862d0dc645f31d8cde829d427094968/docs/work-tracking.md#small-records-flat-visibility)
calls for omitting unused fields. This experiment stores local draft
version-2 tickets and uses the existing reader and acceptance evaluator on
an in-memory adapter for the scoped fixture. The adapter supplies the
fixture gate and project context without creating catalog files.

The current version-1 disk reader requires complete ticket, project and
campaign records. `work-snapshot/1` also requires a campaign and priority
in each row. Publishing absent fields through that wire would change its
contract. The compact files are therefore confined to this disposable
experiment and local triage. A production change needs a reviewed disk and
projection plan with one writer for each cohort.

## Run

Use the verified Linux x86-64 executable from the
[usr runtime lock](../../../bootstrap/xsh-runtime.lock). The check provisions
the disposable worktrees, seeds the inert registered input and scoped ticket,
and runs the title-only capture and ID-only close. It checks the two one-file
diffs, concurrent creation, duplicate identity rejection, stale digest
rejection, and rejection of a changed check input or a pasted proof.

```sh
export WORK_XSH=/absolute/path/to/verified/xsh
timeout 25s sh tools/work/everyday/check.sh
```
