#!/usr/bin/env bash
# Menu fixtures only: never install, alter networking, DD a disk or reboot.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export VPS_TOOLS_TEST_MODE=1 LC_ALL=C
# shellcheck source=/dev/null
source "$ROOT/SSH-Hardening.sh"
fail() { echo "Menu test failed: $*" >&2; exit 1; }
safe_clear() { :; }
audit_action() { :; }
sleep() { :; }
python3() { fail 'layout invoked Python'; }

[[ $(vis_len 'SSH 工具集') = 10 ]] || fail 'CJK cell width'
[[ $(vis_len '●  防火墙  未安装') = 17 ]] || fail 'status cell width'
[[ $(vis_len $'\033[31m中文\033[0m é') = 6 ]] || fail 'ANSI/combining width'
[[ $(vis_len '') = 0 ]] || fail 'empty width'
for COLS in 36 65 66 76; do
    export COLUMNS=$COLS
    for LABEL in 'SSH 工具集' 'BBR TCP 调优' 'DNS 优化' '系统换源' 'Caddy 管理' 'Docker 管理'; do
        OUT=$(menu_pair 1 "$LABEL" '@R@' 'DDNS')
        if [ "$COLS" -ge 66 ]; then
            [[ "$OUT" != *$'\n'* ]] || fail "unexpected stacking: $LABEL/$COLS"
            PREFIX=${OUT%%@R@*}
            [[ $(vis_len "$PREFIX") = "$((COLS / 2))" ]] || fail "right column: $LABEL/$COLS"
        else
            [[ "$OUT" = *$'\n'* ]] || fail "compact menu: $COLS"
        fi
    done
    for LABEL in SSH BBR 防火墙 DDNS; do
        OUT=$(status_pair "$LABEL" 未安装 inactive RIGHT 未安装 inactive)
        if [ "$COLS" -ge 66 ]; then
            PREFIX=${OUT%%RIGHT*}
            [[ $(vis_len "$PREFIX") = "$((COLS / 2 + 3))" ]] || fail "status column: $LABEL/$COLS"
        else
            [[ "$OUT" = *$'\n'* ]] || fail "compact status: $COLS"
        fi
    done
done
export COLUMNS=76
OUT=$(menu_pair 1 '这是一段很长很长很长很长的菜单标签' 2 DDNS)
[[ "$OUT" = *$'\n'* ]] || fail 'long left menu must stack'
OUT=$(status_pair SSH '58585 · 超长公钥状态说明超长公钥状态说明' active RIGHT okay active)
[[ "$OUT" = *$'\n'* ]] || fail 'long status must stack'
OUT=$(menu_pair 1 SSH 2 '这是一段很长很长很长很长很长的右列菜单标签')
[[ "$OUT" = *$'\n'* ]] || fail 'long right menu must stack'
menu_pair 1 单项 >/dev/null || fail 'single menu returned failure'
status_pair SSH okay active >/dev/null || fail 'single status returned failure'

CHOICE=stale
menu_read CHOICE 'test' <<< 0
[[ "$CHOICE" = 0 ]] || fail '0 must return to caller'
if menu_read CHOICE 'test' </dev/null; then fail 'EOF must propagate'; fi
OUT=$(menu_read CHOICE 'test' <<< 00; echo SURVIVED)
[[ "$OUT" != *SURVIVED* ]] || fail '00 did not exit'
menu_read CHOICE 'test' defer-exit <<< 00
[[ "$CHOICE" = 00 ]] || fail 'deferred exit lost cleanup opportunity'
OUT=$(ui_pause <<< 00; echo SURVIVED)
[[ "$OUT" != *SURVIVED* ]] || fail '00 swallowed by pause'
menu_read CHOICE 'test' <<< 0
ui_pause <<< 00 # The return pause must not consume another key or exit.

