#!/usr/bin/env bash
# Boot test for the kernel update module: starts a real cloud image under QEMU/KVM, installs a
# kernel with the module inside it, reboots through the module's own reboot path, and checks the
# machine comes back on the new kernel; then cleans up the old kernel and reboots once more.
# This is the only test that proves a kernel installed by the module actually boots.
# Needs KVM, qemu-system-x86_64, qemu-img and cloud-localds; runs only with KERNEL_VM_TEST=1.
set -euo pipefail

[ "${KERNEL_VM_TEST:-}" = 1 ] || { echo "Kernel VM test skipped (KERNEL_VM_TEST is not 1)."; exit 0; }
DISTRO="${1:?usage: kernel-vm.sh debian-13|ubuntu-24.04|rocky-9}"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PORT="${KERNEL_VM_SSH_PORT:-2222}"
WORK=$(mktemp -d)

# MODE: which module entry point installs the kernel. REQUIRED=1: a newer kernel must exist.
case "$DISTRO" in
    debian-13)
        URL=https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2
        MODE=newer; REQUIRED=1 ;;
    ubuntu-24.04)
        URL=https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img
        MODE=newer; REQUIRED=1 ;;
    rocky-9)
        URL=https://dl.rockylinux.org/pub/rocky/9/images/x86_64/Rocky-9-GenericCloud-Base.latest.x86_64.qcow2
        MODE=update; REQUIRED=0 ;;
    *) echo "Unknown distribution $DISTRO" >&2; exit 1 ;;
esac

dump_serial() {
    [ -f "$WORK/serial.log" ] || return 0
    echo "---- last lines of the VM serial console ----" >&2
    tail -n 60 "$WORK/serial.log" | tr -d '\r' | sed 's/^/    serial| /' >&2 || true
}
fail() { echo "Kernel VM: $*" >&2; dump_serial; exit 1; }
cleanup() {
    [ ! -f "$WORK/qemu.pid" ] || kill "$(cat "$WORK/qemu.pid")" 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

[ -w /dev/kvm ] || fail 'KVM is not available (/dev/kvm)'
for TOOL in qemu-system-x86_64 qemu-img cloud-localds ssh ssh-keygen curl; do
    command -v "$TOOL" >/dev/null || fail "missing tool: $TOOL"
done

echo "== download $URL"
curl -fL --retry 3 --retry-delay 5 -sS -o "$WORK/base.img" "$URL" || fail 'image download failed'
qemu-img create -q -f qcow2 -b "$WORK/base.img" -F qcow2 "$WORK/disk.qcow2" 12G
ssh-keygen -q -t ed25519 -N '' -f "$WORK/key"
cat > "$WORK/user-data" << USERDATA_EOF
#cloud-config
disable_root: false
ssh_pwauth: false
users:
  - name: root
    ssh_authorized_keys:
      - $(cat "$WORK/key.pub")
USERDATA_EOF
printf 'instance-id: kernel-vm-test\nlocal-hostname: kernel-vm-test\n' > "$WORK/meta-data"
cloud-localds "$WORK/seed.img" "$WORK/user-data" "$WORK/meta-data"

echo "== boot $DISTRO"
qemu-system-x86_64 -machine accel=kvm -cpu host -m 2048 -smp 2 \
    -drive "file=$WORK/disk.qcow2,if=virtio,format=qcow2" \
    -drive "file=$WORK/seed.img,if=virtio,format=raw" \
    -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${PORT}-:22" -device virtio-net-pci,netdev=net0 \
    -display none -serial "file:$WORK/serial.log" -daemonize -pidfile "$WORK/qemu.pid"

SSH_OPTS=(-i "$WORK/key" -p "$PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
    -o LogLevel=ERROR -o ConnectTimeout=5 -o BatchMode=yes -o ServerAliveInterval=5 -o ServerAliveCountMax=3)
guest() { ssh "${SSH_OPTS[@]}" root@127.0.0.1 "$@"; }

# Waits until the VM answers with a boot id different from the given one, and prints it.
wait_boot() {
    local PREVIOUS="$1" ID TRIES=120
    while [ "$TRIES" -gt 0 ]; do
        ID=$(guest cat /proc/sys/kernel/random/boot_id 2>/dev/null || true)
        if [ -n "$ID" ] && [ "$ID" != "$PREVIOUS" ]; then
            echo "$ID"
            return 0
        fi
        kill -0 "$(cat "$WORK/qemu.pid")" 2>/dev/null || return 1
        TRIES=$((TRIES - 1))
        sleep 5
    done
    return 1
}
phase() {
    echo "== guest: $1"
    guest bash /root/kernel-vm-guest.sh "$1" "$MODE"
}

BOOT=$(wait_boot '') || fail 'the VM did not come up'
guest 'cat > /root/SSH-Hardening.sh' < "$ROOT/SSH-Hardening.sh"
guest 'cat > /root/kernel-vm-guest.sh' < "$ROOT/tests/kernel-vm-guest.sh"

phase prepare || fail 'guest preparation failed'
phase install || fail 'kernel installation failed'
EXPECTED=$(guest cat /root/kernel-vm.expected)
if [ "$EXPECTED" = none ]; then
    [ "$REQUIRED" = 0 ] || fail "no newer kernel was installed on $DISTRO"
    echo "Kernel VM test for $DISTRO: the image already runs the newest kernel, boot not exercised."
    exit 0
fi

phase reboot || true
BOOT=$(wait_boot "$BOOT") || fail "the VM did not come back after installing $EXPECTED"
phase verify || fail 'verification after the reboot failed'

echo "== reboot after the cleanup"
guest systemctl reboot || true
BOOT=$(wait_boot "$BOOT") || fail 'the VM did not come back after the cleanup'
phase final || fail 'the VM is not on the expected kernel after the cleanup'
echo "Kernel VM test passed for $DISTRO: booted $EXPECTED."
