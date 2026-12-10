#!/usr/bin/env bash
# Real-package kernel update test: installs, switches and removes real kernel packages through
# the module, so its parsing of apt / dnf / apk output is checked against the real tools.
# A container has no kernel of its own, so the "running" release is set by the test; the boot
# itself is covered by tests/kernel-vm.sh. It changes installed packages, so it only runs in the
# disposable containers of distro-smoke.yml and on the CI runner, which adds a real GRUB
# (KERNEL_REAL_PACKAGE_TEST=1).
set -euo pipefail

[ "${KERNEL_REAL_PACKAGE_TEST:-}" = 1 ] || { echo "Kernel distro test skipped (KERNEL_REAL_PACKAGE_TEST is not 1)."; exit 0; }
[ "$(id -u)" = 0 ] || { echo "Kernel distro test needs root" >&2; exit 1; }

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export VPS_TOOLS_TEST_MODE=1 VPS_AUDIT_LOG="$TMP/audit.log" DEBIAN_FRONTEND=noninteractive
# shellcheck source=/dev/null
source "$ROOT/SSH-Hardening.sh"
fail() { echo "Kernel distro: $*" >&2; exit 1; }
note() { echo "== $*"; }

KERNEL_STATE_FILE="$TMP/state"
KT_RUN=""
kernel_is_container() { return 1; }
kernel_running_release() { echo "$KT_RUN"; }
reinstall_request_reboot() { fail 'the test tried to reboot'; }
safety_resolve_pending() { return 0; }

# Runs a module entry point with scripted answers. The output always goes to the CI log.
OUTPUT=""
RC=0
call() {
    local ANSWERS="$1"
    shift
    RC=0
    OUTPUT=$("$@" <<< "$ANSWERS" 2>&1) || RC=$?
    printf '%s\n' "$OUTPUT" | sed 's/^/    | /'
}
expect_ok() { [ "$RC" = 0 ] || fail "$1 (exit $RC)"; }
expect_text() { [[ "$OUTPUT" = *"$1"* ]] || fail "$2"; }

# Files a bootable kernel needs. Inside a container there is no boot loader to check.
assert_kernel_files() {
    local REL="$1"
    [ -s "/boot/vmlinuz-$REL" ] || fail "no kernel image for $REL"
    [ -d "/lib/modules/$REL" ] || fail "no modules for $REL"
    kernel_initrd_path "$REL" >/dev/null || fail "no initramfs for $REL"
    if [ -f /boot/grub/grub.cfg ]; then
        grep -qF "$REL" /boot/grub/grub.cfg || fail "$REL missing from grub.cfg"
        [ -z "$(kernel_boot_check "$REL" | grep '^E:' || true)" ] || fail "boot check: $(kernel_boot_check "$REL")"
    fi
}

