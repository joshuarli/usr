import { baseUrl, credentialPlaceholder, modelId, provider } from "./codex-api-guard.mjs";
import codemodePolicy from "./codemode-policy.json" with { type: "json" };

export const codingTools = ["read", "bash", "edit", "write", "grep", "find", "ls"];
export const codemodeEnabled = codemodePolicy.enabled === true;
export function useCodemode(model, thinking) {
    return codemodeEnabled && typeof thinking === "string" && thinking === codemodePolicy.hybrid[`${provider}/${model}`];
}
const codingRole = (model, thinking) => ({
    model, thinking, tools: useCodemode(model, thinking) ? [...codingTools, "codemode"] : codingTools,
});
// Direct API credits only. Do not import the subscription-backed harness policy.
export const roles = Object.freeze({
    "pi-codex-api-scout": { model: "gpt-6-luna", thinking: "medium", tools: ["read", "grep", "find", "ls"] },
    "pi-codex-api-mechanic": codingRole("gpt-6-luna", "medium"),
    "pi-codex-api-worker": codingRole("gpt-6.1-terra", "high"),
    "pi-codex-api-expert": codingRole(modelId, "medium"),
});

export function childModelScope() {
    const agents = Object.fromEntries(Object.entries(roles).map(([name, role]) =>
        [name, { allow: [`${provider}/${role.model}`] }]));
    return { enforce: true, strict: true,
        allow: [...new Set(Object.values(roles).map(role => `${provider}/${role.model}`))], agents };
}

export function assertLaneCatalog(models) {
    for (const id of new Set(Object.values(roles).map(role => role.model))) {
        if (!models.some(model => allowedModel(model) && model.id === id)) {
            throw new Error(`Pinned Pi runtime lacks direct OpenAI lane model '${id}'; no fallback is allowed`);
        }
    }
}

export function assertChildSelection(ctx) {
    if (!allowedModel(ctx.model) || ctx.isProjectTrusted() ||
        !Object.values(roles).some(role => role.model === ctx.model.id && role.thinking === ctx.thinkingLevel)) {
        throw new Error("Pi child selected a model or reasoning level outside the interactive API lane policy");
    }
}

export function allowedModel(model) {
    return model?.provider === provider && model.api === "openai-responses" &&
        model.baseUrl === baseUrl && model.id.startsWith("gpt-") && !/astra/i.test(model.id);
}

export function assertParent(ctx) {
    if (!allowedModel(ctx.model) || ctx.isProjectTrusted()) {
        throw new Error("This profile requires a direct OpenAI model without Astra and untrusted project configuration");
    }
}

function validTask(task) {
    return task && Object.hasOwn(roles, task.agent) && typeof task.task === "string" && task.task.trim() &&
        Object.keys(task).every(name => ["agent", "task"].includes(name));
}

export function allowedDelegation(input) {
    if (!input || (input.async !== undefined && input.async !== false)) return false;
    const options = input.options;
    if (options !== undefined && (!options || options.agentScope !== "user" || Object.keys(options).length !== 1)) return false;
    return Object.keys(input).every(name => ["agent", "task", "async", "options"].includes(name)) &&
        validTask({ agent: input.agent, task: input.task });
}

export function guardInteractiveResponses(key, allowedIds, checkOnly, abort) {
    const transport = globalThis.fetch;
    let violation;
    function deny(reason) {
        violation = new Error(reason);
        abort();
        throw violation;
    }
    globalThis.fetch = async (input, init) => {
        if (violation) throw violation;
        if (checkOnly || !key) deny("Pi API offline startup attempted a network request");
        const request = new Request(input instanceof Request ? input.clone() : input, init);
        if (request.url !== `${baseUrl}/responses` || request.method !== "POST" ||
            request.headers.get("authorization") !== `Bearer ${credentialPlaceholder}`) {
            deny("Pi attempted a request outside the direct OpenAI Responses API profile");
        }
        let body;
        try { body = await request.clone().json(); }
        catch { deny("Pi submitted an invalid OpenAI Responses request"); }
        if (!allowedIds.has(body?.model) || /astra/i.test(body.model) ||
            (body.service_tier !== undefined && body.service_tier !== "default")) {
            deny("Pi submitted a model or service tier outside the OpenAI API profile");
        }
        request.headers.set("authorization", `Bearer ${key}`);
        let response;
        try { response = await transport(request, { redirect: "error" }); }
        catch (error) {
            const sanitized = new Error(String(error.message ?? error).replaceAll(key, "[redacted]"));
            sanitized.name = String(error.name ?? "Error").replaceAll(key, "[redacted]");
            throw sanitized;
        }
        if (response.ok) return response;
        // Provider errors can echo a rejected credential. Redact before the SDK
        // displays the error or persists it in the interactive session.
        const headers = new Headers();
        for (const [name, value] of response.headers) headers.set(name, value.replaceAll(key, "[redacted]"));
        headers.delete("content-length");
        headers.delete("content-encoding");
        return new Response(response.body ? (await response.text()).replaceAll(key, "[redacted]") : null, {
            status: response.status, statusText: response.statusText.replaceAll(key, "[redacted]"), headers,
        });
    };
    return () => { if (violation) throw violation; };
}

