import { spawnSync } from 'node:child_process';
import { join } from 'node:path';

export function shellRule(command, hook = join(process.env.HOME ?? '', '.local/bin/usr-hook')) {
    const event = JSON.stringify({ tool_name: 'bash', tool_input: { command } });
    const run = spawnSync(hook, ['shellrule'], { input: event, encoding: 'utf8', timeout: 5000 });
    if (run.error || run.status !== 0 || !run.stdout.trim()) return null;
    const decision = JSON.parse(run.stdout).hookSpecificOutput;
    return decision?.permissionDecision === 'deny' ? decision.permissionDecisionReason : null;
}

export default function shellRuleExtension(pi) {
    pi.on('tool_call', (event) => {
        if (event.toolName !== 'bash' || typeof event.input?.command !== 'string') return;
        const reason = shellRule(event.input.command);
        if (reason) return { block: true, reason };
    });
}