# The kernel release a metapackage currently depends on.
meta_release() {
    local DEP
    DEP=$(kernel_apt_meta_kernel "$1")
    DEP=${DEP#linux-image-}
    echo "${DEP#unsigned-}"
}

test_apt() {
    local ID ARCH CODENAME META HWE_META REL_A REL_B PRISTINE=1 TARGET
    ID=$(kernel_os_field ID); ARCH=$(dpkg --print-architecture); CODENAME=$(kernel_os_field VERSION_CODENAME)
    note "$(kernel_os_field PRETTY_NAME), $(apt-get --version | head -1)"
    # The CI runner already has its own kernels and a real GRUB; a container starts with none.
    [ -z "$(kernel_installed_list)" ] || PRISTINE=0
    apt-get update -qq
    note 'releases and repositories read from apt-get indextargets'
    kernel_apt_index_releases | sed 's/^/    /'
    kernel_apt_index_releases | grep -q "^${CODENAME} http" || fail "release $CODENAME not parsed from apt-get indextargets"

    note 'install the kernel metapackage of the running series'
    case "$ID" in
        debian)
            META="linux-image-cloud-$ARCH"; KT_RUN="1.0.0-1-cloud-$ARCH"
            call $'y\n' kernel_update
            expect_ok 'installing the missing metapackage failed'
            expect_text '没有安装内核元包' 'missing metapackage not announced'
            ;;
        ubuntu)
            META=linux-image-virtual
            # A container has no initramfs generator; the kernel package only recommends one.
            apt-get install -y --no-install-recommends initramfs-tools "$META" >/dev/null
            ;;
        *) fail "unexpected apt distribution $ID" ;;
    esac
    kernel_apt_pkg_installed "$META" || fail "$META not installed"
    REL_A=$(meta_release "$META")
    [ -n "$REL_A" ] || fail "no kernel release read from the dependencies of $META"
    assert_kernel_files "$REL_A"
    if [ "$ID" = debian ]; then
        [ "$(kernel_state_get expected)" = "$REL_A" ] || fail "state records $(kernel_state_get expected), installed $REL_A"
        [ -f /boot/grub/grub.cfg ] || expect_text '没有找到 GRUB' 'missing boot loader not mentioned'
    fi

    note "running $REL_A: nothing to update"
    KT_RUN=$REL_A
    [ "$(kernel_apt_tracked_meta)" = "$META" ] || fail "tracked metapackage is $(kernel_apt_tracked_meta), expected $META"
    call '' kernel_update
    expect_ok 'up-to-date check failed'
    expect_text '已是最新' 'up-to-date kernel not reported'
    if [ "$PRISTINE" = 1 ]; then
        [ -z "$(kernel_pending_release)" ] || fail 'pending kernel reported while running the newest'
        kernel_audit_line >/dev/null 2>&1 || fail 'audit flagged an up-to-date kernel'
    fi
    kernel_status_print | sed 's/^/    | /'

    note 'switch to the newer official series'
    rm -f "$KERNEL_STATE_FILE"
    call $'y\ny\n' kernel_newer_track
    REL_B=$REL_A
    if [ "$ID" = debian ]; then
        REL_B=$(meta_release "$META")
    else
        HWE_META="${META}-hwe-$(kernel_os_field VERSION_ID)"
        ! kernel_apt_pkg_installed "$HWE_META" || REL_B=$(meta_release "$HWE_META")
    fi
    if [ "$REL_B" != "$REL_A" ]; then
        expect_ok 'switching series failed although a kernel was installed'
        assert_kernel_files "$REL_B"
        [ "$(kernel_state_get expected)" = "$REL_B" ] || fail "state records $(kernel_state_get expected), installed $REL_B"
        [ "$PRISTINE" = 0 ] || [ "$(kernel_pending_release)" = "$REL_B" ] || fail 'new series kernel not pending'
        if [ "$ID" = debian ]; then
            # Backports kernels are named like stable ones (6.12.95+deb12-cloud-amd64); the package version tells.
            [[ "$(dpkg-query -W -f='${Version}' "linux-image-$REL_B")" = *'~bpo'* ]] || fail "$REL_B is not a backports kernel"
            kernel_apt_release_enabled "${CODENAME}-backports" || fail 'backports source not enabled after the switch'
        fi
    elif [ "$ID" = debian ]; then
        # Backports of an old release are archived: fail cleanly and leave no source behind.
        [ "$CODENAME" != trixie ] || fail 'Debian 13 backports kernel was not installed'
        [ ! -e "$KERNEL_BACKPORTS_LIST" ] || fail 'backports source left behind although nothing was installed'
        note "no backports kernel for $CODENAME"
    else
        [ "$(kernel_os_field VERSION_ID)" != 24.04 ] || fail 'Ubuntu 24.04 HWE kernel was not installed'
        # A new LTS has no separate HWE kernel yet: either the metapackage is missing or it is the same kernel.
        if [[ "$OUTPUT" = *'软件源里没有'* ]]; then
            note 'no HWE metapackage for this release yet'
        else
            expect_ok 'HWE switch failed'
            note 'HWE kernel equals the release kernel'
        fi
    fi

    note 'cleanup never touches the running or the newest kernel'
    call y kernel_cleanup
    expect_ok 'cleanup failed'
    [ "$PRISTINE" = 0 ] || expect_text '没有可清理' 'cleanup offered a kernel that is running or newest'
    kernel_apt_pkg_installed "linux-image-$REL_A" || fail 'cleanup removed the running kernel'
    kernel_apt_pkg_installed "linux-image-$REL_B" || fail 'cleanup removed the new kernel'

    if [ "$REL_B" != "$REL_A" ]; then
        note "running $REL_B: the previous kernel can go"
        KT_RUN=$REL_B
        if [ "$ID" = ubuntu ]; then
            call y kernel_cleanup
            expect_text '内核元包管理' 'kernel held by the release metapackage not reported as kept'
            kernel_apt_pkg_installed "linux-image-$REL_A" || fail 'kernel held by a metapackage was removed'
            apt-get purge -y "$META" >/dev/null
        fi
        call y kernel_cleanup
        expect_ok 'cleanup failed'
        ! kernel_apt_pkg_installed "linux-image-$REL_A" || fail 'old kernel still installed'
        [ ! -e "/boot/vmlinuz-$REL_A" ] || fail 'old kernel image left in /boot'
        kernel_apt_pkg_installed "linux-image-$REL_B" || fail 'cleanup removed the newest kernel'
        assert_kernel_files "$REL_B"
        [ ! -f /boot/grub/grub.cfg ] || ! grep -qF "$REL_A" /boot/grub/grub.cfg || fail 'removed kernel still in grub.cfg'
    fi

    note 'an incomplete kernel can be taken out again'
    TARGET=$REL_B
    KT_RUN="1.0.0-1-other"
    call y kernel_apt_remove_broken "linux-image-$TARGET"
    expect_ok 'removing a kernel package failed'
    ! kernel_apt_pkg_installed "linux-image-$TARGET" || fail 'kernel package still installed'
    [ ! -f /boot/grub/grub.cfg ] || ! grep -qF "$TARGET" /boot/grub/grub.cfg || fail 'removed kernel still in grub.cfg'
}

