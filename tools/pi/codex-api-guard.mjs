import { closeSync, fstatSync, readSync } from "node:fs";

export const modelId = "gpt-6.2-sol";
export const provider = "openai";
export const effort = "medium";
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

export function assertDirectModel(model) {
    if (model?.id !== modelId || model.provider !== provider ||
        model.api !== "openai-responses" || model.baseUrl !== baseUrl) {
        throw new Error("Pi selected a model outside the direct GPT-6.2 Sol API profile");
    }
}

export function assertSelection(ctx) {
    assertDirectModel(ctx.model);
    if (ctx.thinkingLevel !== effort || ctx.isProjectTrusted()) {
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
        if (body?.model !== modelId || body.reasoning?.effort !== effort ||
            (body.service_tier !== undefined && body.service_tier !== "default") ||
            (Array.isArray(body.input) && body.input.some(item =>
                item?.type === "configuration_update" && item.reasoning?.effort !== effort))) {
            deny("Pi submitted an OpenAI Responses request outside the pinned model and reasoning profile");
        }
        request.headers.set("authorization", `Bearer ${key}`);
        return transport(request, { redirect: "error" });
    };
    return () => {
        if (violation) throw violation;
    };
}
