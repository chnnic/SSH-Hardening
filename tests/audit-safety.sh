#!/usr/bin/env bash
# Isolated regressions: never restart host services, reinstall a disk, or change networking.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
AT_TMP=$(mktemp -d)
trap 'rm -rf "$AT_TMP"' EXIT
export VPS_TOOLS_TEST_MODE=1
# shellcheck source=/dev/null
source "$ROOT/SSH-Hardening.sh"
fail() { echo "Audit safety test failed: $*" >&2; exit 1; }
audit_action() { :; }
print_header() { :; }
sleep() { :; }

# A restricted key must never become an unrestricted root login key after DD.
(
    AUTH_KEYS="$AT_TMP/authorized_keys"
    get_config() { echo 2222; }
    ssh_pubkey_fingerprint() { :; }
    printf '%s\n' 'restrict,command="backup --read-only",from="192.0.2.1" ssh-ed25519 AAAARESTRICTED backup' \
        'ssh-ed25519 AAAAADMIN owner' 'ssh-rsa AAAAADMIN2 owner2' > "$AUTH_KEYS"
    reinstall_collect_auth_args <<< y >/dev/null
    [[ "${REINSTALL_AUTH_ARGS[*]}" != *RESTRICTED* ]] || fail 'restricted DD key lost its options'
    [[ "${REINSTALL_AUTH_ARGS[*]}" == *AAAAADMIN* && "${REINSTALL_AUTH_ARGS[*]}" == *AAAAADMIN2* ]] || fail 'plain login keys lost'
    printf '%s\n' 'restrict ssh-ed25519 AAAARESTRICTED backup' > "$AUTH_KEYS"
    ! reinstall_collect_auth_args <<< y >/dev/null || fail 'restricted-only setup allowed reinstall'
    [ "${#REINSTALL_AUTH_ARGS[@]}" = 0 ] || fail 'restricted-only setup produced credentials'
)

# Debian 13: exercise only a harmless miniature engine, never the real installer.
(
    AT_STAGE="$AT_TMP/debian13"
    mkdir -p "$AT_STAGE"
    AT_SCRIPT="$AT_STAGE/reinstall.sh"
    printf 'original\n' > "$AT_SCRIPT"
    AT_HASH=$(file_sha256 "$AT_SCRIPT")
    curl() {
        local AT_OUT="" AT_URL
        while [ "$#" -gt 1 ]; do
            if [ "$1" = -o ]; then AT_OUT="$2"; shift; fi
            shift
        done
        AT_URL="$1"
        case "$AT_URL" in
            https://gh-proxy.org/https://example.invalid/debian.cfg)
                [ "$AT_BAD" != both ] && printf 'original\n' > "$AT_OUT" || return 1 ;;
            *) printf 'not the preseed\n' > "$AT_OUT" ;;
        esac
    }
    AT_BAD=none
    reinstall_debian13_fetch https://example.invalid debian.cfg "$AT_HASH" "$AT_STAGE/result" >/dev/null
    cmp "$AT_SCRIPT" "$AT_STAGE/result" || fail 'proxy returned the wrong preseed'
    AT_BAD=both
    ! reinstall_debian13_fetch https://example.invalid debian.cfg "$AT_HASH" "$AT_STAGE/result" >/dev/null || fail 'accepted corrupt preseed'
    ! reinstall_debian13_prepare "$AT_SCRIPT" debian 13 >/dev/null || fail 'failed download launched engine'
    grep -qx original "$AT_SCRIPT" || fail 'failed download replaced reset script'

    # Match the pinned upstream hooks. No real paths or boot changes in the fixture.
    reinstall_debian13_stage() {
        local D="$1"
        printf '%s\n' 'if wget "$confhome/logviewer.html" -O /tmp/web$web_path; then' > "$D/debian.cfg"
        case "$AT_BAD" in
            missing) ;;
            duplicate) printf '%s\n' 'd-i pkgsel/include string other' '# d-i pkgsel/include string xxx' >> "$D/debian.cfg" ;;
            *) printf '%s\n' '# d-i pkgsel/include string xxx' >> "$D/debian.cfg" ;;
        esac
        printf 'viewer\n' > "$D/logviewer.html"
        cat > "$D/reinstall.sh" <<'STUB'
#!/bin/bash
set -eE
cd "$vps_stage"
mkdir -p configs usr/lib/fetch-url
echo supported > usr/lib/fetch-url/file
mod_initrd_debian_kali() { :; }
if false; then
    curl -LO "$confhome/fix-eth-name.sh"
    curl -LO "$confhome/fix-eth-name.service"
    curl -LO "$confhome/get-xda.sh"
    curl -LO "$confhome/ttys.sh"
    curl -Lo $initrd_dir/trans.sh $confhome/trans.sh
    curl -Lo $initrd_dir/initrd-network.sh $confhome/initrd-network.sh
    find . | cpio --quiet -o -H newc -R 0:0 | gzip -1 >/reinstall-initrd
