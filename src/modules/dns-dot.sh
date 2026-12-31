# systemd-resolved 严格 DNS over TLS。仅管理本工具或已知六行模板的单个 drop-in。
dns_dot_path() { printf '%s\n' /etc/systemd/resolved.conf.d/zz-dot.conf; }

dns_dot_supported() {
    local FILE
    FILE=$(dns_resolv_path)
    [ ! -e /etc/openwrt_release ] &&
        command -v "${DNS_RESOLVECTL_BIN:-resolvectl}" >/dev/null 2>&1 &&
        svc_is_active systemd-resolved &&
        awk '$1=="nameserver" { n++; if ($2!="127.0.0.53") bad=1 } END { exit !(n && !bad) }' "$FILE" 2>/dev/null
}

# 只统计配置了 DNS 的链路。没有上游的虚拟网卡不参与判断。
dns_dot_mode() {
    local MODES SERVERS
    dns_dot_supported || { echo unsupported; return; }
    MODES=$(dns_resolved_read dnsovertls) && SERVERS=$(dns_resolved_read dns) || { echo unknown; return; }
    [[ "$SERVERS" = Global:* ]] || { echo unknown; return; }
    awk '
        /^Global:/ { key="global" }
        /^Link [0-9]+ / { key=$2 }
        /^---$/ { dns=1; next }
        /^(Global:|Link [0-9]+ )/ {
            if (!dns) mode[key]=$NF
            else if (key!="global" && /:[[:space:]]+[^[:space:]]/) used[key]=1
        }
        END {
            current=mode["global"]
            if (current !~ /^(yes|no|opportunistic)$/) { print "unknown"; exit }
            for (i in used) {
                if (mode[i] !~ /^(yes|no|opportunistic)$/) { print "unknown"; exit }
                if (mode[i]!=current) mixed=1
            }
            print mixed ? "mixed" : current
        }' <<< "$MODES"$'\n---\n'"$SERVERS"
}

dns_dot_configured() {
    local FILE
    FILE=$(dns_dot_path)
    if [ -e "$FILE" ] || [ -L "$FILE" ]; then
        svc_is_active systemd-resolved && return 0
    fi
    case "$(dns_dot_mode)" in yes|opportunistic|mixed) return 0 ;; *) return 1 ;; esac
}

dns_dot_status() {
    local MODE LABEL COLOR=$YELLOW
    MODE=$(dns_dot_mode)
    case "$MODE" in
        yes) LABEL="严格加密（DoT，不回退明文）"; COLOR=$GREEN ;;
        no) LABEL="普通模式（DoT 关闭）"; COLOR=$CYAN ;;
        opportunistic) LABEL="机会式加密（可能回退明文）" ;;
        mixed) LABEL="全局和网卡策略不一致，请查看 resolvectl dnsovertls" ;;
        unsupported) LABEL="无法判断（未使用 resolved 单一 127.0.0.53 入口）"; COLOR=$DIM ;;
        *) LABEL="未知（无法读取 resolved 运行状态）" ;;
    esac
    printf '  DNS 加密：%s%s%s\n' "$COLOR" "$LABEL" "$NC"
}

dns_dot_config() {
    printf '%s\n' '[Resolve]' 'DNS=' "DNS=$1" 'FallbackDNS=' 'Domains=~.' 'DNSOverTLS=yes'
}