test_rpm() {
    local PM="$1" ARCH VERSIONS OLD NEW
    ARCH=$(uname -m)
    note "$(kernel_os_field PRETTY_NAME), $($PM --version | head -1)"
    VERSIONS=$($PM -q repoquery --showduplicates --qf '%{version}-%{release}' kernel-core 2>/dev/null | sort -V | uniq)
    note 'kernel-core versions in the repositories'
    printf '%s\n' "$VERSIONS" | sed 's/^/    /'
    OLD=$(printf '%s\n' "$VERSIONS" | head -1); NEW=$(printf '%s\n' "$VERSIONS" | tail -1)
    [ -n "$NEW" ] || fail 'no kernel-core in the repositories'

    if [ "$OLD" != "$NEW" ]; then
        note "running $OLD: the update must be found"
        "$PM" install -y "kernel-core-$OLD" >/dev/null
        KT_RUN="$OLD.$ARCH"
        [ "$(kernel_rpm_core)" = kernel-core ] || fail "kernel package detected as $(kernel_rpm_core)"
        [ "$(kernel_newest_installed)" = "$KT_RUN" ] || fail "installed kernels: $(kernel_installed_list)"
        call n kernel_update
        expect_ok 'declined update returned failure'
        expect_text "kernel-core ${NEW}" 'available kernel version not parsed from check-update'
        ! rpm -q "kernel-core-$NEW" >/dev/null 2>&1 || fail 'declined update still installed'

        # kernel-install does not populate /boot inside a container, so the module may rightly call
        # the result incomplete; the package manager part is what this checks.
        call $'y\n' kernel_update
        rpm -q "kernel-core-$NEW" >/dev/null 2>&1 || fail 'new kernel package not installed'
        if [ "$RC" = 0 ]; then
            [ "$(kernel_state_get expected)" = "$NEW.$ARCH" ] || fail "state records $(kernel_state_get expected)"
        else
            expect_text '没有安装完整' 'failed update without the incomplete-kernel report'
            [ -n "$(kernel_boot_check "$NEW.$ARCH" | grep '^E:' || true)" ] || fail 'update failed although the kernel files are complete'
            note 'new kernel files are incomplete in this container (expected without kernel-install)'
        fi
        [ "$(kernel_pending_release)" = "$NEW.$ARCH" ] || fail 'new kernel not pending'

        note "running $NEW: the previous kernel can go"
        KT_RUN="$NEW.$ARCH"
        call y kernel_cleanup
        expect_ok 'cleanup failed'
        ! rpm -q "kernel-core-$OLD" >/dev/null 2>&1 || fail 'old kernel still installed'
        rpm -q "kernel-core-$NEW" >/dev/null 2>&1 || fail 'cleanup removed the newest kernel'
    else
        note 'only one kernel version in the repositories: update path not exercised'
        "$PM" install -y kernel-core >/dev/null
        KT_RUN="$NEW.$ARCH"
    fi
    call '' kernel_update
    expect_ok 'up-to-date check failed'
    expect_text '已是最新' 'up-to-date kernel not reported'
    call y kernel_cleanup
    expect_text '没有可清理' 'cleanup offered the only kernel'
    kernel_status_print | sed 's/^/    | /'
}

