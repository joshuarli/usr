import assert from "node:assert/strict";
import test from "node:test";
import { requireGreenCi } from "./require-green-ci.mts";

const SHA = "a".repeat(40);

function client(runs: { name: string; status: string; conclusion: string | null }[]) {
  return { rest: { actions: {
    async listWorkflowRunsForRepo(query: { owner: string; repo: string; head_sha: string; per_page: number }) {
      assert.deepEqual(query, { owner: "o", repo: "r", head_sha: SHA, per_page: 100 });
      return { data: { workflow_runs: runs } };
    },
  } } };
}

const check = (runs: Parameters<typeof client>[0]) =>
  requireGreenCi({ github: client(runs), repository: "o/r", sha: SHA, workflow: "usr-hook-release" });

test("passes when every other run completed green, skipped or neutral", async () => {
  assert.equal(await check([
    { name: "policy", status: "completed", conclusion: "success" },
    { name: "pk", status: "completed", conclusion: "skipped" },
    { name: "lint", status: "completed", conclusion: "neutral" },
    { name: "usr-hook-release", status: "in_progress", conclusion: null },
  ]), "green");
});

test("rejects a commit with no other runs", async () => {
  await assert.rejects(check([{ name: "usr-hook-release", status: "in_progress", conclusion: null }]), /no CI runs/);
});

test("rejects failed and unfinished runs", async () => {
  await assert.rejects(check([{ name: "policy", status: "completed", conclusion: "failure" }]), /policy: failure/);
  await assert.rejects(check([{ name: "policy", status: "queued", conclusion: null }]), /policy: queued/);
});
