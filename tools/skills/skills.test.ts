import { test } from 'node:test'
import { strict as assert } from 'node:assert'
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, existsSync, rmSync, symlinkSync } from 'node:fs'
import { resolve, join } from 'node:path'
import { spawnSync } from 'node:child_process'
const repo = resolve(import.meta.dirname, '../..'), cli = join(repo, 'tools/skills/skills.ts')
const run = (...args: string[]) => spawnSync(process.execPath, [cli, ...args], { cwd: repo, encoding: 'utf8' })
function fixture(fn: (root: string, skill: string) => void) {
  const tmp = process.env.TMPDIR || join(repo, '.work/tmp'); mkdirSync(tmp, { recursive: true }); const root = mkdtempSync(join(tmp, 'skills-'))
  try { const skill = join(root, 'alpha'); mkdirSync(skill); writeFileSync(join(skill, 'SKILL.md'), '---\nname: alpha\ndescription: "Use it. Skip other work."\nmetadata:\n  opencode/slash: "true"\n---\n\n**Report:** Done.\n'); fn(root, skill) } finally { rmSync(root, { recursive: true, force: true }) }
}
test('generation derives and removes adapters, detects drift and is idempotent', () => fixture((root, skill) => {
  const file = join(skill, 'SKILL.md'), yaml = join(skill, 'agents/openai.yaml'), original = readFileSync(file, 'utf8')
  writeFileSync(file, original.replace('metadata:', 'disable-model-invocation: true\nmetadata:'))
  assert.equal(run('generate', '--root', root).status, 0)
  assert.match(readFileSync(file, 'utf8'), /opencode\/autoinvoke: "false"/); assert.equal(readFileSync(yaml, 'utf8'), 'policy:\n  allow_implicit_invocation: false\n')
  assert.equal(run('generate', '--check', '--root', root).status, 0)
  writeFileSync(yaml, 'policy:\n  allow_implicit_invocation: true\n'); assert.equal(run('check', '--root', root).status, 1)
  assert.equal(run('generate', '--check', '--root', root).status, 1); assert.match(readFileSync(yaml, 'utf8'), /true/)
  writeFileSync(file, readFileSync(file, 'utf8').replace('disable-model-invocation: true\n', ''))
  assert.equal(run('generate', '--root', root).status, 0); assert.equal(readFileSync(file, 'utf8'), original); assert.equal(existsSync(yaml), false)
  assert.equal(run('generate', '--check', '--root', root).status, 0)
}))
test('malformed frontmatter and unknown references fail', () => fixture((root, skill) => {
  const file = join(skill, 'SKILL.md'), original = readFileSync(file, 'utf8')
  writeFileSync(file, original.replace('metadata:', 'metadata:\n    nested: bad')); const invalid = run('check', '--root', root)
  assert.equal(invalid.status, 1); assert.match(invalid.stderr, /SKILL.md:5:/)
  writeFileSync(file, original + '\n| Task | Skill |\n| --- | --- |\n| x | `missing` |\n'); assert.equal(run('check', '--root', root).status, 1)
}))
test('links do not change invocation', () => fixture((root, skill) => {
  mkdirSync(join(root, 'beta')); writeFileSync(join(root, 'beta/SKILL.md'), '---\nname: beta\ndescription: Explicit\ndisable-model-invocation: true\n---\n\n**Report:** Done.\n')
  writeFileSync(join(skill, 'SKILL.md'), readFileSync(join(skill, 'SKILL.md'), 'utf8') + '\n[beta](../beta/SKILL.md)\n')
  assert.equal(run('generate', '--root', root).status, 0); assert.equal(run('check', '--root', root).status, 0)
  const refs = JSON.parse(run('refs', 'alpha', '--json', '--root', root).stdout); assert.equal(refs[0].invocation, 'explicit')
}))
test('real tree is current', () => { assert.equal(run('check').status, 0); assert.equal(run('generate', '--check').status, 0) })
test('real skill root ignores the Claude Code skill sync', () => {
  assert.equal(spawnSync('git', ['-C', repo, 'check-ignore', '-q', '--no-index', 'dotfiles/base/.agents/skills/synced/bundle/docx/SKILL.md']).status, 0)
})

