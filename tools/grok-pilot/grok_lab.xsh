##! The lab cohort: fresh workspaces, and acceptance by each task's own check script.
use grok_run

## One lab task: files to create, the prompt, and a check that decides acceptance.
export type Task = {id: Str, kind: Str, prompt: Str, setup: Map[Str], check: Str}
type Cohort = {schema: Int, cohort: Str, tasks: List[Task]}

## The tasks of a cohort file.
export proc read_cohort(location: Path) -> Result[List[Task], Error] {
  let cohort = json.read(location)?.require(Cohort)?
  return Err(grok_run.refuse(f"{location.display()} is not a schema 1 cohort")) when cohort.schema != 1 or cohort.tasks.len() == 0
  Ok(cohort.tasks)
}

## The workspace of one task under a cohort directory.
export pure workspace(out: Path, task: Task) -> Path {
  fp"{out}/{task.id}/ws"
}

## Create every task's workspace and prompt.txt in a fresh directory.
export proc prepare(tasks: List[Task], out: Path) -> Result[Unit, Error] {
  return Err(grok_run.refuse(f"{out.display()} already exists; stale work could pass a check")) when out.exists()?
  for task in tasks {
    let place = workspace(out, task)
    place.mkdir(parents: true)?
    fp"{out}/{task.id}/prompt.txt".write(task.prompt + "\n")?
    for {key, value} in task.setup {
      let target = fp"{place}/{key}"
      target.parent().mkdir(parents: true)?
      target.write(value)?
    }
    let location = place.display()
    run git -C $location init -q
  }
  Ok(())
}

## Whether the task's check passes in its workspace.
export proc accepted(task: Task, out: Path) -> Result[Bool, Error] {
  let status = process.run(process.command_argv("sh", ["sh", "-c", task.check], cwd: workspace(out, task), stdin: p"/dev/null",
                                                stdout: p"/dev/null", stderr: p"/dev/null", timeout: 60s))?
  Ok(status.exited_with(0))
}

## Score workspaces another harness worked in, one JSON line per task.
export proc score(tasks: List[Task], out: Path) -> Result[Unit, Error] {
  var passed = 0
  for task in tasks {
    let good = accepted(task, out)?
    if good { passed += 1 }
    print (json.encode({task: task.id, kind: task.kind, accepted: good})?)
  }
  eprint f"accepted {passed}/{tasks.len()}"
  Ok(())
}
