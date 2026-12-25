// Generated from tools/policy; run make generate.
export const HARNESS_IDS = [
  "claude",
  "codex",
  "pi",
  "opencode",
  "opencode-go",
  "devin",
  "antigravity",
  "copilot",
  "fx",
  "grok",
  "muse",
  "deepseek",
  "openrouter"
] as const
export const SWITCH_IDS = [
  "claude",
  "codex",
  "pi",
  "opencode",
  "opencode-go",
  "devin",
  "antigravity",
  "copilot",
  "fx",
  "grok",
  "muse",
  "deepseek",
  "openrouter",
  "subagent-bridge",
  "devin-free",
  "fx-worker",
  "codex-bridge-worker",
  "vercel-token-pass"
] as const
export const HARNESS_LABELS = {
  "claude": "Claude Code",
  "codex": "Codex",
  "pi": "Pi",
  "opencode": "OpenCode",
  "opencode-go": "OpenCode Go",
  "devin": "Devin",
  "antigravity": "Antigravity",
  "copilot": "Copilot CLI",
  "fx": "FX",
  "grok": "Grok Build",
  "muse": "Muse",
  "deepseek": "DeepSeek Harness",
  "openrouter": "OpenRouter"
} as const
export const TIERS = [
  "scout",
  "mechanic",
  "worker",
  "expert"
] as const
export const MAX_SUBAGENT_DEPTH = 2 as const
export const PI_RUN_DEADLINE_MS = 14400000 as const
export const DELEGATION = {
  "scout": [
    "scout"
  ],
  "mechanic": [
    "scout",
    "mechanic"
  ],
  "worker": [
    "scout",
    "mechanic",
    "worker"
  ],
  "expert": [
    "scout",
    "mechanic",
    "worker",
    "expert"
  ]
} as const
export const PI_MODEL_ALLOWLIST = [
  "opencode-go/deepseek-v4.1-flash",
  "openrouter/deepseek/deepseek-v4.1-flash-1214",
  "vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214"
] as const
export const GO_TIER_MODELS = {
  "scout": {
    "providerID": "opencode-go",
    "id": "deepseek-v4.1-flash",
    "variant": "low"
  },
  "mechanic": {
    "providerID": "opencode-go",
    "id": "deepseek-v4.1-flash",
    "variant": "high"
  },
  "worker": {
    "providerID": "opencode-go",
    "id": "deepseek-v4.1-flash",
    "variant": "high"
  },
  "expert": {
    "providerID": "opencode-go",
    "id": "deepseek-v4.1-flash",
    "variant": "max"
  }
} as const
export const OPENROUTER_TIER_MODELS = {
  "scout": {
    "providerID": "openrouter",
    "id": "deepseek/deepseek-v4.1-flash-1214",
    "variant": "off"
  },
  "mechanic": {
    "providerID": "openrouter",
    "id": "deepseek/deepseek-v4.1-flash-1214",
    "variant": "low"
  },
  "worker": {
    "providerID": "openrouter",
    "id": "deepseek/deepseek-v4.1-flash-1214",
    "variant": "high"
  },
  "expert": {
    "providerID": "openrouter",
    "id": "deepseek/deepseek-v4.1-flash-1214",
    "variant": "max"
  }
} as const
export const OPENROUTER_AGENT_NAMES = {
  "scout": "openrouter-scout",
  "mechanic": "openrouter-mechanic",
  "worker": "openrouter-worker",
  "expert": "openrouter-expert"
} as const
export const OPENROUTER_DELEGATION = {
  "scout": [
    "openrouter-scout"
  ],
  "mechanic": [
    "scout",
    "openrouter-mechanic"
  ],
  "worker": [
    "scout",
    "mechanic",
    "openrouter-worker"
  ],
  "expert": [
    "scout",
    "mechanic",
    "worker",
    "openrouter-expert"
  ]
} as const
export const OPENROUTER_ROUTING = {
  "zdr": true,
  "data_collection": "deny",
  "require_parameters": true,
  "allow_fallbacks": false,
  "max_price": {
    "prompt": "0.15",
    "completion": "0.60"
  }
} as const
export const OPENROUTER_THINKING_LEVEL_MAP = {
  "off": "none",
  "minimal": null,
  "low": "low",
  "medium": null,
  "high": "high",
  "xhigh": null,
  "max": "max"
} as const
export const TOKEN_PASS_TIER_MODELS = {
  "scout": {
    "providerID": "vercel-ai-gateway",
    "id": "deepseek/deepseek-v4.1-flash-1214",
    "variant": "off"
  },
  "mechanic": {
    "providerID": "vercel-ai-gateway",
    "id": "deepseek/deepseek-v4.1-flash-1214",
    "variant": "low"
  },
  "worker": {
    "providerID": "vercel-ai-gateway",
    "id": "deepseek/deepseek-v4.1-flash-1214",
    "variant": "high"
  },
  "expert": {
    "providerID": "vercel-ai-gateway",
    "id": "deepseek/deepseek-v4.1-flash-1214",
    "variant": "max"
  }
} as const
export const TOKEN_PASS_AGENT_NAMES = {
  "scout": "token-pass-scout",
  "mechanic": "token-pass-mechanic",
  "worker": "token-pass-worker",
  "expert": "token-pass-expert"
} as const
export const TOKEN_PASS_DELEGATION = {
  "scout": [
    "token-pass-scout"
  ],
  "mechanic": [
    "token-pass-scout",
    "token-pass-mechanic"
  ],
  "worker": [
    "token-pass-scout",
    "token-pass-mechanic",
    "token-pass-worker"
  ],
  "expert": [
    "token-pass-scout",
    "token-pass-mechanic",
    "token-pass-worker",
    "token-pass-expert"
  ]
} as const
export const TIER_TOOLS = {
  "scout": [
    "read",
    "grep",
    "find",
    "ls",
    "subagent",
    "subagent_supervisor"
  ],
  "mechanic": [
    "read",
    "bash",
    "edit",
    "write",
    "grep",
    "find",
    "ls",
    "subagent",
    "subagent_supervisor"
  ],
  "worker": [
    "read",
    "bash",
    "edit",
    "write",
    "grep",
    "find",
    "ls",
    "subagent",
    "subagent_supervisor"
  ],
  "expert": [
    "read",
    "bash",
    "edit",
    "write",
    "grep",
    "find",
    "ls",
    "subagent",
    "subagent_supervisor"
  ]
} as const
export const CODEX_TIER_MODELS = {
  "scout": {
    "model": "gpt-6-luna",
    "effort": "medium"
  },
  "mechanic": {
    "model": "gpt-6-luna",
    "effort": "high"
  },
  "worker": {
    "model": "gpt-6.1-terra",
    "effort": "high"
  }
} as const
export const FX_TIER_MODELS = {
  "scout": {
    "provider": "opencode-go",
    "model": "deepseek-v4.1-flash",
    "effort": "low",
    "runtimeVersion": "0.0.21"
  },
  "mechanic": {
    "provider": "opencode-go",
    "model": "deepseek-v4.1-flash",
    "effort": "high",
    "runtimeVersion": "0.0.21"
  },
  "worker": {
    "provider": "opencode-go",
    "model": "deepseek-v4.1-flash",
    "effort": "high",
    "runtimeVersion": "0.0.21"
  }
} as const
export const FX_GATEWAY_TIER_MODELS = {
  "scout": {
    "provider": "gateway",
    "model": "deepseek/deepseek-v4.1-flash-1214",
    "effort": "low",
    "runtimeVersion": "0.0.21"
  },
  "mechanic": {
    "provider": "gateway",
    "model": "deepseek/deepseek-v4.1-flash-1214",
    "effort": "high",
    "runtimeVersion": "0.0.21"
  },
  "worker": {
    "provider": "gateway",
    "model": "deepseek/deepseek-v4.1-flash-1214",
    "effort": "high",
    "runtimeVersion": "0.0.21"
  }
} as const
export const FX_WORKER_RUNTIME_VERSION = "0.0.21" as const
export const FX_WORKER_TARGETS = {
  "darwin-arm64": {
    "binarySha256": "dd461d7fc59a1bb9c5ce2be2c2da88ded36b106a4bdcb491d6a39305dfb67597",
    "shell": "/bin/sh"
  },
  "linux-arm64": {
    "binarySha256": "b4498250ac69aca70e6cecc450cb261e789aaaaf7903def1add8c3458dd2706e",
    "shell": "/bin/bash"
  },
  "linux-x64": {
    "binarySha256": "689b2a5a3158c272019575c345a5735f172e3e1e64352b5a851f5d6abed30845",
    "shell": "/bin/bash"
  }
} as const
export const FX_NATIVE = {
  "protocol": "openai-chat-completions",
  "baseUrl": "https://opencode.ai/inference/go/openai/v1",
  "contextWindow": 1000000,
  "maxOutputTokens": 384000,
  "supportsToolUse": true,
  "supportsVision": true,
  "interactiveEffort": "high",
  "authCommand": [
    "/bin/sh",
    "-c",
    "token=$(opencode auth export opencode | jaq -er 'first(.[] | select(.active) | .value.access)') || exit 1\n[ -n \"$token\" ] || exit 1\nsession=\"${FX_OPENCODE_SESSION:-}\"\nif [ -z \"$session\" ]; then\nsession_file=\"${FX_HOME:-$HOME/.fx}/.opencode-session\"\nsession=$(cat \"$session_file\" 2>/dev/null) || session=\"\"\nif [ -z \"$session\" ]; then\ncandidate=$(uuidgen 2>/dev/null || cat /proc/sys/kernel/random/uuid 2>/dev/null || od -An -N16 -tx1 /dev/urandom | tr -d ' \\n') || exit 1\n[ -n \"$candidate\" ] || exit 1\ntmp=\"$session_file.$$\"\n(umask 077; printf '%s\\n' \"$candidate\" > \"$tmp\" && ln \"$tmp\" \"$session_file\") 2>/dev/null\nrm -f \"$tmp\"\nsession=$(cat \"$session_file\" 2>/dev/null) || session=\"\"\n[ -n \"$session\" ] || session=\"$candidate\"\nfi\nfi\n[ -n \"$session\" ] || exit 1\nprintf '%s\\n%s\\n' \"$token\" \"$session\" | jaq -Rsc 'split(\"\\n\") | {token: .[0], headers: {\"x-opencode-session\": .[1]}}'"
  ],
  "reasoningEfforts": {
    "off": {
      "thinking": {
        "type": "disabled"
      }
    },
    "low": {
      "thinking": {
        "type": "enabled"
      },
      "reasoning_effort": "low"
    },
    "medium": {
      "thinking": {
        "type": "enabled"
      },
      "reasoning_effort": "medium"
    },
    "high": {
      "thinking": {
        "type": "enabled"
      },
      "reasoning_effort": "high"
    },
    "xhigh": {
      "thinking": {
        "type": "enabled"
      },
      "reasoning_effort": "xhigh"
    },
    "max": {
      "thinking": {
        "type": "enabled"
      },
      "reasoning_effort": "max"
    }
  },
  "profileMcpServers": [],
  "profiles": {
    "scout": {
      "description": "Read-only inventory and evidence gathering.",
      "tools": [
        "toolbox",
        "read_file",
        "grep_files",
        "glob_files",
        "subagent"
      ]
    },
    "mechanic": {
      "description": "Mechanical implementation with specified acceptance.",
      "tools": [
        "toolbox",
        "read_file",
        "shell",
        "edit_file",
        "write_file",
        "grep_files",
        "glob_files",
        "subagent"
      ]
    },
    "worker": {
      "description": "Scoped coding and debugging with proof.",
      "tools": [
        "toolbox",
        "read_file",
        "shell",
        "edit_file",
        "write_file",
        "grep_files",
        "glob_files",
        "subagent"
      ]
    },
    "expert": {
      "description": "Difficult scoped debugging and architectural investigation.",
      "tools": [
        "toolbox",
        "read_file",
        "shell",
        "edit_file",
        "write_file",
        "grep_files",
        "glob_files",
        "subagent"
      ]
    }
  },
  "openRouter": {
    "projected": false,
    "reason": "FX profiles cannot select a provider connection: their model and effort use the session provider, so OpenRouter profiles cannot coexist with the OpenCode Go main provider. All five OpenRouter constraints (zdr, data_collection, require_parameters, allow_fallbacks, max_price) are expressible in a custom connection's request fragment, but that fragment applies only to the configured connection and does not bind a profile to OpenRouter. FX also has no fail-closed ZDR endpoint or key-budget admission preflight."
  }
} as const
export const ROOT_PLANS = {
  "scout": {
    "kind": "codex-last",
    "pi": [
      {
        "providerID": "opencode-go",
        "id": "deepseek-v4.1-flash",
        "variant": "low"
      },
      {
        "providerID": "vercel-ai-gateway",
        "id": "deepseek/deepseek-v4.1-flash-1214",
        "variant": "off"
      }
    ],
    "codex": {
      "model": "gpt-6-luna",
      "effort": "medium"
    },
    "fx": {
      "provider": "opencode-go",
      "model": "deepseek-v4.1-flash",
      "effort": "low",
      "runtimeVersion": "0.0.21"
    },
    "fxGateway": {
      "provider": "gateway",
      "model": "deepseek/deepseek-v4.1-flash-1214",
      "effort": "low",
      "runtimeVersion": "0.0.21"
    },
    "terminal": {
      "providerID": "openrouter",
      "id": "deepseek/deepseek-v4.1-flash-1214",
      "variant": "off"
    }
  },
  "mechanic": {
    "kind": "codex-last",
    "pi": [
      {
        "providerID": "opencode-go",
        "id": "deepseek-v4.1-flash",
        "variant": "high"
      },
      {
        "providerID": "vercel-ai-gateway",
        "id": "deepseek/deepseek-v4.1-flash-1214",
        "variant": "low"
      }
    ],
    "codex": {
      "model": "gpt-6-luna",
      "effort": "high"
    },
    "fx": {
      "provider": "opencode-go",
      "model": "deepseek-v4.1-flash",
      "effort": "high",
      "runtimeVersion": "0.0.21"
    },
    "fxGateway": {
      "provider": "gateway",
      "model": "deepseek/deepseek-v4.1-flash-1214",
      "effort": "high",
      "runtimeVersion": "0.0.21"
    },
    "terminal": {
      "providerID": "openrouter",
      "id": "deepseek/deepseek-v4.1-flash-1214",
      "variant": "low"
    }
  },
  "worker": {
    "kind": "codex-last",
    "pi": [
      {
        "providerID": "opencode-go",
        "id": "deepseek-v4.1-flash",
        "variant": "high"
      },
      {
        "providerID": "vercel-ai-gateway",
        "id": "deepseek/deepseek-v4.1-flash-1214",
        "variant": "high"
      }
    ],
    "codex": {
      "model": "gpt-6.1-terra",
      "effort": "high"
    },
    "fx": {
      "provider": "opencode-go",
      "model": "deepseek-v4.1-flash",
      "effort": "high",
      "runtimeVersion": "0.0.21"
    },
    "fxGateway": {
      "provider": "gateway",
      "model": "deepseek/deepseek-v4.1-flash-1214",
      "effort": "high",
      "runtimeVersion": "0.0.21"
    },
    "terminal": {
      "providerID": "openrouter",
      "id": "deepseek/deepseek-v4.1-flash-1214",
      "variant": "high"
    }
  },
  "expert": {
    "kind": "pi-only",
    "pi": [
      {
        "providerID": "opencode-go",
        "id": "deepseek-v4.1-flash",
        "variant": "max"
      },
      {
        "providerID": "vercel-ai-gateway",
        "id": "deepseek/deepseek-v4.1-flash-1214",
        "variant": "max"
      }
    ],
    "terminal": {
      "providerID": "openrouter",
      "id": "deepseek/deepseek-v4.1-flash-1214",
      "variant": "max"
    }
  }
} as const
export const NATIVE_FALLBACK = {
  "tiers": [
    "scout",
    "mechanic",
    "worker"
  ],
  "claudeModels": {
    "scout": "haiku",
    "mechanic": "sonnet",
    "worker": "sonnet"
  },
  "codexModels": {
    "scout": "gpt-6-luna",
    "mechanic": "gpt-6-luna",
    "worker": "gpt-6.1-terra"
  },
  "codexEfforts": {
    "scout": "medium",
    "mechanic": "high",
    "worker": "high"
  }
} as const
export const BANNED_MODELS = [
  "gemini-4-carbon",
  "gpt-6-astra",
  "gpt-6.1-astra",
  "gpt-6.2-astra",
  "claude-fable",
  "fable"
] as const
export const LANE_PUSH_PERMISSION = "must push the reviewed lane branch before terminal handoff, including blocked work (a push is not acceptance), but never force-push or push another ref" as const
