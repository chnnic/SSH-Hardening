#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export VPS_TOOLS_TEST_MODE=1
# shellcheck source=/dev/null
source "$ROOT/SSH-Hardening.sh"

confirm_change_preview "test" "reject" <<< "n" >/dev/null 2>&1 && { echo "Preview accepted rejection" >&2; exit 1; }
confirm_change_preview "test" "accept" <<< "y" >/dev/null 2>&1 || { echo "Preview rejected confirmation" >&2; exit 1; }

# Reinstall must reject container environments and malformed downloads.
systemd-detect-virt() { echo lxc; }
reinstall_is_container || { echo "Container detection did not reject LXC" >&2; exit 1; }
# shellcheck disable=SC2329 # test stub used indirectly by download helpers
curl() {
    local OUT="" PREV="" arg
    for arg in "$@"; do [ "$PREV" = "-o" ] && OUT="$arg"; PREV="$arg"; done
    printf 'if broken\n' > "$OUT"
}
reinstall_download_engine "$TMP/broken-reinstall.sh" >/dev/null 2>&1 && {
    echo "Malformed reinstall engine passed validation" >&2
    exit 1
}

# The Docker installer must reject malformed downloaded scripts.
docker_download_installer "$TMP/broken-docker.sh" >/dev/null 2>&1 && {
    echo "Malformed Docker installer passed validation" >&2
    exit 1
}
docker() { [ "$1" = "inspect" ] && printf '<no value>\n'; }
[ -z "$(docker_inspect_label fake-id com.docker.compose.project)" ] || {
    echo "Missing Compose label was treated as a real value" >&2
    exit 1
}

[ "$(docker_compose_basename 'https://example.com/path/app.yml?token=1')" = "app.yml" ] || {
    echo "Compose basename parsing failed" >&2
    exit 1
}
[ "$(docker_compose_basename 'https://example.com/path/unknown')" = "compose.yaml" ] || {
    echo "Compose default filename parsing failed" >&2
    exit 1
}

# A broken sshd validation must restore the previous configuration.
SSHD_CONFIG="$TMP/sshd_config"
LAST_SSHD_BACKUP="$TMP/sshd_config.bak"
printf 'Port 2222\n' > "$SSHD_CONFIG"
printf 'Port 22\n' > "$LAST_SSHD_BACKUP"
sshd() { return 1; }
restart_ssh() { return 0; }
apply_and_restart >/dev/null 2>&1 && { echo "Expected SSH validation failure" >&2; exit 1; }
grep -qx 'Port 22' "$SSHD_CONFIG" || { echo "SSH rollback did not restore backup" >&2; exit 1; }

# A tar failure must not leave a partial backup archive.
VPS_DATA_DIR="$TMP/data"
VPS_BACKUP_DIR="$VPS_DATA_DIR/backups"
export VPS_AUDIT_LOG="$TMP/audit.log"
# shellcheck disable=SC2329 # test stub overrides the sourced function for config_backup_create
config_backup_paths() { printf 'tmp/does-not-exist-vps-tools-test\n'; }
config_backup_create injected_failure true >/dev/null 2>&1 && { echo "Expected backup failure" >&2; exit 1; }
if find "$VPS_BACKUP_DIR" -type f -name '*.tar.gz' 2>/dev/null | grep -q .; then
    echo "Partial backup archive was left behind" >&2
    exit 1
fi

# Retention must remove old archives after the configured limit.
mkdir -p "$TMP/source"
printf 'config\n' > "$TMP/source/value"
config_backup_paths() { printf '%s/source/value\n' "${TMP#/}"; }
export VPS_BACKUP_KEEP=2
config_backup_create one true >/dev/null
config_backup_create two true >/dev/null
config_backup_create three true >/dev/null
COUNT=$(find "$VPS_BACKUP_DIR" -type f -name '*.tar.gz' | wc -l | tr -d ' ')
[ "$COUNT" -eq 2 ] || { echo "Backup retention kept $COUNT archives instead of 2" >&2; exit 1; }

# Export/import helpers must validate paths and write archives to a caller-specified destination.
EXPORT_PATH="$TMP/exported-config.tar.gz"
config_export_archive "$EXPORT_PATH" test >/dev/null || { echo "Export helper failed" >&2; exit 1; }
[ -f "$EXPORT_PATH" ] || { echo "Export helper did not create archive" >&2; exit 1; }
config_import_archive() { [ "$1" = "$EXPORT_PATH" ]; }
config_import_archive "$EXPORT_PATH" >/dev/null || { echo "Import helper failed" >&2; exit 1; }

# Imported archives may contain only the explicit VPS Tools configuration allowlist.
mkdir -p "$TMP/archive-source/etc"
printf 'not allowed\n' > "$TMP/archive-source/etc/passwd"
tar -czf "$TMP/malicious-config.tar.gz" -C "$TMP/archive-source" etc/passwd
config_archive_validate "$TMP/malicious-config.tar.gz" >/dev/null 2>&1 && {
    echo "Config import accepted a path outside the allowlist" >&2
    exit 1
}
mkdir -p "$TMP/archive-source/root"
printf 'valid\n' > "$TMP/archive-source/root/.vps-monitor"
tar -czf "$TMP/valid-config.tar.gz" -C "$TMP/archive-source" root/.vps-monitor
config_archive_validate "$TMP/valid-config.tar.gz" >/dev/null \
    || { echo "Config import rejected an allowlisted path" >&2; exit 1; }
(
    export CONFIG_RESTORE_ROOT="$TMP/restored-root"
    config_archive_extract "$TMP/valid-config.tar.gz" >/dev/null
    grep -qx valid "$CONFIG_RESTORE_ROOT/root/.vps-monitor" \
        || { echo "Allowlisted config archive was not restored" >&2; exit 1; }
)

# Firewall installation must never enable UFW when the SSH allow rule failed.
(
    UFW_LOG="$TMP/ufw.log"
    print_header() { :; }
    info() { :; }
    error() { :; }
    pkg_install() { return 0; }
    safety_arm() { return 0; }
    safety_confirm() { :; }
    get_config() { echo 2222; }
    ufw() {
        printf '%s\n' "$*" >> "$UFW_LOG"
        [ "$1 $2" != "allow 2222/tcp" ]
    }
    fw_install ufw >/dev/null 2>&1 && { echo "UFW install succeeded after SSH allow failure" >&2; exit 1; }
    ! grep -q -- '--force enable' "$UFW_LOG" || { echo "UFW was enabled without its SSH rule" >&2; exit 1; }
)

# Atomic replacement must leave the destination untouched when staging fails.
(
    SOURCE="$TMP/update-source"
    DEST="$TMP/update-dest"
    printf 'new\n' > "$SOURCE"
    printf 'old\n' > "$DEST"
    install() { return 1; }
    ! self_atomic_replace "$SOURCE" "$DEST" || { echo "Atomic update ignored install failure" >&2; exit 1; }
    grep -qx old "$DEST" || { echo "Atomic update damaged the current script" >&2; exit 1; }
)

# Caddy startup failure must propagate instead of reporting success.
(
    CADDYFILE="$TMP/Caddyfile"
    : > "$CADDYFILE"
    info() { :; }
    error() { :; }
    svc_is_active() { return 1; }
    svc_start() { return 1; }
    caddy() { [ "$1" = validate ]; }
    ! caddy_reload_config >/dev/null 2>&1 || { echo "Caddy reload hid a startup failure" >&2; exit 1; }
)

# Fail2ban DEFAULT changes must not rewrite the same key in another jail.
(
    export F2B_JAIL_LOCAL="$TMP/jail.local"
    cat > "$F2B_JAIL_LOCAL" <<'EOF'
[DEFAULT]
bantime = 3600
[sshd]
bantime = 120
enabled = true
EOF
    fail2ban-client() { return 0; }
    f2b_set_param bantime 7200 >/dev/null
    [ "$(awk '/^\[DEFAULT\]/{s=1;next} /^\[/{s=0} s && /^bantime/{print $3}' "$F2B_JAIL_LOCAL")" = 7200 ] || exit 1
    [ "$(awk '/^\[sshd\]/{s=1;next} /^\[/{s=0} s && /^bantime/{print $3}' "$F2B_JAIL_LOCAL")" = 120 ] \
        || { echo "Fail2ban DEFAULT update changed sshd override" >&2; exit 1; }
)

# DDNS cron write errors must propagate.
(
    crontab() { return 1; }
    ! ddns_install_cron_job '* * * * * /root/ddns.sh' >/dev/null 2>&1 \
        || { echo "DDNS cron helper hid a write failure" >&2; exit 1; }
)
(
    CRONTAB_DATA="$TMP/ddns-cron-start"
    : > "$CRONTAB_DATA"
    crontab() {
        if [ "${1:-}" = -l ]; then cat "$CRONTAB_DATA"; elif [ "${1:-}" = - ]; then cat > "$CRONTAB_DATA"; else cp "$1" "$CRONTAB_DATA"; fi
    }
    ddns_start_cron_service() { return 1; }
    ! ddns_install_cron_job '* * * * * /root/ddns.sh # VPS_TOOLS_DDNS' >/dev/null 2>&1 \
        || { echo "DDNS cron helper accepted a stopped daemon" >&2; exit 1; }
    ! grep -Fq VPS_TOOLS_DDNS "$CRONTAB_DATA" || { echo "DDNS cron startup failure left a managed job" >&2; exit 1; }
)
(
    DDNS_SCRIPT="$TMP/ddns-status-script"
    : > "$DDNS_SCRIPT"
    crontab() { [ "${1:-}" = -l ] && printf '* * * * * %s %s\n' "$DDNS_SCRIPT" "$DDNS_CRON_MARKER"; }
    ddns_cron_service_running() { return 1; }
    [ "$(ddns_status)" = cron_stopped ] || { echo "DDNS status hid a stopped cron daemon" >&2; exit 1; }
)

# DDNS local configuration changes must be fully reversible, including root crontab.
(
    DDNS_TX_TEST="$TMP/ddns-transaction"
    mkdir -p "$DDNS_TX_TEST"
    DDNS_SCRIPT="$DDNS_TX_TEST/ddns.sh"
    DDNS_TOKEN_FILE="$DDNS_TX_TEST/cf-token"
    DDNS_HUAWEI_KEY_FILE="$DDNS_TX_TEST/huawei-keys"
    DDNS_ZONE_FILE="$DDNS_TX_TEST/zone"
    CRONTAB_DATA="$DDNS_TX_TEST/crontab"
    printf 'old-script\n' > "$DDNS_SCRIPT"
    printf 'old-token\n' > "$DDNS_TOKEN_FILE"
    printf 'old-keys\n' > "$DDNS_HUAWEI_KEY_FILE"
    printf 'old-zone\n' > "$DDNS_ZONE_FILE"
    printf '5 * * * * /usr/local/bin/unrelated\n' > "$CRONTAB_DATA"
    crontab() {
        if [ "${1:-}" = -l ]; then
            cat "$CRONTAB_DATA"
        elif [ "${1:-}" = - ]; then
            cat > "$CRONTAB_DATA"
        else
            cp "$1" "$CRONTAB_DATA"
        fi
    }
    ddns_install_tx_begin || { echo "DDNS transaction snapshot failed" >&2; exit 1; }
    printf 'new-script\n' > "$DDNS_SCRIPT"
    printf 'new-token\n' > "$DDNS_TOKEN_FILE"
    rm -f "$DDNS_HUAWEI_KEY_FILE"
    printf 'new-zone\n' > "$DDNS_ZONE_FILE"
    printf 'managed-cron\n' > "$CRONTAB_DATA"
    ddns_install_tx_restore || { echo "DDNS transaction rollback failed" >&2; exit 1; }
    grep -qx old-script "$DDNS_SCRIPT" || { echo "DDNS rollback did not restore the script" >&2; exit 1; }
    grep -qx old-token "$DDNS_TOKEN_FILE" || { echo "DDNS rollback did not restore the Cloudflare token" >&2; exit 1; }
    grep -qx old-keys "$DDNS_HUAWEI_KEY_FILE" || { echo "DDNS rollback did not restore Huawei credentials" >&2; exit 1; }
    grep -qx old-zone "$DDNS_ZONE_FILE" || { echo "DDNS rollback did not restore provider config" >&2; exit 1; }
    grep -Fq /usr/local/bin/unrelated "$CRONTAB_DATA" || { echo "DDNS rollback did not restore crontab" >&2; exit 1; }
)

# Failed provider test runs must restore the previously working local configuration.
(
    DDNS_TEST="$TMP/ddns-cloudflare-rollback"
    mkdir -p "$DDNS_TEST"
    DDNS_SCRIPT="$DDNS_TEST/ddns.sh"
    DDNS_TOKEN_FILE="$DDNS_TEST/cf-token"
    DDNS_HUAWEI_KEY_FILE="$DDNS_TEST/huawei-keys"
    DDNS_ZONE_FILE="$DDNS_TEST/zone"
    # shellcheck disable=SC2034 # consumed by the sourced DDNS installer
    DDNS_LOG="$DDNS_TEST/ddns.log"
    CRONTAB_DATA="$DDNS_TEST/crontab"
    printf 'old-script\n' > "$DDNS_SCRIPT"
    printf 'old-token\n' > "$DDNS_TOKEN_FILE"
    printf 'old-huawei\n' > "$DDNS_HUAWEI_KEY_FILE"
    printf 'PROVIDER=huawei\n' > "$DDNS_ZONE_FILE"
    printf '*/5 * * * * old-ddns\n' > "$CRONTAB_DATA"
    ddns_ensure_cron() { return 0; }
    ddns_start_cron_service() { return 0; }
    ddns_fetch_public_ip() { echo 198.51.100.10; }
    crontab() {
        if [ "${1:-}" = -l ]; then cat "$CRONTAB_DATA"; elif [ "${1:-}" = - ]; then cat > "$CRONTAB_DATA"; else cp "$1" "$CRONTAB_DATA"; fi
    }
    curl() {
        case "$*" in
            *'/zones?name=example.com'*) printf '%s\n' '{"success":true,"result":[{"id":"zone-id"}]}' ;;
            *'/dns_records?'*) printf '%s\n' '{"success":true,"result":[{"id":"record-id","type":"A","name":"home.example.com","content":"198.51.100.10"}]}' ;;
            *) return 1 ;;
        esac
    }
    bash() { [ "${1:-}" = -n ]; }
    ! ddns_install_cloudflare <<'EOF' >/dev/null 2>&1 || { echo "Cloudflare failed test run returned success" >&2; exit 1; }
example.com

home

token




EOF
    grep -qx old-script "$DDNS_SCRIPT" || { echo "Cloudflare failure did not restore the old script" >&2; exit 1; }
    grep -qx old-token "$DDNS_TOKEN_FILE" || { echo "Cloudflare failure did not restore the old token" >&2; exit 1; }
    grep -qx old-huawei "$DDNS_HUAWEI_KEY_FILE" || { echo "Cloudflare failure removed Huawei credentials too early" >&2; exit 1; }
    grep -qx 'PROVIDER=huawei' "$DDNS_ZONE_FILE" || { echo "Cloudflare failure did not restore provider config" >&2; exit 1; }
    grep -Fq old-ddns "$CRONTAB_DATA" || { echo "Cloudflare failure did not restore crontab" >&2; exit 1; }
)
(
    DDNS_TEST="$TMP/ddns-huawei-rollback"
    mkdir -p "$DDNS_TEST"
    DDNS_SCRIPT="$DDNS_TEST/ddns.sh"
    DDNS_TOKEN_FILE="$DDNS_TEST/cf-token"
    DDNS_HUAWEI_KEY_FILE="$DDNS_TEST/huawei-keys"
    DDNS_ZONE_FILE="$DDNS_TEST/zone"
    # shellcheck disable=SC2034 # consumed by the sourced DDNS installer
    DDNS_LOG="$DDNS_TEST/ddns.log"
    CRONTAB_DATA="$DDNS_TEST/crontab"
    printf 'old-script\n' > "$DDNS_SCRIPT"
    printf 'old-token\n' > "$DDNS_TOKEN_FILE"
    printf 'old-huawei\n' > "$DDNS_HUAWEI_KEY_FILE"
    printf 'PROVIDER=cloudflare\n' > "$DDNS_ZONE_FILE"
    printf '*/5 * * * * old-ddns\n' > "$CRONTAB_DATA"
    ddns_ensure_cron() { return 0; }
    ddns_start_cron_service() { return 0; }
    crontab() {
        if [ "${1:-}" = -l ]; then cat "$CRONTAB_DATA"; elif [ "${1:-}" = - ]; then cat > "$CRONTAB_DATA"; else cp "$1" "$CRONTAB_DATA"; fi
    }
    bash() { [ "${1:-}" = -n ]; }
    ! ddns_install_huawei <<'EOF' >/dev/null 2>&1 || { echo "Huawei failed test run returned success" >&2; exit 1; }
example.com


home

test-ak
test-sk



EOF
    grep -qx old-script "$DDNS_SCRIPT" || { echo "Huawei failure did not restore the old script" >&2; exit 1; }
    grep -qx old-token "$DDNS_TOKEN_FILE" || { echo "Huawei failure removed Cloudflare credentials too early" >&2; exit 1; }
    grep -qx old-huawei "$DDNS_HUAWEI_KEY_FILE" || { echo "Huawei failure did not restore AK/SK" >&2; exit 1; }
    grep -qx 'PROVIDER=cloudflare' "$DDNS_ZONE_FILE" || { echo "Huawei failure did not restore provider config" >&2; exit 1; }
    grep -Fq old-ddns "$CRONTAB_DATA" || { echo "Huawei failure did not restore crontab" >&2; exit 1; }
)

