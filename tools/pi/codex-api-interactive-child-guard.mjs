import { assertChildSelection } from "./codex-api-interactive-guard.mjs";

// Interactive-only guard. The batch helper has a guard for its one selected model and effort.
// The per-agent strict model scope independently binds each registered role to
// its model; this verifies the actual child model, effort and project trust.
export default function guardInteractiveChild(pi) {
    pi.on("session_start", (_event, ctx) => assertChildSelection(ctx));
    pi.on("before_agent_start", (_event, ctx) => {
        try {
            assertChildSelection(ctx);
        } catch (error) {
            ctx.abort();
            throw error;
        }
    });
}
