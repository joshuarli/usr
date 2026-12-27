#!/bin/sh
# Runs in the guest of xfs-root-vm.xsh. "plant" makes files whose metadata a copy could lose; "list" prints everything that a
# conversion has to preserve; "boot" prints the boot files that a failed one has to put back.
set -eu
case "$1" in
plant)
	apk add --quiet attr acl libcap-setcap
	mkdir -p /srv/planted/empty
	cd /srv/planted
	echo one >linked
	ln linked 'second name'
	ln -s /nowhere dangling
	cp /bin/busybox capable
	setcap cap_net_raw+ep capable
	setfattr -n user.note -v kept linked
	setfattr -n trusted.note -v root linked
	setfacl -m u:josh:r,g:wheel:rw linked
	setfacl -d -m u:josh:rx empty
	truncate -s 200M sparse
	echo end >>sparse
	mkfifo pipe
	mknod device c 1 3
	echo odd >"$(printf 'new\nline')"
	chown -h 1234:4321 dangling pipe
	chmod 6751 capable && setcap cap_net_raw+ep capable
	chmod 1777 empty
	touch -d '2001-02-03 04:05:06' linked empty
	;;
list)
	cd /
	# What differs on purpose, or is written at every start.
	find bin sbin lib usr etc home root srv opt boot var -xdev \
		! -path 'boot/*' ! -path 'var/log/*' ! -path 'var/lib/seedrng*' ! -path 'var/lib/dhcpcd*' ! -path 'var/lib/misc*' \
		! -path 'var/cache*' ! -path 'var/tmp*' ! -path 'var/lib/chrony*' ! -path 'root/.ash_history' ! -path 'root/.cache*' \
		! -path etc ! -path etc/fstab ! -path etc/mkinitfs ! -path etc/mkinitfs/mkinitfs.conf ! -path etc/default \
		! -path etc/default/grub ! -path etc/update-extlinux.conf ! -path etc/resolv.conf ! -path etc/mtab ! -path root ! -path boot \
		! -path srv ! -path 'srv/list.*' ! -path srv/boot.before \
		-print0 | sort -z >/run/names
	xargs -0 stat -c '%n|%F|%a|%u:%g|%h|%Y|%t:%T' </run/names | sed '/|directory|/s/|[0-9]*|\([0-9]*\)|0:0$/|\1/'
	xargs -0 sh -c 'for f; do [ ! -L "$f" ] && [ -f "$f" ] && sha256sum "$f"; done; :' sh </run/names
	xargs -0 getfattr -h -d -m - -e hex </run/names 2>/dev/null | sed '/^trusted.SGI_ACL_/d' # how XFS shows the ACLs, which are in the list as system.posix_acl_*
	;;
boot)
	if [ -d /sys/firmware/efi ]; then cd /boot/efi/EFI; else cd /boot; fi
	find . -type f ! -name 'ldlinux*' ! -path ./lost+found | sort | xargs sha256sum
	;;
esac