# PID-lock fallback must recover stale locks and return 75 for a live owner.
DDNS_LOCK_HELPER="$TMP/ddns-lock-helper.sh"
awk 'p{print} /^acquire_lock\(\) \{/{p=1; print; next} p && /^}$/{exit}' "$ROOT/SSH-Hardening.sh" > "$DDNS_LOCK_HELPER"
(
    # shellcheck source=/dev/null
    source "$DDNS_LOCK_HELPER"
    LOCK_FILE="$TMP/ddns-stale.lockfile"
    LOCK_DIR="$TMP/ddns-stale.lock"
    command() {
        if [ "${1:-}" = -v ] && [ "${2:-}" = flock ]; then return 1; fi
        builtin command "$@"
    }
    mkdir -p "$LOCK_DIR"
    printf '99999999\n' > "$LOCK_DIR/pid"
    acquire_lock || { echo "DDNS did not recover a stale PID lock" >&2; exit 1; }
    grep -qx "$$" "$LOCK_DIR/pid" || { echo "DDNS stale lock owner was not replaced" >&2; exit 1; }
)
(
    # shellcheck source=/dev/null
    source "$DDNS_LOCK_HELPER"
    # shellcheck disable=SC2034 # consumed by the extracted acquire_lock helper
    LOCK_FILE="$TMP/ddns-live.lockfile"
    LOCK_DIR="$TMP/ddns-live.lock"
    command() {
        if [ "${1:-}" = -v ] && [ "${2:-}" = flock ]; then return 1; fi
        builtin command "$@"
    }
    mkdir -p "$LOCK_DIR"
    printf '%s\n' "$$" > "$LOCK_DIR/pid"
    if acquire_lock; then
        echo "DDNS accepted a live PID lock" >&2
        exit 1
    else
        RC=$?
    fi
    [ "$RC" -eq 75 ] || { echo "DDNS live lock did not return 75" >&2; exit 1; }
)
(
    DDNS_SCRIPT="$TMP/ddns-running-script"
    DDNS_ZONE_FILE="$TMP/ddns-running-zone"
    cat > "$DDNS_SCRIPT" <<'EOF'
DOMAIN4="v4.example.com"
DOMAIN6=""
ENABLE_A="true"
ENABLE_AAAA="false"
EOF
    cat > "$DDNS_ZONE_FILE" <<'EOF'
DOMAIN=v4.example.com
DOMAIN4=v4.example.com
DOMAIN6=
ENABLE_A=true
ENABLE_AAAA=false
EOF
    bash() { return 75; }
    OUTPUT=$(ddns_run_now)
    grep -Fq '已有一次 DDNS 更新正在运行' <<< "$OUTPUT" || { echo "DDNS manual run hid lock contention" >&2; exit 1; }
)
(
    DDNS_SCRIPT="$TMP/ddns-dual-run-script"
    DDNS_ZONE_FILE="$TMP/ddns-dual-run-zone"
    DDNS_STATE_DIR="$TMP/ddns-dual-run-state"
    mkdir -p "$DDNS_STATE_DIR"
    cat > "$DDNS_SCRIPT" <<'EOF'
DOMAIN4="v4.example.com"
DOMAIN6="v6.example.com"
ENABLE_A="true"
ENABLE_AAAA="true"
EOF
    cat > "$DDNS_ZONE_FILE" <<'EOF'
DOMAIN=v4.example.com
DOMAIN4=v4.example.com
DOMAIN6=v6.example.com
ENABLE_A=true
ENABLE_AAAA=true
EOF
    bash() {
        # Fixed past timestamp keeps this mtime fixture portable across GNU/BSD/BusyBox.
        touch -t 200001010000 "$RUN_MARK"
        printf '2026-08-02 12:00:00|A|v4.example.com|unchanged|198.51.100.10|198.51.100.10\n' > "$DDNS_STATE_DIR/.cf_last_status_A"
        printf '2026-08-02 12:00:01|AAAA|v6.example.com|updated|2001:4860::1|2001:4860::2\n' > "$DDNS_STATE_DIR/.cf_last_status_AAAA"
    }
    OUTPUT=$(ddns_run_now)
    grep -Fq '本次 IPv4:' <<< "$OUTPUT" || { echo "DDNS manual dual-stack run hid IPv4 status" >&2; exit 1; }
    grep -Fq 'A v4.example.com 未变化 198.51.100.10' <<< "$OUTPUT" || { echo "DDNS manual dual-stack IPv4 result is wrong" >&2; exit 1; }
    grep -Fq '本次 IPv6:' <<< "$OUTPUT" || { echo "DDNS manual dual-stack run hid IPv6 status" >&2; exit 1; }
    grep -Fq 'AAAA v6.example.com 更新成功 2001:4860::1 → 2001:4860::2' <<< "$OUTPUT" || { echo "DDNS manual dual-stack IPv6 result is wrong" >&2; exit 1; }
)
(
    DDNS_SCRIPT="$TMP/ddns-mismatch-script"
    DDNS_ZONE_FILE="$TMP/ddns-mismatch-zone"
    cat > "$DDNS_SCRIPT" <<'EOF'
DOMAIN4=""
DOMAIN6="v6.example.com"
ENABLE_A="false"
ENABLE_AAAA="true"
EOF
    cat > "$DDNS_ZONE_FILE" <<'EOF'
DOMAIN=v4.example.com
DOMAIN4=v4.example.com
DOMAIN6=v6.example.com
ENABLE_A=true
ENABLE_AAAA=true
EOF
    bash() { echo "runtime should not execute" >&2; return 1; }
    ! ddns_run_now >/dev/null 2>&1 || { echo "DDNS manual run accepted stale runtime config" >&2; exit 1; }
)

# Viewing saved DDNS credentials masks them unless the user confirms, and checks tokens read-only.
(
    CF_SECRET="cfTokenAbcd0123456789MiddlePartWxyz"
    [ "$(ddns_secret_mask "$CF_SECRET")" = "cfTo…Wxyz（共 35 位）" ] || { echo "DDNS secret mask format is wrong" >&2; exit 1; }
    [ "$(ddns_secret_mask short-secret)" = "****（共 12 位）" ] || { echo "DDNS secret mask exposed a short value" >&2; exit 1; }
    DDNS_ZONE_FILE="$TMP/ddns-view-zone"
    DDNS_TOKEN_FILE="$TMP/ddns-view-token"
    DDNS_HUAWEI_KEY_FILE="$TMP/ddns-view-huawei"
    printf 'PROVIDER=cloudflare\nZONE=example.com\n' > "$DDNS_ZONE_FILE"
    printf '%s\n' "$CF_SECRET" > "$DDNS_TOKEN_FILE"
    chmod 600 "$DDNS_TOKEN_FILE"
    OUTPUT=$(ddns_show_credentials <<< "0" 2>&1)
    grep -Fq 'cfTo…Wxyz' <<< "$OUTPUT" || { echo "DDNS credential view hid the masked token" >&2; exit 1; }
    ! grep -Fq "$CF_SECRET" <<< "$OUTPUT" || { echo "DDNS credential view showed the token without confirmation" >&2; exit 1; }
    ! grep -Fq 'chmod 600' <<< "$OUTPUT" || { echo "DDNS credential view warned about a 600 file" >&2; exit 1; }
    OUTPUT=$(ddns_show_credentials <<< $'1\nn' 2>&1)
    ! grep -Fq "$CF_SECRET" <<< "$OUTPUT" || { echo "DDNS credential view ignored a declined reveal" >&2; exit 1; }
    OUTPUT=$(ddns_show_credentials <<< $'1\ny' 2>&1)
    grep -Fq "$CF_SECRET" <<< "$OUTPUT" || { echo "DDNS credential view did not reveal a confirmed token" >&2; exit 1; }
    chmod 644 "$DDNS_TOKEN_FILE"
    OUTPUT=$(ddns_show_credentials <<< "0" 2>&1)
    grep -Fq "chmod 600 $DDNS_TOKEN_FILE" <<< "$OUTPUT" || { echo "DDNS credential view hid a readable token file" >&2; exit 1; }

    CF_REPLY='{"success":true,"result":[{"id":"zone1"}]}'
    ddns_cf_curl() {
        [ "$1" = "$CF_SECRET" ] || return 1
        [[ "${*: -1}" = *"zones?name=example.com" ]] || return 1
        printf '%s' "$CF_REPLY"
    }
    [ "$(ddns_cf_token_check "$CF_SECRET" example.com)" = valid ] || { echo "DDNS token check rejected a valid token" >&2; exit 1; }
    CF_REPLY='{"success":true,"result":[]}'
    [ "$(ddns_cf_token_check "$CF_SECRET" example.com)" = zone_missing ] || { echo "DDNS token check missed an out-of-scope zone" >&2; exit 1; }
    CF_REPLY='{"success":false,"errors":[{"code":9109,"message":"Invalid access token"}]}'
    [ "$(ddns_cf_token_check "$CF_SECRET" example.com)" = invalid ] || { echo "DDNS token check accepted a revoked token" >&2; exit 1; }
    CF_REPLY='<html>bad gateway</html>'
    [ "$(ddns_cf_token_check "$CF_SECRET" example.com)" = unknown ] || { echo "DDNS token check misread a non-JSON reply" >&2; exit 1; }
    CF_REPLY='{"success":false,"errors":[{"code":9109}]}'
    OUTPUT=$(ddns_show_credentials <<< "2" 2>&1)
    grep -Fq 'Token 无效' <<< "$OUTPUT" || { echo "DDNS credential view hid an invalid token" >&2; exit 1; }

    printf 'PROVIDER=huawei\nZONE=example.com\n' > "$DDNS_ZONE_FILE"
    printf 'AK=HWAKID0123456789ABCD\nSK=HwSecretKey0123456789abcdefXYZ\n' > "$DDNS_HUAWEI_KEY_FILE"
    chmod 600 "$DDNS_HUAWEI_KEY_FILE"
    OUTPUT=$(ddns_show_credentials <<< "0" 2>&1)
    grep -Fq 'HWAK…ABCD' <<< "$OUTPUT" && grep -Fq 'HwSe…fXYZ' <<< "$OUTPUT" \
        || { echo "DDNS credential view hid the masked Huawei keys" >&2; exit 1; }
    ! grep -Fq 'HwSecretKey0123456789abcdefXYZ' <<< "$OUTPUT" || { echo "DDNS credential view showed the Huawei SK without confirmation" >&2; exit 1; }
    OUTPUT=$(ddns_show_credentials <<< $'1\ny' 2>&1)
    grep -Fq 'HwSecretKey0123456789abcdefXYZ' <<< "$OUTPUT" || { echo "DDNS credential view did not reveal confirmed Huawei keys" >&2; exit 1; }

    # A leftover config (DDNS not installed) still offers the view through menu option 8.
    ddns_status() { echo not_installed; }
    OUTPUT=$(ddns_menu <<< $'8\n0\n0' 2>&1)
    grep -Fq '查看已保存的凭据' <<< "$OUTPUT" && grep -Fq 'HWAK…ABCD' <<< "$OUTPUT" \
        || { echo "DDNS menu did not open the credential view" >&2; exit 1; }
)

# Pause and uninstall must preserve DDNS when crontab removal fails.
(
    DDNS_SCRIPT="$TMP/ddns-preserve.sh"
    DDNS_TOKEN_FILE="$TMP/ddns-preserve-token"
    DDNS_HUAWEI_KEY_FILE="$TMP/ddns-preserve-huawei"
    DDNS_ZONE_FILE="$TMP/ddns-preserve-zone"
    : > "$DDNS_SCRIPT"
    : > "$DDNS_TOKEN_FILE"
    : > "$DDNS_HUAWEI_KEY_FILE"
    : > "$DDNS_ZONE_FILE"
    ddns_remove_cron_job() { return 1; }
    ! ddns_pause >/dev/null 2>&1 || { echo "DDNS pause ignored crontab removal failure" >&2; exit 1; }
    ! ddns_uninstall <<< y >/dev/null 2>&1 || { echo "DDNS uninstall ignored crontab removal failure" >&2; exit 1; }
    [ -f "$DDNS_SCRIPT" ] && [ -f "$DDNS_TOKEN_FILE" ] && [ -f "$DDNS_HUAWEI_KEY_FILE" ] && [ -f "$DDNS_ZONE_FILE" ] \
        || { echo "DDNS uninstall deleted files after crontab failure" >&2; exit 1; }
)

# Cross-type Cloudflare records are deleted by default, while an explicit "n" keeps them.
(
    CF_DELETE_LOG="$TMP/cloudflare-delete.log"
    curl() {
        case "$*" in
            *" -X DELETE "*) printf '%s\n' "$*" >> "$CF_DELETE_LOG"; printf '%s\n' '{"success":true}' ;;
            *) printf '%s\n' '{"success":true,"result":[{"id":"stale-aaaa","type":"AAAA","name":"v4.example.com","content":"2001:db8::4"}]}' ;;
        esac
    }
    ddns_cf_cleanup_cross_record zone token AAAA v4.example.com "测试交叉记录" <<< "" >/dev/null
    grep -Fq '/dns_records/stale-aaaa' "$CF_DELETE_LOG" || { echo "DDNS default cross-type cleanup did not delete the selected record" >&2; exit 1; }
    : > "$CF_DELETE_LOG"
    ddns_cf_cleanup_cross_record zone token AAAA v4.example.com "测试交叉记录" <<< "n" >/dev/null
    [ ! -s "$CF_DELETE_LOG" ] || { echo "DDNS declined cross-type cleanup still deleted a record" >&2; exit 1; }
    ddns_cf_cleanup_cross_record zone token AAAA v4.example.com "测试交叉记录" <<< "y" >/dev/null
    grep -Fq '/dns_records/stale-aaaa' "$CF_DELETE_LOG" || { echo "DDNS confirmed cross-type cleanup did not delete the selected record" >&2; exit 1; }
)

# Swap deletion must stop before touching fstab/files when swapoff fails.
(
    print_header() { :; }
    menu_div() { :; }
    info() { :; }
    warn() { :; }
    error() { :; }
    SWAP_PROC_SWAPS="$TMP/proc-swaps-delete"
    printf 'Filename\tType\tSize\tUsed\tPriority\n/tmp/vps-tools-test.swap\tfile\t1024\t0\t-2\n' > "$SWAP_PROC_SWAPS"
    swapoff() { return 1; }
    ! swap_delete <<< $'1\ny' >/dev/null 2>&1 || { echo "Swap delete ignored swapoff failure" >&2; exit 1; }
)

# NTP enablement must report a timedatectl failure.
(
    print_header() { :; }
    info() { :; }
    error() { :; }
    sleep() { :; }
    timedatectl() { [ "${1:-}" = show ] && echo yes && return 0; return 1; }
    systemctl() {
        case "$1" in
            list-unit-files) echo 'systemd-timesyncd.service enabled'; return 0 ;;
            *) return 0 ;;
        esac
    }
    ! ts_enable_ntp >/dev/null 2>&1 || { echo "NTP enablement hid timedatectl failure" >&2; exit 1; }
)

# Multi-IP source switching must arm an exact route rollback and restore on verification failure.
(
    VPS_DATA_DIR="$TMP/ip-source-safety"
    mkdir -p "$VPS_DATA_DIR"
    audit_action() { :; }
    warn() { :; }
    nohup() { return 0; }
    ip_source_safety_arm 4 'default via 192.0.2.1 dev eth0 proto dhcp src 198.51.100.10 metric 100' >/dev/null
    grep -Fq 'ip -4 route replace default via 192.0.2.1 dev eth0 proto dhcp src 198.51.100.10 metric 100' "$SAFETY_SCRIPT" \
        || { echo "Multi-IP safety timer did not preserve the original route" >&2; exit 1; }
    cancel_safety_timer
)
(
    APPLIED=0
    RESTORED=0
    print_header() { :; }
    menu_div() { :; }
    menu_item() { :; }
    ui_prompt() { printf '%s' "$1"; }
    error() { :; }
    warn() { :; }
    confirm_change_preview() { return 0; }
    ip_source_default_iface() { echo eth0; }
    ip_source_default_route() { echo 'default via 192.0.2.1 dev eth0 proto dhcp src 198.51.100.10 metric 100'; }
    ip_source_addresses() { printf '%s\n' 198.51.100.10 198.51.100.11; }
    ip_source_current() { echo 198.51.100.10; }
    ip_source_safety_arm() { return 0; }
    ip_source_route_replace() { APPLIED=1; }
    ip_source_verify() { return 1; }
    ip_source_route_restore() { RESTORED=1; }
    cancel_safety_timer() { :; }
    ! ip_source_switch_family 4 <<< 2 >/dev/null 2>&1 \
        || { echo "Multi-IP switch accepted a failed HTTPS verification" >&2; exit 1; }
    [ "$APPLIED" -eq 1 ] || { echo "Multi-IP switch did not apply the selected route" >&2; exit 1; }
    [ "$RESTORED" -eq 1 ] || { echo "Multi-IP switch did not restore the route after verification failure" >&2; exit 1; }
)

# HTTPS synchronization must not set the clock without enough trusted responses.
(
    print_header() { :; }
    info() { :; }
    warn() { :; }
    error() { :; }
    # shellcheck disable=SC2329 # test stub used indirectly by ts_sync_https
    ts_https_fetch_epoch() { return 1; }
    ! ts_sync_https fallback >/dev/null 2>&1 || { echo "HTTPS time sync accepted zero valid sources" >&2; exit 1; }
)

# HTTPS scheduling must render, activate, replace, and remove a systemd timer safely.
(
    SCHEDULE_DIR="$TMP/https-systemd"
    mkdir -p "$SCHEDULE_DIR/data"
    VPS_DATA_DIR="$SCHEDULE_DIR/data"
    LOCAL_SCRIPT="$ROOT/SSH-Hardening.sh"
    TS_HTTPS_SERVICE_FILE="$SCHEDULE_DIR/vps-tools-https-time.service"
    TS_HTTPS_TIMER_FILE="$SCHEDULE_DIR/vps-tools-https-time.timer"
    TS_HTTPS_INTERVAL_FILE="$SCHEDULE_DIR/data/interval"
    TS_HTTPS_STATE_FILE="$SCHEDULE_DIR/data/state"
    TS_HTTPS_LOCK_FILE="$SCHEDULE_DIR/data/lock"
    SYSTEMCTL_LOG="$SCHEDULE_DIR/systemctl.log"
    systemd_available() { return 0; }
    systemctl() {
        printf '%s\n' "$*" >> "$SYSTEMCTL_LOG"
        [ "${1:-}" = is-active ] && return 0
        return 0
    }
    ts_https_scheduled_run() { return 0; }
    ts_https_schedule_enable 3 >/dev/null || { echo "HTTPS systemd schedule creation failed" >&2; exit 1; }
    grep -q '^OnUnitActiveSec=3h$' "$TS_HTTPS_TIMER_FILE" || { echo "HTTPS systemd interval is wrong" >&2; exit 1; }
    grep -Fq "ExecStart=$LOCAL_SCRIPT --https-time-sync-run" "$TS_HTTPS_SERVICE_FILE" || { echo "HTTPS systemd command is wrong" >&2; exit 1; }
    grep -q '^3$' "$TS_HTTPS_INTERVAL_FILE" || { echo "HTTPS systemd interval state is missing" >&2; exit 1; }
    [ "$(ts_https_schedule_backend)" = systemd ] || { echo "HTTPS systemd schedule status is wrong" >&2; exit 1; }
    ts_https_schedule_disable >/dev/null
    [ ! -e "$TS_HTTPS_TIMER_FILE" ] && [ ! -e "$TS_HTTPS_SERVICE_FILE" ] || { echo "HTTPS systemd schedule was not removed" >&2; exit 1; }
)

# Non-systemd systems must use root crontab without deleting unrelated entries.
(
    SCHEDULE_DIR="$TMP/https-cron"
    mkdir -p "$SCHEDULE_DIR/data"
    VPS_DATA_DIR="$SCHEDULE_DIR/data"
    LOCAL_SCRIPT="$ROOT/SSH-Hardening.sh"
    TS_HTTPS_SERVICE_FILE="$SCHEDULE_DIR/vps-tools-https-time.service"
    TS_HTTPS_TIMER_FILE="$SCHEDULE_DIR/vps-tools-https-time.timer"
    TS_HTTPS_INTERVAL_FILE="$SCHEDULE_DIR/data/interval"
    TS_HTTPS_STATE_FILE="$SCHEDULE_DIR/data/state"
    TS_HTTPS_LOCK_FILE="$SCHEDULE_DIR/data/lock"
    CRONTAB_DATA="$SCHEDULE_DIR/crontab"
    printf '5 4 * * * /usr/local/bin/unrelated\n' > "$CRONTAB_DATA"
    systemd_available() { return 1; }
    systemctl() { return 1; }
    crontab() {
        if [ "${1:-}" = -l ]; then
            cat "$CRONTAB_DATA"
        else
            cp "$1" "$CRONTAB_DATA"
        fi
    }
    ts_https_cron_daemon_enable() { return 0; }
    ts_https_scheduled_run() { return 0; }
    ts_https_schedule_enable 12 >/dev/null || { echo "HTTPS cron schedule creation failed" >&2; exit 1; }
    grep -Fq '17 */12 * * *' "$CRONTAB_DATA" || { echo "HTTPS cron interval is wrong" >&2; exit 1; }
    grep -Fq "$TS_HTTPS_CRON_MARKER" "$CRONTAB_DATA" || { echo "HTTPS cron marker is missing" >&2; exit 1; }
    grep -Fq '/usr/local/bin/unrelated' "$CRONTAB_DATA" || { echo "HTTPS cron replaced an unrelated entry" >&2; exit 1; }
    [ "$(ts_https_schedule_backend)" = cron ] || { echo "HTTPS cron schedule status is wrong" >&2; exit 1; }
    ts_https_schedule_disable >/dev/null
    ! grep -Fq "$TS_HTTPS_CRON_MARKER" "$CRONTAB_DATA" || { echo "HTTPS cron schedule was not removed" >&2; exit 1; }
    grep -Fq '/usr/local/bin/unrelated' "$CRONTAB_DATA" || { echo "HTTPS cron removal deleted an unrelated entry" >&2; exit 1; }
    ts_https_cron_daemon_enable() { return 1; }
    ! ts_https_schedule_enable_cron 6 >/dev/null 2>&1 || { echo "HTTPS cron accepted a stopped daemon" >&2; exit 1; }
    ! grep -Fq "$TS_HTTPS_CRON_MARKER" "$CRONTAB_DATA" || { echo "HTTPS cron daemon failure left a managed entry" >&2; exit 1; }
)

# Scheduled failures must be persisted for the status screen.
(
    VPS_DATA_DIR="$TMP/https-state"
    TS_HTTPS_STATE_FILE="$VPS_DATA_DIR/state"
    TS_HTTPS_LOCK_FILE="$VPS_DATA_DIR/lock"
    ts_sync_https() { return 1; }
    logger() { :; }
    ! ts_https_scheduled_run >/dev/null 2>&1 || { echo "HTTPS scheduled failure was hidden" >&2; exit 1; }
    grep -Fq $'\t失败\tHTTPS' "$TS_HTTPS_STATE_FILE" || { echo "HTTPS scheduled failure state is missing" >&2; exit 1; }
)

