#!/bin/sh
PATH=/usr/bin:/bin
here=$(cd "$(dirname "$0")" && pwd)
while [ "$#" -gt 0 ]; do
    case $1 in
        --hostname) printf '%s\n' "$2" >> "$here/hosts.log"; shift 2 ;;
        --method) method=$2; route=$3; shift 3 ;;
        *) shift ;;
    esac
done
key="$method $route"
if [ "$route" = graphql ]; then
    after=$(sed -n 's/.*"after": *"\([^"]*\)".*/\1/p')
    key="$key#${after:-None}"
fi
printf '%s\n' "$key" >> "$here/requests.log"
name=$(printf '%s' "$key" | tr -c 'A-Za-z0-9' '_')
if [ ! -f "$here/routes/$name.status" ]; then
    printf 'HTTP/2.0 404 Fake\r\nContent-Type: application/json\r\n\r\n{"message": "Not Found"}'
    exit 1
fi
status=$(cat "$here/routes/$name.status")
printf 'HTTP/2.0 %s Fake\n' "$status"
while IFS= read -r line; do
    printf '%s\r\n' "$line"
done < "$here/routes/$name.headers"
printf 'Content-Type: application/json\r\n\r\n'
cat "$here/routes/$name.body"
[ "$status" -lt 400 ]