fi
        mod_initrd_debian_kali
        nextos_cmdline+=" url=$nextos_ks"
test "$nextos_cmdline" = ' url=file:///configs/debian.cfg'
grep -Fq 'cp /configs/logviewer.html' configs/debian.cfg
grep -Fxq 'd-i pkgsel/include string ca-certificates curl' configs/debian.cfg
cmp configs/logviewer.html logviewer.html
test "$*" = 'debian 13 --ssh-port 58585 --username root'
echo ok > ../ran
STUB
        [ "$AT_BAD" != drift ] || printf '        mod_initrd_debian_kali\n' >> "$D/reinstall.sh"
    }
    for AT_BAD in drift missing duplicate; do
        ! reinstall_debian13_prepare "$AT_SCRIPT" debian 13 >/dev/null || fail "accepted changed upstream hooks: $AT_BAD"
        [ ! -e "$AT_STAGE/ran" ] && grep -qx original "$AT_SCRIPT" || fail 'incompatible patch reached engine'
    done
    AT_BAD=none
    reinstall_debian13_prepare "$AT_SCRIPT" debian 13 --ssh-port 58585 >/dev/null
    grep -qx ok "$AT_STAGE/ran" || fail 'local preseed did not reach installer'
    grep -Fq 'url=$nextos_ks' "$AT_SCRIPT" || fail 'reset script was patched'
    [ -z "$(find "$AT_STAGE" -name '.vps-debian13.*')" ] || fail 'preparation files leaked'
)

# The legacy directive name also closes modern keyboard-interactive/PAM authentication.
(
    SSHD_CONFIG="$AT_TMP/sshd_config"
    printf 'PasswordAuthentication yes\nKbdInteractiveAuthentication yes\nUsePAM yes\n' > "$SSHD_CONFIG"
    set_config_file "$SSHD_CONFIG" KbdInteractiveAuthentication yes
    get_config() { echo yes; }
    ssh_key_count() { echo 1; }
    confirm_file_diff() { return 0; }
    safety_arm() { :; }; safety_confirm() { :; }; apply_and_restart() { :; }
    set_login_mode <<< 1 >/dev/null
    grep -qx 'ChallengeResponseAuthentication no' "$SSHD_CONFIG" || fail 'key-only leaves interactive auth enabled'
    if command -v sshd >/dev/null 2>&1 && command -v ssh-keygen >/dev/null 2>&1; then
        ssh-keygen -q -t ed25519 -N '' -f "$AT_TMP/hostkey"
        printf 'HostKey %s\n' "$AT_TMP/hostkey" >> "$SSHD_CONFIG"
        # -G parses without requiring a privilege-separation directory on newer versions.
        # Older Linux versions may require /run/sshd for -T; the fixture check above always runs.
        if sshd -G -f "$SSHD_CONFIG" > "$AT_TMP/effective" 2>/dev/null \
            || sshd -T -f "$SSHD_CONFIG" > "$AT_TMP/effective" 2>/dev/null; then
            # OpenSSH 10.6 prints mixed-case directive names in sshd -G.
            grep -iqx 'kbdinteractiveauthentication no' "$AT_TMP/effective" || fail 'sshd still accepts interactive auth'
            grep -iqx 'usepam yes' "$AT_TMP/effective" || fail 'PAM sessions were disabled'
        fi
    fi
)