test('blank lines inside policy are normalized', () => fixture((root, skill) => {
  const file = join(skill, 'SKILL.md'), yaml = join(skill, 'agents/openai.yaml')
  writeFileSync(file, readFileSync(file, 'utf8').replace('metadata:', 'disable-model-invocation: true\nmetadata:'))
  mkdirSync(join(skill, 'agents')); writeFileSync(yaml, 'policy:\n\n  allow_implicit_invocation: true\n')
  assert.equal(run('generate', '--root', root).status, 0)
  assert.equal(readFileSync(yaml, 'utf8'), 'policy:\n  allow_implicit_invocation: false\n')
}))
for (const [name, content] of [['duplicate policy keys', 'policy:\n  allow_implicit_invocation: false\n  allow_implicit_invocation: true\n'], ['flow policy', 'policy: {allow_implicit_invocation: true}\n']]) {
  test(name + ' is rejected without writing', () => fixture((root, skill) => {
    const yaml = join(skill, 'agents/openai.yaml'); mkdirSync(join(skill, 'agents')); writeFileSync(yaml, content)
    for (const command of ['generate', 'check']) {
      const result = run(command, '--root', root)
      assert.equal(result.status, 1); assert.match(result.stderr, /openai\.yaml:\d+:/); assert.equal(readFileSync(yaml, 'utf8'), content)
    }
  }))
}
test('linked invalid skill is checked', () => fixture((root, skill) => {
  writeFileSync(join(skill, 'SKILL.md'), 'invalid\n'); const installed = join(root, 'installed'); mkdirSync(installed); symlinkSync(skill, join(installed, 'alpha'))
  const result = run('check', '--root', installed); assert.equal(result.status, 1); assert.match(result.stderr, /SKILL.md:1: expected frontmatter/)
}))
test('dangling skill link is rejected', () => fixture((root) => {
  const installed = join(root, 'installed'); mkdirSync(installed); symlinkSync(join(root, 'missing'), join(installed, 'broken'))
  const result = run('check', '--root', installed); assert.equal(result.status, 1); assert.match(result.stderr, /broken/)
}))
test('links to the same skill are deduplicated', () => fixture((root, skill) => {
  const installed = join(root, 'installed'); mkdirSync(installed); symlinkSync(skill, join(installed, 'alpha')); symlinkSync(skill, join(installed, 'alias'))
  const result = run('list', '--json', '--root', installed); assert.equal(result.status, 0, result.stderr); assert.equal(JSON.parse(result.stdout).length, 1)
}))

test('foreign directories must be ignored by the skill root', () => fixture((root) => {
  assert.equal(spawnSync('git', ['init', '-q', root]).status, 0)
  mkdirSync(join(root, 'synced/bundle/docx'), { recursive: true }); writeFileSync(join(root, 'synced/bundle/docx/SKILL.md'), 'foreign\n')
  const stray = run('check', '--root', root); assert.equal(stray.status, 1); assert.match(stray.stderr, /synced: no SKILL\.md/)
  writeFileSync(join(root, '.gitignore'), '/synced/\n')
  const ignored = run('list', '--json', '--root', root); assert.equal(ignored.status, 0, ignored.stderr); assert.deepEqual(JSON.parse(ignored.stdout).map((s: { id: string }) => s.id), ['alpha'])
}))
test('explicit skills cannot describe a situational trigger', () => fixture((root, skill) => {
  const file = join(skill, 'SKILL.md'), original = readFileSync(file, 'utf8')
  writeFileSync(file, original.replace('description: "Use it. Skip other work."', 'description: "Use when the user says they are going to sleep."\ndisable-model-invocation: true'))
  assert.equal(run('generate', '--root', root).status, 0)
  const bad = run('check', '--root', root); assert.equal(bad.status, 1); assert.match(bad.stderr, /alpha: explicit skill description names a situation/)
  writeFileSync(file, readFileSync(file, 'utf8').replace('Use when the user says', 'Use for /alpha when the user says'))
  assert.equal(run('check', '--root', root).status, 0)
}))
test('a skill without **The test:** warns without failing', () => fixture((root, skill) => {
  const file = join(skill, 'SKILL.md'), original = readFileSync(file, 'utf8')
  const bare = run('check', '--root', root); assert.equal(bare.status, 0); assert.match(bare.stdout, /warning: alpha has no closing \*\*The test:\*\*/)
  writeFileSync(file, original.replace('**Report:**', '**The test:** It works.\n\n**Report:**'))
  const covered = run('check', '--root', root); assert.equal(covered.status, 0); assert.doesNotMatch(covered.stdout, /The test/)
}))
test('a skip pointer must name an existing skill', () => fixture((root, skill) => {
  const file = join(skill, 'SKILL.md'), original = readFileSync(file, 'utf8')
  writeFileSync(file, original.replace('Skip other work."', 'Skip other work (use beta), single-use code, and one-off scripts; use gamma."'))
  const bad = run('check', '--root', root); assert.equal(bad.status, 1)
  assert.match(bad.stderr, /alpha: skip pointer names unknown skill: beta/); assert.match(bad.stderr, /alpha: skip pointer names unknown skill: gamma/); assert.doesNotMatch(bad.stderr, /unknown skill: code/)
  for (const id of ['beta', 'gamma']) { mkdirSync(join(root, id)); writeFileSync(join(root, id, 'SKILL.md'), `---\nname: ${id}\ndescription: "Use it. Skip other work."\n---\n\n**Report:** Done.\n`) }
  assert.equal(run('check', '--root', root).status, 0)
}))
