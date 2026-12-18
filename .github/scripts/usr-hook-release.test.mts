import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { decide, publish, releaseTag } from "./usr-hook-release.mts";

const SHA = "a".repeat(40);
const TAG = `usr-hook-release-${SHA}`;

function fake(lookup: "found" | number = 404, failUpload = "") {
  const calls: { op: string; query: unknown }[] = [];
  const outputs: Record<string, string> = {};
  const github = {
    rest: {
      repos: {
        getReleaseByTag: async (query: unknown) => {
          calls.push({ op: "get", query });
          if (lookup === "found") return { data: { id: 1 } };
          throw Object.assign(new Error("lookup failed"), { status: lookup });
        },
        createRelease: async (query: unknown) => { calls.push({ op: "create", query }); return { data: { id: 7 } }; },
        uploadReleaseAsset: async (query: { name: string; release_id: number }) => {
          calls.push({ op: "upload", query: { name: query.name, release_id: query.release_id } });
          if (query.name === failUpload) throw new Error("upload failed");
          return {};
        },
        updateRelease: async (query: unknown) => { calls.push({ op: "update", query }); return {}; },
        deleteRelease: async (query: unknown) => { calls.push({ op: "delete", query }); return {}; },
      },
    },
  };
  const core = { setOutput: (name: string, value: string) => { outputs[name] = value; }, info: () => {} };
  return { github, core, calls, outputs };
}

test("matching hook sources build nothing and make no API call", async () => {
  const f = fake();
  await decide({ ...f, repository: "o/r", sha: SHA, drifted: "false" });
  assert.deepEqual(f.outputs, { release: "false" });
  assert.deepEqual(f.calls, []);
});

test("drifted sources build when no release exists for the commit", async () => {
  const f = fake(404);
  await decide({ ...f, repository: "o/r", sha: SHA, drifted: "true" });
  assert.deepEqual(f.outputs, { release: "true" });
  assert.deepEqual(f.calls, [{ op: "get", query: { owner: "o", repo: "r", tag: TAG } }]);
});

test("drifted sources build nothing when the commit already has a release", async () => {
  const f = fake("found");
  await decide({ ...f, repository: "o/r", sha: SHA, drifted: "true" });
  assert.deepEqual(f.outputs, { release: "false" });
});

test("a lookup error other than 404 fails the step", async () => {
  const f = fake(500);
  await assert.rejects(decide({ ...f, repository: "o/r", sha: SHA, drifted: "true" }), /lookup failed/);
  assert.deepEqual(f.outputs, {});
});

test("a drift value other than true or false fails before any API call", async () => {
  const f = fake();
  await assert.rejects(decide({ ...f, repository: "o/r", sha: SHA, drifted: "" }), /drifted must be true or false/);
  assert.deepEqual(f.calls, []);
});

test("a short or non-hex commit is refused", () => {
  assert.throws(() => releaseTag("abc"), /not a full commit sha/);
  assert.throws(() => releaseTag("G".repeat(40)), /not a full commit sha/);
});

function dist(): string {
  const dir = mkdtempSync(join(tmpdir(), "usr-hook-release-"));
  for (const name of ["usr-hook-x86_64-unknown-linux-musl.tar.xz", "SHA256SUMS", "usr-hook-aarch64-apple-darwin.tar.xz", "notes.txt"])
    writeFileSync(join(dir, name), name);
  return dir;
}

const CREATE = { op: "create", query: { owner: "o", repo: "r", tag_name: TAG, target_commitish: SHA, name: TAG, body: `Built from ${SHA} by run 9.`, prerelease: true, draft: true } };

test("publish uploads every archive then SHA256SUMS to a draft and publishes it last", async () => {
  const dir = dist();
  try {
    const f = fake();
    await publish({ ...f, repository: "o/r", sha: SHA, runId: "9", dir });
    assert.deepEqual(f.calls, [
      CREATE,
      { op: "upload", query: { name: "usr-hook-aarch64-apple-darwin.tar.xz", release_id: 7 } },
      { op: "upload", query: { name: "usr-hook-x86_64-unknown-linux-musl.tar.xz", release_id: 7 } },
      { op: "upload", query: { name: "SHA256SUMS", release_id: 7 } },
      { op: "update", query: { owner: "o", repo: "r", release_id: 7, draft: false } },
    ]);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("a failed upload deletes the draft and never publishes it", async () => {
  const dir = dist();
  try {
    const f = fake(404, "usr-hook-x86_64-unknown-linux-musl.tar.xz");
    await assert.rejects(publish({ ...f, repository: "o/r", sha: SHA, runId: "9", dir }), /upload failed/);
    assert.deepEqual(f.calls.map((call) => call.op), ["create", "upload", "upload", "delete"]);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("publish refuses a directory without SHA256SUMS before creating a release", async () => {
  const dir = mkdtempSync(join(tmpdir(), "usr-hook-release-"));
  try {
    writeFileSync(join(dir, "usr-hook-aarch64-apple-darwin.tar.xz"), "x");
    const f = fake();
    await assert.rejects(publish({ ...f, repository: "o/r", sha: SHA, runId: "9", dir }), /needs SHA256SUMS/);
    assert.deepEqual(f.calls, []);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
