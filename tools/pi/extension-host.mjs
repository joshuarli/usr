// Loads one Pi extension, sends it the events on stdin and reports what it did: extension-host.mjs EXTENSION <STEPS >REPORT
// A step is {event, payload, ctx: {model, hasUI}, env, files, exec}. exec is what pi.exec returns, {error} to throw; without it the program runs.
import { execFile } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const handlers = new Map();
let step;
let seen;
const signal = new AbortController().signal;
const start = (command, args, { timeout, maxBuffer }) => new Promise(resolve => {
    execFile(command, args, { timeout, maxBuffer }, (error, stdout) => {
        resolve({ code: error ? (typeof error.code === 'number' ? error.code : 1) : 0, stdout, killed: Boolean(error?.killed), truncated: false });
    });
});
await (await import(pathToFileURL(process.argv[2]))).default({
    on(event, handler) { handlers.set(event, handler); },
    async exec(command, args, options) {
        seen.exec.push({ command, args, timeout: options.timeout, maxBuffer: options.maxBuffer, signal: options.signal === signal });
        if (!step.exec) return start(command, args, options);
        if (step.exec.error) throw new Error(step.exec.error);
        return step.exec;
    },
});
const steps = [];
for (step of JSON.parse(readFileSync(0, 'utf8'))) {
    seen = { exec: [], aborts: 0, notices: [] };
    for (const [name, value] of Object.entries(step.env ?? {})) {
        if (value === null) delete process.env[name];
        else process.env[name] = value;
    }
    for (const [path, text] of Object.entries(step.files ?? {})) writeFileSync(path, text);
    const payload = step.payload ?? {};
    const ctx = { ...step.ctx, signal, abort() { seen.aborts++; }, ui: { notify(text, kind) { seen.notices.push({ text, kind }); } } };
    const value = await handlers.get(step.event)(payload, ctx);
    steps.push({ value: value ?? null, payload, model: ctx.model ?? null, ...seen });
}
process.stdout.write(JSON.stringify({ events: [...handlers.keys()], steps }));
