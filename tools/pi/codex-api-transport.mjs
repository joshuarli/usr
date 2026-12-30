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

// Pi gets a placeholder key. Only a request that already has the right endpoint, model and effort gets the real one.
export function guardTransport({ key, catalog, placeholder, models, wireEffort, onViolation = () => {} }) {
    let violation;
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
        request.headers.set("authorization", `Bearer ${key}`);
        const response = await transport(request, { redirect: "error" }).catch(error => {
            throw Object.assign(new Error(redacted(error.message ?? error)), { name: redacted(error.name ?? "Error") });
        });
        if (response.ok) return response;
        // A provider error can echo the rejected key, and Pi would show and persist it.
        const headers = new Headers([...response.headers].map(([name, value]) => [name, redacted(value)]));
        headers.delete("content-length");
        headers.delete("content-encoding");
        return new Response(response.body && redacted(await response.text()),
            { status: response.status, statusText: redacted(response.statusText), headers });
    };
}