# Offline bundle creation must package a local script and offline install must place it at the target path.
LOCAL_SCRIPT="$TMP/local-script"
cat > "$LOCAL_SCRIPT" <<'EOF'
#!/bin/bash
APP_VERSION="V3.13.14"
echo offline
EOF
chmod 700 "$LOCAL_SCRIPT"
if ! self_offline_bundle_create >/dev/null; then
    echo "Offline bundle creation failed" >&2
    exit 1
fi
OFFLINE_BUNDLE=$(find "$VPS_DATA_DIR/offline" -type f -name '*.tar.gz' | head -1)
[ -f "$OFFLINE_BUNDLE" ] || { echo "Offline bundle was not created" >&2; exit 1; }
LOCAL_SCRIPT="$TMP/installed-script.sh"
LOCAL_BIN_DIR="$TMP/bin"
self_offline_bundle_install "$OFFLINE_BUNDLE" >/dev/null || { echo "Offline install failed" >&2; exit 1; }
[ -f "$LOCAL_SCRIPT" ] || { echo "Offline install did not place script" >&2; exit 1; }
[ "$(readlink "$LOCAL_BIN_DIR/v")" = "$LOCAL_SCRIPT" ] || { echo "Offline install did not create an isolated shortcut" >&2; exit 1; }

# Process-substitution descriptors are streams, not complete reusable script files.
if self_resolve_script_source /dev/fd/0 >/dev/null 2>&1; then
    echo "Installer accepted a process-substitution descriptor as a complete script" >&2
    exit 1
fi
BROKEN_LINK_TARGET="$TMP/removed-script.sh"
rm -f "$LOCAL_BIN_DIR/v"
ln -s "$BROKEN_LINK_TARGET" "$LOCAL_BIN_DIR/v"
self_install_shortcut v >/dev/null
[ "$(readlink "$LOCAL_BIN_DIR/v")" = "$LOCAL_SCRIPT" ] || { echo "Installer did not repair a dangling shortcut" >&2; exit 1; }
FOREIGN_SCRIPT="$TMP/foreign-command"
printf '#!/bin/sh\nexit 0\n' > "$FOREIGN_SCRIPT"
chmod +x "$FOREIGN_SCRIPT"
rm -f "$LOCAL_BIN_DIR/V"
ln -s "$FOREIGN_SCRIPT" "$LOCAL_BIN_DIR/V"
self_install_shortcut V >/dev/null
[ "$(readlink "$LOCAL_BIN_DIR/V")" = "$FOREIGN_SCRIPT" ] || { echo "Installer overwrote a foreign shortcut" >&2; exit 1; }

# The real updater must reject a mismatched checksum without replacing the local script.
LOCAL_SCRIPT="$TMP/local-script"
export SCRIPT_URL="mock://script"
CHECKSUM_URL="mock://checksum"
printf 'original\n' > "$LOCAL_SCRIPT"
curl() {
    local URL="" OUT="" PREV=""
    for arg in "$@"; do
        [ "$PREV" = "-o" ] && OUT="$arg"
        case "$arg" in mock://*) URL="$arg" ;; esac
        PREV="$arg"
    done
    if [ "$URL" = "$CHECKSUM_URL" ]; then
        printf '%064d  SSH-Hardening.sh\n' 0 > "$OUT"
    else
        cp "$ROOT/SSH-Hardening.sh" "$OUT"
    fi
}
self_update >/dev/null 2>&1
grep -qx 'original' "$LOCAL_SCRIPT" || { echo "Updater replaced script after checksum mismatch" >&2; exit 1; }

# Post-update tc reconciliation must execute the newly installed script, not a function from the old process.
TC_STATE_FILE="$TMP/update-tc.state"
LOCAL_SCRIPT="$TMP/newly-installed-vps-tools"
UPDATE_TC_MARKER="$TMP/update-tc.marker"
export UPDATE_TC_MARKER
printf 'DEV=eth0\nRATE=2200\nBURST_KB=2200\nFORCE=0\n' > "$TC_STATE_FILE"
cat > "$LOCAL_SCRIPT" <<'EOF'
#!/bin/bash
[ "${1:-}" = "--bbr-reconcile-tc" ] || exit 1
[ "${VPS_TOOLS_TEST_MODE:-}" = 0 ] || exit 1
[ "${BBR_TUNE_TEST_MODE:-}" = 0 ] || exit 1
: > "$UPDATE_TC_MARKER"
EOF
chmod +x "$LOCAL_SCRIPT"
self_reconcile_tc_after_update >/dev/null \
    || { echo "Updater could not invoke the new tc reconciliation endpoint" >&2; exit 1; }
[ -f "$UPDATE_TC_MARKER" ] \
    || { echo "Updater reconciled tc through the old process" >&2; exit 1; }

# Changing Port must disable unmanaged Port lines; Port is cumulative in sshd.
(
    CFG="$TMP/sshd-port-dup"
    printf 'Include /etc/ssh/sshd_config.d/*.conf\nPort 22\n  port 2200\nPasswordAuthentication yes\nMatch User backup\n    PasswordAuthentication no\n' > "$CFG"
    set_config_file "$CFG" Port 2222
    sshd_comment_unmanaged_directive "$CFG" Port
    [ "$(grep -cE '^[[:space:]]*[Pp]ort[[:space:]]' "$CFG")" -eq 1 ] \
        || { echo "Old Port lines stayed active after port change" >&2; exit 1; }
    grep -qx 'Port 2222' "$CFG" || { echo "Managed Port line missing" >&2; exit 1; }
    grep -qx '    PasswordAuthentication no' "$CFG" || { echo "Match block was modified" >&2; exit 1; }
)

# Socket-activated sshd (Ubuntu 22.10+) must reload the generator and restart ssh.socket.
(
    unset -f restart_ssh
    eval "$(sed -n '/^restart_ssh() {/,/^}/p' "$ROOT/src/lib/core.sh")"
    CALLS="$TMP/systemctl-calls"
    : > "$CALLS"
    systemd_available() { return 0; }
    systemctl() { echo "$*" >> "$CALLS"; return 0; }
    restart_ssh || { echo "Socket-activated SSH restart failed" >&2; exit 1; }
    grep -qx 'daemon-reload' "$CALLS" && grep -qx 'restart ssh.socket' "$CALLS" \
        || { echo "restart_ssh ignored ssh.socket activation" >&2; exit 1; }
)

# Arming a new rollback must not orphan or silently cancel a pending one.
(
    warn() { :; }; error() { :; }; info() { :; }; audit_action() { :; }
    SAFETY_SCRIPT="$TMP/pending-rollback.sh"
    printf 'sleep 30\n' > "$SAFETY_SCRIPT"
    bash "$SAFETY_SCRIPT" &
    SAFETY_PID=$!
    ! safety_resolve_pending <<< "n" >/dev/null 2>&1 \
        || { echo "Pending rollback was replaced without confirmation" >&2; exit 1; }
    kill -0 "$SAFETY_PID" 2>/dev/null || { echo "Pending rollback was cancelled without confirmation" >&2; exit 1; }
    ! ip_source_safety_arm 4 'default via 192.0.2.1 dev eth0' <<< "n" >/dev/null 2>&1 \
        || { echo "IP source switch cancelled a pending rollback" >&2; exit 1; }
    kill -0 "$SAFETY_PID" 2>/dev/null || { echo "IP source switch killed a pending rollback" >&2; exit 1; }
    safety_resolve_pending <<< "y" >/dev/null 2>&1 || { echo "Confirmed rollback still blocked new changes" >&2; exit 1; }
    [ -z "$SAFETY_PID" ] || { echo "Confirmed rollback was not cleared" >&2; exit 1; }
)

# The rollback script must be self-contained and never reload the full nftables.conf.
(
    VPS_DATA_DIR="$TMP/rollback-script"
    mkdir -p "$VPS_DATA_DIR"
    eval "$(sed -n '/^restart_ssh() {/,/^}/p' "$ROOT/src/lib/core.sh")"
    warn() { :; }; audit_action() { :; }
    config_backup_create() { echo "$TMP/snap.tar.gz"; }
    nohup() { return 0; }
    safety_arm ssh_port >/dev/null
    bash -n "$SAFETY_SCRIPT" || { echo "Rollback script has a syntax error" >&2; exit 1; }
    grep -q '^restart_ssh ()' "$SAFETY_SCRIPT" && grep -q 'rc-service sshd restart' "$SAFETY_SCRIPT" \
        || { echo "Rollback script cannot restart sshd on OpenRC" >&2; exit 1; }
    ! grep -q 'nft -f /etc/nftables.conf' "$SAFETY_SCRIPT" \
        || { echo "Rollback script reloads the full nftables ruleset" >&2; exit 1; }
    grep -q "nft_reload_managed_tables '$NFT_MANAGED_FILE'" "$SAFETY_SCRIPT" \
        || { echo "Rollback script does not restore managed nft tables" >&2; exit 1; }
    cancel_safety_timer
)

# Fail2ban must protect the real SSH port and follow port changes.
(
    F2B_JAIL_LOCAL="$TMP/jail.local"
    info() { :; }; warn() { :; }; error() { :; }
    f2b_status() { echo not_installed; }
    get_config() { echo 2222; }
    [ "$(f2b_ssh_port_value)" = 2222 ] || { echo "Fail2ban jail ignored the custom SSH port" >&2; exit 1; }
    printf '[DEFAULT]\nbantime = 3600\n\n[sshd]\nenabled = true\nport     = ssh\n' > "$F2B_JAIL_LOCAL"
    f2b_sync_ssh_port 22 2222
    [ "$(f2b_section_value sshd port)" = 2222 ] || { echo "Fail2ban port was not synced" >&2; exit 1; }
    printf '[sshd]\nport = 22,8022\n' > "$F2B_JAIL_LOCAL"
    f2b_sync_ssh_port 22 2222
    [ "$(f2b_section_value sshd port)" = "22,8022" ] || { echo "Custom fail2ban ports were overwritten" >&2; exit 1; }
)

# Pasted keys are validated and deduplicated one line at a time.
(
    command -v ssh-keygen >/dev/null 2>&1 || exit 0
    AUTH_KEYS="$TMP/keys/authorized_keys"
    print_header() { :; }; menu_div() { :; }; info() { :; }; warn() { :; }; error() { :; }
    ssh-keygen -q -t ed25519 -N '' -C one -f "$TMP/k1" && ssh-keygen -q -t ed25519 -N '' -C two -f "$TMP/k2"
    mkdir -p "$TMP/keys"
    printf '%s' "$(cat "$TMP/k1.pub")" > "$AUTH_KEYS"
    printf '\n%s\r\n\n%s\n' "$(cat "$TMP/k1.pub")" "$(cat "$TMP/k2.pub")" | add_key >/dev/null
    [ "$(ssh_key_count)" -eq 2 ] || { echo "add_key skipped a new key next to an existing one" >&2; exit 1; }
    printf '%s\nroot@vps:~# junk\n' "$(cat "$TMP/k1.pub" | sed 's/one/three/')" | add_key >/dev/null
    ! grep -q junk "$AUTH_KEYS" || { echo "add_key wrote a non-key line" >&2; exit 1; }
    [ "$(wc -l < "$AUTH_KEYS")" -eq 2 ] || { echo "add_key wrote a partial batch" >&2; exit 1; }
)

# Public keys: ECDSA/FIDO and option-prefixed lines are real keys; comments are not.
(
    AUTH_KEYS="$TMP/keytypes/authorized_keys"
    mkdir -p "$TMP/keytypes"
    printf '%s\n' '# ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICommented old' \
        'ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTY= ecdsa-user' \
        'sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAA fido-user' \
        'no-port-forwarding,command="echo hi" ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC= restricted' > "$AUTH_KEYS"
    [ "$(ssh_key_count)" = 3 ] || { echo "Key counter missed ECDSA/FIDO/option-prefixed keys" >&2; exit 1; }
    [ "$(ssh_pubkey_entries | awk -F '\t' '$4 == 1 {print $2}')" = ssh-rsa ] \
        || { echo "Option-prefixed key was not flagged" >&2; exit 1; }
)

# Appending keys must not glue the new key onto a last line without a newline.
(
    AUTH_KEYS="$TMP/append/authorized_keys"
    mkdir -p "$TMP/append"
    printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOld' > "$AUTH_KEYS"
    ssh_auth_keys_append 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINew new' || { echo "Key append failed" >&2; exit 1; }
    [ "$(ssh_key_count)" = 2 ] && [ "$(wc -l < "$AUTH_KEYS" | tr -d ' ')" = 2 ] \
        || { echo "Appended key was glued onto the previous line" >&2; exit 1; }
    [ "$(ls -ld "$AUTH_KEYS" | cut -c1-10)" = "-rw-------" ] || { echo "authorized_keys lost mode 600" >&2; exit 1; }
)

# generate_key must use the newline-safe append.
(
    command -v ssh-keygen >/dev/null 2>&1 || exit 0
    AUTH_KEYS="$TMP/genkey/authorized_keys"
    mkdir -p "$TMP/genkey"
    print_header() { :; }; menu_div() { :; }; menu_item() { :; }; menu_pair() { :; }
    info() { :; }; warn() { :; }; error() { :; }; audit_action() { :; }
    printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOld' > "$AUTH_KEYS"
    printf '1\ngen\ny\n' | generate_key >/dev/null 2>&1
    [ "$(ssh_key_count)" = 2 ] || { echo "generate_key glued the new key onto the last line" >&2; exit 1; }
)

# Deleting the last key without password login, or the key of this session, needs DELETE and the rollback timer.
(
    AUTH_KEYS="$TMP/delkey/authorized_keys"
    mkdir -p "$TMP/delkey"
    ARMED="$TMP/delkey/armed"
    print_header() { :; }; menu_div() { :; }; menu_pair() { :; }; info() { :; }; warn() { :; }; error() { :; }
    audit_action() { :; }
    get_config() { case "$1" in PasswordAuthentication) echo no ;; PermitRootLogin) echo prohibit-password ;; esac; }
    ssh_current_session_fingerprint() { return 1; }
    safety_arm() { echo armed >> "$ARMED"; }
    safety_confirm() { :; }
    printf '%s\n' 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOnly only' > "$AUTH_KEYS"
    printf '1\ny\n' | delete_key >/dev/null 2>&1
    [ "$(ssh_key_count)" = 1 ] || { echo "Last key was deleted without the DELETE confirmation" >&2; exit 1; }
    printf '1\nDELETE\n' | delete_key >/dev/null 2>&1
    [ "$(ssh_key_count)" = 0 ] && [ -s "$ARMED" ] || { echo "Confirmed last-key deletion did not run under the rollback timer" >&2; exit 1; }

    : > "$ARMED"
    printf '%s\n' '# keep me' 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOne one' \
        'command="x" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITwo two' > "$AUTH_KEYS"
    printf '1\ny\n' | delete_key >/dev/null 2>&1
    grep -qx '# keep me' "$AUTH_KEYS" && grep -q 'ITwo two' "$AUTH_KEYS" && ! grep -q 'IOne' "$AUTH_KEYS" \
        || { echo "delete_key removed the wrong lines" >&2; exit 1; }
    ssh_current_session_fingerprint() { ssh_pubkey_fingerprint ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITwo; }
    command -v ssh-keygen >/dev/null 2>&1 || exit 0
    if [ -n "$(ssh_pubkey_fingerprint ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITwo)" ]; then
        printf '1\ny\n' | delete_key >/dev/null 2>&1
        [ "$(ssh_key_count)" = 1 ] || { echo "Current session key was deleted without DELETE" >&2; exit 1; }
    fi
)

# A rollback that already started must finish and be reported as rolled back, never as cancelled.
(
    warn() { :; }; error() { :; }; info() { :; }; audit_action() { :; }
    SAFETY_SCRIPT="$TMP/firing-rollback.sh"
    {
        safety_rollback_prologue "$SAFETY_SCRIPT"
        printf 'sleep 2\n: > %q\n' "$TMP/rollback-finished"
    } > "$SAFETY_SCRIPT"
    bash "$SAFETY_SCRIPT" 0 &
    SAFETY_PID=$!
    for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "${SAFETY_SCRIPT}.fired" ] && break; sleep 0.2; done
    if safety_confirm <<< "y" >/dev/null 2>&1; then
        echo "Confirmation after the rollback started was reported as a cancel" >&2; exit 1
    fi
    [ -e "$TMP/rollback-finished" ] || { echo "Cancelling interrupted a running rollback" >&2; exit 1; }
    [ -z "$SAFETY_PID" ] || { echo "Fired rollback was not cleared" >&2; exit 1; }
)

# change_port must not sync Fail2ban or close the old port when the rollback already ran.
(
    CALLS="$TMP/change-port-calls"
    : > "$CALLS"
    SSHD_CONFIG="$TMP/change-port-sshd_config"
    printf 'Port 22\n' > "$SSHD_CONFIG"
    print_header() { :; }; menu_div() { :; }; info() { :; }; warn() { :; }; error() { :; }; audit_action() { :; }
    get_config() { echo 22; }
    backup_config() { :; }; set_config_file() { :; }; sshd_comment_unmanaged_directive() { :; }
    confirm_file_diff() { return 0; }; sshd() { return 0; }; firewall_allow_port() { :; }
    apply_and_restart() { return 0; }; ssh_port_report_listeners() { :; }
    safety_arm() {
        SAFETY_SCRIPT="$TMP/expired-rollback.sh"
        : > "${SAFETY_SCRIPT}.fired"
        true & SAFETY_PID=$!
        wait "$SAFETY_PID"
    }
    f2b_sync_ssh_port() { echo f2b >> "$CALLS"; }
    ufw() { echo "ufw $*" >> "$CALLS"; }
    if printf '2222\ny\ny\n' | change_port >/dev/null 2>&1; then
        echo "change_port reported success after the rollback ran" >&2; exit 1
    fi
    [ ! -s "$CALLS" ] || { echo "change_port acted on an already rolled-back port change: $(cat "$CALLS")" >&2; exit 1; }
)

# Disabling IPv6 is refused over an IPv6 SSH session, and the rollback restores runtime IPv6 state.
(
    print_header() { :; }; warn() { :; }; error() { :; }; info() { :; }
    APPLIED="$TMP/v6-applied"
    ip_apply_v6_state() { echo "$1" > "$APPLIED"; }
    safety_arm() { :; }; safety_confirm() { :; }; confirm_change_preview() { return 0; }
    ip() { echo 'default via 192.0.2.1 dev eth0'; }
    SSH_CONNECTION='2001:db8::10 50000 2001:db8::1 22'
    if printf 'y\n' | ip_disable_v6 >/dev/null 2>&1; then echo "IPv6 disable over IPv6 SSH succeeded" >&2; exit 1; fi
    [ ! -e "$APPLIED" ] || { echo "IPv6 was disabled over an IPv6 SSH session" >&2; exit 1; }
    ip() { :; }
    SSH_CONNECTION='198.51.100.10 50000 192.0.2.10 22'
    if printf 'y\n' | ip_disable_v6 >/dev/null 2>&1; then echo "IPv6 disable without IPv4 route succeeded" >&2; exit 1; fi
    [ ! -e "$APPLIED" ] || { echo "IPv6 was disabled without an IPv4 default route" >&2; exit 1; }
)
(
    VPS_DATA_DIR="$TMP/v6-rollback"
    mkdir -p "$VPS_DATA_DIR"
    warn() { :; }; audit_action() { :; }
    config_backup_create() { echo "$TMP/snap.tar.gz"; }
    nohup() { return 0; }
    sysctl() { [ "$1" = -n ] && echo 0; }
    safety_arm disable_v6 >/dev/null
    grep -qx 'sysctl -w net.ipv6.conf.all.disable_ipv6=0 >/dev/null 2>&1 || true' "$SAFETY_SCRIPT" \
        || { echo "Rollback does not restore runtime disable_ipv6" >&2; exit 1; }
    bash -n "$SAFETY_SCRIPT" || { echo "Rollback script has a syntax error" >&2; exit 1; }
    SAFETY_PID="" SAFETY_SCRIPT=""
)

