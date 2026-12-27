// Loaded with node --import. It touches only undici, because importing Pi here would change which fetch Pi's dispatcher captures.
import { pathToFileURL } from "node:url";

const { EnvHttpProxyAgent } = await import(pathToFileURL(process.env.PI_FIXTURE_UNDICI).href);
const dispatch = EnvHttpProxyAgent.prototype.dispatch;
EnvHttpProxyAgent.prototype.dispatch = function (options, handler) {
    if (String(options.origin) !== "https://api.openai.com") throw new Error(`fixture denied network: ${options.origin}`);
    return dispatch.call(this, { ...options, origin: process.env.PI_FIXTURE_ORIGIN }, handler);
};