# All menu selectors must use the central reader, show both navigation keys,
# and handle EOF. This also catches newly added menus forgetting their footer.
awk '
    /^[a-zA-Z_][a-zA-Z_0-9]*\(\) \{/ { nav=0 }
    /menu_pair "0" .*"00"/ || /reinstall_menu_item "00"/ { nav=1 }
    /^[[:space:]]*menu_read / {
        if (!nav || $0 !~ /\|\|/) { print FILENAME ":" FNR ": missing navigation/EOF guard"; bad=1 }
        nav=0; count++
    }
    /read -rp.*(选择|编号|规则 ID|协议 \[)/ { print FILENAME ":" FNR ": unmanaged selector"; bad=1 }
    END { if (count<90) { print "selector inventory unexpectedly small: " count; bad=1 }; exit bad }
' "$ROOT"/src/modules/*.sh || fail 'menu inventory'

print_header() { printf 'HEADER:%s\n' "$1"; }
software_package_manager() { echo apt; }
software_install_packages() { fail 'unexpected package installation'; }
reinstall_download_engine() { fail 'unexpected download'; }
for FN in software_reinstall_menu common_software_menu system_reinstall_menu; do
    OUT=$("$FN" <<< 0; echo RETURNED)
    [[ "$OUT" = *RETURNED* ]] || fail "$FN 0"
    OUT=$("$FN" <<< 00; echo SURVIVED)
    [[ "$OUT" != *SURVIVED* ]] || fail "$FN 00"
    "$FN" </dev/null >/dev/null || fail "$FN EOF"
done
common_software_menu <<< $'1 00\n0' >/dev/null
common_software_menu <<< $'1,0\n0' >/dev/null
common_software_menu <<< $'1\t00\n0' >/dev/null

# Reproduce resolved stub mode without touching the host resolver or network.
(
    mkdir -p "$TMP/run/systemd/resolve"
    printf 'nameserver 127.0.0.53\n' > "$TMP/run/systemd/resolve/stub-resolv.conf"
    ln -s "$TMP/run/systemd/resolve/stub-resolv.conf" "$TMP/resolv.conf"
    dns_resolv_path() { echo "$TMP/resolv.conf"; }
    svc_is_active() { [ "$1" = systemd-resolved ]; }
    default_iface() { echo eth0; }
    dns_detect_network() { echo true:true; }
    DNS_TEST_V4='1.1.1.1 8.8.8.8'
    DNS_TEST_V6='2606:4700:4700::1111 2001:4860:4860::8888'
    DNS_TEST_LIST="$DNS_TEST_V4 $DNS_TEST_V6"
    resolvectl() {
        case "$*" in
            dns) printf 'Global: %s\nLink 2 (eth0): %s\nLink 3 (empty):\n' "$DNS_TEST_LIST" "$DNS_TEST_LIST" ;;
            'dns eth0') printf 'Link 2 (eth0): %s\n' "$DNS_TEST_LIST" ;;
            'dns eth0 '*) shift 2; DNS_TEST_LIST="$*" ;;
            'domain eth0 ~.') : ;;
            *) fail "unexpected resolvectl $*" ;;
        esac
    }
    declare -F dns_resolved_groups >/dev/null || fail 'missing resolved DNS display'
    OUT=$(dns_show_current)
    [[ "$OUT" = *'全局 · 网卡 eth0'* && "$OUT" != *127.0.0.53* && "$OUT" != *empty* ]] || fail 'stub or duplicate scopes'
    for DNS_TEST_IP in $DNS_TEST_LIST; do
        [[ $(grep -Fc "$DNS_TEST_IP" <<< "$OUT") = 1 ]] || fail "missing or duplicate DNS $DNS_TEST_IP"
    done
    OUT=$(dns_menu <<< 0)
    [[ "$OUT" = *'全局 · 网卡 eth0'* && "$OUT" != *127.0.0.53* ]] || fail 'DNS menu shows stub'

    dns_rollback_commands() { :; }
    safety_arm() { :; }
    safety_confirm() { echo CONFIRMED; }
    svc_restart() { [ "$1" = systemd-resolved ]; }
    getent() { return 0; }
    # shellcheck disable=SC2034 # used by the sourced module
    DNS_RESOLVED_CONFIG="$TMP/resolved.conf"
    DNS_TEST_LIST=9.9.9.9
    OUT=$(dns_write "$DNS_TEST_V4" "$DNS_TEST_V6" true <<< y)
    [[ "$OUT" = *'当前 DNS'*9.9.9.9*'目标'*'更新后 DNS'*1.1.1.1*2001:4860:4860::8888*CONFIRMED* &&
       "$OUT" != *127.0.0.53* && "${OUT#*更新后 DNS}" != *9.9.9.9* ]] || fail 'DNS preview or fresh readback'

    resolvectl() { printf 'Global: 1.1.1.1 8.8.8.8\nLink 2 (eth0): 8.8.8.8 1.1.1.1\nLink 4 (vpn0): fd00:: 10.0.0.1\n'; }
    OUT=$(dns_show_current)
    [[ "$OUT" = *全局*1.1.1.1*eth0*8.8.8.8*vpn0*fd00::*10.0.0.1* ]] || fail 'distinct per-link DNS or order lost'
    resolvectl() { return 1; }
    OUT=$(dns_show_current)
    [[ "$OUT" = *127.0.0.53*本地解析入口*上游未知* ]] || fail 'unavailable resolver not labelled'
    resolvectl() { printf 'Global:\nLink 2 (eth0):\n'; }
    [[ $(dns_show_current) = *上游未知* ]] || fail 'empty DNS response'
    dns_resolv_path() { echo "$TMP/static.conf"; }
    printf ' nameserver 9.9.9.9 # static\nnameserver 9.9.9.9\nnameserver ::1\n' > "$TMP/static.conf"
    resolvectl() { echo 'Global: 1.1.1.1'; }
    OUT=$(dns_show_current)
    [[ "$OUT" = *9.9.9.9*IPv4*::1*IPv6* && "$OUT" != *1.1.1.1* && "$OUT" != *9.9.9.9*9.9.9.9* ]] || fail 'static DNS display'
)

