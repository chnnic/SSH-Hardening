# ══════════════════════════════════════════════════════════
#  DNS 优化模块
# ══════════════════════════════════════════════════════════

dns_resolv_path() { printf '%s\n' /etc/resolv.conf; }

# 长 DNS 列表会按终端列宽折行，统一还原每个作用域的一行。
dns_resolved_read() {
    local RAW
    RAW=$(LC_ALL=C SYSTEMD_COLORS=0 SYSTEMD_PAGER=cat COLUMNS=4096 "${DNS_RESOLVECTL_BIN:-resolvectl}" "$@" 2>/dev/null) || return 1
    printf '%s\n' "$RAW" | awk '
        /^[[:space:]]+/ && line { $1=$1; line=line " " $0; next }
        { if (line) print line; line=$0 }
        END { if (line) print line }'
}

# 只合并列表和顺序都相同的作用域，保留 VPN 等网卡各自的 DNS。
dns_resolved_groups() {
    local DATA
    DATA=$(dns_resolved_read dns) || return 1
    printf '%s\n' "$DATA" | awk '
        /^(Global|Link [0-9]+ \(.*\)):[[:space:]]+/ {
            scope="全局"
            if ($1=="Link") {
                scope=$0
                sub(/^Link [0-9]+ \(/, "", scope)
                sub(/\):[[:space:]].*/, "", scope)
                scope="网卡 " scope
            }
            sub(/^(Global|Link [0-9]+ \(.*\)):[[:space:]]+/, "")
            if (!NF) next
            $1=$1
            if (!($0 in labels)) order[++n]=$0
            labels[$0]=labels[$0] (labels[$0] ? " · " : "") scope
        }
        END {
            for (i=1; i<=n; i++) print labels[order[i]] "\t" order[i]
            if (!n) exit 1
        }'
}

dns_show_current() {
    local TITLE="${1:-当前 DNS}" RESOLV RESOLVED_DATA SCOPE LIST IP COLOR FAMILY
    local -a SERVERS
    RESOLV=$(dns_resolv_path)
    LIST=$(awk '$1=="nameserver" && NF>1 && !seen[$2]++ {print $2}' "$RESOLV" 2>/dev/null | paste -sd ' ' -) || LIST=""
    if { dns_systemd_resolved_linked "$RESOLV" ||
         { [[ "$LIST" = 127.0.0.5[34] ]] && svc_is_active systemd-resolved; }; } &&
       RESOLVED_DATA=$(dns_resolved_groups); then
        printf '%s%s 上游（systemd-resolved）%s\n' "$BOLD" "$TITLE" "$NC"
    else
        printf '%s%s（resolv.conf）%s\n' "$BOLD" "$TITLE" "$NC"
        if [ -z "$LIST" ]; then
            printf '    未读取到 DNS 地址\n'
            return
        fi
        RESOLVED_DATA="-"$'\t'"$LIST"
    fi
    while IFS=$'\t' read -r SCOPE LIST; do
        [ "$SCOPE" = "-" ] || printf '    %s\n' "$SCOPE"
        read -r -a SERVERS <<< "$LIST"
        for IP in "${SERVERS[@]}"; do
            case "$IP" in
                127.0.0.53|127.0.0.54) COLOR=$DIM; FAMILY="本地解析入口，上游未知" ;;
                *:*) COLOR=$YELLOW; FAMILY=IPv6 ;;
                *) COLOR=$CYAN; FAMILY=IPv4 ;;
            esac
            printf '      %s%s%s  %s(%s)%s\n' "$COLOR" "$IP" "$NC" "$DIM" "$FAMILY" "$NC"
        done
    done <<< "$RESOLVED_DATA"
}

# 检测网络协议支持
dns_detect_network() {
    local HAS_V4=false HAS_V6=false
    # 检测 IPv4 全局地址
    ip -4 addr show scope global 2>/dev/null | grep -q "inet " && HAS_V4=true
    # 检测 IPv6 全局地址
    local V6_DISABLED
    V6_DISABLED=$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null)
    if [ "$V6_DISABLED" != "1" ]; then
        ip -6 addr show scope global 2>/dev/null | grep -q "inet6" && HAS_V6=true
    fi
    echo "${HAS_V4}:${HAS_V6}"
}