test_apk() {
    local BRANCH PREV OLDVER NEWVER
    note "$(kernel_os_field PRETTY_NAME), $(apk --version)"
    # The previous branch carries an older build of the same kernel series: a real upgrade to detect.
    BRANCH=$(sed -n 's#.*/v\([0-9]*\.[0-9]*\)/main.*#\1#p' /etc/apk/repositories | head -1)
    PREV="${BRANCH%.*}.$((${BRANCH#*.} - 1))"
    apk add --no-cache --repositories-file /dev/null -X "https://dl-cdn.alpinelinux.org/alpine/v${PREV}/main" linux-virt >/dev/null 2>&1 \
        || apk add --no-cache linux-virt >/dev/null
    OLDVER=$(kernel_apk_pkg_version linux-virt)
    [ -n "$OLDVER" ] || fail 'linux-virt version not read'
    KT_RUN=$(kernel_apk_release "$OLDVER" linux-virt)
    [ -d "/lib/modules/$KT_RUN" ] || fail "release $KT_RUN derived from $OLDVER has no modules directory"
    [ "$(kernel_installed_list)" = "$KT_RUN linux-virt $OLDVER" ] || fail "installed kernels: $(kernel_installed_list)"
    ls -l /boot | sed 's/^/    /'

    call n kernel_update
    expect_ok 'declined or up-to-date run failed'
    if [[ "$OUTPUT" = *'升级内核'* ]]; then
        note "running $KT_RUN: upgrade found"
        call $'y\n' kernel_update
        NEWVER=$(kernel_apk_pkg_version linux-virt)
        [ "$NEWVER" != "$OLDVER" ] || fail 'linux-virt was not upgraded'
        [ -d "/lib/modules/$(kernel_apk_release "$NEWVER" linux-virt)" ] || fail 'release derived from the new version has no modules directory'
        if [ "$RC" = 0 ]; then
            [ "$(kernel_state_get expected)" = "$(kernel_apk_release "$NEWVER" linux-virt)" ] || fail "state records $(kernel_state_get expected)"
        else
            expect_text '没有安装完整' 'failed upgrade without the incomplete-kernel report'
            note 'new kernel files are incomplete in this container'
        fi
        [ "$(kernel_pending_release)" = "$(kernel_apk_release "$NEWVER" linux-virt)" ] || fail 'new kernel not pending'
        KT_RUN=$(kernel_apk_release "$NEWVER" linux-virt)
        call '' kernel_update
    else
        note 'no older linux-virt available: upgrade path not exercised'
    fi
    expect_ok 'up-to-date check failed'
    expect_text '已是最新' 'up-to-date kernel not reported'
    call y kernel_cleanup
    expect_text '没有旧内核' 'Alpine cleanup message'
    kernel_status_print | sed 's/^/    | /'
}

PM=$(kernel_pkg_manager)
[ "$PM" = "${EXPECTED_PM:-$PM}" ] || fail "package manager is $PM, expected ${EXPECTED_PM}"
case "$PM" in
    apt) test_apt ;;
    dnf|yum) test_rpm "$PM" ;;
    apk) test_apk ;;
    *) fail "unsupported package manager $PM" ;;
esac
echo "Kernel distro test passed for $PM."
