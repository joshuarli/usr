#!/bin/sh
# Runs in the guest of continue-vm.xsh: checks a provisioned host and prepares one boot with kexec enabled.
set -eu
fail() { printf 'continue-vm-guest: %s\n' "$*" >&2; exit 1; }

ready() {
	[ "$(cat /etc/home/install-mode)" = control-plane ] || fail "install-mode is not control-plane"
	for path in /etc/init.d/usr-setup /etc/runlevels/default/usr-setup /var/lib/usr-setup \
		/etc/init.d/usr-setup-kexec /etc/runlevels/shutdown/usr-setup-kexec \
		/run/usr-setup-kexec /run/usr-setup-initrd; do
		[ ! -e "$path" ] || fail "left behind $path"
	done
	! grep -q '^\.usr-setup' /etc/apk/world || fail "world still holds .usr-setup"
	! command -v kexec >/dev/null 2>&1 || fail "kexec-tools is still installed"
	! rc-update show default | grep -qw usr-setup || fail "usr-setup is still in default"
	! rc-update show shutdown | grep -qw usr-setup-kexec || fail "usr-setup-kexec is still in shutdown"
	[ "$(awk '$2 == "/" { print $3; exit }' /proc/mounts)" = xfs ] || fail "root is not xfs"
	uname -r | grep -q stable || fail "running kernel is not linux-stable"
	if ! INSTALL_MODE=control-plane USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh control-plane >/tmp/verify.log 2>&1; then
		if grep -E '^  (failed|conflict|blocked) ' /tmp/verify.log | grep -v ' reboot ' | grep -q .; then
			cat /tmp/verify.log
			fail "verify.sh control-plane failed"
		fi
	fi
}

skip_state() {
	[ "$(cat /etc/home/skip)" = "$1" ] || fail "/etc/home/skip is [$(cat /etc/home/skip)], not [$1]"
	if [ "$1" = tailscale ]; then
		! rc-update show default | grep -qw tailscale || fail "tailscale is enabled in default"
		! rc-service tailscale status >/dev/null 2>&1 || fail "tailscale is running"
		INSTALL_MODE=control-plane USER_NAME=josh sh /home/josh/usr/host/alpine/provision.sh plan control-plane >/tmp/plan.log 2>&1 ||
			{ cat /tmp/plan.log; fail "plan control-plane failed"; }
		grep -q '^  skipped   tailscale ' /tmp/plan.log || fail "plan does not report tailscale skipped"
		! grep -E '^  (failed|conflict|blocked) ' /tmp/plan.log || { cat /tmp/plan.log; fail "plan complains about a skipped step"; }
	fi
}

kexec_menu() {
	if [ -f /boot/grub/grub.cfg ]; then
		sed -i '/^[[:space:]]*linux\(efi\)\{0,1\}[[:space:]]/s/$/ kexec_load_disabled=0/' /boot/grub/grub.cfg
		grep -q 'kexec_load_disabled=0' /boot/grub/grub.cfg || fail "grub.cfg was not edited"
	elif [ -f /boot/extlinux.conf ]; then
		sed -i '/^[[:space:]]*APPEND[[:space:]]/s/$/ kexec_load_disabled=0/' /boot/extlinux.conf
		grep -q 'kexec_load_disabled=0' /boot/extlinux.conf || fail "extlinux.conf was not edited"
	else
		fail "no boot menu found"
	fi
}

case "$1" in
ready) ready ;;
skip) skip_state "$2" ;;
kexec-menu) kexec_menu ;;
kexec-status)
	printf 'kexec_load_disabled=%s\n' "$(cat /proc/sys/kernel/kexec_load_disabled)"
	grep -qw kexec_load_disabled=0 /proc/cmdline && echo cmdline=kexec_load_disabled=0 || echo cmdline=stock
	;;
*) fail "unknown command $1" ;;
esac
