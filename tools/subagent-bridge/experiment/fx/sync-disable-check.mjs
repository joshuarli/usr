import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readlinkSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

const repo = fileURLToPath(new URL('../../../../', import.meta.url))
const scratch = join(repo, '.work/tmp')
mkdirSync(scratch, { recursive: true })
const root = mkdtempSync(join(scratch, 'sync-disable-'))
const archivePath = join(root, 'source.tar')

function provision(name, disableFx) {
  const checkout = join(root, name)
  mkdirSync(checkout, { recursive: true })
  execFileSync('tar', ['-xf', archivePath, '-C', checkout])
  const git = (...args) => execFileSync('git', ['-C', checkout, ...args], { encoding: 'utf8', timeout: 20000 }).trim()
  git('init', '-q')
  git('config', 'user.name', 'Fixture')
  git('config', 'user.email', 'fixture@example.com')
  git('add', '-A')
  git('commit', '-qm', 'base')
  if (disableFx) {
    const harnessesPath = join(checkout, 'harnesses.json')
    const harnesses = JSON.parse(readFileSync(harnessesPath, 'utf8'))
    assert.equal(harnesses.fx, true)
    harnesses.fx = false
    writeFileSync(harnessesPath, JSON.stringify(harnesses, null, 2) + '\n')
    git('add', 'harnesses.json')
    git('commit', '-qm', 'disable fx')
  }
  return checkout
}

function syncEnv(home, tmp) {
  const env = {
    PATH: '/usr/bin:/bin:/usr/sbin:/sbin',
    HOME: home,
    TARGET: home,
    XDG_STATE_HOME: join(home, '.local/state'),
    TMPDIR: tmp,
    NO_COLOR: '1',
  }
  const cache = process.env.SYNC_XSH_CACHE || join(process.env.HOME || homedir(), '.cache/usr-xsh')
  if (existsSync(cache)) env.SYNC_XSH_CACHE = cache
  return env
}

function runSync(checkout, home, tmp, args) {
  mkdirSync(home, { recursive: true })
  mkdirSync(tmp, { recursive: true })
  const result = spawnSync('sh', ['sync', ...args], { cwd: checkout, env: syncEnv(home, tmp), encoding: 'utf8', timeout: 120000 })
  if (result.error) throw result.error
  return { code: result.status, stdout: result.stdout, stderr: result.stderr }
}

function scanGenerated(checkout) {
  const settings = JSON.parse(readFileSync(join(checkout, 'tools/sync/fx-settings.json'), 'utf8'))
  const connection = settings.providers[settings.provider]
  assert.equal(connection.base_url, 'https://opencode.ai/inference/go/openai/v1')
  for (const path of ['tools/sync/fx-settings.json', 'dotfiles/base/.fx/AGENTS.md', ...['scout', 'mechanic', 'worker', 'expert'].map(tier => `dotfiles/base/.fx/agents/${tier}/profile.json`)]) {
    const text = readFileSync(join(checkout, path), 'utf8')
    assert.ok(!/gateway|spark/i.test(text), `${path} contains gateway or spark`)
  }
  return {
    declared_provider: settings.provider,
    declared_base_url: connection.base_url,
    declared_efforts: Object.keys(connection.model_metadata[settings.models[settings.provider]].reasoning_efforts),
  }
}

