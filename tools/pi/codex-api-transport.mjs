// Shared SDK transport for direct OpenAI API-credit sessions. The caller owns the lifecycle and exact admitted policy.
import { closeSync, fstatSync, readSync } from "node:fs";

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

async function reportedCost(stream, price) {
    const text = await new Response(stream).text();
    for (const line of text.split("\n").reverse()) {
        const usage = line.startsWith("data: {") && JSON.parse(line.slice(6)).response?.usage;
        if (!usage) continue;
        const { cached_tokens: read = 0, cache_write_tokens: written = 0 } = usage.input_tokens_details ?? {};
        return ((usage.input_tokens - read - written) * price.input + read * price.cacheRead + written * price.cacheWrite +
            usage.output_tokens * price.output) / 1e6;
    }
}

// Pi gets a placeholder key. Only a request that already has the right endpoint, model and effort gets the real one.
export function guardTransport({ key, catalog, placeholder, models, wireEffort, limits, price, onRejected, onViolation = () => {} }) {
    let violation;
    let requests = 0;
    let spentUsd = 0;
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
        let reserved = 0;
        if (limits) {
            if (violation) throw violation;
            // OpenAI bills its hosted tools beside the tokens, so the estimate would miss them.
            const tools = [body, ...(Array.isArray(body.input) ? body.input : [])].flatMap(item => item?.tools ?? []);
            if (tools.some(tool => tool?.type !== "function" && tool?.type !== "custom")) deny("Direct API request names a hosted tool");
            if (requests >= limits.maxRequests) deny("Direct API request budget exhausted");
            body.max_output_tokens = Math.min(body.max_output_tokens ?? limits.maxOutputTokens, limits.maxOutputTokens);
            const payload = JSON.stringify(body);
            const size = Buffer.byteLength(payload);
            if (!Number.isSafeInteger(body.max_output_tokens) || body.max_output_tokens < 1 || size > limits.maxRequestBytes) {
                deny("Direct API request outside admitted limits");
            }
            // About three bytes make a token. The estimate stands until the response reports its usage.
            reserved = (size / 3 * price.cacheWrite + body.max_output_tokens * price.output) / 1e6;
            if (spentUsd + reserved > limits.maxUsd) deny(`Direct API spending limit of $${limits.maxUsd} would be exceeded`);
            spentUsd += reserved;
            outgoing = new Request(request, { body: payload });
            outgoing.headers.delete("content-length");
            requests++;
        }
        outgoing.headers.set("authorization", `Bearer ${key}`);
        const response = await transport(outgoing, { redirect: "error" }).catch(error => {
            throw Object.assign(new Error(redacted(error.message ?? error)), { name: redacted(error.name ?? "Error") });
        });
        if (limits && response.status === 429 && requests === 1) {
            violation = new Error("Direct API first request rejected (429)");
            onRejected();
        }
        if (response.ok) {
            if (!limits || !response.body) return response;
            const [passed, metered] = response.body.tee();
            void reportedCost(metered, price).then(cost => { if (cost !== undefined) spentUsd += cost - reserved; }, () => {});
            return new Response(passed, { status: response.status, headers: response.headers });
        }
        // A provider error can echo the rejected key, and Pi would show and persist it.
        const headers = new Headers([...response.headers].map(([name, value]) => [name, redacted(value)]));
        headers.delete("content-length");
        headers.delete("content-encoding");
        return new Response(response.body && redacted(await response.text()),
            { status: response.status, statusText: redacted(response.statusText), headers });
    };
}

