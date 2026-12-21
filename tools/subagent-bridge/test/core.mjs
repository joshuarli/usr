import { readdirSync } from 'node:fs'
import { spawnSync } from 'node:child_process'
const files = readdirSync(new URL('.', import.meta.url)).filter(file => file.endsWith('.test.ts') && !['integration.test.ts', 'tier-policy.test.ts'].includes(file))
const result = spawnSync(process.execPath, ['--test', ...files.map(file => `test/${file}`)], { stdio: 'inherit', env: { ...process.env, USR_ADMISSION: 'off' } })
process.exitCode = result.status ?? 1