# All monitor pages share isolated defaults; cancel/exit must not save or send.
(
    monitor_alert_cfg() { echo "$TMP/monitor.conf"; }
    monitor_alert_load_cfg || true # missing optional settings use defaults
    monitor_alert_load_cfg() { :; }
    monitor_alert_save_cfg() { fail 'navigation saved monitor config'; }
    monitor_alert_install_cron() { fail 'navigation installed cron'; }
    monitor_alert_test_snapshot() { fail 'navigation sent a notification'; }
    monitor_traffic_ensure_baseline() { :; }
    monitor_traffic_cycle_ensure_baseline() { :; }
    monitor_traffic_usage_text() { echo 0; }
    monitor_traffic_usage_triplet() { echo '0 0 0'; }
    monitor_alert_cron_status() { echo absent; }
    monitor_alert_next_daily_time() { echo none; }
    monitor_alert_host_label() { echo fixture; }
    monitor_alert_configured_without_cron() { return 1; }
    for FN in monitor_alert_home_menu monitor_alert_service_menu monitor_alert_notify_menu \
        monitor_alert_resource_menu monitor_alert_service_checks_menu monitor_alert_traffic_menu \
        monitor_alert_daily_menu monitor_alert_renew_menu monitor_alert_advanced_menu \
        monitor_alert_quick_setup_menu monitor_alert_legacy_config_menu \
        system_toolbox_menu config_transfer_menu stun_nat_menu qga_menu kernel_menu login_security_logs; do
        OUT=$("$FN" <<< 0; echo RETURNED)
        [[ "$OUT" = *RETURNED* ]] || fail "$FN 0"
        OUT=$("$FN" <<< 00; echo SURVIVED)
        [[ "$OUT" != *SURVIVED* ]] || fail "$FN 00"
        "$FN" </dev/null >/dev/null || fail "$FN EOF"
    done
    for SUBMENU in 2 3 4 7; do
        OUT=$(monitor_alert_legacy_config_menu <<< "$SUBMENU"$'\n0\n0')
        [[ $(printf '%s\n' "$OUT" | grep -c '^HEADER:监控告警配置') = 2 ]] || fail 'legacy monitor skipped parent'
    done
)
(
    ufw() { [ "$1" = status ] || fail 'navigation deleted firewall rule'; echo '[1] 22 ALLOW'; }
    for FN in ufw_del_port ufw_del_ip; do
        "$FN" <<< 0 >/dev/null
        OUT=$("$FN" <<< 00; echo SURVIVED)
        [[ "$OUT" != *SURVIVED* ]] || fail "$FN 00"
    done
    docker() { echo 'fixture|fixture|running|image'; }
    if docker_select_container <<< 0 >/dev/null; then fail 'cancel selected a container'; fi
    OUT=$(docker_select_container <<< 00; echo SURVIVED)
    [[ "$OUT" != *SURVIVED* ]] || fail 'container selector swallowed 00'
)

