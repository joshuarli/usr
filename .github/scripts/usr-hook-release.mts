import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

type Release = { id: number };
type ReleaseClient = {
  rest: {
    repos: {
      getReleaseByTag(query: { owner: string; repo: string; tag: string }): Promise<{ data: Release }>;
      createRelease(query: {
        owner: string; repo: string; tag_name: string; target_commitish: string; name: string; body: string; prerelease: boolean;
      }): Promise<{ data: Release }>;
      uploadReleaseAsset(query: {
        owner: string; repo: string; release_id: number; name: string; data: Uint8Array; headers: Record<string, string | number>;
      }): Promise<unknown>;
    };
  };
};
type Outputs = { setOutput(name: string, value: string): void; info(message: string): void };

/** The prerelease tag for a source commit. */
export function releaseTag(sha: string): string {
  if (!/^[0-9a-f]{40}$/.test(sha)) throw new Error(`not a full commit sha: ${sha}`);
  return `usr-hook-release-${sha}`;
}

function status(error: unknown): unknown {
  return typeof error === "object" && error !== null && "status" in error ? error.status : undefined;
}

/** Sets output `release` to "true" only when the drift step failed and no release exists for `sha`. */
export async function decide({ github, core, repository, sha, drift }: {
  github: ReleaseClient; core: Outputs; repository: string; sha: string; drift: string;
}): Promise<void> {
  const tag = releaseTag(sha);
  if (drift === "success") {
    core.info("hook sources match the pinned release; nothing to build");
    core.setOutput("release", "false");
    return;
  }
  const [owner, repo] = repository.split("/");
  try {
    await github.rest.repos.getReleaseByTag({ owner, repo, tag });
    core.info(`${tag} already exists`);
    core.setOutput("release", "false");
  } catch (error) {
    if (status(error) !== 404) throw error;
    core.setOutput("release", "true");
  }
}

/** Publishes the prerelease for `sha` with every archive and SHA256SUMS in `dir`. */
export async function publish({ github, core, repository, sha, runId, dir }: {
  github: ReleaseClient; core: Outputs; repository: string; sha: string; runId: string; dir: string;
}): Promise<void> {
  const tag = releaseTag(sha);
  const names = readdirSync(dir).filter((name) => name.endsWith(".tar.xz") || name === "SHA256SUMS").sort();
  if (!names.includes("SHA256SUMS") || names.length < 2) throw new Error(`${dir} needs SHA256SUMS and at least one archive, found: ${names.join(", ")}`);
  const [owner, repo] = repository.split("/");
  const { data: release } = await github.rest.repos.createRelease({
    owner, repo, tag_name: tag, target_commitish: sha, name: tag, body: `Built from ${sha} by run ${runId}.`, prerelease: true,
  });
  for (const name of names) {
    const data = readFileSync(join(dir, name));
    await github.rest.repos.uploadReleaseAsset({
      owner, repo, release_id: release.id, name, data,
      headers: { "content-type": "application/octet-stream", "content-length": data.length },
    });
    core.info(`uploaded ${name}`);
  }
}
