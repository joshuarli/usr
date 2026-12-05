SHELL := /bin/sh
.DEFAULT_GOAL := help

CF ?= cf
NODE ?= node

.PHONY: help deploy-setup.sh generate check-generated toggle-pi-subagent-bridge toggle-devin-free toggle-claude-code-mode toggle-pi-code-mode policy policy-claim policy-release policy-claims subagent-visualization skills-check skills-generate test lint bench

help: ## List targets
	@awk 'BEGIN {FS = ":.*## "} /^[a-z][a-z0-9.-]*:.*## / {printf "%-16s %s\n", $$1, $$2}' $(MAKEFILE_LIST) | sort

deploy-setup.sh: ## Deploy the Alpine bootstrap Worker
	CF_BIN="$(CF)" sh host/setup-deploy

generate: ## Refresh checked-in model policy projections
	@$(NODE) tools/policy/generate.ts
	@$(NODE) tools/policy/subagent-visualization.ts

check-generated: ## Check policy projections without changing files
	@$(NODE) tools/policy/generate.ts --check
	@$(NODE) tools/policy/subagent-visualization.ts --check

toggle-pi-subagent-bridge: ## Flip the bridge switch, regenerate policy, and stage its changes
	@$(NODE) tools/policy/toggle-pi-subagent-bridge.ts

toggle-devin-free: ## Switch Devin between SWE-2.1 Max only and native Fusion; stage changes
	@$(NODE) tools/policy/toggle-devin-free.ts

toggle-claude-code-mode: ## Turn Claude Code's experimental Code Mode on or off for new sessions; stage the settings
	@python3 -I tools/code-mode/toggle.py

toggle-pi-code-mode: ## Turn Pi's hybrid Code Mode on or off for new sessions; regenerate and stage the settings
	@$(NODE) tools/policy/toggle-pi-code-mode.ts

policy: ## Export approved model policy as JSON without provider probes
	@$(NODE) tools/policy/generate.ts --json

policy-claim: ## Claim the checkout-wide model-policy edit area for this worktree
	@$(NODE) tools/policy/claim.ts claim

policy-release: ## Release this worktree's model-policy claim
	@$(NODE) tools/policy/claim.ts release

policy-claims: ## Show the checkout-wide model-policy claim state
	@$(NODE) tools/policy/claim.ts status

subagent-visualization: ## Render docs/subagents.html from the typed policy
	@$(NODE) tools/policy/subagent-visualization.ts

skills-check: ## Check skill metadata and generated adapters
	@$(NODE) tools/skills/skills.ts check
	@$(NODE) tools/skills/skills.ts check --root .agents/skills

skills-generate: ## Refresh skill invocation adapters
	@$(NODE) tools/skills/skills.ts generate

test: ## Run the repository and policy test suites
	@sh sync check
	@sh bootstrap/buildlib-run -- -P -s tools/pi/test_release_install.py
	@sh bootstrap/buildlib-run -- -P -s tools/pi/test_sync_bridge_offline.py
	@python3 -I tools/sync/opencode-worker-test.py
	@sh -n dotfiles/base/.local/bin/pk
	@python3 -I dotfiles/pk-test.py
	@python3 -I dotfiles/export-cookies-test.py
	@$(NODE) --test tools/policy/generate.test.ts
	@$(NODE) --test tools/policy/toggle-pi-subagent-bridge.test.ts
	@$(NODE) --test tools/policy/claim.test.ts
	@$(NODE) --test tools/policy/subagent-visualization.test.ts
	@$(NODE) --experimental-strip-types --test tools/pi-subagent-bridge/test/devin-provider.test.ts
	@python3 -I tools/pi/test_runtime_profiles.py
	@sh bootstrap/buildlib-run -- -P -s tools/pi/test_offline.py

lint: ## Run repository lint checks
	@./lint

bench: ## Time representative sync, pinact, mdtool and todo journeys (BENCH_ARGS=--rounds N)
	@mkdir -p .work/tmp
	@TMPDIR="$$PWD/.work/tmp" python3 -I tools/bench/bench.py $(BENCH_ARGS)

.PHONY: clean
clean: ## Remove local Python test caches for sync and Pi
	@if test -L ./tools; then printf '%s\n' 'make clean: ./tools must be a local directory' >&2; exit 1; fi
	@if test -L ./tools/pi; then printf '%s\n' 'make clean: ./tools/pi must be a local directory' >&2; exit 1; fi
	@if test -L ./tools/sync; then printf '%s\n' 'make clean: ./tools/sync must be a local directory' >&2; exit 1; fi
	@for artifact in ./tools/pi/__pycache__ ./tools/sync/__pycache__; do \
	  if test -L "$$artifact" || { test -e "$$artifact" && ! test -d "$$artifact"; }; then \
	    printf '%s\n' "make clean: $$artifact must be a local build directory" >&2; exit 1; \
	  fi; \
	done
	rm -rf -- ./tools/pi/__pycache__ ./tools/sync/__pycache__