# DD reinstall must pass every supported key, not only the first line.
(
    AUTH_KEYS="$TMP/reinstall/authorized_keys"
    mkdir -p "$TMP/reinstall"
    reinstall_bilingual_info() { :; }; reinstall_bilingual_warn() { :; }
    get_config() { echo 2222; }
    printf '%s\n' 'command="x" ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC= panel' \
        'ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTY= mine' \
        'sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAA fido' > "$AUTH_KEYS"
    reinstall_collect_auth_args <<< "y" >/dev/null 2>&1 || { echo "Reinstall rejected confirmed keys" >&2; exit 1; }
    ARGS=" ${REINSTALL_AUTH_ARGS[*]} "
    case "$ARGS" in *"--ssh-key ecdsa-sha2-nistp256 "*) ;; *) echo "Reinstall missed the login key: $ARGS" >&2; exit 1 ;; esac
    case "$ARGS" in *"--ssh-key ssh-rsa "*) echo "Reinstall expanded a restricted key: $ARGS" >&2; exit 1 ;; esac
    case "$ARGS" in *sk-ssh*|*--password*) echo "Reinstall passed an unsupported key or a password: $ARGS" >&2; exit 1 ;; esac
    if reinstall_collect_auth_args <<< "n" >/dev/null 2>&1; then echo "Reinstall continued without key confirmation" >&2; exit 1; fi
)

# Exporting to a directory writes a file inside it and never changes the directory mode.
(
    info() { :; }; error() { :; }; audit_action() { :; }
    mkdir -p "$TMP/export-dir"
    chmod 1777 "$TMP/export-dir"
    OUT=$(config_export_archive "$TMP/export-dir" dirtest) || { echo "Export to a directory failed" >&2; exit 1; }
    [ "$(ls -ld "$TMP/export-dir" | cut -c1-10)" = "drwxrwxrwt" ] || { echo "Export changed the directory mode" >&2; exit 1; }
    [ -f "$OUT" ] && [ "$(dirname "$OUT")" = "$TMP/export-dir" ] || { echo "Export did not create a file in the directory" >&2; exit 1; }
)

# Firewall removal must never delete SSH allow rules from INPUT.
! grep -q 'iptables -D INPUT -p tcp --dport' "$ROOT/SSH-Hardening.sh" \
    || { echo "Firewall uninstall still deletes SSH ACCEPT rules" >&2; exit 1; }

# Forwarding rules must not capture the SSH port; kernel forwarding is per family and RA-safe.
(
    error() { :; }; warn() { :; }; info() { :; }; audit_action() { :; }
    sshd_effective_ports() { echo 22; }
    SSH_CONNECTION='198.51.100.10 50000 192.0.2.10 22222'
    if nft_reject_ssh_port 10000 60000 >/dev/null 2>&1; then echo "Port range over the session SSH port was accepted" >&2; exit 1; fi
    if nft_reject_ssh_port 22 22 >/dev/null 2>&1; then echo "Forwarding the configured SSH port was accepted" >&2; exit 1; fi
    nft_reject_ssh_port 8080 8090 >/dev/null 2>&1 || { echo "Unrelated port range was rejected" >&2; exit 1; }

    NFT_PROC_SYS="$TMP/procsys"
    NFT_SYSCTL_FILE="$TMP/sysctl.d/99-vps-nftpf-forward.conf"
    mkdir -p "$NFT_PROC_SYS/net/ipv4" "$NFT_PROC_SYS/net/ipv6/conf/all" "$NFT_PROC_SYS/net/ipv6/conf/eth0"
    echo 0 > "$NFT_PROC_SYS/net/ipv4/ip_forward"
    echo 0 > "$NFT_PROC_SYS/net/ipv6/conf/all/forwarding"
    echo 1 > "$NFT_PROC_SYS/net/ipv6/conf/eth0/accept_ra"
    ip() { echo 'default via fe80::1 dev eth0 proto ra metric 1024 expires 1790sec pref medium'; }
    confirm_change_preview() { return 1; }
    if nft_prepare_ip_forward ipv6 >/dev/null 2>&1; then echo "Declined forwarding preview still succeeded" >&2; exit 1; fi
    [ "$(cat "$NFT_PROC_SYS/net/ipv6/conf/all/forwarding")" = 0 ] || { echo "IPv6 forwarding changed without confirmation" >&2; exit 1; }
    confirm_change_preview() { return 0; }
    nft_prepare_ip_forward ipv4 >/dev/null 2>&1 || { echo "IPv4 forwarding failed" >&2; exit 1; }
    [ "$(cat "$NFT_PROC_SYS/net/ipv6/conf/all/forwarding")" = 0 ] || { echo "IPv4 rule enabled IPv6 forwarding" >&2; exit 1; }
    nft_prepare_ip_forward ipv6 >/dev/null 2>&1 || { echo "IPv6 forwarding failed" >&2; exit 1; }
    [ "$(cat "$NFT_PROC_SYS/net/ipv6/conf/eth0/accept_ra")" = 2 ] && [ "$(cat "$NFT_PROC_SYS/net/ipv6/conf/all/forwarding")" = 1 ] \
        || { echo "IPv6 forwarding was enabled without accept_ra=2 on the RA interface" >&2; exit 1; }
    grep -qx 'net/ipv6/conf/eth0/accept_ra = 2' "$NFT_SYSCTL_FILE" && grep -qx 'net.ipv4.ip_forward = 1' "$NFT_SYSCTL_FILE" \
        || { echo "Forwarding settings were not persisted" >&2; exit 1; }
)

# NFT forwarding hands conntrack tuning to the BBR module once rules are applied.
(
    info() { :; }; warn() { :; }
    NFT_STATE_DIR="$TMP/ct-nft"
    NFT_RULES_FILE="$NFT_STATE_DIR/rules.db"
    NFT_MANAGED_FILE="$TMP/ct-nft-managed/vps-tools-nftpf.nft"
    NFT_CONFIG_FILE="$TMP/ct-nft-main.conf"
    mkdir -p "$NFT_STATE_DIR"
    printf '1|ipv4||10080|10080|ip|192.0.2.10|192.0.2.10|80|80|single\n' > "$NFT_RULES_FILE"
    nft() { return 0; }
    nft_generate_config() { echo 'table ip nftpf_nat {}'; }
    nft_main_config_prepare() { return 0; }
    systemd_available() { return 1; }
    bbr_conntrack_tune() { echo "tune:$*" >> "$TMP/ct-calls"; }
    nft_write_and_apply >/dev/null || { echo "NFT apply stub failed" >&2; exit 1; }
    grep -qx 'tune:auto' "$TMP/ct-calls" || { echo "NFT forwarding did not tune conntrack" >&2; exit 1; }
    rm -f "$TMP/ct-calls"
    : > "$NFT_RULES_FILE"
    nft_write_and_apply >/dev/null || { echo "NFT apply stub failed without rules" >&2; exit 1; }
    [ ! -e "$TMP/ct-calls" ] || { echo "NFT tuned conntrack without any forwarding rule" >&2; exit 1; }
)

# Rollback removes config files that appeared after the snapshot, and never runs on an unreadable snapshot.
(
    FAKE="$TMP/fake-root"
    mkdir -p "$FAKE/etc/ssh/sshd_config.d"
    printf 'old\n' > "$FAKE/etc/ssh/sshd_config.d/10-old.conf"
    tar -czf "$TMP/cleanup-snap.tar.gz" -C "$FAKE" etc/ssh/sshd_config.d
    mkdir -p "$FAKE/etc/systemd/resolved.conf.d" "$FAKE/etc/sysctl.d"
    printf 'PasswordAuthentication no\n' > "$FAKE/etc/ssh/sshd_config.d/99-new.conf"
    printf '[Resolve]\nFallbackDNS=\n' > "$FAKE/etc/systemd/resolved.conf.d/99-vps-tools.conf"
    printf 'precedence ::ffff:0:0/96 100\n' > "$FAKE/etc/gai.conf"
    printf 'keep\n' > "$FAKE/etc/sysctl.d/50-user.conf"
    if safety_rollback_cleanup "$TMP/missing-snap.tar.gz" "$FAKE" 2>/dev/null; then
        echo "Rollback cleanup ran without a readable snapshot" >&2; exit 1
    fi
    [ -f "$FAKE/etc/ssh/sshd_config.d/99-new.conf" ] || { echo "Cleanup deleted files without a snapshot" >&2; exit 1; }
    safety_rollback_cleanup "$TMP/cleanup-snap.tar.gz" "$FAKE" || { echo "Rollback cleanup failed" >&2; exit 1; }
    [ -f "$FAKE/etc/ssh/sshd_config.d/10-old.conf" ] || { echo "Cleanup removed a snapshotted file" >&2; exit 1; }
    [ ! -e "$FAKE/etc/ssh/sshd_config.d/99-new.conf" ] && [ ! -e "$FAKE/etc/systemd/resolved.conf.d/99-vps-tools.conf" ] \
        && [ ! -e "$FAKE/etc/gai.conf" ] || { echo "Rollback left new drop-in files active" >&2; exit 1; }
    [ -f "$FAKE/etc/sysctl.d/50-user.conf" ] || { echo "Cleanup touched an unmanaged file" >&2; exit 1; }
)

# The rollback script reloads an active ufw, runs cleanup and caller-specific undo commands.
(
    VPS_DATA_DIR="$TMP/rollback-v4"
    mkdir -p "$VPS_DATA_DIR"
    warn() { :; }; audit_action() { :; }
    config_backup_create() { echo "$TMP/snap.tar.gz"; }
    nohup() { return 0; }
    ufw() { [ "$1" = status ] && echo 'Status: active'; }
    safety_arm dns 'resolvconf -d vps-tools >/dev/null 2>&1 || true' >/dev/null
    bash -n "$SAFETY_SCRIPT" || { echo "Rollback script has a syntax error" >&2; exit 1; }
    grep -q 'ufw reload' "$SAFETY_SCRIPT" || { echo "Rollback does not reload an active ufw" >&2; exit 1; }
    grep -q "^safety_rollback_cleanup '$TMP/snap.tar.gz' /" "$SAFETY_SCRIPT" || { echo "Rollback does not remove new files" >&2; exit 1; }
    grep -qx 'resolvconf -d vps-tools >/dev/null 2>&1 || true' "$SAFETY_SCRIPT" || { echo "Rollback dropped the extra undo command" >&2; exit 1; }
    SAFETY_PID="" SAFETY_SCRIPT=""
)

# A failed change rolls back immediately instead of leaving a timer that later clobbers other edits.
(
    warn() { :; }; error() { :; }; info() { :; }; audit_action() { :; }
    SAFETY_SCRIPT="$TMP/now-rollback.sh"
    {
        printf '#!/bin/bash\n'
        safety_rollback_prologue "$SAFETY_SCRIPT"
        printf ': > %q\n' "$TMP/restored-now"
    } > "$SAFETY_SCRIPT"
    bash "$SAFETY_SCRIPT" &
    SAFETY_PID=$!
    TIMER=$SAFETY_PID
    sleep 0.3
    safety_rollback_now
    [ -e "$TMP/restored-now" ] || { echo "Immediate rollback did not restore" >&2; exit 1; }
    ! kill -0 "$TIMER" 2>/dev/null || { echo "Immediate rollback left the 180s timer running" >&2; exit 1; }
    [ -z "$SAFETY_PID" ] && [ ! -e "$SAFETY_SCRIPT" ] || { echo "Immediate rollback did not clear its state" >&2; exit 1; }
)

# SSH failures (unwritable sshd_config, bad syntax, restart failure) roll back now and never report success.
(
    CALLS="$TMP/ssh-fail-calls"
    SSHD_CONFIG="$TMP/ssh-fail/sshd_config"
    mkdir -p "$TMP/ssh-fail"
    print_header() { :; }; menu_div() { :; }; menu_item() { :; }; menu_pair() { :; }; info() { :; }; warn() { :; }; error() { :; }
    audit_action() { echo "audit $2 $1" >> "$CALLS"; }
    get_config() { echo 22; }; ssh_key_count() { echo 1; }
    backup_config() { :; }; set_config_file() { :; }; sshd_comment_unmanaged_directive() { :; }
    confirm_file_diff() { return 0; }; firewall_allow_port() { :; }; ssh_port_report_listeners() { :; }
    safety_arm() { SAFETY_PID=1; }
    safety_rollback_now() { echo rollback-now >> "$CALLS"; SAFETY_PID=""; }
    safety_confirm() { echo confirm >> "$CALLS"; }

    : > "$CALLS"; printf 'Port 22\n' > "$SSHD_CONFIG"
    cp() { return 1; }
    if printf '2222\n' | change_port >/dev/null 2>&1; then echo "change_port succeeded with an unwritable sshd_config" >&2; exit 1; fi
    unset -f cp
    grep -qx rollback-now "$CALLS" && ! grep -q 'audit SUCCESS' "$CALLS" \
        || { echo "Unwritable sshd_config was not rolled back or was reported as success" >&2; exit 1; }

    : > "$CALLS"
    sshd() { return 1; }
    if printf '2222\n' | change_port >/dev/null 2>&1; then echo "change_port succeeded with bad syntax" >&2; exit 1; fi
    grep -qx rollback-now "$CALLS" || { echo "Syntax failure left the rollback timer pending" >&2; exit 1; }

    : > "$CALLS"
    sshd() { return 0; }; apply_and_restart() { return 1; }
    if printf '2222\n' | change_port >/dev/null 2>&1; then echo "change_port succeeded after restart failure" >&2; exit 1; fi
    grep -qx rollback-now "$CALLS" || { echo "Restart failure left the rollback timer pending" >&2; exit 1; }

    : > "$CALLS"
    printf '1\n' | set_login_mode >/dev/null 2>&1 || true
    grep -qx rollback-now "$CALLS" && ! grep -qx confirm "$CALLS" \
        || { echo "Login mode failure left the rollback timer pending" >&2; exit 1; }
)

# DNS rollback restores NetworkManager and systemd-resolved runtime settings, not only files.
(
    svc_is_active() { return 0; }
    default_iface() { echo eth0; }
    dns_systemd_resolved_linked() { return 0; }
    nmcli() {
        case "$*" in
            "-g NAME connection show --active") echo 'Wired 1' ;;
            "-g ipv4.ignore-auto-dns,ipv4.dns,ipv6.ignore-auto-dns,ipv6.dns connection show Wired 1") printf 'no\n\nno\n\n' ;;
        esac
    }
    resolvectl() {
        case "$1" in
            dns) echo 'Link 2 (eth0): 10.0.0.53 10.0.0.54' ;;
            domain) echo 'Link 2 (eth0): example.internal' ;;
        esac
    }
    resolvconf() { :; }
    OUT=$(dns_rollback_commands /etc/resolv.conf)
    printf '%s\n' "$OUT" | grep -qx "nmcli connection modify Wired\\\\ 1 ipv4.ignore-auto-dns no ipv4.dns '' ipv6.ignore-auto-dns no ipv6.dns '' >/dev/null 2>&1 || true" \
        || { echo "DNS rollback does not restore NetworkManager DNS: $OUT" >&2; exit 1; }
    printf '%s\n' "$OUT" | grep -qx 'resolvectl dns eth0 10.0.0.53 10.0.0.54 >/dev/null 2>&1 || true' \
        && printf '%s\n' "$OUT" | grep -qx 'resolvectl domain eth0 example.internal >/dev/null 2>&1 || true' \
        || { echo "DNS rollback does not restore systemd-resolved link DNS: $OUT" >&2; exit 1; }
    printf '%s\n' "$OUT" | grep -qx 'resolvconf -d vps-tools >/dev/null 2>&1 || true' \
        || { echo "DNS rollback does not drop the resolvconf record" >&2; exit 1; }
)

# Exiting with 00 or self-updating while a rollback is pending must ask first.
(
    MARK="$TMP/exit-confirm"
    SAFETY_PID=12345
    safety_confirm() { echo asked > "$MARK"; SAFETY_PID=""; }
    safe_clear() { :; }; warn() { :; }
    menu_read CH 'x' <<< "00" >/dev/null 2>&1
) || true
[ -s "$TMP/exit-confirm" ] || { echo "00 exit skipped the pending rollback confirmation" >&2; exit 1; }
(
    print_header() { :; }
    safety_resolve_pending() { return 1; }
    curl() { echo "download attempted" > "$TMP/update-download"; return 1; }
    if self_update >/dev/null 2>&1; then echo "self_update ran with an unconfirmed rollback" >&2; exit 1; fi
    [ ! -e "$TMP/update-download" ] || { echo "self_update downloaded before resolving the pending rollback" >&2; exit 1; }
)

# Caddyfile replacements keep a readable mode for User=caddy, and errors never go to a fixed /tmp path.
(
    CADDYFILE="$TMP/caddy/Caddyfile"
    mkdir -p "$TMP/caddy"
    printf 'example.com {\n}\n' > "$CADDYFILE"
    chmod 644 "$CADDYFILE"
    error() { :; }
    caddy() { return 0; }
    caddy_append_safe 'b.example.com {
}' || { echo "Caddy append failed" >&2; exit 1; }
    [ "$(ls -l "$CADDYFILE" | cut -c1-10)" = "-rw-r--r--" ] || { echo "Caddyfile lost its 644 mode after an edit" >&2; exit 1; }
    caddy() { echo 'bad directive' >&2; return 1; }
    if caddy_append_safe 'c.example.com {' >/dev/null 2>&1; then echo "Invalid Caddy block was accepted" >&2; exit 1; fi
    [ "$CADDY_VALIDATE_ERR" = 'bad directive' ] || { echo "Caddy validation error was not captured" >&2; exit 1; }
)
! grep -q '/tmp/caddy_err' "$ROOT/SSH-Hardening.sh" || { echo "Caddy still writes errors to a fixed /tmp path" >&2; exit 1; }

# Ubuntu's relative resolv.conf link restores; links escaping the allowlist are still rejected.
(
    mkdir -p "$TMP/rel-src/etc"
    ln -s ../run/systemd/resolve/stub-resolv.conf "$TMP/rel-src/etc/resolv.conf"
    tar -czf "$TMP/rel-link.tar.gz" -C "$TMP/rel-src" etc/resolv.conf
    export CONFIG_RESTORE_ROOT="$TMP/rel-restore"
    error() { :; }; warn() { :; }; info() { :; }
    config_archive_extract "$TMP/rel-link.tar.gz" >/dev/null 2>&1 \
        || { echo "Ubuntu relative resolv.conf link was rejected" >&2; exit 1; }
    [ "$(readlink "$CONFIG_RESTORE_ROOT/etc/resolv.conf")" = ../run/systemd/resolve/stub-resolv.conf ] \
        || { echo "Relative resolv.conf link was not restored" >&2; exit 1; }
    mkdir -p "$TMP/bad-src/etc/ssh"
    ln -s ../../root/.ssh/authorized_keys "$TMP/bad-src/etc/ssh/sshd_config"
    tar -czf "$TMP/bad-link.tar.gz" -C "$TMP/bad-src" etc/ssh/sshd_config
    if config_archive_extract "$TMP/bad-link.tar.gz" >/dev/null 2>&1; then echo "Relative link outside the allowlist was accepted" >&2; exit 1; fi
    if config_link_normalize etc ../../../x >/dev/null; then echo "Link above the root was normalized" >&2; exit 1; fi
)

# DDNS credentials go to curl through stdin, never through argv.
(
    curl() { printf '%s\n' "$*" > "$TMP/curl-argv"; cat > "$TMP/curl-stdin"; }
    ddns_cf_curl 'cf-SECRET' -s 'https://api.cloudflare.com/client/v4/zones?name=x' >/dev/null
    ! grep -q 'SECRET' "$TMP/curl-argv" && grep -qx 'header = "Authorization: Bearer cf-SECRET"' "$TMP/curl-stdin" \
        || { echo "Cloudflare token was exposed in curl arguments" >&2; exit 1; }
    ddns_tg_curl '123:BOT-SECRET' sendMessage -fsS --data-urlencode 'text=hi' >/dev/null
    ! grep -q 'SECRET' "$TMP/curl-argv" && grep -qx 'url = "https://api.telegram.org/bot123:BOT-SECRET/sendMessage"' "$TMP/curl-stdin" \
        || { echo "Telegram bot token was exposed in curl arguments" >&2; exit 1; }
)
! grep -qE '\-H "Authorization: Bearer|api\.telegram\.org/bot\$\{' "$ROOT/SSH-Hardening.sh" \
    || { echo "A curl call still puts credentials on the command line" >&2; exit 1; }

