type WorkflowRun = { name?: string | null; status: string | null; conclusion: string | null };

type RunsClient = {
  rest: {
    actions: {
      listWorkflowRunsForRepo(query: { owner: string; repo: string; head_sha: string; per_page: number }): Promise<{
        data: { workflow_runs: WorkflowRun[] };
      }>;
    };
  };
};

const PASSING = new Set(["success", "skipped", "neutral"]);

/** Throws unless every other workflow run on `sha` has completed with a passing conclusion. */
export async function requireGreenCi({ github, repository, sha, workflow }: {
  github: RunsClient; repository: string; sha: string; workflow: string;
}): Promise<string> {
  const [owner, repo] = repository.split("/");
  const { data } = await github.rest.actions.listWorkflowRunsForRepo({ owner, repo, head_sha: sha, per_page: 100 });
  const ci = data.workflow_runs.filter((run) => run.name !== workflow);
  if (ci.length === 0) throw new Error(`no CI runs on ${sha}`);
  const blocking = ci.filter((run) => run.status !== "completed" || !PASSING.has(run.conclusion ?? ""));
  if (blocking.length > 0) {
    const detail = blocking.map((run) => `${run.name}: ${run.conclusion || run.status}`).join(", ");
    throw new Error(`red or incomplete CI on ${sha}: ${detail}`);
  }
  return "green";
}
