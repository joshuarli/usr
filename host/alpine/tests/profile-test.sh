#!/bin/sh
set -eu
root=$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)
usr_root=$(CDPATH='' cd -P -- "$root/../.." && pwd)
scratch=$usr_root/.work/tmp/profile-test-$$
home=$scratch/home
stubs=$scratch/stubs
umask 077
mkdir -p "$home/.local/bin" "$stubs"
cleanup() {
	rm -rf "$scratch"
}
trap cleanup 0 HUP INT TERM

cat > "$stubs/tty" <<'EOF'
#!/bin/sh
printf '%s\n' /dev/tty2
EOF
cat > "$home/.local/bin/ish-path-probe" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$home/.local/bin/ish" <<'EOF'
#!/bin/sh
command -v ish-path-probe >/dev/null && printf '%s\n' 'ish started'
EOF
chmod 0755 "$stubs/tty" "$home/.local/bin/ish-path-probe" "$home/.local/bin/ish"
if ! HOME=$home PATH=$stubs /bin/sh -ic ". \"\$1\"" profile "$root/config/profile.sh" >/dev/null 2>&1; then
	printf '%s\n' 'profile-test: interactive ish cannot find user-local tools' >&2
	exit 1
fi

printf '%s\n' 'profile-test: interactive ish finds user-local tools'

if [ ! -x /bin/bash ]; then
	printf '%s\n' 'profile-test: skipped the profile for a CPU that cannot run ish: no /bin/bash'
	exit
fi
hook=$scratch/portable.sh
sed "s|^	hook=.*|	hook=$hook|" "$root/config/profile-portable.sh" >"$hook"
mkdir -p "$home/.config/sh" "$home/.config/ish"
cp "$usr_root/dotfiles/base/.config/sh/config.sh" "$home/.config/sh/config.sh"
shown=$(env HOME="$home" ENV='' PATH="$stubs:/usr/bin:/bin" /bin/sh -ic '. "$0"' "$hook" 2>/dev/null)
if [ "$shown" != 'ish started' ]; then
	printf '%s\n' 'profile-test: portable login did not start ish' >&2
	exit 1
fi
rm "$home/.local/bin/ish"
cat >"$home/.config/ish/config.ish" <<'EOF'
set PAGER less
alias  greet  printf '%s %s\n' hello
alias missing no-such-program-anywhere now
EOF
for start in login env; do
	case $start in
	login) set -- -c '. "$0"' "$hook"; ENV='' ;;
	env) set -- ; ENV=$hook ;;
	esac
	shown=$(printf '%s\n' 'greet you' 'alias missing' 'printf "%s\n" "$EDITOR ${BASH_VERSION:+bash} $ENV"' exit |
		env HOME="$home" ENV="$ENV" PATH="$stubs:/usr/bin:/bin" /bin/sh -i "$@" 2>/dev/null) || :
	for want in 'hello you' "vi bash $hook"; do
		case $shown in *"$want"*) ;; *)
			printf 'profile-test: %s without ish lacks [%s]: %s\n' "$start" "$want" "$shown" >&2
			exit 1
			;;
		esac
	done
	case $shown in *no-such-program*) printf '%s\n' 'profile-test: an alias hides a command behind a missing program' >&2; exit 1 ;; esac
done
printf '%s\n' 'profile-test: without ish, a login and a nested shell are bash with the ish aliases'