# Real DD post-preparation menu; mocked reboot backend records every request.
reinstall_request_reboot() { printf 'reboot\n' >> "$TMP/reboots"; return "${REBOOT_RC:-0}"; }
for INPUT in 0 00 '' $'1\n\n0' $'1\nno\n0'; do
    (reinstall_reboot_menu <<< "$INPUT") >/dev/null
    [[ ! -e "$TMP/reboots" ]] || fail 'unconfirmed reboot'
done
reinstall_reboot_menu </dev/null >/dev/null
reinstall_reboot_menu <<< $'1\nREBOOT' >/dev/null
[[ $(wc -l < "$TMP/reboots" | tr -d ' ') = 1 ]] || fail 'confirmed reboot count'
REBOOT_RC=1
if reinstall_reboot_menu <<< $'1\nREBOOT' > "$TMP/failed-reboot"; then fail 'failed reboot reported success'; fi
[[ $(wc -l < "$TMP/reboots" | tr -d ' ') = 2 ]] || fail 'failed reboot retried'
grep -q '重启请求失败' "$TMP/failed-reboot" || fail 'reboot failure message'

# Upstream success is mandatory. No real downloader/engine/host introspection.
(
    # shellcheck disable=SC2034 # read by the generated script
    REINSTALL_EFI_DIR="$TMP/efi"
    reinstall_is_container() { return 1; }
    findmnt() { echo /dev/mock1; }
    lsblk() { echo mock; }
    systemd-detect-virt() { echo kvm; }
    get_config() { echo 58585; }
    # shellcheck disable=SC2034 # production runner consumes this array
    reinstall_collect_auth_args() { REINSTALL_AUTH_ARGS=(--ssh-port 58585); }
    reinstall_download_engine() { return "${DOWNLOAD_RC:-0}"; }
    reinstall_debian13_prepare() {
        [ "${DOWNLOAD_RC:-0}" = 0 ] || return 1
        printf '%s\n' "$*" >> "$TMP/preseed-engine"
        return "$ENGINE_RC"
    }
    bash() { printf '%s\n' "$*" >> "$TMP/engine"; return "$ENGINE_RC"; }
    reinstall_reboot_menu() { echo ready >> "$TMP/ready"; }
    (
        systemd-detect-virt() { echo microsoft; }
        dmesg() { printf '%s\n' "$SB_LOG"; }
        mokutil() { printf '%s\n' "$SB_MOK"; }
        reinstall_collect_auth_args() { fail 'secure boot reached SSH credentials'; }
        reinstall_debian13_prepare() { fail 'secure boot reached Debian 13 preparation'; }
        reinstall_download_engine() { fail 'secure boot reached download'; }
        reinstall_reboot_menu() { fail 'secure boot reached reboot'; }
        SB_LOG='[    0.000000] secureboot: Secure boot enabled'
        SB_MOK=''
        [ "$(reinstall_secure_boot_state)" = legacy ] || fail 'legacy boot misdetected'
        mkdir -p "$REINSTALL_EFI_DIR/efivars"
        SB_VAR="$REINSTALL_EFI_DIR/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
        if reinstall_run_target Debian debian 13 <<< ERASE-ALL-DATA > "$TMP/blocked"; then fail 'Hyper-V Secure Boot accepted'; fi
        grep -Fq 'Secure Boot' "$TMP/blocked" && grep -Fq 'Hyper-V' "$TMP/blocked" || fail 'missing Hyper-V guidance'
        ! grep -Fq ERASE-ALL-DATA "$TMP/blocked" || fail 'Secure Boot checked after destructive confirmation'
        SB_LOG=''
        SB_MOK='SecureBoot enabled'
        if reinstall_run_target RAW dd --img https://example.invalid/file.raw <<< ERASE-ALL-DATA >/dev/null; then fail 'RAW accepted Secure Boot'; fi
        SB_MOK=''
        printf '\007\000\000\000\001' > "$SB_VAR"
        [ "$(reinstall_secure_boot_state)" = enabled ] || fail 'EFI SecureBoot=1'
        printf '\007\000\000\000\000' > "$SB_VAR"
        [ "$(reinstall_secure_boot_state)" = disabled ] || fail 'EFI SecureBoot=0'
        SB_LOG='secureboot: Secure boot enabled'
        [ "$(reinstall_secure_boot_state)" = enabled ] || fail 'conflicting enabled log ignored'
        : > "$SB_VAR"
        SB_LOG='secureboot: Secure boot disabled'
        [ "$(reinstall_secure_boot_state)" = disabled ] || fail 'disabled boot log'
        SB_LOG=''
        SB_MOK='SecureBoot disabled'
        [ "$(reinstall_secure_boot_state)" = disabled ] || fail 'disabled mokutil'
        mokutil() { return 1; }
        dmesg() { return 1; }
        [ "$(reinstall_secure_boot_state)" = unknown ] || fail 'unknown Secure Boot reported disabled'
        reinstall_secure_boot_check kvm > "$TMP/unknown"
        grep -Fq 'status unknown' "$TMP/unknown" || fail 'unknown Secure Boot warning missing'
    )
    # shellcheck disable=SC2034 # isolate the remaining cases from the host
    REINSTALL_EFI_DIR="$TMP/no-efi"
    ENGINE_RC=1
    if reinstall_run_target Debian debian 13 <<< ERASE-ALL-DATA >/dev/null; then fail 'failed engine accepted'; fi
    [[ ! -e "$TMP/ready" ]] || fail 'failed engine exposed reboot'
    ENGINE_RC=0
    DOWNLOAD_RC=1
    if reinstall_run_target Debian debian 13 <<< ERASE-ALL-DATA >/dev/null; then fail 'failed download accepted'; fi
    [[ ! -e "$TMP/ready" ]] || fail 'failed download exposed reboot'
    DOWNLOAD_RC=0
    reinstall_run_target Debian debian 13 <<< cancel >/dev/null
    [[ ! -e "$TMP/ready" ]] || fail 'cancelled engine exposed reboot'
    reinstall_run_target Debian debian 13 <<< ERASE-ALL-DATA >/dev/null
    [[ $(wc -l < "$TMP/ready" | tr -d ' ') = 1 ]] || fail 'success omitted reboot menu'
    grep -q 'debian 13 --ssh-port 58585' "$TMP/preseed-engine" || fail 'Debian 13 bypassed local preseed preparation'
    reinstall_run_target Debian debian 12 <<< ERASE-ALL-DATA >/dev/null
    grep -q 'debian 12 --ssh-port 58585' "$TMP/engine" || fail 'Debian 12 path changed'
    reinstall_run_target RAW dd --img https://example.invalid/image.raw <<< ERASE-ALL-DATA >/dev/null
    [[ $(wc -l < "$TMP/ready" | tr -d ' ') = 3 ]] || fail 'DD omitted reboot menu'
    grep -q 'dd --img https://example.invalid/image.raw --ssh-port 58585' "$TMP/engine" || fail 'DD arguments changed'
)

# The preset subpage must return to parameters, not the Fail2ban root menu.
(
    ui_pause() { :; }
    f2b_set_param() { fail 'preset cancellation changed config'; }
    restart_fail2ban() { fail 'preset cancellation restarted service'; }
    OUT=$(f2b_config_params <<< $'5\n0\n0')
    [[ $(printf '%s\n' "$OUT" | grep -c '^HEADER:Fail2ban 基础参数配置') = 2 ]] || fail 'Fail2ban skipped parent'
)
echo 'Menu layout, navigation inventory and DD reboot safety tests passed.'