try {
  execFileSync('git', ['-C', repo, 'archive', '--format=tar', '-o', archivePath, 'HEAD'], { timeout: 60000 })
  const disabled = provision('disabled', true)
  const disabledHome = join(root, 'disabled-home')
  const disabledTmp = join(root, 'disabled-tmp')
  const generatedScan = scanGenerated(disabled)

  const links = runSync(disabled, disabledHome, disabledTmp, ['links', '--json'])
  assert.equal(links.code, 0, links.stderr)
  const linksJson = JSON.parse(links.stdout)
  assert.equal(linksJson.counts.applied, 1)
  assert.equal(existsSync(join(disabledHome, '.fx')), false)
  assert.equal(existsSync(join(disabledHome, '.local/bin/fx')), false)
  assert.ok(!readFileSync(join(disabledHome, '.local/state/sync/dl-owned'), 'utf8').split('\n').some(line => line.includes('.fx/') || line.endsWith('.fx')))

  const plan = runSync(disabled, disabledHome, disabledTmp, ['plan', '--json'])
  assert.equal(plan.code, 0, plan.stderr)
  const planJson = JSON.parse(plan.stdout)
  assert.ok(!planJson.tasks.some(task => task.name === 'tool:fx' || task.name === 'fx'))
  assert.ok(!planJson.tasks.some(task => task.name === 'links' && /(^|\/)\.fx(\/|\b)/.test(task.detail || '')))
  assert.equal(existsSync(join(disabledHome, '.fx')), false)

  const toolsFx = runSync(disabled, disabledHome, disabledTmp, ['tools', 'fx'])
  assert.notEqual(toolsFx.code, 0)
  assert.ok(toolsFx.stderr.includes('sync: disabled in harnesses.json: fx'), toolsFx.stderr)
  assert.equal(toolsFx.stdout.trim(), '')
  assert.equal(existsSync(join(disabledHome, '.fx')), false)
  assert.equal(existsSync(join(disabledHome, '.local/bin/fx')), false)

  const doctor = runSync(disabled, disabledHome, disabledTmp, ['doctor'])
  assert.ok(doctor.code === 0 || doctor.code === 1, `unexpected doctor exit ${doctor.code}: ${doctor.stderr}`)
  const doctorText = doctor.stdout + doctor.stderr
  assert.ok(!doctorText.split('\n').some(line => /(^|[\s/])\.fx([/\s]|$)/.test(line)), 'doctor reported .fx')
  assert.ok(!doctorText.split('\n').some(line => /tool:fx/.test(line)), 'doctor reported tool:fx')

  const enabled = provision('enabled', false)
  const enabledHome = join(root, 'enabled-home')
  const enabledTmp = join(root, 'enabled-tmp')
  const control = runSync(enabled, enabledHome, enabledTmp, ['links', '--json'])
  assert.equal(control.code, 0, control.stderr)
  assert.equal(JSON.parse(control.stdout).counts.applied, 1)
  assert.ok(existsSync(join(enabledHome, '.fx/AGENTS.md')))
  assert.ok(existsSync(join(enabledHome, '.fx/agents/scout/profile.json')))
  assert.equal(lstatSync(join(enabledHome, '.fx')).isDirectory(), true)
  const agentRulesLink = readlinkSync(join(enabledHome, '.fx/AGENTS.md'))
  const scoutProfileLink = readlinkSync(join(enabledHome, '.fx/agents/scout/profile.json'))
  assert.ok(agentRulesLink.endsWith('/dotfiles/base/.fx/AGENTS.md'))
  assert.ok(scoutProfileLink.endsWith('/dotfiles/base/.fx/agents/scout/profile.json'))

  console.log(JSON.stringify({
    root,
    generated: generatedScan,
    disabled: {
      links_exit: links.code,
      links_counts: linksJson.counts,
      plan_exit: plan.code,
      plan_counts: planJson.counts,
      plan_has_tool_fx: false,
      tools_fx_exit: toolsFx.code,
      tools_fx_stderr: toolsFx.stderr.trim(),
      doctor_exit: doctor.code,
      fx_home_exists: existsSync(join(disabledHome, '.fx')),
      fx_binary_exists: existsSync(join(disabledHome, '.local/bin/fx')),
      doctor_mentions_fx_config: false,
    },
    control: {
      links_exit: control.code,
      links_counts: JSON.parse(control.stdout).counts,
      fx_agents_link: agentRulesLink,
      scout_profile_link: scoutProfileLink,
    },
  }, null, 2))
} finally {
  execFileSync('rm', ['-rf', archivePath])
}
