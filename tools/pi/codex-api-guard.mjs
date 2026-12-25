// Pi reports a session's model only to an extension inside it. The host loads this into the parent, and pi-subagents loads it into every
// child, which runs in the same process. PI_CODEX_API_POLICY holds the policy that tools/api-launchers/pi_api_profile.xsh wrote.
export function direct(model, { provider, api, base_url, prefix, denied }) {
    return model?.provider === provider && model.api === api && model.baseUrl === base_url &&
        model.id.startsWith(prefix) && !model.id.toLowerCase().includes(denied);
}

export function laneCatalog(models, { catalog, lanes }) {
    const allowed = models.filter(model => direct(model, catalog));
    for (const lane of lanes) {
        if (!allowed.some(model => model.id === lane.model)) {
            throw new Error(`Pinned Pi runtime lacks direct OpenAI lane model '${lane.model}'; no fallback is allowed`);
        }
    }
    return allowed;
}

export function assertSelection(ctx, { catalog, lanes }) {
    if (!direct(ctx.model, catalog) || ctx.isProjectTrusted() ||
        (lanes && !lanes.some(lane => lane.model === ctx.model.id && lane.thinking === ctx.thinkingLevel))) {
        throw new Error("Pi selected a model outside this API profile, an unexpected reasoning level or trusted project configuration");
    }
}

export function guard(pi, policy, ready = () => {}) {
    const check = ctx => { assertSelection(ctx, policy); ready(); };
    const checkOrAbort = (_event, ctx) => {
        // Pi reports an ordinary handler's error and continues unless the turn is aborted.
        try { check(ctx); } catch (error) { ctx.abort(); throw error; }
    };
    pi.on("session_start", (_event, ctx) => assertSelection(ctx, policy));
    pi.on("before_agent_start", checkOrAbort);
    if (!policy.lanes) pi.on("model_select", checkOrAbort);
}

export default pi => guard(pi, JSON.parse(process.env.PI_CODEX_API_POLICY));