# Ubuntu mirrors use ubuntu-ports on non-x86, and an update without usable indexes is not success.
(
    dpkg() { echo arm64; }
    [ "$(mirror_ubuntu_arch_url https://mirrors.aliyun.com/ubuntu)" = https://mirrors.aliyun.com/ubuntu-ports ] \
        && [ "$(mirror_ubuntu_arch_url http://archive.ubuntu.com/ubuntu)" = http://ports.ubuntu.com/ubuntu-ports ] \
        || { echo "arm64 Ubuntu mirror did not switch to ubuntu-ports" >&2; exit 1; }
    dpkg() { echo amd64; }
    [ "$(mirror_ubuntu_arch_url https://mirrors.aliyun.com/ubuntu)" = https://mirrors.aliyun.com/ubuntu ] \
        || { echo "amd64 Ubuntu mirror was rewritten" >&2; exit 1; }
    apt-cache() { printf 'coreutils:\n  Installed: 9.4-3\n  Candidate: (none)\n'; }
    if mirror_apt_index_usable; then echo "Missing package candidates counted as a usable mirror" >&2; exit 1; fi
    apt-cache() { printf 'coreutils:\n  Installed: 9.4-3\n  Candidate: 9.4-3\n'; }
    mirror_apt_index_usable || { echo "Usable mirror was rejected" >&2; exit 1; }
)

# fstab edits never glue onto a last line without a newline; swappiness persists to its own sysctl.d file.
(
    SWAP_FSTAB="$TMP/fstab"
    printf 'UUID=abc / ext4 defaults 0 1\nUUID=def /boot ext4 defaults 0 2' > "$SWAP_FSTAB"
    swap_fstab_update add /swapfile || { echo "fstab add failed" >&2; exit 1; }
    grep -qx 'UUID=def /boot ext4 defaults 0 2' "$SWAP_FSTAB" && grep -qx '/swapfile none swap sw 0 0' "$SWAP_FSTAB" \
        || { echo "fstab swap line was glued onto the previous entry" >&2; exit 1; }
    swap_fstab_update remove /swapfile || { echo "fstab remove failed" >&2; exit 1; }
    ! grep -q swapfile "$SWAP_FSTAB" && grep -qx 'UUID=def /boot ext4 defaults 0 2' "$SWAP_FSTAB" \
        || { echo "fstab remove damaged other entries" >&2; exit 1; }

    SWAP_SYSCTL_CONF="$TMP/sysctl.conf"
    SWAP_SYSCTL_DROPIN="$TMP/sysctl.d/99-vps-swappiness.conf"
    printf '#vm.swappiness=10\n  vm.swappiness = 60\n' > "$SWAP_SYSCTL_CONF"
    swap_persist_swappiness 30 || { echo "swappiness persistence failed" >&2; exit 1; }
    grep -qx 'vm.swappiness = 30' "$SWAP_SYSCTL_DROPIN" || { echo "swappiness drop-in was not written" >&2; exit 1; }
    grep -qx '#vm.swappiness=10' "$SWAP_SYSCTL_CONF" && grep -qx 'vm.swappiness = 30' "$SWAP_SYSCTL_CONF" \
        && ! grep -q '= 60' "$SWAP_SYSCTL_CONF" || { echo "sysctl.conf kept a conflicting swappiness line" >&2; exit 1; }
)

# Fail2ban whitelists loopback and the current SSH client, keeping existing ignoreip entries.
(
    F2B_JAIL_LOCAL="$TMP/f2b-ignore/jail.local"
    mkdir -p "$TMP/f2b-ignore"
    printf '[DEFAULT]\nignoreip = 10.0.0.0/8 127.0.0.1/8\n' > "$F2B_JAIL_LOCAL"
    SSH_CONNECTION='203.0.113.9 50000 192.0.2.1 22'
    [ "$(f2b_ignoreip_value)" = '127.0.0.1/8 ::1 10.0.0.0/8 203.0.113.9' ] \
        || { echo "Fail2ban ignoreip misses the SSH client: $(f2b_ignoreip_value)" >&2; exit 1; }
)
! grep -q 'fail2ban-server -xf start &' "$ROOT/SSH-Hardening.sh" || { echo "Fail2ban install still starts an unmanaged server" >&2; exit 1; }

# A distro-installed Fail2ban without jail.local still follows the new SSH port.
(
    F2B_JAIL_LOCAL="$TMP/f2b-missing/jail.local"
    mkdir -p "$TMP/f2b-missing"
    info() { :; }; warn() { :; }; error() { :; }
    fail2ban-client() { return 0; }
    f2b_status() { echo stopped; }
    f2b_sync_ssh_port 22 2222 || { echo "Port sync failed without jail.local" >&2; exit 1; }
    [ "$(f2b_section_value sshd port)" = 2222 ] || { echo "Fail2ban kept watching port 22 after an SSH port change" >&2; exit 1; }
)

# ufw blocks go to the top of the rule list; firewall helpers open every SSH port.
(
    LOG="$TMP/ufw-calls"
    : > "$LOG"
    print_header() { :; }; info() { :; }; warn() { :; }; error() { :; }; audit_action() { :; }
    ufw() { echo "$*" >> "$LOG"; }
    ufw_block_ip <<< '198.51.100.7' >/dev/null
    grep -qx 'prepend deny from 198.51.100.7 to any' "$LOG" || { echo "ufw deny was appended after allow rules: $(cat "$LOG")" >&2; exit 1; }
    : > "$LOG"
    sshd_effective_ports() { printf '22\n2222\n'; }
    SSH_CONNECTION='203.0.113.9 50000 192.0.2.1 52222'
    fw_allow_ssh_ports ufw || { echo "SSH port allow failed" >&2; exit 1; }
    ssh_protected_ports() { :; }
    if fw_allow_ssh_ports ufw 2>/dev/null; then echo "Empty SSH port list counted as allowed" >&2; exit 1; fi
    unset -f ssh_protected_ports
    eval "$(sed -n '/^ssh_protected_ports() {/,/^}/p' "$ROOT/src/lib/core.sh")"
    [ "$(LC_ALL=C sort "$LOG" | paste -sd, -)" = 'allow 22/tcp,allow 2222/tcp,allow 52222/tcp' ] \
        || { echo "Firewall did not open every SSH port: $(paste -sd, "$LOG")" >&2; exit 1; }
)

# NFT: only this tool's DNAT is masqueraded, access control only drops new connections, listen IPs are validated.
(
    error() { :; }
    NFT_STATE_DIR="$TMP/nft-render"; NFT_RULES_FILE="$NFT_STATE_DIR/rules.db"; NFT_ACCESS_FILE="$NFT_STATE_DIR/access.conf"
    mkdir -p "$NFT_STATE_DIR"
    printf '1|ipv4||10080|10080|ip|192.0.2.10|192.0.2.10|80|80|single\n' > "$NFT_RULES_FILE"
    printf 'mode=whitelist\nentry=ipv4|203.0.113.0/24\n' > "$NFT_ACCESS_FILE"
    OUT=$(nft_generate_config)
    grep -q "th dport 10080 ct mark set ct mark or $NFT_DNAT_MARK dnat to 192.0.2.10:80" <<< "$OUT" \
        || { echo "DNAT rule does not mark its connections" >&2; exit 1; }
    ! grep -qE 'ct status dnat masquerade$' <<< "$OUT" && grep -q "ct mark and $NFT_DNAT_MARK == $NFT_DNAT_MARK masquerade" <<< "$OUT" \
        || { echo "Postrouting masquerades every DNAT connection (Docker loses client IPs)" >&2; exit 1; }
    grep -q 'th dport 10080 ct state new ip saddr != @sources drop' <<< "$OUT" || { echo "Whitelist also drops reply traffic" >&2; exit 1; }
    for BAD in 10.0.0.256 host.example.com ::ffff:192.0.2.1; do
        if nft_validate_listen_ip "$BAD"; then echo "Invalid listen IP accepted: $BAD" >&2; exit 1; fi
    done
    nft_validate_listen_ip 192.0.2.5 && nft_validate_listen_ip 2001:db8::5 && nft_validate_listen_ip '' \
        || { echo "Valid listen IP rejected" >&2; exit 1; }
    getent() { printf '::ffff:192.0.2.1 STREAM v4only.example\n'; }
    if nft_resolve_domain v4only.example ipv6 >/dev/null; then echo "IPv4-mapped address used as IPv6 target" >&2; exit 1; fi
)

# gai.conf: single-space rules count, failed writes roll back, IPv6 egress is not reported as success.
(
    printf 'precedence ::ffff:0:0/96 100\n' > "$TMP/gai-single.conf"
    ip_gai_prefers_v4 "$TMP/gai-single.conf" || { echo "Single-space IPv4 precedence shown as IPv6 default" >&2; exit 1; }
    CALLS="$TMP/gai-calls"
    : > "$CALLS"
    print_header() { :; }; error() { :; }; warn() { echo "warn $*" >> "$CALLS"; }; info() { echo "info $*" >> "$CALLS"; }
    confirm_change_preview() { return 0; }; safety_arm() { :; }; safety_confirm() { :; }
    safety_rollback_now() { echo rollback-now >> "$CALLS"; }
    audit_action() { echo "audit $2" >> "$CALLS"; }
    ip_gai_supported() { return 0; }
    IP_GAI_CONF="$TMP/missing-dir/gai.conf"
    if ip_prefer_v4 >/dev/null 2>&1; then echo "IPv4 preference reported success after a failed write" >&2; exit 1; fi
    grep -qx rollback-now "$CALLS" && ! grep -qx 'audit SUCCESS' "$CALLS" \
        || { echo "Failed gai.conf write was not rolled back" >&2; exit 1; }
    : > "$CALLS"
    IP_GAI_CONF="$TMP/gai.conf"
    curl() { echo 2001:db8::123; }
    ip_prefer_v4 >/dev/null 2>&1 || { echo "IPv4 preference failed" >&2; exit 1; }
    ip_gai_prefers_v4 "$IP_GAI_CONF" || { echo "IPv4 preference rule not written" >&2; exit 1; }
    ! grep -q 'IPv4 优先已生效' "$CALLS" && grep -q '出口仍是 IPv6' "$CALLS" \
        || { echo "IPv6 egress was reported as IPv4 preference success" >&2; exit 1; }
)

# DDNS: an existing record follows the configured proxy/TTL even when the IP is unchanged.
(
    info() { :; }; error() { :; }
    PATCHES="$TMP/cf-patches"
    : > "$PATCHES"
    ddns_cf_curl() { printf '%s\n' "$*" >> "$PATCHES"; printf '{"success":true}'; }
    REC='{"success":true,"result":[{"id":"r1","proxied":false,"ttl":60}]}'
    ddns_cf_record_sync_settings zone tok r1 "$REC" 60 false || { echo "Matching settings failed" >&2; exit 1; }
    [ ! -s "$PATCHES" ] || { echo "Matching settings were patched" >&2; exit 1; }
    ddns_cf_record_sync_settings zone tok r1 "$REC" 60 true || { echo "Proxy sync failed" >&2; exit 1; }
    grep -q -- '-X PATCH' "$PATCHES" && grep -q '"proxied":true' "$PATCHES" \
        || { echo "Enabling the proxy did not update the existing record" >&2; exit 1; }
    : > "$PATCHES"
    ddns_cf_record_sync_settings zone tok r1 '{"success":true,"result":[{"id":"r1","proxied":true,"ttl":1}]}' 60 true
    [ ! -s "$PATCHES" ] || { echo "Proxied record with automatic TTL was patched every time" >&2; exit 1; }
)

# Generated Cloudflare updater: API errors are not "missing", private IPv4 is rejected, settings sync works.
(
    TEMPLATE="$TMP/cf-template.sh"
    awk "/<< 'DDNS_INNER'/{f=1;next} /^DDNS_INNER\$/{f=0} f" "$ROOT/src/modules/ddns.sh" > "$TEMPLATE"
    eval "$(awk '/^cf_record_info\(\) \{/,/^}/' "$TEMPLATE")"
    eval "$(awk '/^valid_ipv4\(\) \{/,/^}/' "$TEMPLATE")"
    eval "$(awk '/^sync_record_settings\(\) \{/,/^}/' "$TEMPLATE")"
    [ "$(printf '{"success":false,"errors":[{"code":9109}]}' | cf_record_info A a.example.com)" = 'QUERY_FAILED|' ] \
        || { echo "Cloudflare API failure was reported as a missing record" >&2; exit 1; }
    if valid_ipv4 10.0.0.5; then echo "Private IPv4 accepted for DDNS" >&2; exit 1; fi
    valid_ipv4 8.8.8.8 || { echo "Public IPv4 rejected" >&2; exit 1; }
    LOG_FILE="$TMP/cf-runtime.log"; PROXIED=true; TTL=60; ZONE_ID=z; API_TOKEN=t
    cf_curl() { printf '%s\n' "$*" >> "$TMP/cf-runtime-calls"; printf '{"success":true}'; }
    sync_record_settings A a.example.com r1 '{"result":{"proxied":false,"ttl":60}}'
    grep -q -- '-X PATCH' "$TMP/cf-runtime-calls" && grep -q '已同步代理/TTL' "$LOG_FILE" \
        || { echo "Generated updater does not sync proxy/TTL when the IP is unchanged" >&2; exit 1; }
)

# DDNS cron is enabled at boot on OpenRC, not only started.
(
    CALLS="$TMP/cron-svc-calls"
    : > "$CALLS"
    DDNS_INITD_DIR="$TMP/initd"
    mkdir -p "$DDNS_INITD_DIR"; : > "$DDNS_INITD_DIR/crond"
    systemd_available() { return 1; }
    rc-update() { echo "rc-update $*" >> "$CALLS"; }
    rc-service() { echo "rc-service $*" >> "$CALLS"; }
    service() { return 1; }
    ddns_cron_service_running() { return 0; }
    ddns_start_cron_service
    grep -qx 'rc-update add crond default' "$CALLS" || { echo "crond was started but not enabled at boot" >&2; exit 1; }
)

# Monitoring: cron gets a full PATH, never installs without a runnable local script, SSH state uses real listeners.
(
    error() { :; }; warn() { :; }; info() { :; }
    [[ "$(monitor_alert_cron_command)" = PATH=/usr/local/sbin:*/usr/sbin:*' --monitor-alert '* ]] \
        || { echo "Monitor cron command lacks /usr/sbin in PATH" >&2; exit 1; }
    monitor_alert_ensure_python() { return 0; }
    self_script_valid() { return 1; }
    self_resolve_script_source() { :; }
    self_install() { return 1; }
    crontab() { echo "crontab $*" >> "$TMP/mon-crontab"; }
    if monitor_alert_install_cron; then echo "Monitor cron installed without a local runner" >&2; exit 1; fi
    [ ! -e "$TMP/mon-crontab" ] || { echo "Monitor cron was written without a local runner" >&2; exit 1; }

    monitor_alert_any_service_state() { echo unknown; }
    sshd_effective_ports() { echo 22; }
    ss() { printf 'LISTEN 0 128 0.0.0.0:22 0.0.0.0:*\n'; }
    [ "$(monitor_alert_ssh_state)" = running ] || { echo "Listening sshd reported as down" >&2; exit 1; }
    ss() { printf 'LISTEN 0 128 0.0.0.0:80 0.0.0.0:*\n'; }
    [ "$(monitor_alert_ssh_state)" = stopped ] || { echo "Missing SSH listener not detected" >&2; exit 1; }
)

# Monthly traffic is not reset every run when the cycle start cannot be computed.
(
    MON_TRAFFIC_ENABLED=yes
    MON_TRAFFIC_CYCLE_BASELINE_DATE=2026-10-01
    MON_TRAFFIC_CYCLE_BASELINE_BYTES=1000
    monitor_traffic_totals() { echo '500 500 999999'; }
    monitor_traffic_current_cycle_start() { :; }
    monitor_alert_save_cfg() { :; }
    monitor_traffic_cycle_ensure_baseline
    [ "$MON_TRAFFIC_CYCLE_BASELINE_BYTES" = 1000 ] || { echo "Traffic cycle baseline was reset without a cycle start" >&2; exit 1; }
)

# Renaming from a loopback hostname keeps localhost resolvable.
(
    SYSTEM_HOSTS_FILE="$TMP/hosts"
    printf '127.0.0.1 localhost localhost.localdomain\n::1 localhost ip6-localhost\n' > "$SYSTEM_HOSTS_FILE"
    system_hostname_sync_hosts localhost relay01
    grep -qx '127.0.0.1 localhost localhost.localdomain' "$SYSTEM_HOSTS_FILE" && grep -qx '::1 localhost ip6-localhost' "$SYSTEM_HOSTS_FILE" \
        || { echo "Hostname change replaced localhost entries" >&2; exit 1; }
    grep -qx '127.0.1.1 relay01' "$SYSTEM_HOSTS_FILE" || { echo "New hostname was not added to hosts" >&2; exit 1; }
)

# OpenWrt with openssh-server: restart via the init script when rc-service/service are absent.
(
    unset -f restart_ssh
    eval "$(sed -n '/^restart_ssh() {/,/^}/p' "$ROOT/src/lib/core.sh")"
    SSH_INITD_DIR="$TMP/openwrt-initd"
    mkdir -p "$SSH_INITD_DIR"
    printf '#!/bin/sh\necho "$1" > %q\n' "$TMP/openwrt-sshd" > "$SSH_INITD_DIR/sshd"
    chmod +x "$SSH_INITD_DIR/sshd"
    systemd_available() { return 1; }
    PATH="$TMP/no-service-bin" restart_ssh || { echo "restart_ssh failed on an OpenWrt-style system" >&2; exit 1; }
    [ "$(cat "$TMP/openwrt-sshd")" = restart ] || { echo "OpenWrt sshd init script was not used" >&2; exit 1; }
)

# SELinux: a new SSH port is labeled ssh_port_t before sshd is restarted.
(
    CALLS="$TMP/semanage-calls"
    : > "$CALLS"
    info() { :; }; error() { :; }; audit_action() { :; }
    getenforce() { echo Enforcing; }
    semanage() {
        if [ "$1 $2" = "port -l" ]; then printf 'ssh_port_t                     tcp      22\n'; return 0; fi
        echo "semanage $*" >> "$CALLS"
    }
    ssh_selinux_allow_port 22 || { echo "Already labeled port failed" >&2; exit 1; }
    [ ! -s "$CALLS" ] || { echo "Already labeled port was relabeled" >&2; exit 1; }
    ssh_selinux_allow_port 2222 || { echo "SELinux port labeling failed" >&2; exit 1; }
    grep -qx 'semanage port -a -t ssh_port_t -p tcp 2222' "$CALLS" || { echo "New SSH port was not labeled for SELinux" >&2; exit 1; }
    getenforce() { echo Disabled; }
    : > "$CALLS"
    ssh_selinux_allow_port 3333 && [ ! -s "$CALLS" ] || { echo "SELinux handling ran while disabled" >&2; exit 1; }
)

# chrony is only "synced" with a selected source; small HTTPS drift does not step the clock.
(
    chronyc() { printf 'Reference ID    : 00000000 ()\nLeap status     : Not synchronised\n'; }
    if ts_chrony_synced; then echo "chrony without sources counted as synced" >&2; exit 1; fi
    chronyc() { printf 'Reference ID    : A29FC87B (time.cloudflare.com)\nLeap status     : Normal\n'; }
    ts_chrony_synced || { echo "Synced chrony was not recognized" >&2; exit 1; }

    print_header() { :; }; info() { :; }; warn() { :; }; error() { :; }; menu_div() { :; }; audit_action() { :; }
    ts_https_fetch_epoch() { date '+%s'; }
    date() { if [ "${1:-}" = -u ] && [ "${2:-}" = -s ]; then echo stepped > "$TMP/date-stepped"; return 0; fi; command date "$@"; }
    ts_sync_https fallback >/dev/null 2>&1 || { echo "HTTPS sync failed with an accurate clock" >&2; exit 1; }
    [ ! -e "$TMP/date-stepped" ] || { echo "HTTPS sync stepped an accurate clock" >&2; exit 1; }
)

# Time zones must be real TZif files below zoneinfo.
(
    TS_ZONEINFO_DIR="$TMP/zoneinfo"
    mkdir -p "$TS_ZONEINFO_DIR/Asia"
    printf 'TZif2fake' > "$TS_ZONEINFO_DIR/Asia/Shanghai"
    printf 'CN +3114+12128 Asia/Shanghai\n' > "$TS_ZONEINFO_DIR/zone.tab"
    ts_zone_valid Asia/Shanghai || { echo "Valid time zone rejected" >&2; exit 1; }
    for BAD in zone.tab ../../etc/passwd /etc/passwd 'Asia/../Asia/Shanghai' ''; do
        if ts_zone_valid "$BAD"; then echo "Invalid time zone accepted: $BAD" >&2; exit 1; fi
    done
)

# Caddy fallback download uses the versioned asset and refuses a checksum mismatch.
(
    info() { :; }; error() { :; }
    curl() {
        local OUT="" PREV="" ARG
        for ARG in "$@"; do [ "$PREV" = -o ] && OUT="$ARG"; PREV="$ARG"; done
        case "$*" in
            *url_effective*) printf 'https://github.com/caddyserver/caddy/releases/tag/v2.11.7' ;;
            *caddy_2.11.7_linux_amd64.tar.gz*) printf 'tampered' > "$OUT" ;;
            *caddy_2.11.7_checksums.txt*) printf '%0128d  caddy_2.11.7_linux_amd64.tar.gz\n' 0 > "$OUT" ;;
            *) return 22 ;;
        esac
    }
    uname() { echo x86_64; }
    install() { echo installed > "$TMP/caddy-installed"; }
    [ "$(caddy_latest_tag)" = v2.11.7 ] || { echo "Caddy latest tag not resolved" >&2; exit 1; }
    if caddy_install_binary >/dev/null 2>&1; then echo "Caddy binary with a bad checksum was installed" >&2; exit 1; fi
    [ ! -e "$TMP/caddy-installed" ] || { echo "Caddy binary installed despite checksum mismatch" >&2; exit 1; }
)

