import assert from "node:assert/strict";
import test from "node:test";
import { pnpmRelease } from "./pnpm-release.mts";

test("passes only public pnpm release metadata to host sync", async () => {
  const asset = { name: "pnpm-darwin-arm64.tar.gz", digest: `sha256:${"a".repeat(64)}` };
  const data = { tag_name: "v12.23.0", assets: [{ ...asset, label: "macOS" }], body: "release notes" };
  const metadata = await pnpmRelease({ github: { rest: { repos: {
    async getLatestRelease(repository) {
      assert.deepEqual(repository, { owner: "pnpm", repo: "pnpm" });
      return { data };
    },
  } } } });
  assert.deepEqual(metadata, { tag_name: data.tag_name, assets: [asset] });
});
