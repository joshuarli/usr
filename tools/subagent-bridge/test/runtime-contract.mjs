import { spawnSync } from 'node:child_process'
const args = process.argv.slice(2)
if (args.length && (args.length !== 2 || args[0] !== '--adapter' || !['codex', 'pi', 'fx'].includes(args[1]))) throw new Error('usage: test:runtime-contract [--adapter codex|pi|fx]')
const files = args[1] === 'pi' ? ['integration', 'tier-policy', 'native-delegation'] : args[1] ? [args[1], 'no-pi', 'session', 'owner-effect'] : ['codex', 'hybrid', 'session', 'owner-effect', 'inspect', 'connect', 'no-pi']
const result = spawnSync(process.execPath, [...(args[1] === 'pi' ? ['--import', './.dev/lib/node_modules/tsx/dist/loader.mjs'] : []), '--test', ...files.map(file => `test/${file}.test.ts`)], { stdio: 'inherit', env: { ...process.env, TSX_TSCONFIG_PATH: 'tsconfig.tsx.json', USR_ADMISSION: 'off' } })
process.exitCode = result.status ?? 1