# Compose projects get their own default directory.
(
    [ "$(docker_compose_project_name 'https://example.com/apps/nextcloud/compose.yaml')" = nextcloud ] \
        && [ "$(docker_compose_project_name 'https://example.com/x/Uptime-Kuma.yml?token=1')" = uptime-kuma ] \
        || { echo "Compose project directory name is not per project" >&2; exit 1; }
)

# Debian resolvconf: DNS goes into head (kept first); dhclient renewals keep the chosen DNS.
(
    DNS_RESOLVCONF_HEAD="$TMP/resolvconf-head"
    printf '# keep this\n' > "$DNS_RESOLVCONF_HEAD"
    resolvconf() { :; }
    dns_debian_resolvconf_apply '1.1.1.1 8.8.8.8' '' false || { echo "resolvconf head write failed" >&2; exit 1; }
    dns_debian_resolvconf_apply '9.9.9.9' '' false || { echo "resolvconf head rewrite failed" >&2; exit 1; }
    grep -qx '# keep this' "$DNS_RESOLVCONF_HEAD" && grep -qx 'nameserver 9.9.9.9' "$DNS_RESOLVCONF_HEAD" \
        && ! grep -q '1.1.1.1' "$DNS_RESOLVCONF_HEAD" || { echo "resolvconf head block was not replaced cleanly" >&2; exit 1; }
    printf 'nameserver 9.9.9.9\nnameserver 192.168.1.1\n' > "$TMP/resolv-prefer"
    dns_resolv_nameservers_prefer "$TMP/resolv-prefer" '9.9.9.9' '' false || { echo "Preferred DNS order not accepted" >&2; exit 1; }
    printf 'nameserver 192.168.1.1\nnameserver 9.9.9.9\n' > "$TMP/resolv-prefer"
    if dns_resolv_nameservers_prefer "$TMP/resolv-prefer" '9.9.9.9' '' false; then echo "DHCP DNS ahead of target accepted" >&2; exit 1; fi

    DNS_DHCLIENT_CONF="$TMP/dhclient.conf"
    printf 'request subnet-mask;\n' > "$DNS_DHCLIENT_CONF"
    pgrep() { [ "$2" = dhclient ]; }
    dns_dhclient_supersede '1.1.1.1 8.8.8.8' || { echo "dhclient supersede failed" >&2; exit 1; }
    grep -qx 'supersede domain-name-servers 1.1.1.1, 8.8.8.8;' "$DNS_DHCLIENT_CONF" && grep -qx 'request subnet-mask;' "$DNS_DHCLIENT_CONF" \
        || { echo "dhclient renewals would restore the old DNS" >&2; exit 1; }
)
! grep -q 'resolvconf -a vps-tools -x' "$ROOT/SSH-Hardening.sh" || { echo "Debian resolvconf still uses the unsupported -x flag" >&2; exit 1; }

# Swap state comes from /proc/swaps (BusyBox swapon has no --show).
(
    SWAP_PROC_SWAPS="$TMP/proc-swaps"
    printf 'Filename\tType\tSize\tUsed\tPriority\n/swap\\040file\tfile\t2097148\t1024\t-2\n/dev/vda2\tpartition\t1048572\t0\t-3\n' > "$SWAP_PROC_SWAPS"
    swapon() { echo "swapon: unrecognized option '--show'" >&2; return 1; }
    swap_is_active '/swap file' && swap_is_active /dev/vda2 || { echo "Active swap not detected without swapon --show" >&2; exit 1; }
    [ "$(swap_active_list | awk -F'\t' '$1 == "/dev/vda2" { print $3 }')" = 1048572 ] || { echo "Swap size not parsed" >&2; exit 1; }
)

# QEMU Guest Agent: detection, RPC policy parsing, removal, and restore.
(
    Q="$TMP/qga"
    mkdir -p "$Q/proc/123" "$Q/proc/456" "$Q/virtio" "$Q/sys" "$Q/apt/preferences.d"
    QGA_PROC_DIR="$Q/proc"; QGA_VIRTIO_DIR="$Q/virtio"; QGA_SYS_VIRTIO_DIR="$Q/sys"
    QGA_CONF_FILE="$Q/qemu-ga.conf"; QGA_BIN_PATHS="$Q/bin/qemu-ga"
    # Stand-in for the real program: detection asks it for its version and options.
    fake_binary() {
        mkdir -p "$Q/bin"
        printf '%s\n' '#!/bin/sh' 'case "$1" in' \
            '  --version) echo "QEMU Guest Agent 8.2.2" ;;' \
            '  --help) echo "  -b, --block-rpcs  LIST"; echo "  -a, --allow-rpcs  LIST" ;;' \
            'esac' > "$Q/bin/qemu-ga"
        chmod +x "$Q/bin/qemu-ga"
    }
    fake_binary
    QGA_BIN="$Q/bin/qemu-ga"; qga_probe_binary
    [ "$QGA_AGENT_VERSION" = 8.2 ] || qfail "agent version not read from the program: $QGA_AGENT_VERSION"
    QGA_APT_PIN_FILE="$Q/apt/preferences.d/vps-tools-no-qemu-guest-agent"
    qfail() { echo "QGA: $*" >&2; exit 1; }
    set_cmdline() { printf '%s\0' "$@" > "$Q/proc/123/cmdline"; }
    printf 'qemu-ga\n' > "$Q/proc/123/comm"; printf 'sshd\n' > "$Q/proc/456/comm"
    printf 'Name:\tqemu-ga\nUid:\t0\t0\t0\t0\n' > "$Q/proc/123/status"
    set_cmdline /usr/sbin/qemu-ga

    [ "$(qga_pids)" = 123 ] || qfail 'process not detected by comm'
    # Any user can name a process qemu-ga: only root-owned ones count.
    mkdir -p "$Q/proc/789"; printf 'qemu-ga\n' > "$Q/proc/789/comm"
    printf 'Name:\tqemu-ga\nUid:\t1000\t1000\t1000\t1000\n' > "$Q/proc/789/status"
    [ "$(qga_pids)" = 123 ] || qfail 'non-root process named qemu-ga was counted'
    rm -rf "$Q/proc/789"
    qga_channel_present && qfail 'channel reported without a virtio port'
    mkdir -p "$Q/sys/vport1p1"; printf 'org.qemu.guest_agent.0\n' > "$Q/sys/vport1p1/name"
    qga_channel_present || qfail 'channel name in sysfs not detected'

    qga_rpc_allowed 123 guest-exec || qfail 'default agent should allow guest-exec'
    set_cmdline /usr/sbin/qemu-ga --block-rpcs=guest-exec,guest-file-open
    qga_rpc_allowed 123 guest-exec && qfail '--block-rpcs ignored'
    qga_rpc_allowed 123 guest-file-open && qfail '--block-rpcs list not split'
    qga_rpc_allowed 123 guest-set-user-password || qfail 'unlisted RPC treated as blocked'
    set_cmdline /usr/sbin/qemu-ga -b guest-exec
    qga_rpc_allowed 123 guest-exec && qfail '-b LIST ignored'
    set_cmdline /usr/bin/qemu-ga --method=virtio-serial --allow-rpcs=guest-ping,guest-shutdown,guest-fsfreeze-freeze
    qga_rpc_allowed 123 guest-exec && qfail 'allow list did not block guest-exec'
    qga_rpc_allowed 123 guest-shutdown || qfail 'allow list blocked an allowed RPC'
    set_cmdline /usr/sbin/qemu-ga
    printf '# note\n[general]\r\n  block-rpcs = guest-exec,guest-set-user-password\r\n' > "$QGA_CONF_FILE"
    qga_rpc_allowed 123 guest-set-user-password && qfail 'config block-rpcs ignored'
    # The agent matches list items exactly: " b" in "a, b" blocks nothing, and keys outside
    # [general] are ignored. Neither may be reported as disabled.
    printf '[general]\nblock-rpcs = guest-exec, guest-set-user-password' > "$QGA_CONF_FILE"
    qga_rpc_allowed 123 guest-exec && qfail 'first list item not blocked'
    qga_rpc_allowed 123 guest-set-user-password || qfail 'space-prefixed list item treated as blocked'
    printf '[other]\nblock-rpcs=guest-exec\n' > "$QGA_CONF_FILE"
    qga_rpc_allowed 123 guest-exec || qfail 'key outside [general] treated as blocking'
    printf '[general]\nblock-rpcs = guest-exec,guest-set-user-password\n' > "$QGA_CONF_FILE"
    # qemu-ga only splits on commas: a ";" list blocks nothing and must not read as safe.
    printf '[general]\nblock-rpcs = guest-exec;guest-set-user-password\n' > "$Q/semicolon.conf"
    set_cmdline /usr/sbin/qemu-ga -c "$Q/semicolon.conf"
    qga_rpc_allowed 123 guest-exec || qfail 'semicolon list treated as blocking'
    set_cmdline /usr/sbin/qemu-ga
    qga_rpc_allowed 123 guest-file-open || qfail 'config blocked an unlisted RPC'
    printf '[general]\nallow-rpcs=guest-ping\n' > "$Q/custom.conf"
    set_cmdline /usr/sbin/qemu-ga -c "$Q/custom.conf"
    qga_rpc_allowed 123 guest-file-open && qfail '-c config file ignored'
    set_cmdline /usr/sbin/qemu-ga
    printf 'LANG=C\0QGA_CONF=%s\0' "$Q/custom.conf" > "$Q/proc/123/environ"
    qga_rpc_allowed 123 guest-file-open && qfail 'QGA_CONF environment ignored'
    rm -f "$Q/proc/123/environ"

    # Config keys only count when this qemu-ga honours them; anything unknown counts as not
    # disabled. Seen on real agents: 7.2 ignores allow-rpcs, 10.1 ignores blacklist.
    printf '[general]\nallow-rpcs=guest-ping\n' > "$QGA_CONF_FILE"
    qga_rpc_allowed 123 guest-exec && qfail 'allow-rpcs config ignored on a version that has it'
    QGA_HELP='  -b, --block-rpcs  LIST'
    qga_rpc_allowed 123 guest-exec || qfail 'allow-rpcs config trusted on a version without it'
    printf '[general]\nblock-rpcs=guest-exec\n' > "$QGA_CONF_FILE"
    QGA_HELP=''
    qga_rpc_allowed 123 guest-exec || qfail 'block-rpcs config trusted without knowing the options'
    printf '[general]\nblacklist=guest-exec\n' > "$QGA_CONF_FILE"
    QGA_AGENT_VERSION=9.0; qga_rpc_allowed 123 guest-exec && qfail 'blacklist config ignored on 9.0'
    QGA_AGENT_VERSION=2.12; qga_rpc_allowed 123 guest-exec && qfail 'blacklist config ignored on 2.12'
    QGA_AGENT_VERSION=10.1; qga_rpc_allowed 123 guest-exec || qfail 'blacklist config trusted on 10.1'
    QGA_AGENT_VERSION=''; qga_rpc_allowed 123 guest-exec || qfail 'blacklist config trusted on an unknown version'
    rm -f "$QGA_CONF_FILE"

    # guest-ssh-* only exists from QEMU 5.2 on; unknown versions are assumed to have it.
    QGA_AGENT_VERSION=3.1; qga_rpc_supported guest-ssh-add-authorized-keys && qfail 'QEMU 3.1 reported guest-ssh RPCs'
    QGA_AGENT_VERSION=5.2; qga_rpc_supported guest-ssh-add-authorized-keys || qfail 'QEMU 5.2 lacks guest-ssh RPCs'
    QGA_AGENT_VERSION=10.1; qga_rpc_supported guest-ssh-add-authorized-keys || qfail 'QEMU 10.1 lacks guest-ssh RPCs'
    QGA_AGENT_VERSION=''; qga_rpc_supported guest-ssh-add-authorized-keys || qfail 'unknown version dropped guest-ssh RPCs'
    QGA_AGENT_VERSION=3.1; qga_rpc_supported guest-exec || qfail 'version gate applied to guest-exec'
    # Without the program, the package version is the fallback.
    QGA_BIN=''; QGA_VERSION='1:3.1+dfsg-8+deb10u8'; qga_probe_binary
    [ "$QGA_AGENT_VERSION" = 3.1 ] || qfail "package version fallback: $QGA_AGENT_VERSION"
    QGA_BIN="$Q/bin/qemu-ga"; qga_probe_binary

    # apt + systemd fixture; state lives in files because detection runs in subshells.
    S="$Q/state"; mkdir -p "$S"
    echo qemu-guest-agent > "$S/pkg"; echo static > "$S/unit"; : > "$S/log"
    systemd_available() { return 0; }
    qga_pkg_manager() { echo apt; }
    sleep() { :; }
    dpkg-query() {
        [ "$(cat "$S/pkg" 2>/dev/null)" = "${*: -1}" ] || return 1
        case "$*" in *Status*) echo 'install ok installed' ;; *) printf '1:7.2+dfsg-7' ;; esac
    }
    systemctl() {
        echo "systemctl $*" >> "$S/log"
        case "$1" in
            is-enabled) cat "$S/unit" ;;
            stop) [ -e "$S/stop-kills" ] && rm -rf "$Q/proc/123"; return 0 ;;
            mask) echo masked > "$S/unit" ;;
            unmask) echo static > "$S/unit" ;;
        esac
        return 0
    }
    apt-get() {
        echo "apt-get $*" >> "$S/log"
        case "$*" in
            "-s purge "*) echo "Purg ${*: -1} [1:7.2]"; cat "$S/extra" 2>/dev/null ;;
            *"purge -y "*) rm -f "$S/pkg" "$Q/bin/qemu-ga"; echo absent > "$S/unit" ;;
            *"install -y "*) echo "${*: -1}" > "$S/pkg"; fake_binary; echo static > "$S/unit" ;;
        esac
        return 0
    }

    # A blocked RPC at the end of the list must not make detection fail under "set -e".
    set_cmdline /usr/sbin/qemu-ga -b guest-ssh-add-authorized-keys
    qga_detect || qfail 'detection returned non-zero'
    [ "$QGA_EXPOSED" = 'guest-exec guest-file-open guest-set-user-password' ] || qfail "exposed RPCs with -b: $QGA_EXPOSED"
    set_cmdline /usr/sbin/qemu-ga
    qga_detect
    [ "$QGA_EXPOSED" = 'guest-exec guest-file-open guest-set-user-password guest-ssh-add-authorized-keys' ] || qfail "exposed RPCs wrong: $QGA_EXPOSED"
    OUTPUT=$(qga_status_print 2>&1)
    [[ "$OUTPUT" = *'以 root 执行命令'* && "$OUTPUT" = *'1:7.2+dfsg-7'* && "$OUTPUT" = *'随通道自动启动'* ]] || qfail "status output: $OUTPUT"
    OUTPUT=$(qga_audit_line 2>&1) && qfail 'audit did not flag an exposed agent'
    [[ "$OUTPUT" = *'修改用户密码、写入 SSH 公钥（'* ]] || qfail "audit line: $OUTPUT"

    # Removal stops when apt would take other packages with it.
    echo 'Remv cloud-guest-utils [1]' > "$S/extra"
    OUTPUT=$(qga_remove <<< y 2>&1) && qfail 'removal ignored dependent packages'
    [[ "$OUTPUT" = *cloud-guest-utils* ]] || qfail "blocker not named: $OUTPUT"
    grep -q 'purge -y' "$S/log" && qfail 'blocked removal still purged'
    rm -f "$S/extra"

    qga_remove <<< n >/dev/null 2>&1
    grep -q 'purge -y' "$S/log" && qfail 'declined removal still purged'

    # The service stop leaves the process running: it must be killed.
    kill() { local P; for P in "$@"; do [ "$P" = -9 ] || rm -rf "$Q/proc/$P"; done; }
    OUTPUT=$(qga_remove <<< y 2>&1) || qfail "removal failed: $OUTPUT"
    [[ "$OUTPUT" = *'已卸载并屏蔽'* ]] || qfail "removal summary missing: $OUTPUT"
    [ ! -e "$S/pkg" ] && [ ! -d "$Q/proc/123" ] || qfail 'package or process left behind'
    grep -q 'systemctl mask qemu-guest-agent.service' "$S/log" || qfail 'service not masked'
    grep -qx 'Pin-Priority: -1' "$QGA_APT_PIN_FILE" || qfail 'apt pin not written'
    grep -q '^#' "$QGA_APT_PIN_FILE" && qfail 'apt pin uses # comments that old apt rejects'
    # qemu-guest-agent-hwe provides qemu-guest-agent: the pin must cover it too.
    grep -qx 'Package: qemu-guest-agent\*' "$QGA_APT_PIN_FILE" || qfail 'apt pin does not cover -hwe'
    OUTPUT=$(qga_remove <<< y 2>&1)
    [[ "$OUTPUT" = *'无需卸载'* ]] || qfail "masked leftovers reported as installed: $OUTPUT"
    qga_audit_line >/dev/null 2>&1 || qfail 'audit flagged a removed agent'

    # Restore removes the pin, unmasks, reinstalls; without a channel it only warns.
    rm -rf "$Q/sys/vport1p1"
    OUTPUT=$(qga_restore <<< y 2>&1) || qfail "restore failed: $OUTPUT"
    [ ! -e "$QGA_APT_PIN_FILE" ] && [ -e "$S/pkg" ] || qfail 'restore left pin or skipped install'
    grep -q 'systemctl unmask qemu-guest-agent.service' "$S/log" || qfail 'restore did not unmask'
    [[ "$OUTPUT" = *'未配置 QGA 通道'* ]] || qfail "restore without channel: $OUTPUT"

    # Ubuntu 26.04's qemu-guest-agent-hwe is the same agent under another package name:
    # detected, purged by its own name, and put back by restore.
    echo qemu-guest-agent-hwe > "$S/pkg"; : > "$S/log"
    qga_detect
    [ -n "$QGA_VERSION" ] && [ "$(qga_pkg_name)" = qemu-guest-agent-hwe ] || qfail '-hwe package not detected'
    OUTPUT=$(qga_remove <<< y 2>&1) || qfail "-hwe removal failed: $OUTPUT"
    grep -q 'purge -y qemu-guest-agent-hwe' "$S/log" || qfail '-hwe purged under the wrong name'
    [ ! -e "$S/pkg" ] || qfail '-hwe package left installed'
    OUTPUT=$(qga_restore <<< y 2>&1) || qfail "-hwe restore failed: $OUTPUT"
    [ "$(cat "$S/pkg")" = qemu-guest-agent-hwe ] || qfail "restore installed $(cat "$S/pkg") instead of -hwe"
    printf 'Explanation: removed-package=curl\n' > "$QGA_APT_PIN_FILE"; rm -f "$S/pkg"
    [ "$(qga_restore_pkg_name)" = qemu-guest-agent ] || qfail 'restore trusted an unknown package name'
    rm -f "$QGA_APT_PIN_FILE"
)

