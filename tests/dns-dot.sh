#!/usr/bin/env bash
# No host DNS, service, or network changes. All files and command responses are fixtures.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export VPS_TOOLS_TEST_MODE=1 LC_ALL=C NO_COLOR=1
# shellcheck source=/dev/null
source "$ROOT/SSH-Hardening.sh"
fail() { echo "DNS over TLS: $*" >&2; exit 1; }
declare -F dns_dot_switch >/dev/null || fail 'missing mode switch'
DT_FILE="$TMP/zz-dot.conf"
DT_LIST='1.1.1.1#cloudflare-dns.com 8.8.8.8#dns.google'
DT_ACTIVE=yes DT_FAIL=none DT_MODE=no DT_LINK=no DT_DNS=9.9.9.9
printf 'nameserver 127.0.0.53\n' > "$TMP/resolv.conf"
dns_dot_path() { echo "$DT_FILE"; }
dns_resolv_path() { echo "$TMP/resolv.conf"; }
dns_detect_network() { echo true:true; }
svc_is_active() { [[ "$1" = systemd-resolved && "$DT_ACTIVE" = yes ]]; }
safe_clear() { :; }
print_header() { echo "$1"; }
audit_action() { echo "$*" >> "$TMP/audit"; }
dns_rollback_commands() { echo undo-fixture; }
safety_arm() {
    [[ "$*" = 'dns_dot undo-fixture' ]] || fail 'wrong guard'
    echo arm >> "$TMP/log"
    if [ -f "$DT_FILE" ]; then cp "$DT_FILE" "$TMP/before"; else rm -f "$TMP/before"; fi
    [ "$DT_FAIL" != arm ]
}
safety_confirm() { echo confirm >> "$TMP/log"; }
safety_rollback_now() {
    echo rollback >> "$TMP/log"
    if [ -f "$TMP/before" ]; then cp "$TMP/before" "$DT_FILE"; else rm -f "$DT_FILE"; fi
}
svc_restart() {
    [[ "$1" = systemd-resolved ]] || fail 'unexpected service'
    echo restart >> "$TMP/log"
    [ "$DT_FAIL" != restart ] || return 1
    if [ -f "$DT_FILE" ]; then
        DT_MODE=yes; DT_DNS=$(sed -n '3s/^DNS=//p' "$DT_FILE")
    else
        DT_MODE=no; DT_DNS=9.9.9.9
    fi
    DT_LINK=$DT_MODE
    if [ "$DT_FAIL" = mixed ]; then DT_LINK=no; fi
}
openssl() { fail 'unexpected real TLS probe'; }
timeout() {
    echo "$*" >> "$TMP/probes"
    case "$*" in
        '6 openssl s_client -connect '*' -servername '*' -verify_hostname '*' -verify_return_error -brief')
            [[ "$DT_FAIL" != tls || "$*" != *8.8.8.8* ]] ;;
        '15 resolvectl --cache=no --synthesize=no --protocol=dns --type=A query captive.apple.com')
            [ "$DT_FAIL" != query ] || return 1
            local DT_FLAG=$DT_MODE DT_FROM=network
            if [ "$DT_FAIL" = plain ]; then DT_FLAG=no; fi
            if [ "$DT_FAIL" = cache ]; then DT_FROM=cache; fi
            printf 'captive.apple.com IN A 192.0.2.1\n-- Data is authenticated: no; Data was acquired via local or encrypted transport: %s\n-- Data from: %s\n' "$DT_FLAG" "$DT_FROM" ;;
        *) return 1 ;;
    esac
}
resolvectl() {
    case "$*" in
        dns)
            local DT_SERVERS=$DT_DNS
            if [ "$DT_FAIL" = dns ]; then DT_SERVERS=8.8.4.4; fi
            printf 'Global: %s\nLink 2 (eth0): 9.9.9.9\nLink 3 (unused):\n' "${DT_SERVERS/ /$'\n        '}" ;;
        domain) [ "$DT_FAIL" != domain ] && echo 'Global: ~.' ;;
        dnsovertls)
            [ "$DT_FAIL" != mode ] || return 1
            printf 'Global: %s\nLink 2 (eth0): %s\nLink 3 (unused): no\n' "$DT_MODE" "$DT_LINK" ;;
        *) return 1 ;;
    esac
}
dns_write() { fail 'plain DNS overwrote strict mode'; }
for DT_BAD in '1.2.3.4' '1.2.3.4#' '1.2.3.4#bad..host' '1.2.3.4#-bad.name' '1.2.3.4#foo.bar#bad' \
    '1.2.3.4#dns.test;id' '1.2.3.4#dns.test DNSOverTLS=no' '0.999.1.1#x.y' '::1::1#x.y' '1:2:3#x.y' \
    '1:2:3:4:5:6:7:8::#x.y' '1.2.3.4:53#x.y' $'1.2.3.4#dns.test\nDNSOverTLS=no'; do
    if dns_dot_validate "$DT_BAD"; then fail "accepted $DT_BAD"; fi