# 仅允许 IP#证书域名，既不接受端口、接口或额外指令，也不执行输入内容。
dns_dot_validate() {
    local ITEM IP NAME LABEL SEP PART LC_ALL=C
    local -a ITEMS LABELS
    [[ "$1" =~ ^[a-zA-Z0-9.:#-]+(\ [a-zA-Z0-9.:#-]+){0,3}$ ]] || return 1
    read -r -a ITEMS <<< "$1"
    for ITEM in "${ITEMS[@]}"; do
        IP=${ITEM%%#*}; NAME=${ITEM#*#}
        [[ "$ITEM" = *'#'* && "$NAME" = *.* && "$NAME" != *. && ${#NAME} -le 253 ]] || return 1
        IFS=. read -r -a LABELS <<< "$NAME"
        for LABEL in "${LABELS[@]}"; do
            [[ "$LABEL" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]] || return 1
        done
        [[ "$NAME" = *[a-zA-Z]* ]] || return 1
        if [[ "$IP" = *:* ]]; then
            [[ "$IP" =~ ^[0-9a-fA-F:]+$ && "$IP" != *:::* && "$IP" != : ]] || return 1
            SEP=${IP//[^:]/}
            if [[ "$IP" = *::* ]]; then
                [[ "${IP#*::}" != *::* && ${#SEP} -le 8 ]] || return 1
                [[ ${#SEP} -lt 8 || "$IP" = ::* || "$IP" = *:: ]] || return 1
            else
                [ "${#SEP}" -eq 7 ] || return 1
            fi
            [[ "$IP" != :[^:]* && "$IP" != *[^:]: ]] || return 1
            IFS=: read -r -a LABELS <<< "$IP"
            for PART in "${LABELS[@]}"; do [ "${#PART}" -le 4 ] || return 1; done
        else
            [[ "$IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ && ! "$IP" =~ (^|\.)0[0-9] ]] || return 1
            IFS=. read -r -a LABELS <<< "$IP"
            for PART in "${LABELS[@]}"; do [ "$PART" -le 255 ] || return 1; done
        fi
    done
}

dns_dot_existing() {
    local FILE="$1" OLD
    [ -f "$FILE" ] && [ ! -L "$FILE" ] || return 1
    OLD=$(sed -n '3s/^DNS=//p' "$FILE") || return 1
    dns_dot_validate "$OLD" && dns_dot_config "$OLD" | cmp -s - "$FILE" || return 1
    printf '%s\n' "$OLD"
}

dns_dot_probe() {
    local IP=${1%%#*} NAME=${1#*#}
    [[ "$IP" != *:* ]] || IP="[$IP]"
    timeout 6 openssl s_client -connect "$IP:853" -servername "$NAME" \
        -verify_hostname "$NAME" -verify_return_error -brief </dev/null >/dev/null 2>&1
}

dns_dot_write() {
    local FILE="$1" TARGET="$2" STAGE
    if [ -z "$TARGET" ]; then
        rm -f -- "$FILE"
        return
    fi
    mkdir -p "$(dirname "$FILE")" || return 1
    STAGE=$(mktemp "${FILE}.XXXXXX") || return 1
    dns_dot_config "$TARGET" > "$STAGE" && chmod 644 "$STAGE" && mv -f "$STAGE" "$FILE" && return 0
    rm -f -- "$STAGE"
    return 1
}

dns_dot_verify() {
    local TARGET="$1" MODE=no DATA ANSWER
    [ -z "$TARGET" ] || MODE=yes
    [ "$(dns_dot_mode)" = "$MODE" ] || { error "全局或网卡加密策略未按预期生效"; return 1; }
    if [ -n "$TARGET" ]; then
        DATA=$(dns_resolved_read dns) && grep -Fxq "Global: $TARGET" <<< "$DATA" ||
            { error "全局 DNS 与目标不一致"; return 1; }
        DATA=$(dns_resolved_read domain) && grep -Eq '^Global:.*[[:space:]]~\.([[:space:]]|$)' <<< "$DATA" ||
            { error "全局 DNS 路由未生效"; return 1; }
    fi
    ANSWER=$(LC_ALL=C SYSTEMD_COLORS=0 SYSTEMD_PAGER=cat timeout 15 "${DNS_RESOLVECTL_BIN:-resolvectl}" \
        --cache=no --synthesize=no --protocol=dns --type=A query captive.apple.com 2>/dev/null) &&
        [[ "$ANSWER" = *'Data from: network'* && "$ANSWER" = *"local or encrypted transport: $MODE"* ]] ||
        { error "未通过 captive.apple.com 的实时 DNS 传输校验"; return 1; }
}

dns_dot_switch() {
    local TARGET="$1" FILE OLD="" ACTION ITEM LINE PREVIEW
    local -a ITEMS UNDO=()
    FILE=$(dns_dot_path)
    dns_dot_supported || { error "需要运行中的 systemd-resolved 和唯一的 127.0.0.53 入口，不支持 OpenWrt"; return 1; }
    command -v timeout >/dev/null || { error "缺少 timeout，未修改配置"; return 1; }
    command -v cmp >/dev/null || { error "缺少 cmp，无法安全比对配置"; return 1; }
    if [ -L "${FILE%/*}" ]; then error "配置目录为符号链接，无法保证回滚"; return 1; fi
    safety_resolve_pending || return 1
    if [ -e "$FILE" ] || [ -L "$FILE" ]; then
        OLD=$(dns_dot_existing "$FILE") || { error "$FILE 包含其他配置或为链接，已保留原文件"; return 1; }
    fi
    if [ -n "$TARGET" ]; then
        dns_dot_validate "$TARGET" || { error "请输入 1 到 4 个 IP#证书域名，以空格分隔"; return 1; }
        if [ "$(dns_dot_mode)" = unknown ]; then error "无法读取加密策略，未修改配置"; return 1; fi
        command -v openssl >/dev/null || { error "请先安装 openssl 与系统 CA 证书"; return 1; }
        ACTION="启用严格 DNS 加密"
        PREVIEW="目标：$TARGET（TCP 853，失败不回退明文）"
    else
        if [ -z "$OLD" ]; then
            if [ "$(dns_dot_mode)" = no ]; then info "当前已是普通模式"; return 0; fi
            warn "加密策略由其他配置管理，没有可移除的 zz-dot.conf"
            return 1
        fi
        ACTION="切换到普通 DNS"
        PREVIEW="移除此配置并恢复原有 DNS，查询将使用明文"
    fi
    confirm_change_preview "$ACTION" "文件：$FILE" "原加密上游：${OLD:-未配置}" "$PREVIEW" \
        "将重启 systemd-resolved 并验证实际解析，失败立即回滚" || { warn "已取消"; return 0; }
    if [ -n "$TARGET" ]; then
        read -r -a ITEMS <<< "$TARGET"
        for ITEM in "${ITEMS[@]}"; do
            info "检查 TCP 853 和 TLS 证书：$ITEM"
            dns_dot_probe "$ITEM" || { error "连接或证书验证失败，未修改 DNS：$ITEM"; return 1; }
        done
    fi
    if [ -n "$OLD" ]; then
        [ "$(dns_dot_existing "$FILE")" = "$OLD" ] || { error "配置已变化，请重新操作"; return 1; }
    elif [ -e "$FILE" ] || [ -L "$FILE" ]; then
        error "配置已变化，请重新操作"; return 1
    fi
    # 保留原 DNS/网卡配置，回滚脚本在恢复快照并重启服务后恢复链路设置。
    while IFS= read -r LINE; do UNDO+=("$LINE"); done < <(dns_rollback_commands "$(dns_resolv_path)")
    safety_arm dns_dot "${UNDO[@]+"${UNDO[@]}"}" || return 1
    if ! dns_dot_write "$FILE" "$TARGET" || ! svc_restart systemd-resolved || ! dns_dot_verify "$TARGET"; then
        error "$ACTION 失败，正在回滚"
        safety_rollback_now
        audit_action "$ACTION" FAILED
        return 1
    fi
    audit_action "$ACTION" SUCCESS
    info "$ACTION 已通过实时解析和传输校验"
    dns_dot_status
    dns_show_current "  更新后 DNS"
    safety_confirm
}

dns_dot_menu() {
    local CH TARGET CF='1.1.1.1#cloudflare-dns.com' GOOGLE='8.8.8.8#dns.google'
    while true; do
        print_header "DNS 加密 · DNS over TLS"
        dns_dot_status
        dns_show_current "  当前 DNS"
        ui_hint "严格模式要求 TCP 853 和有效证书，解析失败不会回退明文"
        menu_item "1" "Cloudflare + Google"
        menu_item "2" "Cloudflare  1.1.1.1"
        menu_item "3" "Google  8.8.8.8"
        menu_item "4" "Quad9  9.9.9.9"
        menu_item "5" "阿里云  223.5.5.5"
        menu_item "6" "自定义加密 DNS（IPv4 / IPv6）"
        menu_item "7" "切换到普通 DNS"
        menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
        menu_read CH '选择加密 DNS [0-7]: ' || return 0
        case "$CH" in
            0) return 0 ;;
            1) TARGET="$CF $GOOGLE" ;;
            2) TARGET="$CF" ;;
            3) TARGET="$GOOGLE" ;;
            4) TARGET="9.9.9.9#dns.quad9.net" ;;
            5) TARGET="223.5.5.5#dns.alidns.com" ;;
            6)
                ui_hint "示例：$CF $GOOGLE"
                menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
                menu_read TARGET '输入 IP#证书域名（空格分隔，0 返回，00 退出）: ' || return 0
                case "$TARGET" in 0|"") continue ;; esac
                ;;
            7) TARGET="" ;;
            *) warn "无效选项"; continue ;;
        esac
        dns_dot_switch "$TARGET" || true
        ui_pause
    done
}
