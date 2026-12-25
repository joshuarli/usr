/** Explicit switches for fixtures; production always reads harnesses.json. */
import { SWITCH_IDS, parseHarnessSwitches } from "../src/harnesses.ts"

export const ALL_HARNESSES = parseHarnessSwitches(Object.fromEntries(SWITCH_IDS.map(id => [id, id !== "vercel-token-pass"])))
export const NO_HARNESSES = parseHarnessSwitches({ ...Object.fromEntries(SWITCH_IDS.map(id => [id, false])), "subagent-bridge": true })
