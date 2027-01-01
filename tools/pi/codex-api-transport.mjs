// Shared SDK transport for direct OpenAI API-credit sessions. The caller owns the lifecycle and exact admitted policy.
import { closeSync, fstatSync, readSync } from "node:fs";
import { setTimeout as sleep } from "node:timers/promises";

export function readCredential({ offline = false, placeholder }) {
    const descriptor = process.env.PI_CODEX_API_KEY_FD;
    delete process.env.PI_CODEX_API_KEY_FD;
    if (offline) return;
    const fd = Number(descriptor);
    if (!/^\d+$/.test(descriptor ?? "") || fd < 3 || fd > 0x7fffffff) throw new Error("Pi API job requires a vault credential pipe");
    const buffer = Buffer.alloc(4097);
    try {
        const pipe = fstatSync(fd);
        if (!pipe.isFIFO() && !pipe.isSocket()) throw new Error("Pi API job requires an anonymous vault credential pipe");
        let length = 0;
        for (let count = -1; count && length < buffer.length; length += count) count = readSync(fd, buffer, length, buffer.length - length, null);
        const value = buffer.toString("utf8", 0, length);
        if (length === buffer.length || !/^sk-[A-Za-z0-9_-]+$/.test(value) || value === placeholder) {
            throw new Error("The vault value must be an OpenAI API key");
        }
        return value;
    } finally {
        buffer.fill(0);
        closeSync(fd);
    }
}

function requestedEffort(body) {
    // Pi carries some models' effort in configuration_update items and keeps the top-level value at medium, so that the cached prefix survives.
    const updates = Array.isArray(body.input) ? body.input.filter(item => item?.type === "configuration_update") : [];
    if (!updates.length) return body.reasoning?.effort;
    const efforts = new Set(updates.map(item => item.reasoning?.effort));
    return efforts.size === 1 && body.reasoning?.effort === "medium" ? [...efforts][0] : undefined;
}

// OpenAI can also refuse inside the stream of a 200 response. Nothing has run before the model's first item.
async function refusalIn(stream) {
    let pending = "";
    for await (const text of stream.pipeThrough(new TextDecoderStream())) {
        const lines = (pending + text).split("\n");
        pending = lines.pop();
        for (const line of lines.filter(line => line.startsWith("data:"))) {
            let event;
            try { event = JSON.parse(line.slice(5)); } catch { continue; }
            if (["response.created", "response.queued", "response.in_progress"].includes(event?.type)) continue;
            return event?.error || event?.type === "error" || event?.type === "response.failed" ? line : undefined;
        }
    }
}

// Lanes share the account's tokens per minute, so OpenAI can refuse a request that it would accept seconds later.
const RATE_RETRIES = 12;
function rateDelay(refused, attempt) {
    const [, amount, unit] = /rate limit reached.*?try again in ([\d.]+)(ms|s)\b/is.exec(refused) ?? [];
    if (!amount || attempt === RATE_RETRIES) return;
    return Number(amount) * (unit === "s" ? 1000 : 1) + Math.random() * Math.min(1000 * 2 ** attempt, 30_000);
}

// Pi gets a placeholder key. Only a request that already has the right endpoint, model and effort gets the real one.
export function guardTransport({ key, catalog, placeholder, models, wireEffort, limits, onRejected, onViolation = () => {} }) {
    let violation;
    let requests = 0;
    const redacted = text => key ? String(text).replaceAll(key, "[redacted]") : String(text);
    const transport = globalThis.fetch;
    const deny = reason => {
        violation = new Error(reason);
        onViolation(violation);
        throw violation;
    };
    globalThis.fetch = async (input, init) => {
        if (violation) throw violation;
        if (!key) deny("Pi API offline startup attempted a network request");
        const request = new Request(input instanceof Request ? input.clone() : input, init);
        if (request.url !== `${catalog.base_url}/responses` || request.method !== "POST" ||
            request.headers.get("authorization") !== `Bearer ${placeholder}`) {
            deny("Pi attempted a request outside the direct OpenAI Responses API profile");
        }
        const body = await request.clone().json().catch(() => deny("Pi submitted an invalid OpenAI Responses request"));
        if (!models.has(body?.model) || (wireEffort && requestedEffort(body) !== wireEffort) ||
            (body.service_tier !== undefined && body.service_tier !== "default")) {
            deny("Pi submitted an OpenAI Responses request outside the selected model and reasoning profile");
        }
        let outgoing = request;
        if (limits) {
            if (violation) throw violation;
            // OpenAI bills its hosted tools beside the tokens, so the request and token limits would not bound them.
            const tools = [body, ...(Array.isArray(body.input) ? body.input : [])].flatMap(item => item?.tools ?? []);
            if (tools.some(tool => tool?.type !== "function" && tool?.type !== "custom")) deny("Direct API request names a hosted tool");
            if (requests >= limits.maxRequests) deny("Direct API request budget exhausted");
            body.max_output_tokens = Math.min(body.max_output_tokens ?? limits.maxOutputTokens, limits.maxOutputTokens);
            const payload = JSON.stringify(body);
            if (!Number.isSafeInteger(body.max_output_tokens) || body.max_output_tokens < 1 || Buffer.byteLength(payload) > limits.maxRequestBytes) {
                deny("Direct API request outside admitted limits");
            }
            outgoing = new Request(request, { body: payload });
            outgoing.headers.delete("content-length");
            requests++;
        }
        outgoing.headers.set("authorization", `Bearer ${key}`);
        let response, refused;
        for (let attempt = 0, delay = 0; delay !== undefined; attempt++) {
            await sleep(delay, undefined, { signal: request.signal });
            response = await transport(outgoing.clone(), { redirect: "error" }).catch(error => {
                throw Object.assign(new Error(redacted(error.message ?? error)), { name: redacted(error.name ?? "Error") });
            });
            if (!limits) break;
            if (response.ok && response.body) {
                const [probe, rest] = response.body.tee();
                response = new Response(rest, response);
                refused = await refusalIn(probe);
            } else {
                refused = response.status === 429 ? await response.clone().text() : undefined;
            }
            delay = rateDelay(refused, attempt);
            if (delay !== undefined) await response.body?.cancel();
        }
        // OpenAI refused the key or its budget before any work, so another route may take the turn.
        const rejected = [401, 403, 429].includes(response.status) ? response.status : refused && 429;
        if (limits && requests === 1 && rejected) {
            violation = new Error(`Direct API first request rejected (${rejected})`);
            onRejected(rejected);
        }
        if (response.ok) return response;
        // A provider error can echo the rejected key, and Pi would show and persist it.
        const headers = new Headers([...response.headers].map(([name, value]) => [name, redacted(value)]));
        headers.delete("content-length");
        headers.delete("content-encoding");
        return new Response(response.body && redacted(await response.text()),
            { status: response.status, statusText: redacted(response.statusText), headers });
    };
}

