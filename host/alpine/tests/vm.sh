#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
case ${VM_ARCH:-$(uname -m)} in
	arm64 | aarch64) arch=aarch64 ;;
	x86_64 | amd64) arch=x86_64 ;;
	*) echo "vm: VM_ARCH must be aarch64 or x86_64" >&2; exit 1 ;;
esac
iso=alpine-virt-3.24.3-$arch.iso
mirror=https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/$arch
edge=https://dl-cdn.alpinelinux.org/alpine/edge
work=$PWD/.work/vm-$arch
rootpw=homevmroot
userpw=homevmuser
console=$work/console.log

fail() {
	printf 'vm: FAIL: %s (console: %s)\n' "$*" "$console" >&2
	if [ -n "${diagnose:-}" ] && qemu_running; then
		send "$diagnose"
		monitor "screendump $work/failure.ppm"
		sleep 3
	fi
	stop_vm
	exit 1
}

say() { printf 'vm: %s\n' "$*"; }

qemu_running() { [ -f "$work/qemu.pid" ] && kill -0 "$(cat "$work/qemu.pid")" 2>/dev/null; }

stop_vm() {
	exec 3>&-
	! qemu_running || kill "$(cat "$work/qemu.pid")"
	[ -z "${bridge:-}" ] || kill "$bridge" 2>/dev/null || :
	bridge=
}

size() { echo $(($(wc -c < "$console"))); }

since() { tail -c "+$(($1 + 1))" "$console"; }

wait_for() {
	start=$1 pattern=$2 limit=$3
	while [ "$limit" -gt 0 ]; do
		since "$start" | grep -aq -- "$pattern" && return 0
		qemu_running || fail "vm exited while waiting for: $pattern"
		sleep 1
		limit=$((limit - 1))
	done
	fail "timed out waiting for: $pattern"
}

send() { printf '%s\r' "$1" >&3; }

run() {
	start=$(size)
	printf 'vm: + %s\n' "$1" >&2
	send "$1; echo RC=\$?:$start:"
	wait_for "$start" "RC=[0-9]*:$start:" "${2:-300}"
	since "$start" | grep -ao "RC=[0-9]*:$start:" | head -n 1 | sed 's/RC=\([0-9]*\):.*/\1/'
}

must() {
	rc=$(run "$@")
	[ "$rc" = 0 ] || fail "exit $rc: $1"
}

poll() { must "for i in \$(seq 90); do $1 && break; sleep 1; done; $1" 120; }

monitor() { { printf '%s\n' "$1"; sleep 1; } | nc -U "$work/monitor.sock" >/dev/null; }

type_tty1() {
	{
		printf '%s\n' "$1" | fold -w 1 | while read -r ch; do printf 'sendkey %s\n' "$ch"; sleep 0.2; done
		printf 'sendkey ret\n'
		sleep 1
	} | nc -U "$work/monitor.sock" >/dev/null
}

tty1_prompt() { poll "tr -s ' ' < /dev/vcs1 | sed 's/ *\$//' | grep -q '$1\$'"; }

boot() {
	rm -f "$work/serial.sock" "$work/qemu.pid" "$work/console.fifo"
	: > "$console"
	# shellcheck disable=SC2086
	$qemu "$@" || fail 'qemu did not start'
	mkfifo "$work/console.fifo"
	nc -U "$work/serial.sock" < "$work/console.fifo" >> "$console" &
	bridge=$!
	exec 3> "$work/console.fifo"
	wait_for 0 'login:' 180
}

login() {
	start=$(size)
	send root
	sleep 2
	! since "$start" | grep -aq 'Password:' || send "$rootpw"
	send "stty -echo; PS1='VM# '"
	wait_for "$start" 'VM# ' 30
}

poweroff() {
	send poweroff
	i=0
	while qemu_running && [ "$i" -lt 120 ]; do sleep 1; i=$((i + 1)); done
	qemu_running && fail 'vm did not power off'
	stop_vm
}

[ -z "$(git status --porcelain)" ] || { echo 'vm: commit changes first; the VM provisions HEAD' >&2; exit 1; }
command -v "qemu-system-$arch" >/dev/null || { echo "vm: qemu-system-$arch is required" >&2; exit 1; }
firmware=
for candidate in "$(dirname "$(command -v "qemu-system-$arch")")/../share/qemu/edk2-$arch-code.fd" \
	"/usr/share/qemu/edk2-$arch-code.fd" /usr/share/AAVMF/AAVMF_CODE.fd /usr/share/OVMF/OVMF_CODE.fd; do
	[ -f "$candidate" ] && { firmware=$candidate; break; }
