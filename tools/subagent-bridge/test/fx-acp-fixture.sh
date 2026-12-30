#!/bin/sh
mode=$1
acplog=$2
fxhome=$3
sid=acp-native
prompt_id=""

send() {
  printf '%s\n' "$1"
}

request_id() {
  printf '%s\n' "$1" | sed -n 's/.*"id":\([0-9][0-9]*\).*/\1/p' | head -1
}

open_session() {
  mkdir -p "$fxhome/sessions/v2/$sid"
  if [ ! -f "$fxhome/sessions/v2/$sid/log.jsonl" ]; then
    printf '%s\n' "{\"v\":1,\"kind\":\"session_created\",\"id\":\"$sid\",\"workspace\":\"$PWD\",\"role\":\"root\"}" > "$fxhome/sessions/v2/$sid/log.jsonl"
  fi
}

config_options() {
  model=${FIXTURE_MODEL:-fixture-model}
  if [ "$mode" = "wrong-pin" ]; then model=other-model; fi
  printf '[{"id":"provider","currentValue":"%s"},{"id":"model","currentValue":"%s"},{"id":"effort","currentValue":"high"}]' "${FIXTURE_PROVIDER:-fixture}" "$model"
}

append_quota() {
  log="$fxhome/sessions/v2/$sid/log.jsonl"
  if [ "$mode" = "quota-auxiliary" ]; then
    printf '%s\n' '{"v":1,"seq":2,"ts":1798200000000,"kind":"item","turn":1,"type":"model_call","data":{"purpose":"turn","outcome":"completed","provider":"fixture","model":"fixture-model"}}' >> "$log"
    printf '%s\n' '{"v":1,"seq":3,"ts":1798200000000,"kind":"item","turn":1,"type":"model_call","data":{"purpose":"compaction","outcome":"failed","provider":"fixture","model":"fixture-model","failure":"quota_exhausted","retry_after_s":477266}}' >> "$log"
  else
    printf '%s\n' '{"v":1,"seq":2,"ts":1798200000000,"kind":"item","turn":1,"type":"model_call","data":{"purpose":"turn","outcome":"failed","provider":"fixture","model":"fixture-model","failure":"quota_exhausted","retry_after_s":477266}}' >> "$log"
  fi
}

printf 'fixture stderr\n' >&2

