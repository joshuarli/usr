SHELL := /bin/sh
.DEFAULT_GOAL := help

.PHONY: help update generate check-generated toggle-subagent-bridge bridge-use-fx bridge-use-pi toggle-codex-bridge-worker toggle-devin-free toggle-claude-code-mode toggle-pi-code-mode policy policy-claim policy-release policy-claims skills-check skills-generate test lint bench

help: ## List targets
	@awk 'BEGIN {FS = ":.*## "} /^[a-z][a-z0-9.-]*:.*## / {printf "%-16s %s\n", $$1, $$2}' $(MAKEFILE_LIST) | sort

update: ## Detect the host and run its upgrader (plan; UPDATE_ARGS=apply to upgrade)
	@sh host/update $(UPDATE_ARGS)

generate: ## Refresh checked-in model policy projections
	@sh tools/policy/policy.sh generate

check-generated: ## Check policy projections without changing files
	@sh tools/policy/policy.sh generate --check

toggle-subagent-bridge: ## Flip the bridge switch, regenerate policy, and stage its changes
	@sh tools/policy/policy.sh toggle subagent-bridge

bridge-use-fx: ## Opt in to qualified FX bridge routes; keep native harnesses unchanged
	@sh tools/policy/policy.sh runtime fx

bridge-use-pi: ## Disable new FX bridge routes and return to the existing Pi policy
	@sh tools/policy/policy.sh runtime pi

toggle-codex-bridge-worker: ## Flip Codex bridge worker admission without changing native Codex
	@sh tools/policy/policy.sh toggle codex-bridge-worker

toggle-devin-free: ## Switch Devin between SWE-2.1 Max only and native Fusion; stage changes
	@sh tools/policy/policy.sh toggle devin-free

toggle-claude-code-mode: ## Turn Claude Code's experimental Code Mode on or off for new sessions; stage the settings
	@sh tools/code-mode/toggle

toggle-pi-code-mode: ## Toggle hybrid Code Mode for qualified Pi profiles; stage policy
	@sh tools/policy/policy.sh toggle pi-code-mode

policy: ## Export approved model policy as JSON without provider probes
	@sh tools/policy/policy.sh generate --json

policy-claim: ## Claim the checkout-wide model-policy edit area for this worktree
	@sh tools/policy/claim.sh claim

policy-release: ## Release this worktree's model-policy claim
	@sh tools/policy/claim.sh release

policy-claims: ## Show the checkout-wide model-policy claim state
	@sh tools/policy/claim.sh status

skills-check: ## Check skill metadata and generated adapters
	@sh tools/skills/skills.sh check
	@sh tools/skills/skills.sh check --root .agents/skills

skills-generate: ## Refresh skill invocation adapters
	@sh tools/skills/skills.sh generate

test: ## Run the repository and policy test suites
	@sh sync check

lint: ## Run repository lint checks
	@./lint

bench: ## Time representative sync, mdtool and todo journeys (BENCH_ARGS=--rounds N)
	@mkdir -p .work/tmp
	@TMPDIR="$$PWD/.work/tmp" sh tools/bench/bench.sh $(BENCH_ARGS)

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
