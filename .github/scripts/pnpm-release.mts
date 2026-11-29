type ReleaseClient = {
  rest: {
    repos: {
      getLatestRelease(repository: { owner: string; repo: string }): Promise<{
        data: { tag_name: string; assets: { name: string; digest?: string | null }[] };
      }>;
    };
  };
};

export async function pnpmRelease({ github }: { github: ReleaseClient }) {
  const { data } = await github.rest.repos.getLatestRelease({ owner: "pnpm", repo: "pnpm" });
  return {
    tag_name: data.tag_name,
    assets: data.assets.map(({ name, digest }) => ({ name, digest })),
  };
}