while IFS= read -r line; do
  [ -n "$line" ] || continue
  case "$line" in
    *'"method":"initialize"'*)
      req=$(request_id "$line")
      version=0.0.21
      if [ "$mode" = "wrong-agent" ]; then version=0.0.20; fi
      send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"result\":{\"protocolVersion\":1,\"agentInfo\":{\"name\":\"fx\",\"version\":\"$version\"}}}"
      ;;
    *'"method":"session/new"'*)
      req=$(request_id "$line")
      if [ "$mode" = "session-error" ]; then
        send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"error\":{\"code\":-32602,\"message\":\"Session refused\"}}"
      elif [ "$mode" = "bad-session" ]; then
        send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"result\":{\"sessionId\":\"bad id!\",\"configOptions\":$(config_options)}}"
      else
        open_session
        send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"result\":{\"sessionId\":\"$sid\",\"configOptions\":$(config_options)}}"
      fi
      ;;
    *'"method":"session/resume"'*)
      req=$(request_id "$line")
      open_session
      send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"result\":{\"configOptions\":$(config_options)}}"
      ;;
    *'"method":"session/prompt"'*)
      req=$(request_id "$line")
      prompt_id=$req
      case "$mode" in
        malformed)
          printf 'not-json\n'
          ;;
        crash)
          exit 0
          ;;
        hold|deadline|cancel)
          ;;
        permission)
          send "{\"jsonrpc\":\"2.0\",\"id\":\"perm-1\",\"method\":\"session/request_permission\",\"params\":{\"sessionId\":\"$sid\",\"toolCall\":{\"toolCallId\":\"t1\"},\"options\":[]}}"
          ;;
        policy)
          send "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"$sid\",\"update\":{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"w1\",\"name\":\"web_fetch\",\"status\":\"pending\"}}}"
          ;;
        supervision)
          send "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"$sid\",\"update\":{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"t0\",\"name\":\"read_file\",\"status\":\"pending\"}}}"
          ;;
        stream-conflict)
          prompt_id=""
          send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"error\":{\"code\":-32603,\"message\":\"ConflictingIdentity\"}}"
          ;;
        go-*|gateway-*)
          prompt_id=""
          message='API access denied · HTTP 403 · permission_error: Your OpenCode Go subscription has ended. Get it back at https://opencode.ai/console/org_fixture/go?comeback=1.'
          shown=false
          steps=0
          failure=forbidden
          case "$mode" in
            gateway-*)
              message='API request failed · HTTP 402 · insufficient_funds: AI Gateway requires a positive credit balance for all requests (including BYOK requests). Buy AI Gateway Credit at https://vercel.com/fixture/~/ai-gateway?modal=top-up.'
              failure=provider_error
              if [ "$mode" = gateway-text ]; then shown=true; fi
              ;;
          esac
          if [ "$mode" != go-no-http ]; then
            printf '%s\n' '1798651839394 [agent] event=prompt_finish turn_id=1 outcome_kind=http_error' >> "$acplog"
          fi
          case "$mode" in
            go-denied) message='API access denied · HTTP 403 · permission_error: Forbidden' ;;
            go-text) shown=true ;;
            go-tools) steps=1 ;;
          esac
          printf '{"type":"model_call","data":{"provider":"%s","purpose":"turn","failure":"%s","outcome":"failed","showed_text":%s,"after_tool_step_count":%s}}\n' "$FIXTURE_PROVIDER" "$failure" "$shown" "$steps" >> "$fxhome/sessions/v2/$sid/log.jsonl"
          send "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"$sid\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"$message\"}}}}"
          send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"result\":{\"stopReason\":\"refusal\"}}"
          ;;
        refusal)
          prompt_id=""
          send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"result\":{\"stopReason\":\"refused\"}}"
          ;;
        max-tokens)
          prompt_id=""
          send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"result\":{\"stopReason\":\"max_tokens\"}}"
          ;;
        max-turn)
          prompt_id=""
          send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"result\":{\"stopReason\":\"max_turn_requests\"}}"
          ;;
        refused-step)
          prompt_id=""
          printf 'outcome_kind=step_limit\n' >> "$acplog"
          send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"result\":{\"stopReason\":\"refused\"}}"
          ;;
        unknown-stop)
          prompt_id=""
          send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"result\":{\"stopReason\":\"strange\"}}"
          ;;
        no-stop)
          prompt_id=""
          send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"result\":{\"usage\":{\"inputTokens\":1}}}"
          ;;
        detached)
          stubborn='trap "" TERM; echo $$ >"$1.new"; mv "$1.new" "$1"; while :; do sleep 1; done'
          if command -v setsid >/dev/null; then setsid sh -c "$stubborn" sh "$fxhome/child" & else set -m; sh -c "$stubborn" sh "$fxhome/child" & fi
          while [ ! -s "$fxhome/child" ]; do sleep 0.1; done
          prompt_id=""
          send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"result\":{\"stopReason\":\"end_turn\"}}"
          ;;
        quota-*)
          append_quota
          send "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"$sid\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"PROOF fixture\\nACCEPTANCE: met\"}}}}"
          prompt_id=""
          if [ "$mode" = "quota-error" ]; then
            send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"error\":{\"code\":-32603,\"message\":\"ConflictingIdentity\"}}"
          else
            stop=end_turn
            if [ "$mode" = "quota-refused" ]; then stop=refused; fi
            send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"result\":{\"stopReason\":\"$stop\"}}"
          fi
          ;;
        *)
          send "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"$sid\",\"update\":{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"t0\",\"name\":\"read_file\",\"status\":\"pending\"}}}"
          send "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"$sid\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"PROOF fixture\\nACCEPTANCE: met\"}}}}"
          prompt_id=""
          send "{\"jsonrpc\":\"2.0\",\"id\":$req,\"result\":{\"stopReason\":\"end_turn\",\"usage\":{\"inputTokens\":1,\"outputTokens\":1}}}"
          ;;
      esac
      ;;
    *'"method":"session/cancel"'*)
      if [ -n "$prompt_id" ]; then
        send "{\"jsonrpc\":\"2.0\",\"id\":$prompt_id,\"result\":{\"stopReason\":\"cancelled\"}}"
        prompt_id=""
      fi
      ;;
    *'"id":"perm-1"'*)
      ;;
  esac
done
exit 0
