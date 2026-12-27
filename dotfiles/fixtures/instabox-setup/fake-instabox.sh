#!/bin/sh
log=${IB_LOG:?}
fix=${IB_FIX:?}
printf '%s\n' "$*" >> "$log"
cmd=$1
shift
case "$cmd" in
  org)
    [ "$1" = "get" ] || exit 1
    printf '{"id":"%s","role":"owner"}\n' "$2"
    exit 0
    ;;
  usage)
    cat "$fix/usage.json"
    exit 0
    ;;
  secrets)
    sub=$1
    shift
    case "$sub" in
      ls)
        cat "$fix/secrets-ls.json"
        exit 0
        ;;
      show)
        box=$1
        if [ -f "$fix/selection-$box" ]; then names=$(cat "$fix/selection-$box"); else names='["GEMINI_API_KEY"]'; fi
        printf '{"secrets":%s}\n' "$names"
        exit 0
        ;;
      select)
        box=$1
        shift
        while [ $# -gt 0 ]; do
          case "$1" in
            --secrets)
              printf '%s' "$2" > "$fix/selection-$box"
              shift 2
              ;;
            *) shift ;;
          esac
        done
        printf '{}\n'
        exit 0
        ;;
      push)
        printf '{"guest":{"state":"applied"}}\n'
        exit 0
        ;;
      set)
        name=$1
        shift
        org=""
        hosts=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --org) org=$2; shift 2 ;;
            --host) hosts="$hosts${hosts:+,}\"$2\""; shift 2 ;;
            --json) shift ;;
            *) shift ;;
          esac
        done
        value=$(cat)
        eval "expected=\${EXPECT_$name-}"
        if [ -n "$expected" ] && [ "$value" = "$expected" ]; then printf 'stdin=ok\n' >> "$log"; else printf 'stdin=bad\n' >> "$log"; fi
        if [ -n "${IB_SET_FAIL:-}" ]; then exit 1; fi
        case "$name" in
          OPENAI_API_KEY) printf '{"id":"sec_openai","name":"OPENAI_API_KEY","orgId":"%s","version":1,"hosts":["api.openai.com"]}\n' "$org" ;;
          *) printf '{"id":"sec_%s","name":"%s","orgId":"%s","version":1,"hosts":[%s]}\n' "$name" "$name" "$org" "$hosts" ;;
        esac
        exit 0
        ;;
    esac
    ;;
  get)
    printf '{"id":"%s","orgId":"org_test","state":"running"}\n' "$1"
    exit 0
    ;;
  exec)
    cat > "$fix/exec-input.json"
    printf 'INSTABOX-BASIC-SETUP '
    cat "$fix/exec-response.json"
    exit 0
    ;;
esac
exit 1