done
dns_dot_validate "$DT_LIST" && dns_dot_validate '2606:4700:4700::1111#cloudflare-dns.com' || fail 'valid input'
dns_dot_probe '2606:4700:4700::1111#cloudflare-dns.com'
grep -Fq '[2606:4700:4700::1111]:853 -servername cloudflare-dns.com -verify_hostname cloudflare-dns.com' "$TMP/probes" || fail 'IPv6 SNI'
DT_ACTIVE=no
if dns_dot_switch "$DT_LIST" <<< y >/dev/null; then fail 'inactive resolved accepted'; fi
DT_ACTIVE=yes
echo 'nameserver 8.8.8.8' >> "$TMP/resolv.conf"
if dns_dot_switch "$DT_LIST" <<< y >/dev/null; then fail 'bypass accepted'; fi
printf 'nameserver 127.0.0.53\n' > "$TMP/resolv.conf"
DT_MODE=opportunistic DT_LINK=opportunistic
[[ "$(dns_dot_status)" = *机会式* ]] || fail 'opportunistic'
DT_MODE=yes DT_LINK=no
[[ "$(dns_dot_status)" = *不一致* ]] || fail 'per-link override'
DT_FAIL=mode
[[ "$(dns_dot_status)" = *未知* ]] || fail 'missing runtime state'
if dns_dot_switch "$DT_LIST" <<< y >/dev/null; then fail 'enabled without runtime status'; fi
DT_MODE=no DT_LINK=no DT_FAIL=none
dns_dot_switch "$DT_LIST" <<< n >/dev/null
DT_FAIL=tls
if dns_dot_switch "$DT_LIST" <<< y >/dev/null; then fail 'second certificate failure ignored'; fi
[[ ! -e "$DT_FILE" && ! -e "$TMP/log" ]] || fail 'mutation before approval and probes'
DT_FAIL=none
dns_menu <<< $'8\n1\ny\n\n0\n0' > "$TMP/on"
grep -Fq 'DNS 加密：严格加密' "$TMP/on" && grep -Fq "$DT_LIST" "$TMP/on" || fail 'menu after enable'
[[ "$(cat "$TMP/log")" = $'arm\nrestart\nconfirm' ]] || fail 'enable guard order'
printf '[Resolve]\nDNS=\nDNS=%s\nFallbackDNS=\nDomains=~.\nDNSOverTLS=yes\n' "$DT_LIST" > "$TMP/expected"
cmp "$TMP/expected" "$DT_FILE" || fail 'user template mismatch'
dns_menu <<< $'1\n\n0' > "$TMP/guard"
grep -Fq '切回普通模式' "$TMP/guard" || fail 'unprotected plain preset'
dns_dot_switch '9.9.9.9#dns.quad9.net' <<< y >/dev/null
grep -Fxq 'DNS=9.9.9.9#dns.quad9.net' "$DT_FILE" || fail 'change provider'
DT_FAIL=query
if dns_dot_switch '' <<< y >/dev/null; then fail 'plain DNS query failure ignored'; fi
grep -Fxq 'DNS=9.9.9.9#dns.quad9.net' "$DT_FILE" || fail 'disable rollback'
DT_FAIL=none
dns_menu <<< $'9\ny\n\n0' > "$TMP/off"
[[ ! -e "$DT_FILE" ]] && grep -Fq 'DNS 加密：普通模式' "$TMP/off" || fail 'plain mode'
for DT_FAIL in arm restart mixed dns domain query plain cache; do
    : > "$TMP/log"
    if dns_dot_switch "$DT_LIST" <<< y >/dev/null; then fail "accepted $DT_FAIL failure"; fi
    [[ ! -e "$DT_FILE" ]] || fail "left config after $DT_FAIL"
    if [ "$DT_FAIL" != arm ]; then
        [[ "$(cat "$TMP/log")" = $'arm\nrestart\nrollback' ]] || fail "rollback order $DT_FAIL"
    fi
done
DT_FAIL=none
cp "$TMP/expected" "$DT_FILE"
echo 'DNSSEC=yes' >> "$DT_FILE"
if dns_dot_switch '' <<< y >/dev/null; then fail 'deleted external config'; fi
if dns_dot_switch "$DT_LIST" <<< y >/dev/null; then fail 'overwrote external config'; fi
grep -q DNSSEC "$DT_FILE" || fail 'lost unrelated settings'
mv "$DT_FILE" "$TMP/foreign"
ln -s "$TMP/expected" "$DT_FILE"
if dns_dot_switch '' <<< y >/dev/null; then fail 'deleted symlink'; fi
[[ -L "$DT_FILE" ]] || fail 'lost symlink'
OUT=$(dns_dot_menu <<< $'6\n0\n0'; echo RETURNED)
[[ "$OUT" = *RETURNED* ]] || fail '0 back'
OUT=$(dns_dot_menu <<< 00; echo SURVIVED)
[[ "$OUT" != *SURVIVED* ]] || fail '00 exit'
echo 'DNS over TLS mode, menu, verification and rollback tests passed.'
