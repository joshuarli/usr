import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { pathToFileURL } from 'node:url';

const extension = (await import(pathToFileURL(process.argv[2]))).default;
let handler;
const events = [];
extension({
    on(event, callback) { events.push(event); handler = callback; },
    exec(command, args, options) {
        return new Promise(resolve => {
            execFile(command, args, { timeout: options.timeout, maxBuffer: options.maxBuffer }, (error, stdout) => {
                resolve({ code: error ? (typeof error.code === 'number' ? error.code : 1) : 0, stdout, killed: Boolean(error?.killed), truncated: false });
            });
        });
    },
});
assert.deepEqual(events, ['before_agent_start']);
const signal = new AbortController().signal;
const first = await handler({}, { signal });
assert.equal(first.message.customType, 'usr-agent-mail');
assert.equal(first.message.content.split('queued for pi').length, 2);
assert.match(first.message.content, /^send from host\/sender \[[0-9a-f]{32}\]: queued for pi$/);
assert.equal(await handler({}, { signal }), undefined);
process.env.USR_SCOPED_WORKER = '1';
assert.equal(await handler({}, { signal }), undefined);