export function policyExtension({ stockProvider, registerRequiredChildExtensions, registerSubagentCapabilityCeiling,
    childExtensions, state }) {
    return pi => {
        // Reload clears native registrations. Re-register the filtered catalog on every load.
        pi.registerProvider(stockProvider);
        const registrations = [];
        const refreshCodemode = ctx => {
            const active = pi.getActiveTools();
            const enabled = useCodemode(ctx.model.id, ctx.thinkingLevel);
            if (enabled !== active.includes("codemode")) {
                pi.setActiveTools(enabled ? [...active, "codemode"] : active.filter(name => name !== "codemode"));
                if (enabled && !pi.getActiveTools().includes("codemode")) throw new Error("Pi codemode tool is unavailable");
            }
        };
        pi.on("session_start", (_event, ctx) => {
            assertParent(ctx);
            refreshCodemode(ctx);
            const sessionId = ctx.sessionManager.getSessionId();
            registrations.push(registerRequiredChildExtensions({
                sessionId, requireForAllRunners: true,
                extensions: childExtensions.map((path, index) => ({ id: `pi-api-interactive-${index}`, path })),
            }));
            registrations.push(registerSubagentCapabilityCeiling({
                sessionId, source: "pi-codex-api-interactive",
                ceiling: { allowedAgents: Object.keys(roles), allowedTools: [...new Set(Object.values(roles).flatMap(role => role.tools))] },
            }));
            for (const [name, role] of Object.entries(roles)) {
                const request = { version: 1, name, definition: {
                    description: `Native OpenAI ${role.model}/${role.thinking} ${name.split("-").at(-1)} for focused coding tasks`,
                    systemPrompt: "Complete the assigned task and report findings, changes, and verification. Do not delegate further.",
                    model: `${provider}/${role.model}`, thinking: role.thinking, runner: { type: "pi" },
                    tools: role.tools, extensions: [], defaultContext: "fresh", defaultAsync: false,
                    defaultTimeoutMs: 14_400_000, inheritProjectContext: true,
                } };
                pi.events.emit("pi-subagents:runtime-agent-register:v1", request);
                if (!request.result?.ok) throw request.result?.error ?? new Error(`Pi did not register ${name}`);
                registrations.push(request.result.registration);
            }
            state.ready = true;
            if (ctx.hasUI) ctx.ui.setStatus("pi-api", "OpenAI API · Luna/Terra/Sol lanes · no Astra");
        });
        pi.on("before_agent_start", (_event, ctx) => {
            try {
                assertParent(ctx);
                refreshCodemode(ctx);
                if (!state.ready) throw new Error("Native Pi API worker policy is not ready");
            } catch (error) {
                ctx.abort();
                throw error;
            }
        });
        pi.on("model_select", (_event, ctx) => {
            try { assertParent(ctx); refreshCodemode(ctx); } catch (error) { ctx.abort(); throw error; }
        });
        pi.on("tool_call", (event, ctx) => {
            if (event.toolName === "codemode" && !useCodemode(ctx.model?.id, ctx.thinkingLevel)) {
                return { block: true, reason: "Code Mode is disabled for this Pi model and reasoning level." };
            }
            if (event.toolName === "subagent" && (!state.ready || !allowedDelegation(event.input))) {
                return { block: true, reason: "Use a pi-codex-api scout/mechanic/worker/expert with a task. Only foreground native Pi jobs without launch overrides are allowed." };
            }
        });
        pi.on("session_shutdown", () => {
            state.ready = false;
            for (const registration of registrations.reverse()) registration.dispose();
        });
    };
}
