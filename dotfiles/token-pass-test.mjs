import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import { test } from 'node:test';

const launcher = fileURLToPath(new URL('./base/.local/bin/token-pass', import.meta.url));
const model = 'deepseek/deepseek-v4.1-flash-1214';
const fixtureKey = 'fixture-token-pass-key';
function rig(t) {
    const home = mkdtempSync(join(tmpdir(), 'usr-token-pass-'));
    t.after(() => rmSync(home, { recursive: true, force: true }));
    const bin = join(home, '.local/bin');
    const shims = join(home, '.local/lib/harness-shims');
    mkdirSync(bin, { recursive: true });
    mkdirSync(shims, { recursive: true });
    mkdirSync(join(home, '.pi/agent'), { recursive: true });
    mkdirSync(join(home, '.fx'), { recursive: true });
    const capture = join(home, 'capture');
    const calls = join(home, 'vault-calls');
    const put = (path, content) => writeFileSync(join(home, path), content);
    function exe(path, body) {
        writeFileSync(path, '#!/bin/sh\nset -eu\n' + body, { mode: 0o755 });
    }
    exe(join(bin, 'harness-enabled'), '[ "${DISABLED:-}" != "$1" ]\n');
    exe(join(bin, 'vault'), 'printf "%s\\n" "$*" >> "$VAULT_CALLS"\n[ "$*" = "get VERCEL_TOKEN_PASS_API_KEY" ]\n[ "${VAULT_FAIL:-}" != 1 ]\nprintf "%s\\n" "${FIXTURE_KEY-fixture-token-pass-key}"\n');
    for (const client of ['pi', 'opencode', 'fx']) {
        exe(join(shims, client), 'if [ "$*" = "--standalone auth export vercel" ]; then\n    [ "${EXPORT_FAIL:-}" != 1 ]\n    printf "%s\\n" "${ACCOUNTS:-[]}"\n    exit\nfi\n[ "${AI_GATEWAY_API_KEY:-}" = fixture-token-pass-key ]\n[ -z "${VERCEL_OIDC_TOKEN:-}" ]\n[ -z "${VERCEL_TOKEN_PASS_API_KEY:-}" ]\nprintf "%s\\n" "$@" > "$CAPTURE"\n');
    }
    const env = { ...process.env, HOME: home, PATH: bin + ':' + process.env.PATH, CAPTURE: capture, VAULT_CALLS: calls,
        AI_GATEWAY_API_KEY: 'wrong-generic-key', VERCEL_OIDC_TOKEN: 'wrong-oidc-token',
        VERCEL_TOKEN_PASS_API_KEY: 'wrong-environment-key' };
    delete env.PI_CODING_AGENT_DIR;
    delete env.FX_HOME;
    const run = (args, extra = {}) => spawnSync('/bin/sh', [launcher, ...args], { env: { ...env, ...extra }, encoding: 'utf8' });
    return { run, put, capture, calls };
}
test('explicit native routes use one vault credential, not ambient auth or argv secrets', t => {
    const r = rig(t);
    for (const [client, expected] of [
        ['pi', ['--provider', 'vercel-ai-gateway', '--model', model, '--thinking', 'high']],
        ['opencode', ['--standalone', '--model', 'vercel/' + model]],
        ['fx', ['--provider', 'gateway', '--model', model, '--effort', 'high', '--no-ultrafast']],
    ]) {
        const result = r.run([client, '--', 'review this']);
        assert.equal(result.status, 0, result.stderr);
        assert.equal(result.stdout, '');
        assert.deepEqual(readFileSync(r.capture, 'utf8').trimEnd().split('\n'), [...expected, 'review this']);
        assert.ok(!readFileSync(r.capture, 'utf8').includes(fixtureKey));
    }
    assert.deepEqual(readFileSync(r.calls, 'utf8').trimEnd().split('\n'), Array(3).fill('get VERCEL_TOKEN_PASS_API_KEY'));
});
test('disabled harness, ambiguous arguments, saved credentials and overrides fail before vault', t => {
    const r = rig(t);
    assert.notEqual(r.run(['pi'], { DISABLED: 'pi' }).status, 0);
    assert.notEqual(r.run(['pi', '--provider', 'openrouter']).status, 0);
    assert.notEqual(r.run(['opencode'], { ACCOUNTS: '[{"value":"fixture-saved-secret"}]' }).status, 0);
    assert.notEqual(r.run(['opencode'], { EXPORT_FAIL: '1' }).status, 0);
    r.put('.pi/agent/auth.json', '{"vercel-ai-gateway":{"type":"api_key","key":"fixture-saved-secret"}}');
    assert.notEqual(r.run(['pi']).status, 0);
    r.put('.pi/agent/auth.json', '{}');
    r.put('.pi/agent/models.json', '{"providers":{"vercel-ai-gateway":{}}}');
    assert.notEqual(r.run(['pi']).status, 0);
    r.put('.fx/settings.json', '{"credential_source":"stored_key"}');
    assert.notEqual(r.run(['fx']).status, 0);
    r.put('.fx/settings.json', '{"gateway_endpoint":{}}');
    assert.notEqual(r.run(['fx']).status, 0);
    assert.equal(existsSync(r.calls), false);
    assert.equal(existsSync(r.capture), false);
});
test('vault failure and empty/malformed keys do not launch the client', t => {
    const r = rig(t);
    for (const env of [{ VAULT_FAIL: '1' }, { FIXTURE_KEY: '' }, { FIXTURE_KEY: 'two words' }]) {
        const result = r.run(['pi'], env);
        assert.notEqual(result.status, 0);
        assert.ok(!result.stderr.includes(fixtureKey));
    }
    assert.equal(existsSync(r.capture), false);
});
