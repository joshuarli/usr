#!/bin/sh
PATH=/usr/bin:/bin
dir=$1
port=$2
cr=$(printf '\r')
mkfifo "$dir/pipe"
serve() {
    IFS= read -r request || exit 0
    request=${request%"$cr"}
    method=${request%% *}
    target=${request#* }
    target=${target%% *}
    auth=''
    length=0
    while IFS= read -r line; do
        line=${line%"$cr"}
        [ -n "$line" ] || break
        case $line in
            [Aa]uthorization:*) auth=${line#*: } ;;
            [Cc]ontent-[Ll]ength:*) length=${line#*: } ;;
        esac
    done
    path=${target#/}
    case $path in
        api/v3/graphql) ;;
        api/v3/*) path=${path#api/v3/} ;;
        api/graphql) path=graphql ;;
    esac
    key="$method $path"
    if [ "$path" = graphql ]; then
        after=$(dd bs=1 count="$length" 2>/dev/null | sed -n 's/.*"after": *"\([^"]*\)".*/\1/p')
        key="$key#${after:-None}"
    fi
    printf '%s\t%s\n' "$key" "$auth" >> "$dir/requests.log"
    name=$(printf '%s' "$key" | tr -c 'A-Za-z0-9' '_')
    if [ -f "$dir/routes/$name.status" ]; then
        status=$(cat "$dir/routes/$name.status")
        body="$dir/routes/$name.body"
        headers="$dir/routes/$name.headers"
    else
        status=404
        body="$dir/not-found.body"
        headers=/dev/null
    fi
    size=$(wc -c < "$body")
    printf 'HTTP/1.1 %s Fake\r\n' "$status"
    while IFS= read -r line; do
        printf '%s\r\n' "$line"
    done < "$headers"
    printf 'Content-Type: application/json\r\nContent-Length: %s\r\nConnection: close\r\n\r\n' "$((size + 0))"
    cat "$body"
}
printf '{"message": "Not Found"}' > "$dir/not-found.body"
while :; do
    nc -l 127.0.0.1 "$port" < "$dir/pipe" | serve > "$dir/pipe"
done
