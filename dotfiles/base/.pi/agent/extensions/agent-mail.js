export default function agentMail(pi) {
    pi.on('before_agent_start', async (_event, ctx) => {
        if (process.env.USR_SCOPED_WORKER === '1') return;
        try {
            const result = await pi.exec('agent-mail-check', ['--ack'], {
                timeout: 5000, maxBuffer: 65536, signal: ctx.signal,
            });
            if (result.code !== 3 || result.killed || result.truncated) return;
            const content = JSON.parse(result.stdout)
                .map(message => `${message.type} from ${message.from} [${message.id}]: ${message.text}`)
                .join('\n');
            return { message: { customType: 'usr-agent-mail', content, display: false } };
        } catch {
            // Mail is advisory; a failed check cannot prevent a run from starting.
        }
    });
}
