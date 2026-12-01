import { nestedCallRefusal as runtimeRefusal, registerTierGuard as runtimeGuard } from "../src/nested-guard.ts"
import { ALL_HARNESSES } from "./harness-fixtures.ts"

export function nestedCallRefusal(...args: Parameters<typeof runtimeRefusal>) {
  return runtimeRefusal(args[0], args[1], args[2], args[3], args[4] ?? ALL_HARNESSES)
}

export function registerTierGuard(...args: Parameters<typeof runtimeGuard>) {
  return runtimeGuard(args[0], args[1], args[2] ?? ALL_HARNESSES)
}