# Kernel update: series detection, boot verification, space guard, install, cleanup, newer series.
(
    K="$TMP/kernel"
    mkdir -p "$K/boot/grub" "$K/modules" "$K/apt"
    : > "$K/db"; : > "$K/log"
    kfail() { echo "Kernel: $*" >&2; exit 1; }
    KERNEL_BOOT_DIR="$K/boot"; KERNEL_MODULES_DIR="$K/modules"; KERNEL_STATE_FILE="$K/state"
    KERNEL_BACKPORTS_LIST="$K/apt/vps-tools-backports.list"; KERNEL_OS_RELEASE="$K/os-release"
    KERNEL_OPHUB_RELEASE="$K/ophub-release"
    KERNEL_ARMBIAN_RELEASE="$K/armbian-release"; KERNEL_ARMBIAN_IMAGE_RELEASE="$K/armbian-image-release"
    KERNEL_GRUB_DEFAULT_FILE="$K/default-grub"; KERNEL_BOOT_ID_FILE="$K/boot_id"; KERNEL_MEMINFO="$K/meminfo"
    KT_RUN=6.1.0-28-cloud-amd64; KT_PM=apt; KT_CONTAINER=0; KT_AVAIL=4000000
    echo boot-1 > "$K/boot_id"
    printf 'MemAvailable: 900000 kB\nSwapFree: 0 kB\n' > "$K/meminfo"
    printf 'ID=debian\nVERSION_ID="12"\nVERSION_CODENAME=bookworm\n' > "$K/os-release"
    kernel_running_release() { echo "$KT_RUN"; }
    kernel_pkg_manager() { echo "$KT_PM"; }
    kernel_is_container() { [ "$KT_CONTAINER" = 1 ]; }
    kernel_fs_avail_kb() { echo "$KT_AVAIL"; }
    kernel_fs_id() { echo '/dev/vda1|/'; }
    safety_resolve_pending() { return 0; }
    reinstall_request_reboot() { echo reboot >> "$K/log"; }
    sleep() { :; }
    sync() { :; }
    install_effect() { :; }

    # A tiny package database: name, version, depends.
    db_add() { printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}" >> "$K/db"; }
    db_del() { awk -F'\t' -v n="$1" '$1 != n' "$K/db" > "$K/db.new"; mv "$K/db.new" "$K/db"; }
    dpkg-query() {
        local FORMAT='${Package}\n' ARG NAME VER DEP FOUND=1 LINE PAT
        local PATTERNS=()
        for ARG in "$@"; do
            case "$ARG" in -W) ;; -f=*) FORMAT=${ARG#-f=} ;; *) PATTERNS+=("$ARG") ;; esac
        done
        while IFS=$'\t' read -r NAME VER DEP; do
            for PAT in "${PATTERNS[@]}"; do
                # shellcheck disable=SC2053 # the argument is a glob, as in dpkg-query
                [[ "$NAME" == $PAT ]] || continue
                LINE=${FORMAT//'${Status}'/install ok installed}
                LINE=${LINE//'${Package}'/$NAME}; LINE=${LINE//'${Version}'/$VER}
                LINE=${LINE//'${Pre-Depends}'/}; LINE=${LINE//'${Depends}'/$DEP}
                # shellcheck disable=SC2059 # the format carries \t and \n escapes
                printf "$LINE"
                FOUND=0; break
            done
        done < "$K/db"
        return "$FOUND"
    }
    dpkg() {
        local FIRST
        [ "$1" = --compare-versions ] && [ "$2" != "$4" ] || return 1
        FIRST=$(printf '%s\n%s\n' "$2" "$4" | sort -V | head -1)
        case "$3" in lt) [ "$FIRST" = "$2" ] ;; gt) [ "$FIRST" = "$4" ] ;; *) return 1 ;; esac
    }
    apt-get() {
        local ARGS=" $* " P SEEN=0
        echo "apt-get $*" >> "$K/log"
        case "$ARGS" in
            *" indextargets "*) cat "$K/indextargets" 2>/dev/null; return 0 ;;
            *" update "*) return "${APT_UPDATE_RC:-0}" ;;
            *" --print-uris "*) echo "'http://mirror/a.deb' a.deb 52428800 SHA256:0"; return 0 ;;
            *" -s purge "*)
                for P in "$@"; do
                    [ "$SEEN" = 0 ] || echo "Purg $P [1]"
                    [ "$P" != purge ] || SEEN=1
                done
                [ ! -f "$K/purge-extra" ] || cat "$K/purge-extra"
                return 0 ;;
            *" -s "*) [ -f "$K/sim" ] || { echo 'E: Unable to locate package'; return 100; }; cat "$K/sim"; return 0 ;;
            *" purge "*)
                for P in "$@"; do
                    [ "$SEEN" = 0 ] || db_del "$P"
                    [ "$P" != purge ] || SEEN=1
                done
                return 0 ;;
            *" install "*) install_effect; return "${APT_INSTALL_RC:-0}" ;;
        esac
        return 0
    }
    # Real apt tools flush line by line and keep writing after the line a caller wants: a reader
    # that stops early kills them with SIGPIPE, which pipefail turns into "package not found".
    # The padding makes these stubs behave the same way.
    awk 'BEGIN { for (i = 0; i < 40000; i++) print "     500 filler" }' > "$K/pad"
    apt-cache() {
        case "$1" in
            policy) [ ! -f "$K/policy-$2" ] || cat "$K/policy-$2" "$K/pad" || return $? ;;
            show) echo 'Installed-Size: 102400'; cat "$K/pad" || return $? ;;
            madison) [ ! -f "$K/madison" ] || cat "$K/madison" "$K/pad" || return $? ;;
        esac
        return 0
    }
    mk_kernel() {
        echo kernel > "$K/boot/vmlinuz-$1"
        [ "${2:-}" = noinitrd ] || echo initrd > "$K/boot/initrd.img-$1"
        mkdir -p "$K/modules/$1"
        echo "linux /vmlinuz-$1 root=/dev/vda1" >> "$K/boot/grub/grub.cfg"
    }

    [ "$(kernel_flavour 6.1.0-28-cloud-amd64)" = cloud-amd64 ] || kfail 'Debian cloud series'
    [ "$(kernel_flavour 6.12.38+deb13-amd64)" = amd64 ] || kfail 'Debian 13 series'
    [ "$(kernel_flavour 6.12.9+bpo-cloud-amd64)" = cloud-amd64 ] || kfail 'backports series'
    [ "$(kernel_flavour 6.8.0-45-generic)" = generic ] || kfail 'Ubuntu series'
    kernel_flavour 5.14.0-427.13.1.el9_4.x86_64 >/dev/null && kfail 'RHEL release has no series suffix'

    # A container shares the host kernel; OpenWrt ships the kernel inside the firmware.
    KT_CONTAINER=1
    OUTPUT=$(kernel_update 2>&1) && kfail 'container was not refused'
    [[ "$OUTPUT" = *'共用内核'* ]] || kfail "container message: $OUTPUT"
    ! grep -q apt-get "$K/log" || kfail 'container run touched the package manager'
    kernel_audit_line >/dev/null 2>&1 || kfail 'audit must stay silent in a container'
    # Armbian/ophub board kernels are outside the Debian package stream. Refuse
    # before apt refresh and explain which board tool should manage the kernel.
    KT_CONTAINER=0
    printf 'ID=debian\nVERSION_ID="13"\nVERSION_CODENAME=bookworm\n' > "$K/os-release"
    KT_RUN=6.12.112-ophub
    OUTPUT=$(kernel_update 2>&1) && kfail 'ophub kernel was not refused'
    [[ "$OUTPUT" = *'Armbian / ophub'* ]] || kfail "ophub message: $OUTPUT"
    OUTPUT=$(kernel_status_print 2>&1)
    [[ "$OUTPUT" = *'Armbian / ophub'* ]] || kfail "ophub status: $OUTPUT"
    KT_RUN=6.12.112-armbian
    kernel_is_armbian || kfail 'armbian kernel suffix was not detected'
    KT_RUN=6.12.112-custom
    kernel_is_armbian && kfail 'unrelated custom kernel was misdetected as Armbian'
    # ophub stable 6.12 lookup accepts only exact 6.12.N kernel assets and the
    # safe updater pins the selected version, keeps a backup, and never reboots.
    KT_RUN=6.12.112-ophub
    curl() {
        case "$*" in
            *ophub/kernel/releases*) printf '%s' '{"assets":[{"name":"6.12.121.tar.gz"},{"name":"6.12.123.tar.gz"},{"name":"6.18.7.tar.gz"},{"name":"deb-6.12.124.tar.gz"}]}' ;;
            *) return 1 ;;
        esac
    }
    (
        export KT_BOARD="$K/board"
        flock() { [ "$*" = "-n 9" ]; }
        KERNEL_BOOT_DIR="$KT_BOARD/boot"; KERNEL_MODULES_DIR="$KT_BOARD/modules"
        KERNEL_OPHUB_RELEASE="$KT_BOARD/ophub-release"; KERNEL_OPHUB_TOOL="$KT_BOARD/armbian-update"
        KERNEL_OPHUB_BACKUP="$KT_BOARD/backup"; KERNEL_STATE_FILE="$KT_BOARD/state"
        mkdir -p "$KERNEL_BOOT_DIR/dtb/amlogic" "$KERNEL_MODULES_DIR/$KT_RUN" "$KT_BOARD/bin"
        echo "KERNEL_REPO='ophub/kernel'
KERNEL_TAGS='stable'
PLATFORM='amlogic'
BOOT_CONF='uEnv.txt'
FDTFILE='test.dtb'" > "$KERNEL_OPHUB_RELEASE"
        echo FDT=/dtb/amlogic/test.dtb > "$KERNEL_BOOT_DIR/uEnv.txt"
        echo dtb > "$KERNEL_BOOT_DIR/dtb/amlogic/test.dtb"
        echo dep > "$KERNEL_MODULES_DIR/$KT_RUN/modules.dep"
        echo old > "$KERNEL_BOOT_DIR/vmlinuz-$KT_RUN"
        echo old-init > "$KERNEL_BOOT_DIR/uInitrd-$KT_RUN"
        cp "$KERNEL_BOOT_DIR/vmlinuz-$KT_RUN" "$KERNEL_BOOT_DIR/zImage"
        cp "$KERNEL_BOOT_DIR/uInitrd-$KT_RUN" "$KERNEL_BOOT_DIR/uInitrd"
        printf '%s\n' '#!/bin/bash' 'echo reboot >> "$KT_BOARD/log"; exit 1' > "$KT_BOARD/bin/reboot"
        chmod +x "$KT_BOARD/bin/reboot"
        export PATH="$KT_BOARD/bin:$PATH"
        cat > "$KERNEL_OPHUB_TOOL" <<'KT_UPDATER'
#!/bin/bash
set -eu
[ "$*" = "-u stable -k 6.12.123 -b yes -d deb -r ophub/kernel" ]
check_kernel() { [ ! -e ./linux-image.deb ]; }
backup_kernel() {
    mkdir -p "$KT_BOARD/backup/6.12.112"
    for part in boot modules dtb-amlogic; do
        echo archive > "$KT_BOARD/backup/6.12.112/$part-6.12.112-ophub.tar.gz"
    done
    (cd "$KT_BOARD/backup/6.12.112" && sha256sum *.tar.gz > sha256sums)
}
check_kernel
backup_kernel
echo install >> "$KT_BOARD/log"
mkdir -p "$KT_BOARD/modules/6.12.123-ophub"
echo dep > "$KT_BOARD/modules/6.12.123-ophub/modules.dep"
cd "$KT_BOARD/boot"
echo new > vmlinuz-6.12.123-ophub
cp vmlinuz-6.12.123-ophub zImage
echo new-init > uInitrd-6.12.123-ophub
cp uInitrd-6.12.123-ophub uInitrd
reboot
KT_UPDATER
        chmod +x "$KERNEL_OPHUB_TOOL"
        cd "$KT_BOARD"
        touch linux-image.deb
        [ "$(kernel_ophub_latest_612)" = 6.12.123 ] || kfail 'ophub latest 6.12 parsing failed'
        [ "$(kernel_ophub_current_612)" = 6.12.112 ] || kfail 'ophub current 6.12 parsing failed'
        KT_CONTAINER=1 kernel_ophub_update <<< y >/dev/null 2>&1 && kfail 'container allowed'
        KT_RUN=6.12.112-armbian kernel_ophub_update <<< y >/dev/null 2>&1 && kfail 'non-ophub allowed'
        KT_RUN=6.18.2-ophub kernel_ophub_update <<< y >/dev/null 2>&1 && kfail 'wrong series allowed'
        KT_AVAIL=12 kernel_ophub_update <<< y >/dev/null 2>&1 && kfail 'low space ignored'
        OUTPUT=$(KT_RUN=6.12.124-ophub kernel_ophub_update <<< y 2>&1)
        [[ "$OUTPUT" = *'不会降级'* ]] || kfail 'downgrade allowed'
        OUTPUT=$(kernel_ophub_update <<< n 2>&1) || kfail "ophub update check failed: $OUTPUT"
        [[ "$OUTPUT" = *'已取消'* ]] && [ ! -e "$KT_BOARD/log" ] || kfail "ophub cancellation failed: $OUTPUT"
        sed 's/^reboot$/systemctl reboot/' "$KERNEL_OPHUB_TOOL" > "$KT_BOARD/unknown"
        chmod +x "$KT_BOARD/unknown"
        KERNEL_OPHUB_TOOL="$KT_BOARD/unknown" kernel_ophub_prepare "$KT_BOARD/copy" && kfail 'unexpected reboot accepted'
        OUTPUT=$(kernel_ophub_update <<< $'y\nREBOOT' 2>&1) || kfail "ophub update failed: $OUTPUT"
        [ "$(cat "$KT_BOARD/log")" = install ] && ! grep -q reboot "$K/log" || kfail 'unexpected reboot'
        [ "$(kernel_state_get expected)" = 6.12.123-ophub ] || kfail 'ophub state not recorded'
        [ "$(kernel_state_get verification)" = verified ] || kfail 'ophub not verified'
        grep -qx reboot "$KERNEL_OPHUB_TOOL" || kfail 'original updater modified'
        kernel_ophub_update <<< y >/dev/null 2>&1 && kfail 'repeated upgrade before reboot'
        echo broken > "$KERNEL_BOOT_DIR/uInitrd"
        kernel_reboot_prompt <<< REBOOT >/dev/null 2>&1 && kfail 'reboot with broken initrd'
        kernel_state_write 6.12.123-ophub "$KT_RUN" unverified
        kernel_reboot_prompt <<< REBOOT >/dev/null 2>&1 && kfail 'unverified reboot'
        ! grep -q reboot "$K/log" || kfail 'reboot issued after failed verification'
    )
    KT_RUN=6.1.0-28-cloud-amd64
    KT_PM=opkg
    OUTPUT=$(kernel_update 2>&1) && kfail 'OpenWrt was not refused'
    [[ "$OUTPUT" = *sysupgrade* ]] || kfail "OpenWrt message: $OUTPUT"
    KT_PM=apt

    # The tracked metapackage is the installed one whose dependency has the running series.
    mk_kernel "$KT_RUN"
    db_add "linux-image-$KT_RUN" 6.1.119-1
    OUTPUT=$(kernel_apt_tracked_meta) && kfail 'missing metapackage reported as installed'
    [ "$OUTPUT" = linux-image-cloud-amd64 ] || kfail "derived metapackage: $OUTPUT"
    db_add linux-image-cloud-amd64 6.1.119-1 "linux-image-$KT_RUN (= 6.1.119-1)"
    db_add linux-image-amd64-dbg 6.1.119-1 "linux-image-$KT_RUN-dbg (= 6.1.119-1)"
    [ "$(kernel_apt_tracked_meta)" = linux-image-cloud-amd64 ] || kfail 'installed metapackage not found'
    cp "$K/db" "$K/db.debian"
    (
        : > "$K/db"; KT_RUN=6.8.0-45-generic
        db_add linux-image-6.8.0-45-generic 6.8.0-45.45
        db_add linux-image-virtual 6.8.0-45.45 'linux-image-6.8.0-45-generic, linux-modules-6.8.0-45-generic'
        [ "$(kernel_apt_tracked_meta)" = linux-image-virtual ] || kfail 'Ubuntu virtual metapackage not matched by dependency'
        db_add linux-image-virtual-hwe-24.04 6.11.0-17.17 'linux-image-6.11.0-17-generic'
        [ "$(kernel_apt_tracked_meta)" = linux-image-virtual-hwe-24.04 ] || kfail 'newer metapackage of the same series not preferred'
        KT_RUN=5.14.0-427.13.1.el9_4.x86_64
        kernel_apt_tracked_meta >/dev/null && kfail 'unknown series must not yield a metapackage'
        true
    ) || exit 1
    mv "$K/db.debian" "$K/db"

    # Boot verification of a freshly installed kernel.
    KT_NEW=6.1.0-31-cloud-amd64
    mk_kernel "$KT_NEW"
    [ -z "$(kernel_boot_check "$KT_NEW" | grep '^E:' || true)" ] || kfail "complete kernel flagged: $(kernel_boot_check "$KT_NEW")"
    rm "$K/boot/initrd.img-$KT_NEW"
    kernel_boot_check "$KT_NEW" | grep -q '^E:.*initramfs' || kfail 'missing initramfs not flagged'
    echo initrd > "$K/boot/initrd.img-$KT_NEW"; rmdir "$K/modules/$KT_NEW"
    kernel_boot_check "$KT_NEW" | grep -q '^E:.*模块目录' || kfail 'missing modules not flagged'
    mkdir "$K/modules/$KT_NEW"; : > "$K/boot/vmlinuz-$KT_NEW"
    kernel_boot_check "$KT_NEW" | grep -q '^E:.*内核文件' || kfail 'empty kernel image not flagged'
    echo kernel > "$K/boot/vmlinuz-$KT_NEW"
    grep -v "$KT_NEW" "$K/boot/grub/grub.cfg" > "$K/grub.old"; cp "$K/grub.old" "$K/boot/grub/grub.cfg"
    kernel_boot_check "$KT_NEW" | grep -q '^E:.*启动项' || kfail 'kernel missing from grub.cfg not flagged'
    mv "$K/boot/grub/grub.cfg" "$K/grub.keep"
    kernel_boot_check "$KT_NEW" | grep -q '^W:.*引导配置' || kfail 'unknown boot loader must be a warning'
    kernel_boot_check "$KT_NEW" | grep -q '^E:' && kfail 'unknown boot loader must not be fatal'
    mv "$K/grub.keep" "$K/boot/grub/grub.cfg"; echo "linux /vmlinuz-$KT_NEW" >> "$K/boot/grub/grub.cfg"
    if ! command -v grubby >/dev/null 2>&1; then
        echo 'GRUB_DEFAULT=0' > "$K/default-grub"; mkdir -p "$K/default-grub.d"
        echo 'GRUB_DEFAULT="saved"' > "$K/default-grub.d/50-cloud.cfg"
        kernel_boot_check "$KT_NEW" | grep -q '^W:GRUB_DEFAULT=saved' || kfail 'non-zero GRUB_DEFAULT not reported'
        rm -rf "$K/default-grub" "$K/default-grub.d"
    fi
    rm -rf "$K/boot/vmlinuz-$KT_NEW" "$K/boot/initrd.img-$KT_NEW" "$K/modules/$KT_NEW"
    cp "$K/grub.old" "$K/boot/grub/grub.cfg"

    # Update: preview, install, verify, record, and reboot only on the exact word.
    printf '%s\n' "Inst linux-image-$KT_NEW (6.1.128-1 Debian-Security:12/stable-security [amd64])" \
        'Inst linux-image-cloud-amd64 [6.1.119-1] (6.1.128-1 Debian-Security:12/stable-security [amd64])' \
        "Conf linux-image-$KT_NEW (6.1.128-1 Debian-Security:12/stable-security [amd64])" > "$K/sim"
    install_effect() {
        mk_kernel "$KT_NEW"; db_add "linux-image-$KT_NEW" 6.1.128-1
        db_del linux-image-cloud-amd64; db_add linux-image-cloud-amd64 6.1.128-1 "linux-image-$KT_NEW (= 6.1.128-1)"
    }
    : > "$K/log"
    OUTPUT=$(kernel_update <<< n 2>&1) || kfail "declined update returned failure: $OUTPUT"
    ! grep -q -- '-y .* install ' "$K/log" || kfail 'declined update still installed'
    [[ "$OUTPUT" = *"linux-image-$KT_NEW（6.1.128-1）"* && "$OUTPUT" = *'下载约 50 MB'* ]] || kfail "preview lacks kernel or size: $OUTPUT"

    KT_AVAIL=150000
    OUTPUT=$(kernel_update <<< y 2>&1) && kfail 'update allowed without disk space'
    [[ "$OUTPUT" = *'磁盘空间不足'* ]] || kfail "space message: $OUTPUT"
    ! grep -q -- '-y .* install ' "$K/log" || kfail 'install ran without disk space'
    KT_AVAIL=4000000

    echo 'Remv important-package [1.0]' >> "$K/sim"
    OUTPUT=$(kernel_update <<< y 2>&1) && kfail 'update allowed although apt would remove packages'
    [[ "$OUTPUT" = *important-package* ]] || kfail "removal blocker message: $OUTPUT"
    grep -v '^Remv' "$K/sim" > "$K/sim.new"; mv "$K/sim.new" "$K/sim"

    OUTPUT=$(kernel_update <<< $'y\nreboot' 2>&1) || kfail "update failed: $OUTPUT"
    grep -q -- '-y .* install linux-image-cloud-amd64$' "$K/log" || kfail 'metapackage not installed'
    [ "$(kernel_state_get expected)" = "$KT_NEW" ] && [ "$(kernel_state_get previous)" = "$KT_RUN" ] || kfail 'update state not recorded'
    ! grep -q '^reboot$' "$K/log" || kfail 'rebooted without the exact word REBOOT'
    [ "$(kernel_pending_release)" = "$KT_NEW" ] || kfail 'installed kernel not reported as pending'
    kernel_audit_line >/dev/null 2>&1 && kfail 'audit ignored a kernel waiting for reboot'
    OUTPUT=$(kernel_state_report 2>&1); [[ "$OUTPUT" = *'等待重启'* ]] && [ -f "$K/state" ] || kfail "pending state: $OUTPUT"
    OUTPUT=$(kernel_reboot_prompt <<< REBOOT 2>&1) || kfail "reboot prompt failed: $OUTPUT"
    grep -q '^reboot$' "$K/log" || kfail 'REBOOT did not request a reboot'

    # After the reboot: report once whether the new kernel is running.
    echo boot-2 > "$K/boot_id"
    OUTPUT=$(kernel_state_report 2>&1); [[ "$OUTPUT" = *'没有进入新内核'* ]] || kfail "failed switch not reported: $OUTPUT"
    [ ! -e "$K/state" ] || kfail 'failed-switch report must not repeat'
    kernel_state_write "$KT_NEW" "$KT_RUN" || kfail 'state write'
    OUTPUT=$(KT_RUN=$KT_NEW; kernel_state_report 2>&1); [[ "$OUTPUT" = *'已启动到新内核'* ]] || kfail "successful switch not reported: $OUTPUT"
    [ ! -e "$K/state" ] || kfail 'success report must not repeat'

    # Nothing to install: say so, and remind about the kernel still waiting for a reboot.
    printf '0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.\n' > "$K/sim"
    OUTPUT=$(kernel_update <<< '' 2>&1) || kfail "up-to-date run failed: $OUTPUT"
    [[ "$OUTPUT" = *'已是最新'* && "$OUTPUT" = *'需要重启'* ]] || kfail "up-to-date message: $OUTPUT"

    # Cleanup keeps the running and the newest kernel and never widens the removal.
    KT_OLD=6.1.0-25-cloud-amd64
    mk_kernel "$KT_OLD"; db_add "linux-image-$KT_OLD" 6.1.106-3; db_add "linux-headers-$KT_OLD" 6.1.106-3
    [ "$(kernel_newest_installed)" = "$KT_NEW" ] || kfail "version order: $(kernel_installed_list)"
    echo 'Remv dkms-module [1.0]' > "$K/purge-extra"
    OUTPUT=$(kernel_cleanup <<< y 2>&1) && kfail "cleanup allowed although apt would remove more: $OUTPUT"
    [[ "$OUTPUT" = *dkms-module* ]] || kfail "cleanup blocker message: $OUTPUT"
    rm "$K/purge-extra"
    OUTPUT=$(kernel_cleanup <<< y 2>&1) || kfail "cleanup failed: $OUTPUT"
    ! grep -q "linux-image-$KT_OLD\|linux-headers-$KT_OLD" "$K/db" || kfail 'old kernel packages left installed'
    grep -q "linux-image-$KT_RUN" "$K/db" && grep -q "linux-image-$KT_NEW" "$K/db" || kfail 'cleanup removed the running or newest kernel'
    OUTPUT=$(kernel_cleanup <<< y 2>&1) || kfail "second cleanup failed: $OUTPUT"
    [[ "$OUTPUT" = *'没有可清理'* ]] || kfail "nothing-to-clean message: $OUTPUT"
    OUTPUT=$(KT_RUN=6.9.9-custom; kernel_cleanup <<< y 2>&1) && kfail 'cleanup ran although the running kernel is not a package'
    [[ "$OUTPUT" = *'无法判断'* ]] || kfail "unknown running kernel message: $OUTPUT"

    # A kernel that did not install completely: no reboot offer, and it can be taken out again.
    KT_BAD=6.1.0-32-cloud-amd64
    printf '%s\n' "Inst linux-image-$KT_BAD (6.1.129-1 Debian-Security:12/stable-security [amd64])" \
        'Inst linux-image-cloud-amd64 [6.1.128-1] (6.1.129-1 Debian-Security:12/stable-security [amd64])' > "$K/sim"
    install_effect() { mk_kernel "$KT_BAD" noinitrd; db_add "linux-image-$KT_BAD" 6.1.129-1; }
    : > "$K/log"; rm -f "$K/state"
    OUTPUT=$(kernel_update <<< $'y\ny' 2>&1) && kfail 'incomplete kernel reported as success'
    [[ "$OUTPUT" = *'没有安装完整'* && "$OUTPUT" = *initramfs* ]] || kfail "incomplete kernel message: $OUTPUT"
    [ ! -e "$K/state" ] || kfail 'incomplete kernel recorded as pending'
    ! grep -q '^reboot$' "$K/log" || kfail 'reboot offered after an incomplete install'
    grep -q -- "-y .* purge linux-image-$KT_BAD\$" "$K/log" || kfail 'incomplete kernel not removed on request'
    rm -rf "$K/boot/vmlinuz-$KT_BAD" "$K/modules/$KT_BAD"
    grep -v "$KT_BAD" "$K/boot/grub/grub.cfg" > "$K/grub.new"; mv "$K/grub.new" "$K/boot/grub/grub.cfg"

    # A failed download leaves nothing behind: plain failure, no "do not reboot" alarm.
    install_effect() { :; }
    : > "$K/log"
    OUTPUT=$(APT_INSTALL_RC=100; kernel_update <<< $'y\ny' 2>&1) && kfail 'failed download reported as success'
    [[ "$OUTPUT" = *'没有装上'* && "$OUTPUT" != *'没有安装完整'* ]] || kfail "failed download message: $OUTPUT"
    ! grep -q ' purge ' "$K/log" || kfail 'failed download offered a removal'
    [ ! -e "$K/state" ] || kfail 'failed download recorded as pending'

    # A rebuild under the same kernel release cannot be told apart by uname -r: no pending state.
    printf '%s\n' "Inst linux-image-$KT_RUN [6.1.119-1] (6.1.119-2 Debian-Security:12/stable-security [amd64])" > "$K/sim"
    : > "$K/log"; rm -f "$K/state"
    OUTPUT=$(kernel_update <<< $'y\n' 2>&1) || kfail "in-place upgrade failed: $OUTPUT"
    [[ "$OUTPUT" = *'原地升级'* ]] || kfail "in-place upgrade not explained: $OUTPUT"
    [ ! -e "$K/state" ] || kfail 'in-place upgrade recorded a release that is already running'

    # Debian backports: add the source from the mirror in use, and take it back when nothing was installed.
    printf 'Release: bookworm\nRepo-URI: http://mirror.example/debian/\n\nRelease: bookworm-security\nRepo-URI: http://mirror.example/debian-security/\n' > "$K/indextargets"
    echo ' linux-image-cloud-amd64 | 6.12.9-1~bpo12+1 | http://mirror.example/debian bookworm-backports/main amd64 Packages' > "$K/madison"
    KT_BPO=6.12.9+bpo-cloud-amd64
    printf '%s\n' "Inst linux-image-$KT_BPO (6.12.9-1~bpo12+1 Debian Backports:stable-backports [amd64])" \
        'Inst linux-image-cloud-amd64 [6.1.128-1] (6.12.9-1~bpo12+1 Debian Backports:stable-backports [amd64])' > "$K/sim"
    OUTPUT=$(kernel_newer_track <<< $'y\nn' 2>&1) || kfail "declined backports switch failed: $OUTPUT"
    [ ! -e "$KERNEL_BACKPORTS_LIST" ] || kfail 'backports source left behind after cancelling'
    install_effect() { mk_kernel "$KT_BPO"; db_add "linux-image-$KT_BPO" '6.12.9-1~bpo12+1'; }
    : > "$K/log"
    OUTPUT=$(kernel_newer_track <<< $'y\ny\n' 2>&1) || kfail "backports switch failed: $OUTPUT"
    grep -qx 'deb http://mirror.example/debian bookworm-backports main' "$KERNEL_BACKPORTS_LIST" || kfail "backports source: $(cat "$KERNEL_BACKPORTS_LIST" 2>&1)"
    grep -q -- '-y .* -t bookworm-backports install linux-image-cloud-amd64$' "$K/log" || kfail 'backports kernel not installed from backports'
    [ "$(kernel_state_get expected)" = "$KT_BPO" ] || kfail 'backports kernel not recorded'
    printf 'Release: bookworm-backports\nRepo-URI: http://mirror.example/debian/\n' >> "$K/indextargets"
    rm -f "$KERNEL_BACKPORTS_LIST"; printf '0 upgraded.\n' > "$K/sim"
    OUTPUT=$(kernel_newer_track <<< '' 2>&1) || kfail "repeat backports switch failed: $OUTPUT"
    [ ! -e "$KERNEL_BACKPORTS_LIST" ] || kfail 'backports source duplicated although already enabled'
    [[ "$OUTPUT" = *'没有比当前更新'* ]] || kfail "repeat backports message: $OUTPUT"

    # Ubuntu HWE: LTS only, and the full metapackage follows the image metapackage.
    (
        : > "$K/db"; : > "$K/log"; KT_RUN=6.8.0-45-generic; rm -f "$K/state"
        printf 'ID=ubuntu\nVERSION_ID="24.04"\nVERSION="24.10 (Oracular Oriole)"\n' > "$K/os-release"
        OUTPUT=$(kernel_newer_track <<< y 2>&1) && kfail 'HWE offered on a non-LTS release'
        printf 'ID=ubuntu\nVERSION_ID="24.04"\nVERSION="24.04.2 LTS (Noble Numbat)"\n' > "$K/os-release"
        mk_kernel "$KT_RUN"; db_add "linux-image-$KT_RUN" 6.8.0-45.45
        db_add linux-image-virtual 6.8.0-45.45 "linux-image-$KT_RUN"; db_add linux-virtual 6.8.0-45.45
        for NAME in linux-image-virtual-hwe-24.04 linux-virtual-hwe-24.04; do
            printf '  Installed: (none)\n  Candidate: 6.11.0-17.17~24.04.2\n' > "$K/policy-$NAME"
        done
        printf '  Installed: (none)\n  Candidate: (none)\n' > "$K/policy-linux-headers-virtual-hwe-24.04"
        KT_HWE=6.11.0-17-generic
        printf '%s\n' "Inst linux-image-$KT_HWE (6.11.0-17.17~24.04.2 Ubuntu:24.04/noble-updates [amd64])" \
            'Inst linux-image-virtual-hwe-24.04 (6.11.0-17.17~24.04.2 Ubuntu:24.04/noble-updates [amd64])' > "$K/sim"
        install_effect() { mk_kernel "$KT_HWE"; db_add "linux-image-$KT_HWE" '6.11.0-17.17~24.04.2'; }
        OUTPUT=$(kernel_newer_track <<< $'y\n' 2>&1) || kfail "HWE switch failed: $OUTPUT"
        grep -q -- '-y .* install linux-image-virtual-hwe-24.04 linux-virtual-hwe-24.04$' "$K/log" || kfail "HWE package set: $(cat "$K/log")"
        db_add linux-image-virtual-hwe-24.04 6.11.0-17.17 "linux-image-$KT_HWE"
        OUTPUT=$(KT_RUN=$KT_HWE; kernel_newer_track <<< y 2>&1) || kfail "HWE repeat failed: $OUTPUT"
        [[ "$OUTPUT" = *'已经在 HWE'* ]] || kfail "HWE repeat message: $OUTPUT"
        # The original metapackage still depends on the release kernel: that one is not an old kernel.
        OUTPUT=$(KT_RUN=$KT_HWE; kernel_cleanup <<< y 2>&1) || kfail "cleanup after HWE failed: $OUTPUT"
        [[ "$OUTPUT" = *'没有可清理'* && "$OUTPUT" = *'内核元包管理'* ]] || kfail "kernel held by a metapackage was offered for removal: $OUTPUT"
        db_del linux-image-virtual
        OUTPUT=$(KT_RUN=$KT_HWE; kernel_cleanup <<< y 2>&1) || kfail "cleanup without the old metapackage failed: $OUTPUT"
        ! grep -q "^linux-image-6.8.0-45-generic" "$K/db" || kfail 'released kernel not cleaned after its metapackage was removed'
    ) || exit 1

    # RHEL family: the new release comes from check-update, old kernels go by exact name.
    (
        KT_PM=dnf; KT_RUN=5.14.0-427.13.1.el9_4.x86_64; KT_NEWVR=5.14.0-503.14.1.el9_5; rm -f "$K/state"; : > "$K/log"
        rm -rf "$K/boot" "$K/modules"; mkdir -p "$K/boot/loader/entries" "$K/modules"
        mk_el() {
            echo kernel > "$K/boot/vmlinuz-$1"; echo initrd > "$K/boot/initramfs-$1.img"; mkdir -p "$K/modules/$1"
            echo "linux /vmlinuz-$1" > "$K/boot/loader/entries/id-$1.conf"
        }
        mk_el "$KT_RUN"; printf '%s\n' 5.14.0-427.13.1.el9_4 > "$K/rpmdb"
        rpm() {
            local ARGS=" $* " V LAST="${*: -1}"
            case "$ARGS" in
                *" -qf "*) echo kernel-core; return 0 ;;
                *" -e --test "*) return 0 ;;
                *" --qf "*) while read -r V; do echo "$V.x86_64 kernel-core-$V.x86_64 $V"; done < "$K/rpmdb"; return 0 ;;
            esac
            case "$LAST" in
                kernel-core|kernel-modules) return 0 ;;
                kernel-core-*|kernel-modules-*) V=${LAST#kernel-core-}; V=${V#kernel-modules-}; grep -qx "${V%.x86_64}" "$K/rpmdb" ;;
                *) return 1 ;;
            esac
        }
        grubby() { echo "$K/boot/vmlinuz-$KT_NEWVR.x86_64"; }
        dnf() {
            local V
            echo "dnf $*" >> "$K/log"
            case " $* " in
                *" check-update "*) printf 'kernel-core.x86_64    %s    baseos\nkernel-modules.x86_64    %s    baseos\n' "$KT_NEWVR" "$KT_NEWVR"; return 100 ;;
                *" upgrade "*) mk_el "$KT_NEWVR.x86_64"; echo "$KT_NEWVR" >> "$K/rpmdb" ;;
                *" remove "*) for V in "$@"; do case "$V" in kernel-core-*) V=${V#kernel-core-}; grep -vx "${V%.x86_64}" "$K/rpmdb" > "$K/rpmdb.new"; mv "$K/rpmdb.new" "$K/rpmdb" ;; esac; done ;;
            esac
            return 0
        }
        OUTPUT=$(kernel_update <<< $'y\n' 2>&1) || kfail "dnf update failed: $OUTPUT"
        grep -q 'dnf -y upgrade kernel-core kernel-modules$' "$K/log" || kfail "dnf package set: $(cat "$K/log")"
        [ "$(kernel_state_get expected)" = "$KT_NEWVR.x86_64" ] || kfail "dnf release not derived: $(kernel_state_get expected)"
        [ "$(kernel_pending_release)" = "$KT_NEWVR.x86_64" ] || kfail 'dnf pending kernel'
        echo 5.14.0-362.8.1.el9_3 >> "$K/rpmdb"; mk_el 5.14.0-362.8.1.el9_3.x86_64
        OUTPUT=$(kernel_cleanup <<< y 2>&1) || kfail "dnf cleanup failed: $OUTPUT"
        grep -q 'dnf -y remove kernel-core-5.14.0-362.8.1.el9_3.x86_64 kernel-modules-5.14.0-362.8.1.el9_3.x86_64$' "$K/log" || kfail "dnf cleanup set: $(cat "$K/log")"
        OUTPUT=$(kernel_newer_track 2>&1) && kfail 'newer series offered on RHEL'
        [[ "$OUTPUT" = *ELRepo* ]] || kfail "RHEL newer-series message: $OUTPUT"
    ) || exit 1

    # Alpine: one kernel per series, release derived from the package version.
    (
        KT_PM=apk; KT_RUN=6.6.58-0-virt; rm -f "$K/state"; : > "$K/log"; echo 6.6.58-r0 > "$K/apkver"
        rm -rf "$K/boot" "$K/modules"; mkdir -p "$K/boot/extlinux" "$K/modules/$KT_RUN"
        echo kernel > "$K/boot/vmlinuz-virt"; echo initrd > "$K/boot/initramfs-virt"
        echo 'LINUX vmlinuz-virt' > "$K/boot/extlinux/extlinux.conf"
        kernel_apk_diskless() { return 1; }
        apk() {
            echo "apk $*" >> "$K/log"
            case " $* " in
                *" info -e linux-virt "*) return 0 ;;
                *" info -e "*) return 1 ;;
                *" info -v "*) echo "linux-virt-$(cat "$K/apkver")"; echo 'linux-firmware-none-20240513-r0' ;;
                *" --simulate "*) [ "$(cat "$K/apkver")" = 6.6.63-r0 ] && echo 'OK: 100 MiB in 50 packages' || echo '(1/1) Upgrading linux-virt (6.6.58-r0 -> 6.6.63-r0)' ;;
                *" add --upgrade "*) echo 6.6.63-r0 > "$K/apkver"; rm -rf "$K/modules/$KT_RUN"; mkdir -p "$K/modules/6.6.63-0-virt" ;;
            esac
            return 0
        }
        [ "$(kernel_installed_list)" = '6.6.58-0-virt linux-virt 6.6.58-r0' ] || kfail "apk kernel list: $(kernel_installed_list)"
        OUTPUT=$(kernel_update <<< $'y\n' 2>&1) || kfail "apk update failed: $OUTPUT"
        [[ "$OUTPUT" = *'没有可回退'* ]] || kfail "apk preview lacks the no-fallback warning: $OUTPUT"
        [ "$(kernel_state_get expected)" = 6.6.63-0-virt ] || kfail "apk release not derived: $(kernel_state_get expected)"
        [ "$(kernel_pending_release)" = 6.6.63-0-virt ] || kfail 'apk pending kernel'
        OUTPUT=$(kernel_update <<< '' 2>&1) || kfail "apk repeat failed: $OUTPUT"
        [[ "$OUTPUT" = *'已是最新'* ]] || kfail "apk up-to-date message: $OUTPUT"
        kernel_apk_diskless() { return 0; }
        OUTPUT=$(kernel_update <<< y 2>&1) && kfail 'diskless Alpine was not refused'
        [[ "$OUTPUT" = *update-kernel* ]] || kfail "diskless message: $OUTPUT"
    ) || exit 1
)

echo "Fault injection tests passed."