# Reload restored firewalls BEFORE restarting SSH; each backend failure must roll back.
(
    AT_DIR="$AT_TMP/restore"
    mkdir -p "$AT_DIR/source/etc/ufw" "$AT_DIR/source/etc/firewalld" "$AT_DIR/source/etc/nftables.d"
    printf 'ENABLED=yes\n' > "$AT_DIR/source/etc/ufw/ufw.conf"
    printf 'ALLOW 2222\n' > "$AT_DIR/source/etc/ufw/user.rules"
    printf '# fixture\n' > "$AT_DIR/source/etc/firewalld/firewalld.conf"
    printf '# fixture\n' > "$AT_DIR/source/etc/nftables.d/vps-tools-nftpf.nft"
    tar -czf "$AT_DIR/source.tar.gz" -C "$AT_DIR/source" etc/ufw etc/firewalld etc/nftables.d/vps-tools-nftpf.nft
    CONFIG_RESTORE_ROOT="$AT_DIR/target"
    config_backup_create() { echo "$AT_DIR/source.tar.gz"; }
    safety_resolve_pending() { return 0; }
    dns_rollback_commands() { :; }
    safety_arm() { echo arm >> "$AT_DIR/calls"; }
    safety_confirm() { echo confirm >> "$AT_DIR/calls"; }
    safety_rollback_now() { echo rollback >> "$AT_DIR/calls"; }
    svc_is_active() { [ "$1" = firewalld ]; }
    sshd() { [ "$AT_FAILURE" != syntax ]; }
    sshd_effective_ports() { echo 2222; }
    restart_ssh() { echo ssh >> "$AT_DIR/calls"; [ "$AT_FAILURE" != ssh ]; }
    ss() { [ "$AT_FAILURE" = listener ] || echo 'LISTEN 0 128 0.0.0.0:2222 0.0.0.0:*'; }
    ufw() {
        case "$1" in
            status) echo 'Status: active' ;;
            reload)
                echo ufw >> "$AT_DIR/calls"
                [ "$AT_FAILURE" != ufw ] || return 1
                cp "$CONFIG_RESTORE_ROOT/etc/ufw/user.rules" "$AT_DIR/live-ufw" ;;
            *) fail "unexpected ufw action $*" ;;
        esac
    }
    firewall-cmd() { echo firewalld >> "$AT_DIR/calls"; [ "$AT_FAILURE" != firewalld ]; }
    nft_reload_managed_tables() { echo nft >> "$AT_DIR/calls"; [ "$AT_FAILURE" != nft ]; }
    AT_FAILURE=none
    config_backup_restore "$AT_DIR/source.tar.gz" <<< RESTORE >/dev/null
    grep -qx 'ALLOW 2222' "$AT_DIR/live-ufw" || fail 'UFW runtime was not restored'
    awk '/^ufw$/ {u=NR} /^firewalld$/ {f=NR} /^ssh$/ {s=NR} END {exit !(u && f && s>u && s>f)}' "$AT_DIR/calls" \
        || fail 'SSH restarted before firewalls'
    grep -qx confirm "$AT_DIR/calls" || fail 'successful restore was not confirmed'
    for AT_FAILURE in syntax ufw firewalld nft ssh listener; do
        : > "$AT_DIR/calls"
        ! config_backup_restore "$AT_DIR/source.tar.gz" <<< RESTORE >/dev/null || fail "restore accepted $AT_FAILURE failure"
        grep -qx rollback "$AT_DIR/calls" || fail "no immediate rollback for $AT_FAILURE"
        ! grep -qx confirm "$AT_DIR/calls" || fail "failed $AT_FAILURE restore reached confirmation"
    done
)

# The selected archive and active safety snapshot survive retention, even at limit 1.
(
    VPS_DATA_DIR="$AT_TMP/retention"
    VPS_BACKUP_DIR="$VPS_DATA_DIR/backups"
    mkdir -p "$VPS_BACKUP_DIR" "$AT_TMP/retention-source/root"
    printf 'saved\n' > "$AT_TMP/retention-source/root/.vps-monitor"
    tar -czf "$VPS_BACKUP_DIR/20000101_manual.tar.gz" -C "$AT_TMP/retention-source" root/.vps-monitor
    CONFIG_RESTORE_ROOT="$AT_TMP/retention-target"
    config_backup_paths() { printf '%s/retention-source/root/.vps-monitor\n' "${AT_TMP#/}"; }
    config_restore_network() { return 0; }
    safety_resolve_pending() { return 0; }
    dns_rollback_commands() { :; }
    safety_arm() { SAFETY_SNAPSHOT=$(config_backup_create safety_test true); }
    safety_confirm() { :; }
    for AT_KEEP in 20 1; do
        export VPS_BACKUP_KEEP="$AT_KEEP"
        for ((AT_I=2; AT_I<=AT_KEEP; AT_I++)); do
            printf -v AT_NAME '200001%02d_manual.tar.gz' "$AT_I"
            cp "$VPS_BACKUP_DIR/20000101_manual.tar.gz" "$VPS_BACKUP_DIR/$AT_NAME"
        done
        config_backup_restore "$VPS_BACKUP_DIR/20000101_manual.tar.gz" <<< RESTORE >/dev/null
        grep -qx saved "$CONFIG_RESTORE_ROOT/root/.vps-monitor" || fail 'selected backup was not extracted'
        [ -f "$VPS_BACKUP_DIR/20000101_manual.tar.gz" ] || fail 'selected backup was pruned'
        [ -f "$SAFETY_SNAPSHOT" ] || fail 'active rollback snapshot was pruned'
    done
)

