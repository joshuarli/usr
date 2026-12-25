// Loaded with node --import: Pi calls the global fetch, so a fixture that must stay offline can only stop it inside the process.
const send = globalThis.fetch;
globalThis.fetch = (input, init) => {
    const { hostname } = new URL(typeof input === 'string' || input instanceof URL ? input : input.url);
    if (!['127.0.0.1', 'localhost', '[::1]'].includes(hostname)) throw new Error('fixture denied network: ' + hostname);
    return send(input, init);
};
