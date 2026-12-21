#!/usr/bin/env bash
# Guest half of tests/kernel-vm.sh. It installs kernels and reboots the machine it runs on:
# it is copied into the disposable test VM and must never be run anywhere else.
set -euo pipefail

case "$(hostname)" in
    kernel-vm-test|kernel-vm-test.*) ;;
    *) echo "Refusing to run outside the kernel test VM." >&2; exit 1 ;;
esac
PHASE="${1:?phase}"
MODE="${2:-update}"
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
EXPECTED_FILE=/root/kernel-vm.expected
PREVIOUS_FILE=/root/kernel-vm.previous
export VPS_TOOLS_TEST_MODE=1 DEBIAN_FRONTEND=noninteractive
# shellcheck source=/dev/null
source "$DIR/SSH-Hardening.sh"
fail() { echo "Kernel VM guest: $*" >&2; exit 1; }
boot_errors() { kernel_boot_check "$1" | grep '^E:' || true; }

case "$PHASE" in
    prepare)
        echo "$(kernel_os_field PRETTY_NAME), kernel $(uname -r)"
        # First boot: let cloud-init finish and keep background apt runs off the package lock.
        if command -v cloud-init >/dev/null 2>&1; then cloud-init status --wait >/dev/null 2>&1 || true; fi
        systemctl stop apt-daily.timer apt-daily-upgrade.timer unattended-upgrades.service >/dev/null 2>&1 || true
        systemctl stop apt-daily.service apt-daily-upgrade.service >/dev/null 2>&1 || true
        kernel_guard || fail 'the VM was refused as unsupported'
        kernel_running_is_installed || fail "running kernel $(uname -r) is not among the installed packages: $(kernel_installed_list)"
        kernel_status_print
        [ -z "$(boot_errors "$(uname -r)")" ] || fail "boot check of the running kernel: $(boot_errors "$(uname -r)")"
        kernel_audit_line || fail 'audit reports a pending kernel on a fresh image'
        ;;
    install)
        BEFORE=$(uname -r)
        case "$MODE" in
            newer) kernel_newer_track <<< $'y\ny\n' || fail 'switching to the newer series failed' ;;
            update) kernel_update <<< $'y\n' || fail 'kernel update failed' ;;
            *) fail "unknown mode $MODE" ;;
        esac
        EXPECTED=$(kernel_state_get expected)
        if [ -z "$EXPECTED" ]; then
            echo none > "$EXPECTED_FILE"
            exit 0
        fi
        [ "$EXPECTED" != "$BEFORE" ] || fail 'the recorded kernel is the running one'
        [ "$(kernel_pending_release)" = "$EXPECTED" ] || fail "pending kernel is $(kernel_pending_release), expected $EXPECTED"
        [ -z "$(boot_errors "$EXPECTED")" ] || fail "boot check of the new kernel: $(boot_errors "$EXPECTED")"
        if kernel_audit_line; then fail 'audit ignored the kernel waiting for a reboot'; fi
        kernel_status_print
        echo "$BEFORE" > "$PREVIOUS_FILE"
        echo "$EXPECTED" > "$EXPECTED_FILE"
        ;;
    reboot)
        # The module's own reboot path; the SSH session ends with it.
        kernel_reboot_prompt <<< REBOOT
        ;;
    verify)
        EXPECTED=$(cat "$EXPECTED_FILE"); PREVIOUS=$(cat "$PREVIOUS_FILE")
        [ "$(uname -r)" = "$EXPECTED" ] || fail "booted $(uname -r), expected $EXPECTED"
        OUTPUT=$(kernel_state_report 2>&1)
        printf '%s\n' "$OUTPUT"
        [[ "$OUTPUT" = *'已启动到新内核'* ]] || fail 'the successful switch was not reported'
        kernel_audit_line || fail 'audit still reports a pending kernel'
        if [ "$(kernel_os_field ID)" = ubuntu ]; then
            # The release metapackages still depend on the old kernel; it only becomes removable
            # once they are gone.
            OUTPUT=$(kernel_cleanup <<< y 2>&1) || fail "cleanup failed: $OUTPUT"
            printf '%s\n' "$OUTPUT"
            # Ubuntu archives can update the release metapackage to depend only
            # on the newly installed kernel. Preserve the old one when it is
            # still referenced, and allow cleanup when it is no longer held.
            if printf '%s\n' "$(kernel_apt_meta_releases)" | grep -qFx "$PREVIOUS"; then
                printf '%s\n' "$(kernel_installed_list)" | grep -q "^$PREVIOUS " || fail 'kernel held by the release metapackage was removed'
            fi
            NAMES=()
            for NAME in linux-virtual linux-image-virtual linux-headers-virtual linux-generic linux-image-generic linux-headers-generic; do
                ! kernel_apt_pkg_installed "$NAME" || NAMES+=("$NAME")
            done
            [ "${#NAMES[@]}" -eq 0 ] || apt-get purge -y "${NAMES[@]}"
        fi
        kernel_cleanup <<< y || fail 'cleanup failed'
        LIST=$(kernel_installed_list)
        printf '%s\n' "$LIST"
        ! printf '%s\n' "$LIST" | grep -q "^$PREVIOUS " || fail 'the previous kernel is still installed'
        printf '%s\n' "$LIST" | grep -q "^$EXPECTED " || fail 'the running kernel was removed'
        [ -z "$(boot_errors "$EXPECTED")" ] || fail "boot check after the cleanup: $(boot_errors "$EXPECTED")"
        ;;
    final)
        [ "$(uname -r)" = "$(cat "$EXPECTED_FILE")" ] || fail "booted $(uname -r) after the cleanup"
        kernel_status_print
        ;;
    *) fail "unknown phase $PHASE" ;;
esac