done
[ -n "$firmware" ] || { echo "vm: no $arch UEFI firmware found" >&2; exit 1; }
# x86_64 passes invariant TSC through so the guest exercises the TSC boot option.
case $(uname -s)-$(uname -m)-$arch in
	Darwin-arm64-aarch64) accel='-accel hvf -cpu host' machine=virt ;;
	Linux-aarch64-aarch64) accel='-accel kvm -cpu host' machine=virt ;;
	Linux-x86_64-x86_64) accel='-accel kvm -cpu host,+invtsc' machine=q35 ;;
	*-aarch64) accel='-accel tcg -cpu max' machine=virt ;;
	*) accel='-accel tcg -cpu max,+invtsc' machine=q35 ;;
esac
if command -v shasum >/dev/null; then sha256='shasum -a 256'; else sha256='sha256sum'; fi

mkdir -p "$work/share"
if [ ! -f "$work/$iso" ]; then
	curl -fsS -o "$work/$iso.part" "$mirror/$iso"
	curl -fsS -o "$work/$iso.sha256" "$mirror/$iso.sha256"
	(cd "$work" && sed "s/$iso\$/$iso.part/" "$iso.sha256" | $sha256 -c -s -) || { echo "vm: $iso checksum mismatch" >&2; exit 1; }
	mv "$work/$iso.part" "$work/$iso"
fi

