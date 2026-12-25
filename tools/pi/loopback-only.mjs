// Loaded with node --import: Pi calls the global fetch, so a fixture that must stay offline can only stop it inside the process.
const send = globalThis.fetch;
const redirect = process.env.USR_LOOPBACK_REDIRECT;
if (redirect) {
    const dispatcher = process.env.USR_LOOPBACK_DISPATCHER;
    if (dispatcher) await import(dispatcher);
}
globalThis.fetch = (input, init) => {
    const requestUrl = typeof input === 'string' || input instanceof URL ? input : input.url;
    const url = new URL(requestUrl);
    const target = redirect ? new URL(url.pathname + url.search, redirect) : url;
    if (!['127.0.0.1', 'localhost', '[::1]'].includes(target.hostname)) throw new Error('fixture denied network: ' + target.hostname);
    if (!redirect) return send(input, init);
    const forwarded = typeof input === 'string' || input instanceof URL ? target.href : new Request(target.href, input);
    return send(forwarded, init);
};
