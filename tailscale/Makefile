TS_TAILNET ?= -
POLICY = policy.json
API = https://api.tailscale.com/api/v2/tailnet/$(TS_TAILNET)/acl
REMOTE = .work/tmp/policy.remote.json

.DEFAULT_GOAL := check

check:
	jaq empty $(POLICY)

fetch:
	@TS_API_KEY=$$(vault get TS_API_KEY 2>/dev/null); \
	[ -n "$$TS_API_KEY" ] || { echo "Failed to get TS_API_KEY from vault" >&2; exit 1; }; \
	mkdir -p .work/tmp; \
	answer=$$(curl -sS --fail-with-body -u "$$TS_API_KEY:" -H 'Accept: application/json' $(API)) || { printf '%s\n' "$$answer" >&2; exit 1; }; \
	printf '%s\n' "$$answer" > $(REMOTE); \
	jaq empty $(REMOTE)

require-iac: ## Fail unless iac describes the usr scope
	@set -eu; iac_scope=usr; iac_host=; \
	iac_scope=$${iac_scope:-}; \
	iac_host=$${iac_host:-}; \
	[ -n "$$iac_scope" ] || { printf 'iac: no scope selected\n' >&2; exit 1; }; \
	if [ -n "$${IAC_ROOT:-}" ]; then iac=$$IAC_ROOT/bin/iac; else iac=$$(command -v iac) || iac=; fi; \
	[ -n "$$iac" ] && [ -x "$$iac" ] || { printf 'iac: set IAC_ROOT to a checkout with bin/iac, or put iac on PATH\n' >&2; exit 1; }; \
	inventory=$$("$$iac" inventory --json) || { printf 'iac: cannot read the inventory\n' >&2; exit 1; }; \
	printf '%s\n' "$$inventory" | jaq -e '.schema == 1' >/dev/null || { printf 'iac: the inventory schema is not 1\n' >&2; exit 1; }; \
	if [ -n "$$iac_host" ]; then printf '%s\n' "$$inventory" | jaq -e --arg scope "$$iac_scope" --arg host "$$iac_host" ".schema == 1 and any(.scopes[]; .id == \$$scope and any(.hosts[]; . == \$$host)) and any(.hosts[]; .id == \$$host)" >/dev/null || { printf 'iac: the inventory does not describe host %s in scope %s\n' "$$iac_host" "$$iac_scope" >&2; exit 1; }; fi; \
	if [ -z "$$iac_host" ]; then printf '%s\n' "$$inventory" | jaq -e --arg scope "$$iac_scope" ".schema == 1 and any(.scopes[]; .id == \$$scope)" >/dev/null || { printf 'iac: the inventory does not describe scope %s\n' "$$iac_scope" >&2; exit 1; }; fi

apply: require-iac check
	@TS_API_KEY=$$(vault get TS_API_KEY 2>/dev/null); \
	[ -n "$$TS_API_KEY" ] || { echo "Failed to get TS_API_KEY from vault" >&2; exit 1; }; \
	headers=$$(curl -sS --fail-with-body -u "$$TS_API_KEY:" -H 'Accept: application/hujson' -D - -o /dev/null $(API)) || { echo "Failed to read the live policy; nothing applied" >&2; exit 1; }; \
	ETAG=$$(printf '%s\n' "$$headers" | tr -d '\r' | rg -i '^etag:' | cut -d' ' -f2-); \
	[ -n "$$ETAG" ] || { echo "Tailscale sent no ETag for the live policy; nothing applied" >&2; exit 1; }; \
	curl -sS --fail-with-body -u "$$TS_API_KEY:" -H 'Content-Type: application/hujson' -H "If-Match: $$ETAG" --data-binary "@$(POLICY)" $(API)