rm -f "$work"/share/* "$work/qemu.log" "$work/monitor.sock" "$work/disk.qcow2" "$work/vars.fd" "$work/desktop.ppm" "$work/failure.ppm"
git bundle create -q "$work/share/usr.bundle" HEAD
cp tests/answers "$work/share/answers"
# 32G: desktop layer (chromium-class helium) exhausts an 8G disk.
qemu-img create -q -f qcow2 "$work/disk.qcow2" 32G
if [ "$arch" = x86_64 ]; then
	cp "$(dirname "$firmware")/edk2-i386-vars.fd" "$work/vars.fd" || { echo 'vm: no edk2-i386-vars.fd next to the x86_64 firmware' >&2; exit 1; }
else
	dd if=/dev/zero of="$work/vars.fd" bs=1048576 count=64 2>/dev/null
fi
trap stop_vm EXIT INT TERM

qemu="qemu-system-$arch -M $machine $accel -m 4096 -smp 4
-drive if=pflash,format=raw,readonly=on,file=$firmware -drive if=pflash,format=raw,file=$work/vars.fd
-drive file=$work/disk.qcow2,if=virtio -drive file=fat:ro:$work/share,format=raw,if=virtio,readonly=on
-nic user,model=virtio-net-pci -device virtio-gpu-pci -device qemu-xhci -device usb-kbd -display none
-serial unix:$work/serial.sock,server=on,wait=off -monitor unix:$work/monitor.sock,server=on,wait=off
-pidfile $work/qemu.pid -daemonize -D $work/qemu.log -trace runstate_set -trace chr_socket_*"

say 'installing stock Alpine'
boot -drive "file=$work/$iso,if=virtio,media=cdrom,readonly=on"
login
must 'mkdir -p /media/share && mount -t vfat -o ro /dev/vdb1 /media/share'
start=$(size)
send "ROOTFS=xfs MKFS_OPTS_ROOT='-m reflink=1' APKREPOSOPTS='$edge/main $edge/community' DISKOPTS='-m sys -k stable /dev/vda' ERASE_DISKS=/dev/vda setup-alpine -f /media/share/answers; echo SETUP=\$?:"
answered=0
key_answered=
until since "$start" | grep -aq 'SETUP=[0-9]*:'; do
	prompts=$(since "$start" | grep -ao 'New password:\|Retype password:' | wc -l)
	if [ "$prompts" -gt "$answered" ]; then
		answered=$((answered + 1))
		if [ "$answered" -le 2 ]; then send "$rootpw"; else send "$userpw"; fi
	fi
	if [ -z "$key_answered" ] && since "$start" | grep -aq 'ssh key or URL'; then send none; key_answered=1; fi
	qemu_running || fail 'vm exited during setup-alpine'
	sleep 1
done
since "$start" | grep -aq 'SETUP=0:' || fail 'setup-alpine failed'
poweroff

say 'provisioning'
boot
login
# shellcheck disable=SC2016
must 'awk '\''$2 == "/" && $3 == "xfs" { found = 1 } END { exit !found }'\'' /proc/mounts'
must "layout=\$(blkid) && printf '%s\n' \"\$layout\" && case \"\$layout\" in *'TYPE=\"ext4\"'*) false ;; esac"
must 'mkdir -p /media/share && mount -t vfat -o ro /dev/vdb1 /media/share'
must 'apk add -q git curl' 600
must "su josh -c 'cd ~ && git clone -q /media/share/usr.bundle usr && git -C usr remote set-url origin https://github.com/joshuarli/usr'"
must 'cp /etc/apk/world /root/world.before'

[ "$(run 'INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/nopass.log 2>&1')" != 0 ] ||
	fail 'install accepted a user without a password'
must "grep -q 'josh has no usable password' /root/nopass.log && cmp /etc/apk/world /root/world.before"
must "echo 'josh:$userpw' | chpasswd"

# Published bootstrap entrypoint: host/setup.sh (the worker serves this file),
# not install.sh directly, so the XFS gate, edge check and clone/pull path are
# exercised end to end. A non-XFS root is refused before any apk change.
must 'cd /home/josh/usr && INSTALL_MODE=server USER_NAME=josh sh host/setup.sh > /root/server.log 2>&1 || { cat /root/server.log; false; }' 1800
[ "$arch" = x86_64 ] || must 'INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh server' 120
must 'apk info -e tailscale'
must 'rc-update show default | grep -qw tailscale'
must 'rc-service tailscale status'
must 'test -S /run/tailscale/tailscaled.sock'
must 'grep -qx tun /etc/modules'
must 'test -c /dev/net/tun'
must 'grep -q "provisioned server for josh" /root/server.log'
must '! apk info -e seatd && ! apk info -e wlroots0.20 && ! command -v dwl && ! command -v ghostty-custom'
must 'test ! -e /usr/local/bin/home-session && test ! -e /etc/init.d/home-runtime && cmp /home/josh/usr/host/alpine/config/profile.sh /etc/profile.d/home-session.sh'
must 'cmp /home/josh/usr/host/alpine/config/sudo /usr/local/bin/sudo'
must "su -s /bin/sh josh -c '/usr/local/bin/sudo -n /bin/true'"
must 'cp /etc/apk/world /root/world.server'
must '! find /home/josh/usr -user root | grep .'
must "find /etc/sysctl.d/90-home.conf /etc/modules /etc/default/grub /boot /etc/profile.d/home-session.sh /etc/doas.d /etc/clang*/ -type f 2>/dev/null | sort | xargs sha256sum > /root/server.sums"
must 'INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/server-rerun.log 2>&1 || { cat /root/server-rerun.log; false; }' 600
must "! grep -E '^home: (added|regenerated|generated)' /root/server-rerun.log && sha256sum -c -s /root/server.sums && cmp /etc/apk/world /root/world.server"
must "sh /home/josh/usr/host/alpine/provision.sh plan server > /root/plan-server.log; cat /root/plan-server.log; ! grep -E '^  (apply|conflict) ' /root/plan-server.log | grep -v -E ' (apk-index|tailscale) '" 300
must 'cmp /home/josh/usr/host/alpine/config/sysctl.conf /etc/sysctl.d/90-home.conf'
# shellcheck disable=SC2016
must 'test "$(cat /proc/sys/net/ipv4/tcp_congestion_control)" = bbr && test "$(cat /proc/sys/vm/swappiness)" = 10 && test "$(cat /proc/sys/net/core/rmem_max)" = 7500000'
must 'grep -qx tcp_bbr /etc/modules && rc-update show boot | grep -qw sysctl'
if [ "$arch" = x86_64 ]; then
	must 'grep -q "tsc=nowatchdog" /etc/default/grub && grep -q "tsc=nowatchdog" /boot/grub/grub.cfg'
	must 'apk info -e amd-ucode && apk info -e intel-ucode && grep -q amd-ucode.img /boot/grub/grub.cfg && grep -q intel-ucode.img /boot/grub/grub.cfg'
	[ "$(run 'INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh server > /root/preboot.log 2>&1')" != 0 ] ||
		fail 'verify accepted a kernel booted without tsc=nowatchdog'
	must "grep -q 'booted without tsc=nowatchdog' /root/preboot.log"
	must "cp /etc/default/grub /root/grub.good && sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT=\"/GRUB_CMDLINE_LINUX_DEFAULT=\"clocksource=hpet /' /etc/default/grub"
	[ "$(run 'INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/clock.log 2>&1')" != 0 ] ||
		fail 'install accepted a non-TSC clocksource option'
	must "grep -q 'clocksource=hpet selects another clocksource' /root/clock.log && cmp /etc/apk/world /root/world.server"
	must 'cp /root/grub.good /etc/default/grub'
	say 'rebooting into the server boot configuration'
	poweroff
	boot
	login
	must 'grep -qw tsc=nowatchdog /proc/cmdline'
	# shellcheck disable=SC2016
	must 'test "$(cat /proc/sys/net/ipv4/tcp_congestion_control)" = bbr && test "$(cat /proc/sys/net/core/default_qdisc)" = fq'
	must 'INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh server' 120
	must 'mkdir -p /media/share && mount -t vfat -o ro /dev/vdb1 /media/share'