# Official directory archives, old flat archives and bare scripts share validation/atomic install.
(
    VPS_DATA_DIR="$AT_TMP/offline-data"
    VPS_VERSION_DIR="$VPS_DATA_DIR/versions"
    LOCAL_SCRIPT="$AT_TMP/offline-bin/vps-tools"
    LOCAL_BIN_DIR="$AT_TMP/offline-bin"
    self_install_shortcut() { :; }
    safety_resolve_pending() { return 0; }
    bash "$ROOT/build-offline-package.sh" --output "$AT_TMP/packages" >/dev/null
    self_offline_bundle_install "$AT_TMP/packages/vps-tools-offline-$APP_VERSION.tar.gz" >/dev/null
    cmp "$LOCAL_SCRIPT" "$ROOT/SSH-Hardening.sh" || fail 'official directory archive not installed'
    mkdir "$AT_TMP/flat"
    printf '#!/bin/bash\nAPP_VERSION="V3.13.14"\n' > "$AT_TMP/flat/SSH-Hardening.sh"
    at_pack() {
        printf '%s  SSH-Hardening.sh\n' "$(file_sha256 "$AT_TMP/flat/SSH-Hardening.sh")" > "$AT_TMP/flat/SSH-Hardening.sh.sha256"
        tar -czf "$AT_TMP/flat.tar.gz" -C "$AT_TMP/flat" SSH-Hardening.sh SSH-Hardening.sh.sha256
    }
    at_pack
    self_offline_bundle_install "$AT_TMP/flat.tar.gz" >/dev/null
    cmp "$LOCAL_SCRIPT" "$AT_TMP/flat/SSH-Hardening.sh" || fail 'legacy archive not installed'
    AT_BACKUP=$(find "$VPS_VERSION_DIR" -type f -name '*.sh' | head -1)
    cmp "$AT_BACKUP" "$ROOT/SSH-Hardening.sh" || fail 'previous installed version not backed up'
    cp "$LOCAL_SCRIPT" "$AT_TMP/original-installed"
    for AT_BAD in 'if broken' '#!/bin/bash'; do
        printf '%s\n' "$AT_BAD" > "$AT_TMP/flat/SSH-Hardening.sh"
        at_pack
        ! self_offline_bundle_install "$AT_TMP/flat.tar.gz" >/dev/null 2>&1 || fail 'invalid script archive accepted'
        cmp "$LOCAL_SCRIPT" "$AT_TMP/original-installed" || fail 'invalid archive modified installed version'
    done
    cp "$AT_TMP/original-installed" "$AT_TMP/flat/SSH-Hardening.sh"
    tar -czf "$AT_TMP/missing-hash.tar.gz" -C "$AT_TMP/flat" SSH-Hardening.sh
    ! self_offline_bundle_install "$AT_TMP/missing-hash.tar.gz" >/dev/null 2>&1 || fail 'missing checksum accepted'
    printf 'bad\n' > "$AT_TMP/flat/SSH-Hardening.sh.sha256"
    tar -czf "$AT_TMP/bad-hash.tar.gz" -C "$AT_TMP/flat" SSH-Hardening.sh SSH-Hardening.sh.sha256
    ! self_offline_bundle_install "$AT_TMP/bad-hash.tar.gz" >/dev/null 2>&1 || fail 'bad checksum accepted'
    mkdir "$AT_TMP/link-package"
    ln -s "$AT_TMP/original-installed" "$AT_TMP/link-package/SSH-Hardening.sh"
    tar -czf "$AT_TMP/link.tar.gz" -C "$AT_TMP/link-package" SSH-Hardening.sh
    ! self_offline_bundle_install "$AT_TMP/link.tar.gz" >/dev/null 2>&1 || fail 'archive symlink accepted'
    cp "$AT_TMP/original-installed" "$AT_TMP/next.sh"
    for AT_FAILURE in write rename signal; do
        (
            install() {
                if [ "$AT_FAILURE" = write ] || [ "$AT_FAILURE" = signal ]; then
                    printf '#!/bi' > "${!#}"
                    [ "$AT_FAILURE" != signal ] || sh -c 'kill -TERM "$PPID"'
                    return 1
                fi
                command install "$@"
            }
            mv() {
                [ "$AT_FAILURE" != rename ] || [ "${!#}" != "$LOCAL_SCRIPT" ] || return 1
                command mv "$@"
            }
            ! self_offline_bundle_install "$AT_TMP/next.sh" >/dev/null 2>&1 || fail "atomic $AT_FAILURE failure ignored"
        )
        cmp "$LOCAL_SCRIPT" "$AT_TMP/original-installed" || fail "$AT_FAILURE damaged installed script"
        [ -z "$(find "$LOCAL_BIN_DIR" -name '.vps-tools.update.*')" ] || fail 'atomic replacement left temporary file'
    done
    self_offline_bundle_install "$AT_TMP/next.sh" >/dev/null
    cmp "$LOCAL_SCRIPT" "$AT_TMP/next.sh" || fail 'bare script installation failed'
)

echo 'Audit SSH/DD, restore retention/runtime and offline installation tests passed.'