dns_expected_nameservers() {
    local V4_LIST="$1" V6_LIST="$2" HAS_V6="$3"
    printf '%s\n' $V4_LIST
    [ "$HAS_V6" = "true" ] && [ -n "$V6_LIST" ] && printf '%s\n' $V6_LIST
}

dns_resolv_nameservers_match() {
    local RESOLV="$1" V4_LIST="$2" V6_LIST="$3" HAS_V6="$4" ACTUAL EXPECTED
    [ -r "$RESOLV" ] || return 1
    ACTUAL=$(awk '/^[[:space:]]*nameserver[[:space:]]+/ { print $2 }' "$RESOLV" 2>/dev/null)
    EXPECTED=$(dns_expected_nameservers "$V4_LIST" "$V6_LIST" "$HAS_V6")
    [ "$ACTUAL" = "$EXPECTED" ]
}

dns_systemd_resolved_linked() {
    local RESOLV="$1" RESOLVECTL_BIN="${DNS_RESOLVECTL_BIN:-resolvectl}" TARGET
    command -v "$RESOLVECTL_BIN" >/dev/null 2>&1 || return 1
    svc_is_active systemd-resolved || return 1
    [ -L "$RESOLV" ] || return 1
    TARGET=$(readlink -f "$RESOLV" 2>/dev/null || true)
    [ -n "$TARGET" ] || TARGET=$(readlink "$RESOLV" 2>/dev/null || true)
    case "$TARGET" in
        */run/systemd/resolve/*) return 0 ;;
        *) return 1 ;;
    esac
}

dns_systemd_resolved_configure() {
    local ALL_DNS="$1"
    local CONF="${DNS_RESOLVED_CONFIG:-/etc/systemd/resolved.conf.d/99-vps-tools.conf}" TMP
    mkdir -p "$(dirname "$CONF")" || return 1
    TMP=$(mktemp "${CONF}.XXXXXX") || return 1
    if ! {
        printf '%s\n' '[Resolve]'
        printf 'DNS=%s\n' "$ALL_DNS"
        printf '%s\n' 'FallbackDNS=' 'Domains=~.'
    } > "$TMP"; then
        rm -f "$TMP"
        return 1
    fi
    chmod 644 "$TMP" 2>/dev/null || true
    mv "$TMP" "$CONF" || { rm -f "$TMP"; return 1; }
}

dns_systemd_resolved_link_apply() {
    local IFACE="$1" ALL_DNS="$2"
    local RESOLVECTL_BIN="${DNS_RESOLVECTL_BIN:-resolvectl}"
    command -v "$RESOLVECTL_BIN" >/dev/null 2>&1 || return 1
    "$RESOLVECTL_BIN" dns "$IFACE" $ALL_DNS || return 1
    "$RESOLVECTL_BIN" domain "$IFACE" '~.' || return 1
}

dns_systemd_resolved_link_match() {
    local IFACE="$1" ALL_DNS="$2" ACTUAL EXPECTED
    local RESOLVECTL_BIN="${DNS_RESOLVECTL_BIN:-resolvectl}"
    command -v "$RESOLVECTL_BIN" >/dev/null 2>&1 || return 1
    ACTUAL=$(dns_resolved_read dns "$IFACE" | awk -F': ' 'NF > 1 { print $2; exit }')
    EXPECTED="$ALL_DNS"
    [ "$ACTUAL" = "$EXPECTED" ]
}

dns_networkmanager_apply() {
    local V4_LIST="$1" V6_LIST="$2" HAS_V6="$3" CON NM_COUNT=0
    while IFS= read -r CON; do
        [ -n "$CON" ] || continue
        NM_COUNT=$((NM_COUNT + 1))
        nmcli connection modify "$CON" ipv4.ignore-auto-dns yes ipv4.dns "$V4_LIST" 2>/dev/null \
            || { error "NetworkManager IPv4 DNS 写入失败：$CON"; return 1; }
        if [ "$HAS_V6" = true ] && [ -n "$V6_LIST" ]; then
            nmcli connection modify "$CON" ipv6.ignore-auto-dns yes ipv6.dns "$V6_LIST" 2>/dev/null \
                || { error "NetworkManager IPv6 DNS 写入失败：$CON"; return 1; }
        else
            nmcli connection modify "$CON" ipv6.ignore-auto-dns yes ipv6.dns "" 2>/dev/null \
                || { error "NetworkManager IPv6 自动 DNS 清理失败：$CON"; return 1; }
        fi
    done < <(nmcli -g NAME connection show --active 2>/dev/null)
    [ "$NM_COUNT" -gt 0 ] || { error "NetworkManager 没有活动连接"; return 1; }
    nmcli device reapply "$(default_iface)" 2>/dev/null || svc_restart NetworkManager \
        || { error "NetworkManager DNS 应用失败"; return 1; }
}

dns_resolvconf_configure() {
    local V4_LIST="$1" V6_LIST="$2" HAS_V6="$3"
    local CONF="${DNS_RESOLVCONF_CONFIG:-/etc/resolvconf.conf}" TMP ALL_DNS
    ALL_DNS="$V4_LIST"
    [ "$HAS_V6" = "true" ] && [ -n "$V6_LIST" ] && ALL_DNS="$ALL_DNS $V6_LIST"
    TMP=$(mktemp "${CONF}.vps-tools.XXXXXX") || return 1
    if [ -f "$CONF" ]; then
        awk '
            $0 == "# BEGIN VPS TOOLS DNS" { skip=1; next }
            $0 == "# END VPS TOOLS DNS" { skip=0; next }
            !skip { print }
        ' "$CONF" > "$TMP" || { rm -f "$TMP"; return 1; }
    fi
    {
        [ ! -s "$TMP" ] || printf '\n'
        printf '%s\n' '# BEGIN VPS TOOLS DNS'
        # /dev/null makes openresolv ignore interface/DHCP DNS sources.
        printf '%s\n' 'resolv_conf_passthrough=/dev/null'
        printf 'name_servers="%s"\n' "$ALL_DNS"
        printf '%s\n' '# END VPS TOOLS DNS'
    } >> "$TMP" || { rm -f "$TMP"; return 1; }
    chmod 644 "$TMP" 2>/dev/null || true
    mv "$TMP" "$CONF" || { rm -f "$TMP"; return 1; }
}

dns_resolvconf_apply() {
    local RESOLV="$1" V4_LIST="$2" V6_LIST="$3" HAS_V6="$4"
    local RESOLVCONF_BIN="${DNS_RESOLVCONF_BIN:-resolvconf}"
    command -v "$RESOLVCONF_BIN" >/dev/null 2>&1 || return 1
    dns_resolvconf_configure "$V4_LIST" "$V6_LIST" "$HAS_V6" || return 1
    "$RESOLVCONF_BIN" -u || return 1
    dns_resolv_nameservers_match "$RESOLV" "$V4_LIST" "$V6_LIST" "$HAS_V6"
}

# 生成 DNS 回滚时额外执行的命令：快照只含文件，NetworkManager 连接属性、
# systemd-resolved 链路 DNS 和 resolvconf 接口记录都要按修改前的值显式恢复。
dns_rollback_commands() {
    local RESOLV="$1" CON IFACE OLD_DNS OLD_DOMAIN
    local V4_IGNORE V4_DNS V6_IGNORE V6_DNS
    if command -v nmcli >/dev/null 2>&1 && svc_is_active NetworkManager; then
        while IFS= read -r CON; do
            [ -n "$CON" ] || continue
            { read -r V4_IGNORE; read -r V4_DNS; read -r V6_IGNORE; read -r V6_DNS; } < <(
                nmcli -g ipv4.ignore-auto-dns,ipv4.dns,ipv6.ignore-auto-dns,ipv6.dns connection show "$CON" 2>/dev/null)
            [ -n "$V4_IGNORE" ] || continue
            printf 'nmcli connection modify %q ipv4.ignore-auto-dns %q ipv4.dns %q ipv6.ignore-auto-dns %q ipv6.dns %q >/dev/null 2>&1 || true\n' \
                "$CON" "$V4_IGNORE" "$V4_DNS" "${V6_IGNORE:-no}" "$V6_DNS"
        done < <(nmcli -g NAME connection show --active 2>/dev/null)
        IFACE=$(default_iface)
        [ -z "$IFACE" ] || printf 'nmcli device reapply %q >/dev/null 2>&1 || true\n' "$IFACE"
    fi
    if dns_systemd_resolved_linked "$RESOLV"; then
        IFACE=$(default_iface)
        if [ -n "$IFACE" ]; then
            OLD_DNS=$(dns_resolved_read dns "$IFACE" | awk -F': ' 'NF > 1 { print $2; exit }')
            OLD_DOMAIN=$(dns_resolved_read domain "$IFACE" | awk -F': ' 'NF > 1 { print $2; exit }')
            if [ -n "$OLD_DNS" ]; then
                # shellcheck disable=SC2086 # 多个 DNS 需要拆成多个参数
                printf 'resolvectl dns %q' "$IFACE"; printf ' %q' $OLD_DNS; printf ' >/dev/null 2>&1 || true\n'
                printf 'resolvectl domain %q' "$IFACE"
                # shellcheck disable=SC2086
                [ -z "$OLD_DOMAIN" ] || printf ' %q' $OLD_DOMAIN
                printf ' >/dev/null 2>&1 || true\n'
            else
                printf 'resolvectl revert %q >/dev/null 2>&1 || true\n' "$IFACE"
            fi
        fi
    fi
    if command -v resolvconf >/dev/null 2>&1; then
        printf '%s\n' 'resolvconf -d vps-tools >/dev/null 2>&1 || true' 'resolvconf -u >/dev/null 2>&1 || true'
    fi
}

DNS_RESOLVCONF_HEAD="${DNS_RESOLVCONF_HEAD:-/etc/resolvconf/resolv.conf.d/head}"
DNS_DHCLIENT_CONF="${DNS_DHCLIENT_CONF:-/etc/dhcp/dhclient.conf}"

# 在 head 中维护本工具的 nameserver 块（保留其它内容），然后让 resolvconf 重新生成。
dns_debian_resolvconf_apply() {
    local V4_LIST="$1" V6_LIST="$2" HAS_V6="$3" TMP
    mkdir -p "$(dirname "$DNS_RESOLVCONF_HEAD")" || return 1
    TMP=$(mktemp "${DNS_RESOLVCONF_HEAD}.tmp.XXXXXX") || return 1
    {
        [ ! -f "$DNS_RESOLVCONF_HEAD" ] || awk '
            $0 == "# BEGIN VPS TOOLS DNS" { skip=1; next }
            $0 == "# END VPS TOOLS DNS" { skip=0; next }
            !skip { print }' "$DNS_RESOLVCONF_HEAD"
        printf '%s\n' '# BEGIN VPS TOOLS DNS'
        dns_expected_nameservers "$V4_LIST" "$V6_LIST" "$HAS_V6" | sed 's/^/nameserver /'
        printf '%s\n' '# END VPS TOOLS DNS'
    } > "$TMP" || { rm -f "$TMP"; return 1; }
    chmod 644 "$TMP" && mv "$TMP" "$DNS_RESOLVCONF_HEAD" || { rm -f "$TMP"; return 1; }
    resolvconf -d vps-tools >/dev/null 2>&1 || true
    resolvconf -u
}

# head 模式下 DHCP 的 DNS 可能排在后面：只要求目标 DNS 依次排在最前（libc 最多用 3 个）。
dns_resolv_nameservers_prefer() {
    local RESOLV="$1" V4_LIST="$2" V6_LIST="$3" HAS_V6="$4" ACTUAL EXPECTED N
    EXPECTED=$(dns_expected_nameservers "$V4_LIST" "$V6_LIST" "$HAS_V6" | head -3)
    N=$(printf '%s\n' "$EXPECTED" | grep -c .)
    ACTUAL=$(awk '/^[[:space:]]*nameserver[[:space:]]+/ { print $2 }' "$RESOLV" 2>/dev/null | head -"$N")
    [ "$ACTUAL" = "$EXPECTED" ]
}

# dhclient 正在使用时，写入 supersede 让续租后的 resolv.conf 仍使用目标 IPv4 DNS。
dns_dhclient_supersede() {
    local V4_LIST="$1" TMP SERVERS
    [ -f "$DNS_DHCLIENT_CONF" ] || return 1
    pgrep -x dhclient >/dev/null 2>&1 || return 1
    SERVERS=$(printf '%s' "$V4_LIST" | tr ' ' '\n' | awk 'NF' | paste -sd, - | sed 's/,/, /g')
    [ -n "$SERVERS" ] || return 1
    TMP=$(mktemp "${DNS_DHCLIENT_CONF}.tmp.XXXXXX") || return 1
    {
        awk '
            $0 == "# BEGIN VPS TOOLS DNS" { skip=1; next }
            $0 == "# END VPS TOOLS DNS" { skip=0; next }
            !skip { print }' "$DNS_DHCLIENT_CONF"
        printf '%s\n' '# BEGIN VPS TOOLS DNS'
        printf 'supersede domain-name-servers %s;\n' "$SERVERS"
        printf '%s\n' '# END VPS TOOLS DNS'
    } > "$TMP" || { rm -f "$TMP"; return 1; }
    chmod 644 "$TMP" && mv "$TMP" "$DNS_DHCLIENT_CONF" || { rm -f "$TMP"; return 1; }
}

dns_write() {
    local V4_LIST="$1"
    local V6_LIST="$2"
    local HAS_V6="$3"  # 是否写入 v6 DNS
    local RESOLV ALL_DNS="$V4_LIST" BACKEND="static"
    RESOLV=$(dns_resolv_path)
    [ "$HAS_V6" = "true" ] && [ -n "$V6_LIST" ] && ALL_DNS="$ALL_DNS $V6_LIST"
    local CURRENT_DNS
    CURRENT_DNS=$(dns_show_current)
    confirm_change_preview "DNS 配置" "${CURRENT_DNS//\\/\\\\}" "目标：$ALL_DNS" || { warn "已取消"; return; }
    local UNDO=() LINE
    while IFS= read -r LINE; do UNDO+=("$LINE"); done < <(dns_rollback_commands "$RESOLV")
    safety_arm dns "${UNDO[@]+"${UNDO[@]}"}" || return 1

    if command -v nmcli >/dev/null 2>&1 && svc_is_active NetworkManager; then
        BACKEND="NetworkManager"
        dns_networkmanager_apply "$V4_LIST" "$V6_LIST" "$HAS_V6" || return 1
    elif dns_systemd_resolved_linked "$RESOLV"; then
        BACKEND="systemd-resolved"
        dns_systemd_resolved_configure "$ALL_DNS" \
            || { error "无法写入 systemd-resolved 配置"; return 1; }
        svc_restart systemd-resolved || { error "systemd-resolved 重启失败"; return 1; }
        local RESOLVED_IFACE; RESOLVED_IFACE=$(default_iface)
        if [ -n "$RESOLVED_IFACE" ]; then
            dns_systemd_resolved_link_apply "$RESOLVED_IFACE" "$ALL_DNS" \
                || { error "systemd-resolved 链路 DNS 写入失败：$RESOLVED_IFACE"; return 1; }
            dns_systemd_resolved_link_match "$RESOLVED_IFACE" "$ALL_DNS" \
                || { error "systemd-resolved 链路 DNS 校验失败：$RESOLVED_IFACE"; return 1; }
        else
            error "无法确定默认网卡，未修改 systemd-resolved 链路 DNS"
            return 1
        fi
    elif command -v resolvconf >/dev/null 2>&1; then
        if resolvconf --version 2>/dev/null | grep -qi openresolv || [ -f /etc/resolvconf.conf ]; then
            BACKEND="openresolv"
            dns_resolvconf_apply "$RESOLV" "$V4_LIST" "$V6_LIST" "$HAS_V6" \
                || { error "openresolv DNS 覆盖失败"; return 1; }
        else
            # Debian 的 resolvconf 不支持 -x：接口记录排在 DHCP 记录之后，libc 又只用前 3 个 nameserver。
            # 改写 head（始终排在最前），目标 DNS 就会优先使用。
            BACKEND="resolvconf head"
            dns_debian_resolvconf_apply "$V4_LIST" "$V6_LIST" "$HAS_V6" \
                || { error "resolvconf DNS 写入失败"; return 1; }
        fi
    else
        local STATIC_NOTE=""
        # 以前加过不可变属性时先去掉；不再恢复它，否则系统和 DHCP 都无法再更新 DNS。
        chattr -i "$RESOLV" 2>/dev/null || true
        cp -a "$RESOLV" "${RESOLV}.bak.$(date +%Y%m%d_%H%M%S)" 2>/dev/null || true
        local OTHER
        OTHER=$(grep -v "^nameserver" "$RESOLV" 2>/dev/null)
        if ! {
            [ -n "$OTHER" ] && echo "$OTHER"
            for ip in $ALL_DNS; do echo "nameserver $ip"; done
        } > "$RESOLV"; then
            error "无法写入 $RESOLV"
            return 1
        fi
        # ifupdown + isc-dhcp-client 续租时会重写 resolv.conf：让 dhclient 使用同样的 DNS。
        if dns_dhclient_supersede "$V4_LIST"; then
            STATIC_NOTE="（已同步 dhclient，DHCP 续租不会改回）"
        elif pgrep -x dhclient >/dev/null 2>&1 || pgrep -x udhcpc >/dev/null 2>&1; then
            STATIC_NOTE="（注意：DHCP 客户端续租时可能改回原 DNS）"
        fi
    fi

    if { { [ "$BACKEND" = "openresolv" ] && ! dns_resolv_nameservers_match "$RESOLV" "$V4_LIST" "$V6_LIST" "$HAS_V6"; } \
        || { [ "$BACKEND" = "resolvconf head" ] && ! dns_resolv_nameservers_prefer "$RESOLV" "$V4_LIST" "$V6_LIST" "$HAS_V6"; }; }; then
        error "DNS 后端未按目标覆盖，实际配置未改变"
        audit_action "DNS更新失败，后端 $BACKEND 未覆盖旧 nameserver" FAILED
        return 1
    fi

    local DNS_OK=false
    if command -v getent >/dev/null 2>&1; then getent hosts github.com >/dev/null 2>&1 && DNS_OK=true
    elif command -v nslookup >/dev/null 2>&1; then nslookup github.com >/dev/null 2>&1 && DNS_OK=true
    else ping -c 1 -W 3 github.com >/dev/null 2>&1 && DNS_OK=true
    fi
    if [ "$DNS_OK" != true ]; then
        error "DNS 解析测试失败，保留自动回滚计时器"
        audit_action "DNS更新失败，后端 $BACKEND" FAILED
        return 1
    fi
    info "DNS 已通过 $BACKEND 持久化更新 ✓${STATIC_NOTE:-}"
    audit_action "更新DNS，后端 $BACKEND" SUCCESS
    echo ""
    dns_show_current "  更新后 DNS"
    safety_confirm
}

dns_menu() {
    while true; do
        print_header "DNS 优化"
        dns_dot_status
        dns_show_current "  当前 DNS"
        echo ""

        # 检测网络协议
        local NET_INFO; NET_INFO=$(dns_detect_network)
        local HAS_V4; HAS_V4=$(echo "$NET_INFO" | cut -d: -f1)
        local HAS_V6; HAS_V6=$(echo "$NET_INFO" | cut -d: -f2)

        # 显示当前网络状态
        local V4_LABEL V6_LABEL
        [ "$HAS_V4" = "true" ] && V4_LABEL="${GREEN}有 IPv4${NC}" || V4_LABEL="${YELLOW}无 IPv4${NC}"
        [ "$HAS_V6" = "true" ] && V6_LABEL="${GREEN}有 IPv6${NC}" || V6_LABEL="${DIM}无 IPv6${NC}"
        echo -e "  网络：$V4_LABEL  $V6_LABEL"
        [ "$HAS_V6" = "true" ] || echo -e "  ${DIM}（未检测到 IPv6，仅显示 IPv4 DNS 选项）${NC}"
        echo ""

        menu_div
        echo -e "  ${BOLD}国外 DNS：${NC}"
        if [ "$HAS_V6" = "true" ]; then
            menu_item "1" "Cloudflare  ${DIM}v4 1.1.1.1 / 1.0.0.1${NC}"
            echo -e "             v6: 2606:4700:4700::1111"
            menu_item "2" "Google  ${DIM}v4 8.8.8.8 / 8.8.4.4${NC}"
            echo -e "             v6: 2001:4860:4860::8888"
            menu_item "3" "混合推荐  ${DIM}Cloudflare + Google 双栈${NC}"
        else
            menu_item "1" "Cloudflare  ${DIM}1.1.1.1 / 1.0.0.1${NC}"
            menu_item "2" "Google  ${DIM}8.8.8.8 / 8.8.4.4${NC}"
            menu_item "3" "混合推荐  ${DIM}1.1.1.1 + 8.8.8.8${NC}"
        fi
        menu_div
        echo -e "  ${BOLD}国内 DNS：${NC}"
        if [ "$HAS_V6" = "true" ]; then
            menu_item "4" "阿里云  ${DIM}v4 223.5.5.5 / 223.6.6.6${NC}"
            echo -e "             v6: 2400:3200::1"
            menu_item "5" "腾讯 DNSPod  ${DIM}119.29.29.29 / 183.60.83.19${NC}"
            menu_item "6" "114 DNS  ${DIM}114.114.114.114 / 114.114.115.115${NC}"
        else
            menu_item "4" "阿里云  ${DIM}223.5.5.5 / 223.6.6.6${NC}"
            menu_item "5" "腾讯 DNSPod  ${DIM}119.29.29.29 / 183.60.83.19${NC}"
            menu_item "6" "114 DNS  ${DIM}114.114.114.114 / 114.114.115.115${NC}"
        fi
        menu_div
        menu_item "7" "手动编辑 DNS 配置"
        menu_item "8" "加密 DNS（DoT）· 启用或更换上游" "$CYAN"
        menu_item "9" "切换到普通 DNS"
        menu_item "10" "DNS 劫持检测与防护" "$CYAN"
        menu_pair "0" "返回主菜单" "00" "退出脚本" "$RED" "$RED"
        menu_div
        echo ""
        menu_read CH '选择 DNS [0-10]: ' || return 0

        if [[ "$CH" = [1-7] ]] && dns_dot_configured; then
            warn "存在加密 DNS 配置。请用 8 更换加密上游，或用 9 切回普通模式后再修改。"
            ui_pause
            continue
        fi

        case "$CH" in
            1) dns_write "1.1.1.1 1.0.0.1" "2606:4700:4700::1111 2606:4700:4700::1001" "$HAS_V6" ;;
            2) dns_write "8.8.8.8 8.8.4.4" "2001:4860:4860::8888 2001:4860:4860::8844" "$HAS_V6" ;;
            3) dns_write "1.1.1.1 8.8.8.8" "2606:4700:4700::1111 2001:4860:4860::8888" "$HAS_V6" ;;
            4) dns_write "223.5.5.5 223.6.6.6" "2400:3200::1 2400:3200:baba::1" "$HAS_V6" ;;
            5) dns_write "119.29.29.29 183.60.83.19" "" "$HAS_V6" ;;
            6) dns_write "114.114.114.114 114.114.115.115" "" "$HAS_V6" ;;
            7)
                warn "即将用 $(get_editor) 编辑 /etc/resolv.conf"
                confirm_change_preview "手动编辑 DNS" "文件：/etc/resolv.conf" "保存后将立即影响域名解析" || { warn "已取消"; continue; }
                safety_arm dns_manual || return 1
                chattr -i /etc/resolv.conf 2>/dev/null
                ui_continue
                open_editor /etc/resolv.conf
                local MANUAL_DNS_OK=false
                if command -v getent >/dev/null 2>&1 && getent hosts github.com >/dev/null 2>&1; then
                    MANUAL_DNS_OK=true
                elif command -v nslookup >/dev/null 2>&1 && nslookup github.com >/dev/null 2>&1; then
                    MANUAL_DNS_OK=true
                elif ping -c 1 -W 3 github.com >/dev/null 2>&1; then
                    MANUAL_DNS_OK=true
                fi
                if [ "$MANUAL_DNS_OK" = true ]; then
                    info "DNS 配置已保存并通过解析测试"
                    audit_action "手动编辑DNS配置" SUCCESS
                    dns_show_current "  更新后 DNS"
                    safety_confirm
                else
                    error "DNS 解析测试失败，自动回滚计时器仍在运行"
                    audit_action "手动编辑DNS配置失败" FAILED
                fi
                ;;
            8) dns_dot_menu; continue ;;
            9) dns_dot_switch "" || true ;;
            10) dns_check_menu; continue ;;
            0) return ;;
            00) safe_clear; echo -e "${GREEN}已退出。${NC}"; exit 0 ;;
            *) warn "无效选项"; sleep 1; continue ;;
        esac

        [ "${CH}" != "0" ] && ui_pause
    done
}