fi

must "grep -q '^tty0::respawn' /etc/inittab || echo 'tty0::respawn:/sbin/getty 38400 tty0' >> /etc/inittab"
[ "$(run 'INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/tty0.log 2>&1')" != 0 ] ||
	fail 'install accepted a tty0 getty that shares tty1'
must "grep -q 'getty on tty0 shares the tty1 console' /root/tty0.log && cmp /etc/apk/world /root/world.server"
must "sed -i 's/^tty0::/#tty0::/' /etc/inittab && kill -HUP 1"
must "echo 'export WLR_RENDERER=pixman' > /etc/profile.d/00-vm-renderer.sh"
must 'find /boot /etc/network /etc/fstab /etc/inittab /etc/doas.conf /etc/doas.d /etc/apk/repositories /etc/hostname /etc/modules -type f 2>/dev/null | sort | xargs sha256sum > /root/baseline'

must "echo 'echo unmanaged' > /etc/profile.d/home-session.sh"
[ "$(run 'INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/conflict.log 2>&1')" != 0 ] ||
	fail 'install accepted an unmanaged conflicting file'
must "grep -q 'home-session.sh exists and was not installed by home' /root/conflict.log || { cat /root/conflict.log; false; }"
must "grep -qx 'echo unmanaged' /etc/profile.d/home-session.sh && cmp /etc/apk/world /root/world.server"
must 'rm /etc/profile.d/home-session.sh'

managed='/usr/local/bin/dwl /usr/local/bin/ghostty-custom /usr/local/share/home/ghostty-custom.tag /usr/local/bin/home-session /usr/local/bin/sudo /etc/init.d/home-runtime /etc/conf.d/home-runtime /etc/profile.d/home-session.sh /etc/clang*/clang.cfg /etc/clang*/clang++.cfg'
must 'INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/install.log 2>&1 || { cat /root/install.log; false; }' 2400
must 'USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh' 120
must "stat -c '%n %Y %a' $managed > /root/mtimes && cp /etc/apk/world /root/world.first"
must 'INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/rerun.log 2>&1 || { cat /root/rerun.log; false; }' 600
must "! grep -E '^home: (added|regenerated|generated)' /root/rerun.log"
must "sh /home/josh/usr/host/alpine/provision.sh plan desktop > /root/plan.log; cat /root/plan.log; ! grep -E '^  (apply|conflict) ' /root/plan.log | grep -v -E ' (apk-index|tailscale) '" 300
must "stat -c '%n %Y %a' $managed | cmp - /root/mtimes && cmp /etc/apk/world /root/world.first"
must 'sha256sum -c -s /root/baseline'
poweroff

say 'booting provisioned system'
boot
login
must 'USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh' 120

say 'graphical session'
diagnose='ps -o user,tty,args | grep -v "\\["; tail -20 /run/user/1000/dwl.log'
# Alpine's guest kernel can leave the emulated USB keyboard unbound at boot.
must 'modprobe usbhid && modprobe hid_generic'
tty1_prompt 'login:'
type_tty1 josh
tty1_prompt 'Password:'
type_tty1 "$userpw"
poll 'pidof dwl >/dev/null && pidof ghostty-custom >/dev/null && pidof ish >/dev/null'
must "test \"\$(stat -c %U /run/user/\$(id -u josh)/wayland-0)\" = josh"
monitor 'sendkey meta_l-ret'
poll 'test $(pidof ghostty-custom | wc -w) -eq 2'
monitor 'sendkey ctrl-ret'
poll 'test $(pidof ghostty-custom | wc -w) -eq 3'
monitor 'sendkey shift-ret'
poll 'pidof bemenu-run >/dev/null'
monitor "screendump $work/desktop.ppm"
must '! pidof Xwayland >/dev/null'

say 'session recovery'
must 'kill $(pidof dwl)'
poll '! pidof dwl >/dev/null && ps -o user,tty,args | grep -q "^josh *4,1 */home/josh/[.]local/bin/ish$"'
poweroff
say PASS
