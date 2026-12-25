import { closeSync, fstatSync, readSync } from "node:fs";

export const modelId = "gpt-6.2-sol";
export const provider = "openai";
export const effort = "medium";
export const jobModel = "PI_CODEX_API_MODEL";
export const jobEffort = "PI_CODEX_API_EFFORT";
export const baseUrl = "https://api.openai.com/v1";
export const credentialPlaceholder = "sk-pi-codex-api-placeholder";

export function readCredential(checkOnly = false) {
    const descriptor = process.env.PI_CODEX_API_KEY_FD;
    delete process.env.PI_CODEX_API_KEY_FD;
    if (checkOnly) return;
    const fd = Number(descriptor);
    if (!/^\d+$/.test(descriptor ?? "") || !Number.isSafeInteger(fd) || fd < 3 || fd > 0x7fffffff) {
        throw new Error("Pi API job requires a vault credential pipe");
    }
    const buffer = Buffer.alloc(4097);
    try {
        const pipe = fstatSync(fd);
        if (!pipe.isFIFO() && !pipe.isSocket()) throw new Error("Pi API job requires an anonymous vault credential pipe");
        let length = 0;
        while (length < buffer.length) {
            const count = readSync(fd, buffer, length, buffer.length - length, null);
            if (count === 0) break;
            length += count;
        }
        const value = buffer.toString("utf8", 0, length);
        if (length === buffer.length || !/^sk-[A-Za-z0-9_-]+$/.test(value) || value === credentialPlaceholder) {
            throw new Error("The vault value must be an OpenAI API key");
        }
        return value;
    } finally {
        buffer.fill(0);
        closeSync(fd);
    }
}

export function allowedModel(model) {
    return model?.provider === provider && model.api === "openai-responses" &&
        model.baseUrl === baseUrl && model.id.startsWith("gpt-") && !/astra/i.test(model.id);
}

export function assertDirectModel(model) {
    const wanted = process.env[jobModel];
    if (!allowedModel(model) || model.id !== wanted) {
        throw new Error(`Pi did not select the direct OpenAI model '${wanted}'; list the allowed models with pi-codex-api-interactive --list-models (Astra is prohibited)`);
    }
}

export function assertSelection(ctx) {
    assertDirectModel(ctx.model);
    if (ctx.thinkingLevel !== process.env[jobEffort] || ctx.isProjectTrusted()) {
        throw new Error("Pi selected an unexpected reasoning level or trusted project configuration");
    }
}

export default function guardModel(pi) {
    // pi-subagents treats a required child extension's startup error as a launch failure.
    pi.on("session_start", (_event, ctx) => assertSelection(ctx));
    pi.on("before_agent_start", (_event, ctx) => {
        try {
            assertSelection(ctx);
        } catch (error) {
            // Pi reports ordinary event handler errors and continues unless the run is aborted.
            ctx.abort();
            throw error;
        }
    });
}

function requestedEffort(body) {
    // Pi carries the effort of some models in configuration_update items and then keeps the
    // top-level value at medium, so that the cached prompt prefix survives a change.
    const updates = Array.isArray(body?.input) ? body.input.filter(item => item?.type === "configuration_update") : [];
    if (!updates.length) return body?.reasoning?.effort;
    const efforts = new Set(updates.map(item => item.reasoning?.effort));
    return efforts.size === 1 && body.reasoning?.effort === "medium" ? [...efforts][0] : undefined;
}

export function guardResponses(key, checkOnly, abort) {
    const transport = globalThis.fetch;
    let violation;
    function deny(reason) {
        violation = new Error(reason);
        abort();
        throw violation;
    }

    // Stock OpenAI Responses uses fetch. Guard the serialized request after Pi and the provider
    // have selected the endpoint, credentials, model, and wire effort. Foreground children share
    // this Node process and the same guard, including requests made during context compaction.
    globalThis.fetch = async (input, init) => {
        if (violation) throw violation;
        if (checkOnly) deny("Pi API preflight attempted a network request");
        const request = new Request(input instanceof Request ? input.clone() : input, init);
        if (request.url !== `${baseUrl}/responses` || request.method !== "POST" ||
            request.headers.get("authorization") !== `Bearer ${credentialPlaceholder}`) {
            deny("Pi attempted a request outside the direct OpenAI Responses API profile");
        }
        let body;
        try {
            body = await request.clone().json();
        } catch {
            deny("Pi submitted an invalid OpenAI Responses request");
        }
        const wanted = process.env[jobEffort];
        if (body?.model !== process.env[jobModel] || requestedEffort(body) !== (wanted === "off" ? "none" : wanted) ||
            (body.service_tier !== undefined && body.service_tier !== "default")) {
            deny("Pi submitted an OpenAI Responses request outside the selected model and reasoning profile");
        }
        request.headers.set("authorization", `Bearer ${key}`);
        return transport(request, { redirect: "error" });
    };
    return () => {
        if (violation) throw violation;
    };
}
