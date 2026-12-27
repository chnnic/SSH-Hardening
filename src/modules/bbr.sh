# ══════════════════════════════════════════════════════════
#  BBR TCP 调优模块
# ══════════════════════════════════════════════════════════

SERVICE_TC="/etc/systemd/system/tc-fq.service"
SERVICE_TC_INIT="/etc/init.d/tc-fq"
TC_HELPER="/usr/local/libexec/vps-tools-tc-fq"
TC_STATE_FILE="/var/lib/vps-tools/tc-fq.state"
TC_BACKUP_DIR="/var/lib/vps-tools/tc-backups"
SERVICE_CWND="/etc/systemd/system/initcwnd.service"
SERVICE_CWND_INIT="/etc/init.d/initcwnd"
CWND_HELPER="/usr/local/libexec/vps-tools-initcwnd"
CWND_STATE_FILE="/var/lib/vps-tools/initcwnd.state"
SYSCTL_FILE="/etc/sysctl.d/99-vps-bbr.conf"
BBR_BASELINE_FILE="/var/lib/vps-tools/bbr-sysctl-baseline.conf"
BBR_PROC_SYS="/proc/sys"
BBR_PROC_NET="/proc/net"
BBR_MEMINFO="/proc/meminfo"
BBR_SAMPLE_BEFORE=""
BBR_SAMPLE_END=""
BBR_BASIC_GROUPS="TIMESTAMPS SACK DSACK WINDOW_SCALING MODERATE_RCVBUF NO_METRICS_SAVE REORDERING"
BBR_SYSCTL_DIRS="/etc/sysctl.d:/run/sysctl.d:/usr/local/lib/sysctl.d:/usr/lib/sysctl.d:/lib/sysctl.d"
BBR_SYSCTL_MAIN="/etc/sysctl.conf"
BBR_NOTSENT_LOWAT=131072
BBR_FILE_MAX_TARGET=1048576
BBR_SCENE_PORT_MIN=10000
BBR_MODULES_LOAD_FILE="${BBR_MODULES_LOAD_FILE:-/etc/modules-load.d/vps-tools-conntrack.conf}"
BBR_MODPROBE_FILE="${BBR_MODPROBE_FILE:-/etc/modprobe.d/vps-tools-conntrack.conf}"
BBR_CONNTRACK_HASHSIZE="${BBR_CONNTRACK_HASHSIZE:-/sys/module/nf_conntrack/parameters/hashsize}"

bbr_default_ipv6_iface() {
    local DEV
    DEV=$(ip -6 route get 2606:4700:4700::1111 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)
    [ -n "$DEV" ] || DEV=$(ip -6 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)
    echo "$DEV" | grep -qE '^[[:alnum:]_.-]{1,15}$' || DEV=""
    printf '%s\n' "$DEV"
}

bbr_scene_keys() {
    local IPV6_IFACE
    IPV6_IFACE=$(bbr_default_ipv6_iface)
    IPV6_IFACE=$(printf '%s' "$IPV6_IFACE" | tr '.' '/')
    printf '%s\n' \
        net.ipv4.ip_forward \
        net.ipv6.conf.all.forwarding \
        net.core.somaxconn \
        net.core.netdev_max_backlog \
        net.ipv4.tcp_max_syn_backlog \
        net.netfilter.nf_conntrack_max \
        net.netfilter.nf_conntrack_tcp_timeout_established \
        net.netfilter.nf_conntrack_tcp_timeout_time_wait \
        net.ipv4.ip_local_port_range \
        net.ipv4.tcp_max_tw_buckets \
        net.ipv4.ip_local_reserved_ports \
        net.ipv6.conf.default.accept_ra \
        fs.file-max
    if [ -n "$IPV6_IFACE" ]; then printf 'net.ipv6.conf.%s.accept_ra\n' "$IPV6_IFACE"; fi
}

bbr_retired_keys() {
    printf '%s\n' \
        vm.min_free_kbytes \
        net.ipv4.tcp_mem \
        net.ipv4.tcp_adv_win_scale \
        net.ipv4.tcp_fastopen_blackhole_timeout_sec \
        net.ipv4.tcp_ecn \
        net.ipv4.tcp_slow_start_after_idle \
        net.ipv4.tcp_tw_reuse \
        net.ipv4.tcp_fin_timeout \
        net.ipv4.tcp_keepalive_time
}

bbr_managed_keys() {
    printf '%s\n' \
        net.core.default_qdisc \
        net.ipv4.tcp_congestion_control \
        net.core.rmem_max \
        net.core.wmem_max \
        net.ipv4.tcp_rmem \
        net.ipv4.tcp_wmem \
        net.ipv4.tcp_notsent_lowat \
        net.ipv4.tcp_fastopen \
        net.ipv4.tcp_mtu_probing \
        net.ipv4.tcp_ecn \
        net.ipv4.tcp_ecn_fallback \
        net.ipv4.udp_rmem_min \
        net.ipv4.udp_wmem_min
    bbr_scene_keys
    local GROUP
    for GROUP in IDLE $BBR_BASIC_GROUPS; do bbr_tcp_keys "$GROUP"; done
}

bbr_runtime_snapshot() {
    local DEST="$1" EXTRA_CONFIG="${2:-}" SCOPE="${3:-all}" DIR TMP KEY VALUE CAPTURED=0
    DIR=$(dirname "$DEST")
    mkdir -p "$DIR" 2>/dev/null || return 1
    TMP=$(mktemp "${DEST}.tmp.XXXXXX") || return 1
    {
        echo "# VPS TOOLS BBR sysctl runtime snapshot"
        echo "# captured: $(date '+%Y-%m-%d %H:%M:%S')"
        while IFS= read -r KEY; do
            [ -n "$KEY" ] || continue
            # 旧安装已管理但未留下基线的键，不能把当前调优值冒充原值。
            if [ "$SCOPE" = baseline ] && [ -f "$SYSCTL_FILE" ] && bbr_config_has_key "$(cat "$SYSCTL_FILE")" "$KEY"; then
                continue
            fi
            if VALUE=$(sysctl -n "$KEY" 2>/dev/null); then
                printf '%s = %s\n' "$KEY" "$VALUE"
                CAPTURED=$(( CAPTURED + 1 ))
            fi
        done < <({ [ "$SCOPE" = config ] || bbr_managed_keys; bbr_config_keys "$EXTRA_CONFIG"; } | awk '!seen[$0]++')
    } > "$TMP"
    if [ "$CAPTURED" -eq 0 ] && [ "$SCOPE" != baseline ]; then
        rm -f "$TMP"
        return 1
    fi
    chmod 600 "$TMP" 2>/dev/null || true
    mv "$TMP" "$DEST" || { rm -f "$TMP"; return 1; }
}

# 旧安装曾持久化、但没有记录首次基线的键：标记为“原值未知”，以后不能把调优值补采成基线。
bbr_baseline_unknown() {
    [ -f "$BBR_BASELINE_FILE" ] && grep -qxF "# VPS_TOOLS_BASELINE_UNKNOWN=$1" "$BBR_BASELINE_FILE"
}

bbr_baseline_mark_unknown() {
    local KEY TMP ADDED=0
    [ "$#" -gt 0 ] || return 0
    mkdir -p "$(dirname "$BBR_BASELINE_FILE")" || return 1
    TMP=$(mktemp "${BBR_BASELINE_FILE}.tmp.XXXXXX") || return 1
    [ ! -f "$BBR_BASELINE_FILE" ] || cp "$BBR_BASELINE_FILE" "$TMP" || { rm -f "$TMP"; return 1; }
    for KEY in "$@"; do
        bbr_baseline_unknown "$KEY" && continue
        printf '# VPS_TOOLS_BASELINE_UNKNOWN=%s\n' "$KEY" >> "$TMP" || { rm -f "$TMP"; return 1; }
        ADDED=$(( ADDED + 1 ))
    done
    [ "$ADDED" -gt 0 ] || { rm -f "$TMP"; return 0; }
    chmod 600 "$TMP" && mv "$TMP" "$BBR_BASELINE_FILE" || { rm -f "$TMP"; return 1; }
}

bbr_ensure_baseline() {
    if [ ! -s "$BBR_BASELINE_FILE" ]; then
        bbr_runtime_snapshot "$BBR_BASELINE_FILE" "" baseline || {
            error "无法保存 BBR 应用前运行参数基线"
            return 1
        }
        return 0
    fi

    local TMP KEY VALUE ADDED=0
    TMP=$(mktemp "${BBR_BASELINE_FILE}.tmp.XXXXXX") || return 1
    cp "$BBR_BASELINE_FILE" "$TMP" || { rm -f "$TMP"; return 1; }
    while IFS= read -r KEY; do
        [ -n "$KEY" ] || continue
        if ! bbr_baseline_value "$KEY" >/dev/null 2>&1 && VALUE=$(sysctl -n "$KEY" 2>/dev/null); then
            if [ -f "$SYSCTL_FILE" ] && bbr_config_has_key "$(cat "$SYSCTL_FILE")" "$KEY"; then
                continue
            fi
            bbr_baseline_unknown "$KEY" && continue
            printf '%s = %s\n' "$KEY" "$VALUE" >> "$TMP"
            ADDED=$(( ADDED + 1 ))
        fi
    done < <(bbr_managed_keys)
    if [ "$ADDED" -eq 0 ]; then
        rm -f "$TMP"
        return 0
    fi
    chmod 600 "$TMP" && mv "$TMP" "$BBR_BASELINE_FILE" || {
        rm -f "$TMP"
        error "无法保存 BBR 应用前运行参数基线"
        return 1
    }
}

# 无符号十进制比较（fs.file-max 可达 LONG_MAX，按长度再按字典序比较避免溢出）。
bbr_uint_greater() {
    case "$1$2" in ''|*[!0-9]*) return 1 ;; esac
    local A="${1#"${1%%[!0]*}"}" B="${2#"${2%%[!0]*}"}"
    [ "${#A}" -ne "${#B}" ] && { [ "${#A}" -gt "${#B}" ]; return; }
    [[ "$A" > "$B" ]]
}

bbr_baseline_value() {
    local KEY="$1"
    [ -f "$BBR_BASELINE_FILE" ] || return 1
    awk -F= -v key="$KEY" '
        {
            lhs=$1
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", lhs)
        }
        lhs == key {
            sub(/^[^=]*=[[:space:]]*/, "")
            print
            found=1
            exit
        }
        END { if (!found) exit 1 }
    ' "$BBR_BASELINE_FILE"
}

bbr_restore_baseline_key() {
    local KEY="$1" VALUE
    VALUE=$(bbr_baseline_value "$KEY" 2>/dev/null || true)
    [ -n "$VALUE" ] || { warn "基线中没有 ${KEY}，保持当前运行值"; return 1; }
    sysctl -w "${KEY}=${VALUE}" >/dev/null 2>&1 || {
        warn "无法恢复基线参数：${KEY}"
        return 1
    }
}

bbr_restore_runtime_snapshot() {
    local SNAPSHOT="$1" KEY VALUE FAILED=0 CONFIG GUARD_FAILED=0
    [ -f "$SNAPSHOT" ] || return 1
    CONFIG=$(cat "$SNAPSHOT")
    # 恢复混合的接口转发值时，任何接口 forwarding=1 都可能清理整个
    # namespace 的 RA 路由。临时保护原来接受 RA 的接口，最后再恢复原值。
    if printf '%s\n' "$CONFIG" | grep -qE '^net\.ipv6\.conf\.[^ ]+\.forwarding[[:space:]]*=[[:space:]]*1[[:space:]]*$'; then
        while IFS='=' read -r KEY VALUE; do
            KEY=$(printf '%s' "$KEY" | bbr_sysctl_normalize)
            VALUE=$(printf '%s' "$VALUE" | bbr_sysctl_normalize)
            case "$KEY:$VALUE" in
                net.ipv6.conf.*.accept_ra:1)
                    bbr_sysctl_write_verified "$KEY" 2 || GUARD_FAILED=1 ;;
            esac
        done <<< "$CONFIG"
    fi
    while IFS='=' read -r KEY VALUE; do
        KEY=$(printf '%s' "$KEY" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        VALUE=$(printf '%s' "$VALUE" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        case "$KEY" in ""|\#*) continue ;; esac
        if [ "$GUARD_FAILED" = 1 ]; then
            case "$KEY:$VALUE" in net.ipv6.conf.*.forwarding:1) FAILED=1; continue ;; esac
        fi
        bbr_sysctl_write_verified "$KEY" "$VALUE" || FAILED=1
    done < <(bbr_runtime_plan "$CONFIG")
    bbr_verify_runtime "$CONFIG" || FAILED=1
    return "$FAILED"
}

# IPv6 accept_ra=2 必须先于转发；全局转发先于 default/接口转发；
# accept_ra=0/1 和其他被连带修改的值最后恢复。持久化使用相同顺序。
bbr_runtime_plan() {
    printf '%s\n' "$1" | awk -F= -v keep="${2:-runtime}" '
        function rank(key) {
            if(key ~ /^net\.ipv6\.conf\..+\.accept_ra$/ && values[key]+0 == 2) return 0
            if(key ~ /^(net\.ipv4\.ip_forward|net\.ipv[46]\.conf\.all\.forwarding)$/) return 1
            if(key ~ /^net\.ipv[46]\.conf\.default\.forwarding$/) return 2
            if(key ~ /^net\.ipv[46]\.conf\..+\.forwarding$/) return 3
            return 4
        }
        {raw[NR]=$0}
        /^[[:space:]]*[#;]/ || !/=/ {next}
        {key=$1; gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
         if(!first) first=NR
         keys[NR]=key; last[key]=NR
         if(!(key in values)) order[++n]=key
         value=$0; sub(/^[^=]*=/, "", value); values[key]=value}
        END {
            if(keep == "config") {
                if(!first) first=NR+1
                for(i=1;i<first;i++) print raw[i]
                for(p=0;p<=4;p++) for(i=first;i<=NR;i++) {
                    if(keys[i] != "") {
                        if(last[keys[i]]==i && rank(keys[i])==p) print raw[i]
                    } else if(p==4) print raw[i]
                }
            } else {
                for(p=0;p<=4;p++) for(i=1;i<=n;i++)
                    if(rank(order[i])==p) print order[i] " = " values[order[i]]
            }
        }
    '
}

bbr_verify_runtime() {
    local CONFIG="$1" KEY VALUE ACTUAL FAILED=0
    while IFS='=' read -r KEY VALUE; do
        KEY=$(printf '%s' "$KEY" | bbr_sysctl_normalize)
        VALUE=$(printf '%s' "$VALUE" | bbr_sysctl_normalize)
        [ -n "$KEY" ] || continue
        if ! ACTUAL=$(sysctl -n "$KEY" 2>/dev/null); then
            error "最终状态不可读：${KEY}"
            FAILED=1
        elif [ "$(printf '%s\n' "$ACTUAL" | bbr_sysctl_normalize)" != "$VALUE" ]; then
            error "最终状态不一致：${KEY}（可能被其他参数重置）"
            FAILED=1
        fi
    done < <(bbr_runtime_plan "$CONFIG")
    return "$FAILED"
}

# 只扩展有全局转发副作用的事务，不让独立 TCP 开关触碰其他运行参数。
# 用 proc 路径枚举接口，再按 procps 规则转回键，兼容 eth0.100 等名字。
bbr_forwarding_affected_keys() {
    local CONFIG="$1" PATHNAME IPV4=0 IPV6=0 KEY
    while IFS= read -r KEY; do
        case "$KEY" in
            net.ipv4.ip_forward|net.ipv4.conf.all.forwarding) IPV4=1 ;;
            net.ipv6.conf.*.forwarding) IPV6=1 ;;
        esac
    done < <(bbr_config_keys "$CONFIG")
    if [ "$IPV4" = 1 ]; then
        for PATHNAME in "$BBR_PROC_SYS"/net/ipv4/conf/*/forwarding "$BBR_PROC_SYS"/net/ipv4/conf/all/accept_redirects; do
            [ -f "$PATHNAME" ] || continue
            # ip_forward 与 conf/all/forwarding 是同一内核值，避免重复管理别名。
            [ "$PATHNAME" != "$BBR_PROC_SYS/net/ipv4/conf/all/forwarding" ] || continue
            printf '%s\n' "${PATHNAME#"$BBR_PROC_SYS"/}" | tr '/.' './'
        done
    fi
    if [ "$IPV6" = 1 ]; then
        for PATHNAME in "$BBR_PROC_SYS"/net/ipv6/conf/*/forwarding "$BBR_PROC_SYS"/net/ipv6/conf/*/force_forwarding "$BBR_PROC_SYS"/net/ipv6/conf/*/accept_ra; do
            [ -f "$PATHNAME" ] || continue
            printf '%s\n' "${PATHNAME#"$BBR_PROC_SYS"/}" | tr '/.' './'
        done
    fi
}

bbr_ensure_flock() {
    command -v flock >/dev/null 2>&1 && return 0
    warn "BBR 安全事务需要 flock，正在安装 util-linux..."
    pkg_install util-linux || true
    command -v flock >/dev/null 2>&1 && return 0
    error "缺少 flock，已取消应用；请安装发行版的 util-linux/flock 包后重试"
    return 1
}

bbr_config_has_key() {
    local CONFIG="$1" KEY="$2"
    printf '%s\n' "$CONFIG" | awk -F= -v key="$KEY" '
        {
            lhs=$1
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", lhs)
            if (lhs == key) found=1
        }
        END { exit !found }
    '
}

bbr_config_value() {
    local CONFIG="$1" KEY="$2"
    printf '%s\n' "$CONFIG" | awk -F= -v key="$KEY" '
        {
            lhs=$1
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", lhs)
        }
        lhs == key {
            sub(/^[^=]*=[[:space:]]*/, "")
            gsub(/[[:space:]]+$/, "")
            value=$0
            found=1
        }
        END { if (!found) exit 1; print value }
    '
}

bbr_config_keys() {
    printf '%s\n' "$1" | awk -F= '
        {
            lhs=$1
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", lhs)
            if (lhs ~ /^[[:alnum:]_.\/-]+$/) print lhs
        }
    '
}

bbr_config_dynamic_scene_keys() {
    bbr_config_keys "$1" | awk '/^net\.ipv6\.conf\..+\.accept_ra$/ { print }'
}

# sysctl 的点号/斜杠语义与 procps 一致（接口名中的点以斜杠表示）。
bbr_sysctl_path() {
    local KEY="$1"
    case "$KEY" in
        *.*) case "${KEY%%.*}" in */*) ;; *) KEY=$(printf '%s' "$KEY" | tr './' '/.') ;; esac ;;
    esac
    printf '%s/%s\n' "$BBR_PROC_SYS" "$KEY"
}

bbr_sysctl_normalize() {
    awk '{$1=$1; print}'
}

bbr_sysctl_write_verified() {
    local KEY="$1" VALUE="$2" ACTUAL DETAIL PATHNAME
    PATHNAME=$(bbr_sysctl_path "$KEY")
    if [ ! -w "$PATHNAME" ]; then
        error "参数无写入权限或只读：${KEY}"
        return 1
    fi
    # 空值（如内核默认的 ip_local_reserved_ports）直接写 /proc：sysctl -w key= 在部分实现中报格式错误。
    if [ -z "$VALUE" ]; then
        if ! printf '\n' > "$PATHNAME" 2>/dev/null; then
            error "参数写入失败：${KEY}"
            return 1
        fi
        ACTUAL=$(sysctl -n "$KEY" 2>/dev/null) || { error "参数写入后无法回读：${KEY}"; return 1; }
        [ -z "$(printf '%s\n' "$ACTUAL" | bbr_sysctl_normalize)" ] || { error "参数回读不一致：${KEY}，期望空值，实际 ${ACTUAL}"; return 1; }
        return 0
    fi
    # IPv6 即使重复写入 forwarding=1 也可能清掉 RA 路由，避免无意义重写。
    case "$KEY" in
        net.ipv6.conf.*.forwarding)
            ACTUAL=$(sysctl -n "$KEY" 2>/dev/null) || return 1
            [ "$(printf '%s\n' "$ACTUAL" | bbr_sysctl_normalize)" != "$VALUE" ] || return 0 ;;
    esac
    if ! DETAIL=$(LC_ALL=C sysctl -w "${KEY}=${VALUE}" 2>&1); then
        case "$DETAIL" in
            *'permission denied'*|*'Permission denied'*|*'Operation not permitted'*|*'Read-only file system'*)
                error "参数无写入权限或只读：${KEY}" ;;
            *) error "参数写入失败：${KEY} (${DETAIL})" ;;
        esac
        return 1
    fi
    if ! ACTUAL=$(sysctl -n "$KEY" 2>/dev/null); then
        error "参数写入后无法回读：${KEY}"
        return 1
    fi
    if [ "$(printf '%s\n' "$ACTUAL" | bbr_sysctl_normalize)" != "$(printf '%s\n' "$VALUE" | bbr_sysctl_normalize)" ]; then
        error "参数回读不一致：${KEY}，期望 ${VALUE}，实际 ${ACTUAL}"
        return 1
    fi
}

bbr_tcp_keys() {
    case "$1" in
        IDLE) echo net.ipv4.tcp_slow_start_after_idle ;;
        TIMESTAMPS|SACK|DSACK|WINDOW_SCALING|MODERATE_RCVBUF|NO_METRICS_SAVE|REORDERING)
            printf 'net.ipv4.tcp_%s\n' "$(printf '%s' "$1" | tr 'A-Z' 'a-z')" ;;
        TFO) echo net.ipv4.tcp_fastopen ;;
        MTU) echo net.ipv4.tcp_mtu_probing ;;
        ECN) printf '%s\n' net.ipv4.tcp_ecn net.ipv4.tcp_ecn_fallback ;;
        *) return 1 ;;
    esac
}

# 偏好与 sysctl 原子保存于同一文件；system 标记阻止预设重新接管。
bbr_tcp_config() {
    local CURRENT="${1:-}" GROUP KEY VALUE
    if [ "$#" -eq 0 ] && [ -f "$SYSCTL_FILE" ]; then CURRENT=$(cat "$SYSCTL_FILE"); fi
    for GROUP in TFO MTU ECN IDLE $BBR_BASIC_GROUPS; do
        if printf '%s\n' "$CURRENT" | grep -qx "# VPS_TOOLS_TCP_${GROUP}=system"; then
            echo "# VPS_TOOLS_TCP_${GROUP}=system"
            continue
        fi
        # 只有 MTU 默认接管。旧版无标记的慢启动值仍按淘汰项处理。
        if [ "$GROUP" != MTU ] \
            && ! printf '%s\n' "$CURRENT" | grep -qx "# VPS_TOOLS_TCP_${GROUP}=managed"; then
            echo "# VPS_TOOLS_TCP_${GROUP}=system"
            continue
        fi
        echo "# VPS_TOOLS_TCP_${GROUP}=managed"
        for KEY in $(bbr_tcp_keys "$GROUP"); do
            VALUE=$(bbr_config_value "$CURRENT" "$KEY" 2>/dev/null || true)
            if [ -z "$VALUE" ]; then
                case "$GROUP" in TFO) VALUE=3 ;; MTU) VALUE=1 ;; ECN) continue ;; esac
            fi
            printf '%s = %s\n' "$KEY" "$VALUE"
        done
    done
}

bbr_tcp_without_group() {
    local CONFIG="$1" GROUP="$2" KEYS
    KEYS=$(bbr_tcp_keys "$GROUP") || return 1
    printf '%s\n' "$CONFIG" | awk -v keys="${KEYS//$'\n'/,}" -v group="$GROUP" '
        BEGIN { n=split(keys, a, ","); for(i=1;i<=n;i++) drop[a[i]]=1 }
        $0 ~ "^# VPS_TOOLS_TCP_" group "=" {next}
        { key=$0; sub(/=.*/, "", key); gsub(/^[[:space:]]+|[[:space:]]+$/, "", key) }
        !(key in drop) { print }
    '
}

bbr_audit() {
    if declare -F audit_action >/dev/null; then
        audit_action "$@"
    elif command -v logger >/dev/null; then
        logger -t bbr-tune "$2 $1" || true
    fi
}

bbr_tcp_target() {
    case "$1" in
        TFO|REORDERING) echo 3 ;;
        NO_METRICS_SAVE) echo 0 ;;
        *) echo 1 ;;
    esac
}

bbr_basic_status() {
    local GROUP KEY CURRENT TARGET LABEL STATUS
    echo "  TCP 基础能力检查（当前 / 推荐）"
    for GROUP in $BBR_BASIC_GROUPS; do
        KEY=$(bbr_tcp_keys "$GROUP")
        TARGET=$(bbr_tcp_target "$GROUP")
        case "$GROUP" in
            TIMESTAMPS) LABEL=时间戳 ;;
            SACK) LABEL=选择性确认 ;;
            DSACK) LABEL=重复确认 ;;
            WINDOW_SCALING) LABEL=窗口缩放 ;;
            MODERATE_RCVBUF) LABEL=接收缓冲自动调整 ;;
            NO_METRICS_SAVE) LABEL='路径指标缓存（0 为启用）' ;;
            REORDERING) LABEL=初始乱序容忍值 ;;
        esac
        CURRENT=$(sysctl -n "$KEY" 2>/dev/null) || CURRENT=""
        case "$CURRENT" in
            ''|*[!0-9]*) STATUS='?'; CURRENT=不可读 ;;
            "$TARGET") STATUS='✓' ;;
            *) STATUS='!' ;;
        esac
        echo "  $STATUS  $LABEL  $CURRENT / $TARGET  (${KEY##*.})"
    done
    echo "  ! 表示与通用建议不同，请先核对应用和线路需求。"
}

# 只接管当前偏离推荐的项。快照用于提交时的并发检查。
bbr_tcp_change() {
    local MODE=$1 GROUP KEY CURRENT TARGET CONFIG="" ANSWER TITLE
    local BBR_SELECTED_GROUPS=() PREVIEW=()
    shift
    [ ! -f "$SYSCTL_FILE" ] || CONFIG=$(cat "$SYSCTL_FILE") || return 1
    for GROUP in "$@"; do
        KEY=$(bbr_tcp_keys "$GROUP") || return 1
        if [ "$MODE" = system ]; then
            bbr_config_has_key "$CONFIG" "$KEY" || continue
            TARGET=$(bbr_baseline_value "$KEY") || { error "缺少 $KEY 的首次基线，已取消"; return 1; }
        elif [ "$MODE" = off ]; then
            TARGET=0
        else
            TARGET=$(bbr_tcp_target "$GROUP")
        fi
        CURRENT=$(sysctl -n "$KEY" 2>/dev/null) || CURRENT=""
        case "$CURRENT" in
            ''|*[!0-9]*)
                if [ "$MODE" = system ] || [ "$GROUP" = IDLE ]; then error "$KEY 不可读，已取消"; return 1; fi
                warn "$KEY 不可读，跳过"; continue ;;
        esac
        if [ "$MODE" = on ] && [ "$GROUP" != IDLE ] && [ "$CURRENT" = "$TARGET" ]; then
            continue
        fi
        BBR_SELECTED_GROUPS+=("$GROUP")
        PREVIEW+=("$KEY  $CURRENT → $TARGET")
    done
    [ "${#BBR_SELECTED_GROUPS[@]}" -gt 0 ] || { info "没有需要变更的可用参数"; return 0; }
    TITLE="TCP 设置（保存并跨预设生效）"
    [ "$MODE" != system ] || TITLE="恢复 TCP 首次基线并退出管理"
    if declare -F confirm_change_preview >/dev/null; then
        confirm_change_preview "$TITLE" "${PREVIEW[@]}" || { warn "已取消"; return 0; }
    else
        echo "  $TITLE"
        printf '    %s\n' "${PREVIEW[@]}"
        read -rp '  确认应用以上变更？(y/N): ' ANSWER || ANSWER=n
        [[ "$ANSWER" =~ ^[yY]([eE][sS])?$ ]] || { warn "已取消"; return 0; }
    fi
    if bbr_tcp_commit "$CONFIG" "$MODE" "${BBR_SELECTED_GROUPS[@]}"; then
        bbr_audit "TCP $MODE ${BBR_SELECTED_GROUPS[*]}" SUCCESS
    else
        bbr_audit "TCP $MODE ${BBR_SELECTED_GROUPS[*]}" FAILED
        return 1
    fi
}

bbr_tcp_set() {
    bbr_tcp_set_groups "$2" "$1"
}

# 多个分组在同一事务内写入：任一参数不支持或写入失败都整体回滚，不会只改一半。
bbr_tcp_set_groups() {
    local CONFIG=""
    [ ! -f "$SYSCTL_FILE" ] || CONFIG=$(cat "$SYSCTL_FILE") || return 1
    bbr_tcp_commit "$CONFIG" "$@"
}

bbr_tcp_commit() {
    local CONFIG="$1" MODE="$2" GROUP ORIGINAL_CONFIG RESTORE="" KEYS="" GROUP_KEYS KEY VALUE
    shift 2
    case "$MODE" in on|off|system) ;; *) return 1 ;; esac
    [ "$#" -gt 0 ] || return 1
    ORIGINAL_CONFIG="$CONFIG"
    for GROUP in "$@"; do
        GROUP_KEYS=$(bbr_tcp_keys "$GROUP") || return 1
        KEYS="${KEYS}${GROUP_KEYS}"$'\n'
        # 恢复时缺少已管理键的基线必须停止，不能猜测内核默认值。
        if [ "$MODE" = system ]; then
            for KEY in $GROUP_KEYS; do
                if bbr_config_has_key "$CONFIG" "$KEY"; then
                    VALUE=$(bbr_baseline_value "$KEY" 2>/dev/null) || {
                        error "缺少 ${KEY} 的首次基线，无法恢复原值"
                        return 1
                    }
                    RESTORE="${RESTORE}${KEY} = ${VALUE}"$'\n'
                fi
            done
        fi
        CONFIG=$(bbr_tcp_without_group "$CONFIG" "$GROUP") || return 1
        if [ "$MODE" = system ]; then
            CONFIG="${CONFIG}"$'\n'"# VPS_TOOLS_TCP_${GROUP}=system"
        else
            CONFIG="${CONFIG}"$'\n'"# VPS_TOOLS_TCP_${GROUP}=managed"
            for KEY in $GROUP_KEYS; do
                VALUE=0
                if [ "$MODE" = on ]; then
                    VALUE=$(bbr_tcp_target "$GROUP")
                fi
                [ "$KEY" != net.ipv4.tcp_ecn_fallback ] || VALUE=1
                CONFIG="${CONFIG}"$'\n'"${KEY} = ${VALUE}"
            done
        fi
    done
    KEYS=$(printf '%s' "$KEYS" | awk 'NF')
    bbr_apply_sysctl "$CONFIG" preserve "$RESTORE" "$KEYS" "$KEYS" "$ORIGINAL_CONFIG"
}

# 一键推荐：TFO=3、ECN=1 + fallback=1、MTU=1。先列出当前值与目标值再确认。
bbr_tcp_apply_recommended() {
    local GROUP KEY CURRENT TARGET ANSWER
    echo ""
    menu_div
    echo "  一键推荐将同时设置："
    for GROUP in TFO ECN MTU; do
        for KEY in $(bbr_tcp_keys "$GROUP"); do
            case "$KEY" in net.ipv4.tcp_fastopen) TARGET=3 ;; *) TARGET=1 ;; esac
            CURRENT=$(sysctl -n "$KEY" 2>/dev/null || echo 不可读)
            printf '    %-28s %s → %s（%s）\n' "$KEY" "$CURRENT" "$TARGET" "$(bbr_tcp_value_description "$KEY" "$TARGET")"
        done
    done
    echo "  TFO 需应用支持；ECN 需对端与链路兼容，异常时由 fallback 回退。"
    echo "  三项在同一事务内写入，任一项不支持或失败都会整体回滚。"
    menu_div
    read -rp "  确认应用推荐设置？(Y/n，默认Y): " ANSWER || ANSWER=n
    [ -z "$ANSWER" ] && ANSWER=y
    printf '%s\n' "$ANSWER" | grep -qiE '^y(es)?$' || { warn "已取消"; return 0; }
    if bbr_tcp_set_groups on TFO ECN MTU; then
        info "已应用推荐设置：TFO=3 · ECN=1 + fallback=1 · MTU=1 ✓"
    else
        warn "推荐设置未应用，所有参数保持原值，请查看上方原因"
        return 1
    fi
}

bbr_tcp_value_description() {
    # 只解释状态，不把“允许协商/按需探测”当成连接已实际使用该功能。
    # 含额外位标志或未来内核取值时保留原数字，不误判为关闭。
    case "$1:$2" in
        net.ipv4.tcp_slow_start_after_idle:1) echo '已开启：空闲后重新慢启动' ;;
        net.ipv4.tcp_slow_start_after_idle:0) echo '已关闭：空闲后保留拥塞窗口' ;;
        net.ipv4.tcp_fastopen:0) echo '已关闭' ;;
        net.ipv4.tcp_fastopen:1) echo '仅客户端开启' ;;
        net.ipv4.tcp_fastopen:2) echo '仅服务端开启' ;;
        net.ipv4.tcp_fastopen:3) echo '已开启：客户端 + 服务端' ;;
        net.ipv4.tcp_fastopen:*) echo '其他取值；需核对 TFO 位标志' ;;
        net.ipv4.tcp_ecn:0) echo '已关闭' ;;
        net.ipv4.tcp_ecn:1) echo '已开启：入站 + 出站 ECN' ;;
        net.ipv4.tcp_ecn:2) echo '仅入站 ECN；出站不主动启用' ;;
        net.ipv4.tcp_ecn:3) echo '已开启：入站 + 出站 AccECN' ;;
        net.ipv4.tcp_ecn:4) echo '已开启：入站 AccECN / 出站 ECN' ;;
        net.ipv4.tcp_ecn:5) echo '仅入站 AccECN；出站不主动启用' ;;
        net.ipv4.tcp_ecn_fallback:0) echo '已关闭异常回退' ;;
        net.ipv4.tcp_ecn_fallback:1) echo '已开启：ECN 异常时允许回退' ;;
        net.ipv4.tcp_mtu_probing:0) echo '已关闭' ;;
        net.ipv4.tcp_mtu_probing:1) echo '已开启按需模式：检测到黑洞后探测' ;;
        net.ipv4.tcp_mtu_probing:2) echo '始终探测' ;;
        *) echo '未知取值；请核对内核文档' ;;
    esac
}

bbr_tcp_recommendation() {
    case "$1" in
        net.ipv4.tcp_slow_start_after_idle) echo '1（默认跟随系统，关闭后可能增加突发流量）' ;;
        net.ipv4.tcp_fastopen) echo '3（客户端 + 服务端；需应用支持）' ;;
        net.ipv4.tcp_ecn) echo '1（主动启用增强时；配合 fallback=1）' ;;
        net.ipv4.tcp_ecn_fallback) echo '1（允许异常回退；ECN 关闭时不生效）' ;;
        net.ipv4.tcp_mtu_probing) echo '1（按需探测，非始终探测）' ;;
        *) return 1 ;;
    esac
}

bbr_tcp_status() {
    local GROUP KEY CURRENT SAVED BASE CONFIG=""
    [ ! -f "$SYSCTL_FILE" ] || CONFIG=$(cat "$SYSCTL_FILE")
    for GROUP in TFO ECN MTU IDLE; do
        for KEY in $(bbr_tcp_keys "$GROUP"); do
            SAVED=$(bbr_config_value "$CONFIG" "$KEY" 2>/dev/null || echo 跟随系统)
            BASE=$(bbr_baseline_value "$KEY" 2>/dev/null || echo 未记录)
            printf '  %s\n' "$KEY"
            if CURRENT=$(sysctl -n "$KEY" 2>/dev/null) && [ -n "$CURRENT" ]; then
                printf '    当前: %s（%s）\n' "$CURRENT" "$(bbr_tcp_value_description "$KEY" "$CURRENT")"
            else
                printf '    当前: 不支持或不可读（无法判断开关状态）\n'
            fi
            printf '    推荐: %s\n    已保存: %s · 首次基线: %s\n' \
                "$(bbr_tcp_recommendation "$KEY")" "$SAVED" "$BASE"
        done
    done
}

bbr_tcp_menu() {
    local CH ACTION GROUP MODE
    while true; do
        print_header "TCP 增强"
        bbr_tcp_status
        echo ""
        echo "  推荐值是本工具的手动增强建议，不会自动修改当前参数。"
        echo "  开启表示内核配置允许，不代表每条连接已使用或一定提速。"
        echo "  TFO 需应用配合；MTU=1 是按需探测，不是关闭。"
        echo "  ECN 需对端和链路兼容；默认保留系统策略，启用时搭配回退。"
        echo "  恢复原值会退出本工具管理，后续预设仍保留此选择。"
        menu_item "1" "TCP Fast Open"
        menu_item "2" "ECN + fallback"
        menu_item "3" "MTU 黑洞探测"
        menu_item "4" "一键推荐  ${DIM}TFO 3 · ECN 1 + fallback 1 · MTU 1${NC}"
        menu_item "5" "空闲后慢启动（独立设置）"
        menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
        menu_read CH '选择 [0-5]: ' || return 0
        case "$CH" in
            5) GROUP=IDLE ;;
            1) GROUP=TFO ;; 2) GROUP=ECN ;; 3) GROUP=MTU ;;
            4) bbr_tcp_apply_recommended; ui_pause; continue ;;
            0) return ;; 00) exit 0 ;; *) continue ;;
        esac
        case "$GROUP" in
            TFO) menu_item "1" "启用（推荐 3：客户端 + 服务端）" ;;
            ECN) menu_item "1" "启用（增强建议：ECN=1 + fallback=1）" ;;
            MTU) menu_item "1" "启用按需探测（推荐 1）" ;;
            IDLE) menu_item "1" "开启空闲后慢启动（1）" ;;
        esac
        if [ "$GROUP" = ECN ]; then
            menu_item "2" "关闭 ECN（ECN=0；保留 fallback=1）"
        else
            menu_item "2" "关闭（0）"
        fi
        menu_item "3" "恢复首次基线并退出管理"
        menu_pair "0" "取消" "00" "退出脚本" "$RED" "$RED"
        menu_read ACTION '选择操作 [0-3]: ' || return 0
        case "$ACTION" in 1) MODE=on ;; 2) MODE=off ;; 3) MODE=system ;; *) continue ;; esac
        if [ "$GROUP" = IDLE ]; then
            bbr_tcp_change "$MODE" IDLE || warn "慢启动设置未应用"
            ui_pause
            continue
        fi
        bbr_tcp_set "$GROUP" "$MODE" || warn "TCP 增强未应用，请查看上方原因"
        ui_pause
    done
}

# ── 状态显示 ──────────────────────────────────────────────
bbr_print_status() {
    local DEV TC_BIN RATE
    DEV=$(default_iface)
    TC_BIN=$(command -v tc 2>/dev/null || true)
    RATE="未设置"
    [ -z "$TC_BIN" ] || RATE=$(bbr_tc_rate_display "$DEV" "$TC_BIN")
    local BBR; BBR=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "未知")
    local CWND
    CWND=$(ip -4 route show default 2>/dev/null | grep -oE 'initcwnd [0-9]+' | head -1 | awk '{print $2}')
    [ -n "$CWND" ] || CWND=$(ip -6 route show default 2>/dev/null | grep -oE 'initcwnd [0-9]+' | head -1 | awk '{print $2}')
    [ -z "$CWND" ] && CWND="10（默认）"

    # 读取缓冲区大小
    local RMEM_MAX WMEM_MAX RMEM_MB WMEM_MB
    RMEM_MAX=$(sysctl -n net.core.rmem_max 2>/dev/null || echo 0)
    WMEM_MAX=$(sysctl -n net.core.wmem_max 2>/dev/null || echo 0)
    RMEM_MB=$(( RMEM_MAX / 1048576 ))
    WMEM_MB=$(( WMEM_MAX / 1048576 ))

    # tcp_rmem / tcp_wmem 的 max 字段
    local TCP_RMEM_MAX TCP_WMEM_MAX TCP_RMEM_MB TCP_WMEM_MB
    TCP_RMEM_MAX=$(sysctl -n net.ipv4.tcp_rmem 2>/dev/null | awk '{print $3}')
    TCP_WMEM_MAX=$(sysctl -n net.ipv4.tcp_wmem 2>/dev/null | awk '{print $3}')
    TCP_RMEM_MB=$(( ${TCP_RMEM_MAX:-0} / 1048576 ))
    TCP_WMEM_MB=$(( ${TCP_WMEM_MAX:-0} / 1048576 ))

    echo -e "  ${CYAN}网卡${NC} ${BOLD}$DEV${NC}  ${CYAN}CC${NC} ${BOLD}$BBR${NC}  ${CYAN}cwnd${NC} ${BOLD}$CWND${NC}  ${CYAN}限速${NC} ${BOLD}$RATE${NC}"
    # 检测缓冲区是否超过物理内存四分之一（显示警告）
    local MEM_TOTAL_MB
    MEM_TOTAL_MB=$(bbr_physical_memory_mb)
    local RMEM_COLOR WMEM_COLOR
    RMEM_COLOR="$BOLD"
    WMEM_COLOR="$BOLD"
    if [ "${MEM_TOTAL_MB:-0}" -gt 0 ]; then
        [ "$RMEM_MB" -gt $(( MEM_TOTAL_MB / 4 )) ] && RMEM_COLOR="${YELLOW}${BOLD}"
        [ "$WMEM_MB" -gt $(( MEM_TOTAL_MB / 4 )) ] && WMEM_COLOR="${YELLOW}${BOLD}"
    fi
    echo -e "  ${CYAN}缓冲${NC} rmem ${RMEM_COLOR}${RMEM_MB}MB${NC}  wmem ${WMEM_COLOR}${WMEM_MB}MB${NC}  tcp_r ${BOLD}${TCP_RMEM_MB}MB${NC}  tcp_w ${BOLD}${TCP_WMEM_MB}MB${NC}  ${DIM}物理内存 ${MEM_TOTAL_MB}MB${NC}"
    bbr_conntrack_status_line
}

# conntrack 表满时内核直接丢新连接的包，网卡和 CPU 看起来都正常，最难排查。
bbr_conntrack_status_line() {
    local HINT="${1:-应用任一场景预设即可调整}" MAX COUNT PCT COLOR="$BOLD" TARGET
    MAX=$(bbr_conntrack_current 2>/dev/null) || return 0
    [ "$MAX" -gt 0 ] || return 0
    COUNT=$(cat "$(bbr_sysctl_path net.netfilter.nf_conntrack_count)" 2>/dev/null || echo 0)
    case "$COUNT" in ''|*[!0-9]*) COUNT=0 ;; esac
    PCT=$(( COUNT * 100 / MAX ))
    [ "$PCT" -lt 70 ] || COLOR="${YELLOW}${BOLD}"
    [ "$PCT" -lt 90 ] || COLOR="${RED}${BOLD}"
    echo -e "  ${CYAN}conntrack${NC} ${COLOR}${COUNT} / ${MAX}（${PCT}%）${NC}"
    TARGET=$(bbr_conntrack_max_for_memory "$(bbr_physical_memory_mb)")
    if [ "$PCT" -ge 90 ]; then
        warn "conntrack 表接近满载，新连接会被丢包（dmesg: nf_conntrack: table full）"
    fi
    if bbr_uint_greater "$TARGET" "$MAX"; then
        echo -e "  ${YELLOW}conntrack 上限偏小（推荐 ${TARGET}），${HINT}${NC}"
    fi
}

# ── 备份 sysctl ───────────────────────────────────────────
bbr_backup_sysctl() {
    local BAK CURRENT_CONFIG=""
    BAK="${SYSCTL_FILE}.bak.$(date +%Y%m%d_%H%M%S)"
    [ -e "$BAK" ] && BAK="${BAK}.$$"
    [ ! -f "$SYSCTL_FILE" ] || CURRENT_CONFIG=$(cat "$SYSCTL_FILE")
    if bbr_runtime_snapshot "$BAK" "$CURRENT_CONFIG" && bbr_tcp_config | awk '/^# VPS_TOOLS_TCP_/' >> "$BAK"; then
        info "已备份当前运行参数至：$BAK"
    else
        error "BBR 运行参数备份失败"
        return 1
    fi
}

# 备份快照包含全部场景键。转发 / RA 会立即影响路由、NAT 和 Docker，
# 改动必须单独确认；也不能借还原把本工具原本未管理的键变成持久化管理。
# 结果写入 BBR_RESTORE_CONFIG（提示需要读终端，不能放进命令替换）。
bbr_restore_routing_filter() {
    local CONFIG="$1" OLD="$2" KEY VALUE CURRENT CHANGED="" ANSWER ACCEPT=n LINE OUT=""
    while IFS= read -r KEY; do
        bbr_restore_is_routing_key "$KEY" || continue
        VALUE=$(bbr_config_value "$CONFIG" "$KEY" | bbr_sysctl_normalize)
        CURRENT=$(sysctl -n "$KEY" 2>/dev/null | bbr_sysctl_normalize) || CURRENT=""
        [ "$VALUE" = "$CURRENT" ] || CHANGED="${CHANGED}${KEY}: ${CURRENT:-不可读} → ${VALUE}"$'\n'
    done < <(bbr_config_keys "$CONFIG" | awk '!seen[$0]++')
    if [ -n "$CHANGED" ]; then
        warn "该备份会修改以下转发 / RA 参数，可能立即影响路由、NAT 或 Docker 网络："
        printf '%s' "$CHANGED" | sed 's/^/    /'
        read -rp "  同时还原这些参数？(y/N，默认N): " ANSWER || ANSWER=n
        printf '%s\n' "$ANSWER" | grep -qiE '^y(es)?$' && ACCEPT=y
    fi
    while IFS= read -r LINE; do
        KEY=$(printf '%s' "${LINE%%=*}" | bbr_sysctl_normalize)
        case "$LINE" in *=*) ;; *) OUT="${OUT}${LINE}"$'\n'; continue ;; esac
        if [ -z "$KEY" ] || [ "${KEY#[#;]}" != "$KEY" ] || ! bbr_restore_is_routing_key "$KEY"; then
            OUT="${OUT}${LINE}"$'\n'
            continue
        fi
        if ! bbr_config_has_key "$OLD" "$KEY"; then
            # 原本未管理：只有用户确认恢复的改动才写入，否则不借还原接管该键。
            [ "$ACCEPT" = y ] && printf '%s' "$CHANGED" | grep -q "^${KEY}: " && OUT="${OUT}${LINE}"$'\n'
            continue
        fi
        if [ "$ACCEPT" = y ] || ! printf '%s' "$CHANGED" | grep -q "^${KEY}: "; then
            OUT="${OUT}${LINE}"$'\n'
        else
            # 已管理但拒绝改动：保存为当前运行值，避免下次开机才突然切换。
            CURRENT=$(sysctl -n "$KEY" 2>/dev/null | bbr_sysctl_normalize) || CURRENT=""
            [ -z "$CURRENT" ] || OUT="${OUT}${KEY} = ${CURRENT}"$'\n'
        fi
    done <<< "$CONFIG"
    # 备份里没有、当前配置却在管理的转发 / RA 键：备份没有表达意图，保留当前运行值，
    # 否则会被当作“不再管理”自动恢复到基线，静默关闭转发。
    while IFS= read -r KEY; do
        bbr_restore_is_routing_key "$KEY" || continue
        bbr_config_has_key "$CONFIG" "$KEY" && continue
        CURRENT=$(sysctl -n "$KEY" 2>/dev/null | bbr_sysctl_normalize) || continue
        [ -n "$CURRENT" ] && OUT="${OUT}${KEY} = ${CURRENT}"$'\n'
    done < <(bbr_config_keys "$OLD" | awk '!seen[$0]++')
    BBR_RESTORE_CONFIG="$OUT"
}

bbr_restore_is_routing_key() {
    case "$1" in
        net.ipv4.ip_forward|net.ipv4.conf.*.forwarding|net.ipv6.conf.*.forwarding|net.ipv6.conf.*.accept_ra) return 0 ;;
        *) return 1 ;;
    esac
}

# ── 还原 sysctl ───────────────────────────────────────────
bbr_restore_sysctl() {
    print_header "还原 TCP sysctl 配置"

    local LIST_FILE
    LIST_FILE=$(mktemp "${TMPDIR:-/tmp}/vps_bbr_bak.XXXXXX") || { error "无法创建备份列表"; return 1; }
    ls -t "${SYSCTL_FILE}.bak."* 2>/dev/null > "$LIST_FILE"

    if [ ! -s "$LIST_FILE" ]; then
        rm -f "$LIST_FILE"
        warn "未找到任何备份文件"
        return
    fi

    local i=1
    while IFS= read -r f; do
        # stat 兼容：BusyBox stat 用 -c '%y'，但格式有差异，改用 ls -l 更通用
        local FDATE
        FDATE=$(ls -l "$f" 2>/dev/null | awk '{print $6, $7}')
        echo -e "  ${GREEN}[$i]${NC} $(basename "$f")  ${DIM}${FDATE}${NC}"
        i=$(( i + 1 ))
    done < "$LIST_FILE"

    local TOTAL=$(( i - 1 ))
    echo -e "  ${YELLOW}[d]${NC} 清除全部备份"
    menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
    echo ""
    menu_read CH '选择备份编号: ' defer-exit || { rm -f "$LIST_FILE"; return 0; }

    case "$CH" in
        0) rm -f "$LIST_FILE"; return ;;
        00) rm -f "$LIST_FILE"; safe_clear; echo -e "${GREEN}已退出。${NC}"; exit 0 ;;
        d|D)
            read -rp "  确认清除全部 ${TOTAL} 个备份？(Y/n，默认Y): " C
            [ -z "$C" ] && C="y"
            if echo "$C" | grep -qiE '^y(es)?$'; then
                rm -f "${SYSCTL_FILE}.bak."*
                info "已清除全部备份 ✓"
            else
                warn "已取消"
            fi
            ;;
        *)
            # 纯数字且在范围内
            if echo "$CH" | grep -qE '^[0-9]+$' && [ "$CH" -ge 1 ] && [ "$CH" -le "$TOTAL" ]; then
                local T CONFIG RESTORE="" GROUP KEY VALUE
                T=$(sed -n "${CH}p" "$LIST_FILE")
                CONFIG=$(cat "$T")
                # 快照恢复运行值，同时保留“跟随系统”的退出管理偏好。
                for GROUP in TFO ECN MTU IDLE $BBR_BASIC_GROUPS; do
                    if printf '%s\n' "$CONFIG" | grep -qx "# VPS_TOOLS_TCP_${GROUP}=system"; then
                        for KEY in $(bbr_tcp_keys "$GROUP"); do
                            if VALUE=$(bbr_config_value "$CONFIG" "$KEY" 2>/dev/null); then
                                RESTORE="${RESTORE}${KEY} = ${VALUE}"$'\n'
                            fi
                        done
                        CONFIG=$(bbr_tcp_without_group "$CONFIG" "$GROUP")$'\n'"# VPS_TOOLS_TCP_${GROUP}=system"
                    fi
                done
                local OLD_CONFIG=""
                [ ! -f "$SYSCTL_FILE" ] || OLD_CONFIG=$(cat "$SYSCTL_FILE")
                # 旧备份含 vm.swappiness；它已不属于 BBR 网络调优，不随网络参数还原。
                CONFIG=$(printf '%s\n' "$CONFIG" | awk '{ key=$0; sub(/=.*/, "", key); gsub(/^[[:space:]]+|[[:space:]]+$/, "", key) } key != "vm.swappiness"')
                bbr_restore_routing_filter "$CONFIG" "$OLD_CONFIG"
                CONFIG="$BBR_RESTORE_CONFIG"
                if bbr_apply_sysctl "$CONFIG" baseline "$RESTORE" '' '' "$OLD_CONFIG"; then
                    bbr_handoff_swappiness "$OLD_CONFIG"
                    bbr_conntrack_sync_persistence
                    info "已还原运行参数：$(basename "$T") ✓"
                else
                    error "还原未完全成功，请查看上方失败参数"
                fi
            else
                error "无效选项"
            fi
            ;;
    esac
    rm -f "$LIST_FILE"
}

# ── 应用 sysctl ───────────────────────────────────────────
bbr_apply_sysctl() (
    local CONFIG="$1" STALE_MODE="${2:-ask}" RESTORE="${3:-}" REQUIRED="${4:-}" APPLY_ONLY="${5:-}"
    local TX_SNAPSHOT="" TMP_FILE="" TX_DIRTY=0 KEY VALUE LINE OLD="" STALE="" ANSWER
    local SKIPPED=0 RUNTIME="" PATHNAME SNAPSHOT_CONFIG FILTERED_RESTORE=""
    ensure_sysctl || return 1
    bbr_ensure_flock || return 1
    mkdir -p "$(dirname "$SYSCTL_FILE")" || return 1
    # 持有固定 inode 的内核锁；不删除锁文件，SIGKILL/重启也不会留下死锁。
    # 旧版目录锁没有所有者信息，不能擅自认定旧进程已经退出。
    local TX_LOCK="${SYSCTL_FILE}.lock"
    if [ -d "$TX_LOCK" ]; then
        error "检测到旧版 BBR 目录锁 ${TX_LOCK}；确认旧版进程已退出后，请手动 rmdir 此空目录再重试"
        return 1
    fi
    exec 9>>"$TX_LOCK" || { error "无法打开 BBR 事务锁：${TX_LOCK}"; return 1; }
    flock -n 9 || { error "另一个 BBR 参数事务正在运行，或当前文件系统不支持 flock（${TX_LOCK}）"; return 1; }
    trap '
        trap "" INT TERM HUP PIPE
        if [ "$TX_DIRTY" = 1 ]; then
            if bbr_restore_runtime_snapshot "$TX_SNAPSHOT"; then
                warn "本次运行参数修改已回滚，原持久化配置保留"
            else
                error "部分运行参数回滚失败，请检查；快照保留于 ${TX_SNAPSHOT}"
                TX_SNAPSHOT=""
            fi
        fi
        [ -z "$TMP_FILE" ] || rm -f "$TMP_FILE"
        [ -z "$TX_SNAPSHOT" ] || rm -f "$TX_SNAPSHOT"
    ' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    [ ! -f "$SYSCTL_FILE" ] || OLD=$(cat "$SYSCTL_FILE")
    if [ "$#" -ge 6 ] && [ "$OLD" != "$6" ]; then
        error "配置已被其他操作更新，请重试本次操作"
        return 1
    fi
    bbr_ensure_baseline || return 1

    # 可选项首次接管必须能恢复，旧安装没有记录时不猜测。
    if [ -n "$APPLY_ONLY" ]; then
        local OPT
        for OPT in IDLE $BBR_BASIC_GROUPS; do
            KEY=$(bbr_tcp_keys "$OPT")
            printf '%s\n' "$APPLY_ONLY" | grep -Fxq "$KEY" || continue
            if bbr_config_has_key "$CONFIG" "$KEY" && ! bbr_baseline_value "$KEY" >/dev/null; then
                error "缺少 ${KEY} 的首次基线，已取消"
                return 1
            fi
        done
    fi

    # 已接管的 ECN 必须成对保持，换预设/内核后也不能只应用一半。
    if printf '%s\n' "$CONFIG" | grep -qx '# VPS_TOOLS_TCP_ECN=managed'; then
        if [ -z "$APPLY_ONLY" ] || printf '%s\n' "$APPLY_ONLY" | grep -qx net.ipv4.tcp_ecn; then
            for KEY in $(bbr_tcp_keys ECN); do
                bbr_config_has_key "$CONFIG" "$KEY" || { error "ECN 配置不完整：缺少 ${KEY}"; return 1; }
            done
            REQUIRED="${REQUIRED}"$'\n'"$(bbr_tcp_keys ECN)"
        fi
    fi

    # 先收集恢复项，暂不修改内核；所有恢复也属于本次事务。
    if [ "$STALE_MODE" != preserve ]; then
        for KEY in $(bbr_retired_keys); do
            if bbr_config_has_key "$OLD" "$KEY" && ! bbr_config_has_key "$CONFIG" "$KEY"; then
                bbr_config_has_key "$RESTORE" "$KEY" && continue
                if VALUE=$(bbr_baseline_value "$KEY" 2>/dev/null); then
                    RESTORE="${RESTORE}${KEY} = ${VALUE}"$'\n'
                else
                    warn "旧参数 ${KEY} 缺少首次基线，保留运行值；新配置不再持久化"
                fi
            fi
        done
        while IFS= read -r KEY; do
            if bbr_config_has_key "$OLD" "$KEY" && ! bbr_config_has_key "$CONFIG" "$KEY"; then
                # fs.file-max 只升不降：原值更大时直接恢复，不需要用户判断。
                if [ "$KEY" = fs.file-max ]; then
                    bbr_config_has_key "$RESTORE" "$KEY" && continue
                    if VALUE=$(bbr_baseline_value "$KEY" 2>/dev/null) && LINE=$(sysctl -n "$KEY" 2>/dev/null) \
                        && bbr_uint_greater "$VALUE" "$LINE"; then
                        RESTORE="${RESTORE}${KEY} = ${VALUE}"$'\n'
                        info "fs.file-max 恢复为原值 ${VALUE}（本工具不再写入更低的 ${LINE}）"
                    fi
                    continue
                fi
                STALE="${STALE}${KEY}"$'\n'
            fi
        done < <({ bbr_scene_keys; bbr_config_dynamic_scene_keys "$OLD"; } | awk '!seen[$0]++')
        if [ -n "$STALE" ]; then
            warn "新预设不再管理以下场景参数（可恢复为首次调优前的值）："
            for KEY in $STALE; do
                printf '    %s：当前 %s，原值 %s\n' "$KEY" \
                    "$(sysctl -n "$KEY" 2>/dev/null | bbr_sysctl_normalize || echo 不可读)" \
                    "$(bbr_baseline_value "$KEY" 2>/dev/null || echo 未记录)"
            done
            printf '%s' "$STALE" | grep -q 'forward' && warn "恢复转发参数可能影响路由/NAT"
            local STALE_ROUTING=0
            # 已删除接口的键不会影响路由，不必为它们打断还原流程。
            for KEY in $STALE; do
                bbr_restore_is_routing_key "$KEY" && [ -e "$(bbr_sysctl_path "$KEY")" ] && STALE_ROUTING=1
            done
            ANSWER=n
            # 转发 / RA 会立即影响路由、NAT 和 Docker：即使是还原模式也必须单独确认。
            if [ "$STALE_MODE" = baseline ] && [ "$STALE_ROUTING" = 0 ]; then
                ANSWER=y
            else
                read -rp "  恢复这些参数到首次基线？(y/N): " ANSWER || ANSWER=n
            fi
            if printf '%s\n' "$ANSWER" | grep -qiE '^y(es)?$'; then
                for KEY in $STALE; do
                    if VALUE=$(bbr_baseline_value "$KEY" 2>/dev/null); then
                        RESTORE="${RESTORE}${KEY} = ${VALUE}"$'\n'
                    else
                        warn "参数 ${KEY} 缺少首次基线，保留运行值"
                    fi
                done
            else
                # 不恢复时，转发 / RA 继续按当前运行值持久化，避免重启后悄悄改变路由。
                for KEY in $STALE; do
                    bbr_restore_is_routing_key "$KEY" || continue
                    VALUE=$(sysctl -n "$KEY" 2>/dev/null | bbr_sysctl_normalize) || continue
                    [ -n "$VALUE" ] || continue
                    CONFIG="${CONFIG}"$'\n'"${KEY} = ${VALUE}"
                    info "保留 ${KEY} = ${VALUE}（继续持久化）"
                done
            fi
        fi
    fi

    # 恢复项也要检测存在性；旧内核参数/已删除接口可退出管理，但权限
    # 错误及用户明确要求的增强参数仍必须失败，不能伪装成“不支持”。
    while IFS='=' read -r KEY VALUE; do
        KEY=$(printf '%s' "$KEY" | bbr_sysctl_normalize)
        VALUE=$(printf '%s' "$VALUE" | bbr_sysctl_normalize)
        [ -n "$KEY" ] || continue
        if [ ! -e "$(bbr_sysctl_path "$KEY")" ]; then
            if printf '%s\n' "$REQUIRED" | grep -Fqx "$KEY"; then
                error "内核不支持所选增强参数：${KEY}"
                return 1
            fi
            warn "旧恢复项已不存在，跳过：${KEY}"
            continue
        fi
        FILTERED_RESTORE="${FILTERED_RESTORE}${KEY} = ${VALUE}"$'\n'
    done < <(bbr_runtime_plan "$RESTORE")
    RESTORE="$FILTERED_RESTORE"

    # 先验证并完成暂存文件，再写入运行参数。
    TMP_FILE=$(mktemp "${SYSCTL_FILE}.tmp.XXXXXX") || { error "无法暂存 sysctl 配置"; return 1; }
    while IFS= read -r LINE; do
        case "$LINE" in
            *[![:space:]]*) ;;
            *) printf '%s\n' "$LINE" >> "$TMP_FILE" || return 1; continue ;;
        esac
        if printf '%s\n' "$LINE" | grep -qE '^[[:space:]]*[#;]'; then
            printf '%s\n' "$LINE" >> "$TMP_FILE" || return 1
            continue
        fi
        KEY=$(printf '%s' "${LINE%%=*}" | bbr_sysctl_normalize)
        VALUE=$(printf '%s' "${LINE#*=}" | bbr_sysctl_normalize)
        if [ "$LINE" = "${LINE#*=}" ] || ! printf '%s\n' "$KEY" | grep -qE '^[[:alnum:]_-]+([./][[:alnum:]_-]+)+$'; then
            error "无效的 sysctl 配置行：${LINE}"
            return 1
        fi
        if [ -z "$VALUE" ]; then
            # 内核默认就是空的保留端口：只在运行时清空，不持久化空值行。
            if [ "$KEY" != net.ipv4.ip_local_reserved_ports ]; then
                error "无效的 sysctl 配置行：${LINE}"
                return 1
            fi
            if [ -z "$APPLY_ONLY" ] || printf '%s\n' "$APPLY_ONLY" | grep -Fqx "$KEY"; then
                [ ! -e "$(bbr_sysctl_path "$KEY")" ] || RUNTIME="${RUNTIME}${KEY} = "$'\n'
            fi
            continue
        fi
        if [ -n "$APPLY_ONLY" ] && ! printf '%s\n' "$APPLY_ONLY" | grep -Fqx "$KEY"; then
            printf '%s\n' "$LINE" >> "$TMP_FILE" || return 1
            continue
        fi
        PATHNAME=$(bbr_sysctl_path "$KEY")
        if [ ! -e "$PATHNAME" ]; then
            case "$KEY" in
                net.core.default_qdisc|net.ipv4.tcp_congestion_control)
                    error "内核不支持核心参数：${KEY}"; return 1 ;;
            esac
            if printf '%s\n' "$REQUIRED" | grep -Fqx "$KEY"; then
                error "内核不支持所选增强参数：${KEY}"
                return 1
            fi
            warn "内核不支持，跳过参数：${KEY}"
            printf '# skipped unsupported: %s\n' "$LINE" >> "$TMP_FILE" || return 1
            SKIPPED=$(( SKIPPED + 1 ))
            continue
        fi
        printf '%s = %s\n' "$KEY" "$VALUE" >> "$TMP_FILE" || return 1
        RUNTIME="${RUNTIME}${KEY} = ${VALUE}"$'\n'
    done <<< "$CONFIG"
    RUNTIME=$(bbr_runtime_plan "${RESTORE}${RUNTIME}")
    CONFIG=$(bbr_runtime_plan "$(cat "$TMP_FILE")" config) || return 1
    printf '%s\n' "$CONFIG" > "$TMP_FILE" || return 1
    chmod 644 "$TMP_FILE" || return 1
    TX_SNAPSHOT=$(mktemp "${TMPDIR:-/tmp}/vps-bbr-transaction.XXXXXX") || return 1
    SNAPSHOT_CONFIG="$RUNTIME"
    while IFS= read -r KEY; do
        [ -n "$KEY" ] || continue
        SNAPSHOT_CONFIG="${SNAPSHOT_CONFIG}"$'\n'"${KEY} = snapshot-only"
    done < <(bbr_forwarding_affected_keys "$RUNTIME")
    if [ -n "$RUNTIME" ]; then
        bbr_runtime_snapshot "$TX_SNAPSHOT" "$SNAPSHOT_CONFIG" config || { error "无法保存运行快照"; return 1; }
    fi

    # 每个待写参数都必须有可读的旧值，才能保证失败时可恢复。
    while IFS= read -r KEY; do
        [ -n "$KEY" ] || continue
        if ! bbr_config_value "$(cat "$TX_SNAPSHOT")" "$KEY" >/dev/null; then
            error "无法读取 ${KEY} 的旧值，取消事务"
            return 1
        fi
    done < <(bbr_config_keys "$SNAPSHOT_CONFIG" | awk '!seen[$0]++')

    TX_DIRTY=1
    while IFS='=' read -r KEY VALUE; do
        KEY=$(printf '%s' "$KEY" | bbr_sysctl_normalize)
        VALUE=$(printf '%s' "$VALUE" | bbr_sysctl_normalize)
        [ -n "$KEY" ] || continue
        bbr_sysctl_write_verified "$KEY" "$VALUE" || return 1
    done <<< "$RUNTIME"
    bbr_verify_runtime "$RUNTIME" || return 1
    # rename 是提交点；信号不能落在提交与清除回滚标记之间。
    trap '' INT TERM HUP
    if ! mv "$TMP_FILE" "$SYSCTL_FILE"; then
        error "无法保存 ${SYSCTL_FILE}"
        return 1
    fi
    TMP_FILE=""
    TX_DIRTY=0
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    local DROPPED_UNKNOWN=()
    while IFS= read -r KEY; do
        [ -n "$KEY" ] || continue
        bbr_config_has_key "$CONFIG" "$KEY" && continue
        bbr_baseline_value "$KEY" >/dev/null 2>&1 || DROPPED_UNKNOWN+=("$KEY")
    done < <(bbr_config_keys "$OLD" | awk '!seen[$0]++')
    bbr_baseline_mark_unknown "${DROPPED_UNKNOWN[@]+"${DROPPED_UNKNOWN[@]}"}" \
        || warn "无法记录缺少基线的参数，后续基线可能不准确"
    flock -u 9
    exec 9>&-
    [ "$SKIPPED" -eq 0 ] || warn "共跳过 ${SKIPPED} 个内核不存在的参数，已注释保存"
    [ ! -s "$TC_STATE_FILE" ] || bbr_tc_reconcile_saved || true
    info "sysctl 配置已验证并保存到 ${SYSCTL_FILE} ✓"
)

# ── 应用 tc 限速 ──────────────────────────────────────────
bbr_tc_qdisc_type() {
    awk 'NR==1 { print $2 }' <<< "$1"
}

bbr_tc_qdisc_handle() {
    awk 'NR==1 { print $3 }' <<< "$1"
}

bbr_tc_root_line() {
    awk '
        $1 == "qdisc" {
            for (i = 4; i <= NF; i++) {
                if ($i == "root") { print; exit }
            }
        }
    ' <<< "$1"
}

bbr_tc_qdisc_safe_to_replace() {
    case "$1" in
        ""|mq|fq|fq_codel|noqueue|pfifo_fast) return 0 ;;
        *) return 1 ;;
    esac
}

# fq 带 maxrate 时是外部限速，不是内核默认队列；只看类型会误删/误报。
bbr_tc_root_safe_to_replace() {
    local LINE="$1"
    bbr_tc_qdisc_safe_to_replace "$(bbr_tc_qdisc_type "$LINE")" || return 1
    ! awk '{ for (i = 1; i <= NF; i++) if ($i == "maxrate") found = 1 } END { exit !found }' <<< "$LINE"
}

bbr_tc_current_rate() {
    local DEV="$1" TC_BIN="$2" RATE
    RATE=$("$TC_BIN" class show dev "$DEV" 2>/dev/null | grep -oE 'rate [^ ]+' | head -1 | awk '{print $2}')
    [ -z "$RATE" ] && RATE=$("$TC_BIN" qdisc show dev "$DEV" 2>/dev/null | grep -oE 'rate [^ ]+' | head -1 | awk '{print $2}')
    [ -z "$RATE" ] && RATE=$("$TC_BIN" qdisc show dev "$DEV" 2>/dev/null | grep -oE 'maxrate [^ ]+' | head -1 | awk '{print $2}')
    printf '%s\n' "$RATE"
}

bbr_tc_owned_rate() {
    local DEV="$1" TC_BIN="$2" RATE QDISCS CLASSES
    CLASSES=$("$TC_BIN" class show dev "$DEV" 2>/dev/null || true)
    RATE=$(printf '%s\n' "$CLASSES" | awk '
        $1 == "class" && $2 == "htb" && $3 == "1:10" {
            for (i = 1; i < NF; i++) if ($i == "rate") { print $(i + 1); exit }
        }
    ')
    if [ -z "$RATE" ]; then
        QDISCS=$("$TC_BIN" qdisc show dev "$DEV" 2>/dev/null || true)
        RATE=$(printf '%s\n' "$QDISCS" | awk '
            $1 == "qdisc" && $2 == "fq" && $3 == "100:" {
                for (i = 1; i < NF; i++) if ($i == "maxrate") { print $(i + 1); exit }
            }
        ')
    fi
    printf '%s\n' "$RATE"
}

bbr_tc_saved_values() {
    local DEV RATE BURST_KB FORCE
    DEV=$(bbr_state_value "$TC_STATE_FILE" DEV 2>/dev/null || true)
    RATE=$(bbr_state_value "$TC_STATE_FILE" RATE 2>/dev/null || true)
    BURST_KB=$(bbr_state_value "$TC_STATE_FILE" BURST_KB 2>/dev/null || true)
    FORCE=$(bbr_state_value "$TC_STATE_FILE" FORCE 2>/dev/null || true)
    echo "$DEV" | grep -qE '^[[:alnum:]_.-]{1,15}$' || return 1
    echo "$RATE" | grep -qE '^[0-9]+$' || return 1
    echo "$BURST_KB" | grep -qE '^[0-9]+$' || return 1
    [ "$RATE" -gt 0 ] && [ "$BURST_KB" -gt 0 ] || return 1
    case "$FORCE" in 0|1) : ;; *) FORCE=0 ;; esac
    printf '%s %s %s %s\n' "$DEV" "$RATE" "$BURST_KB" "$FORCE"
}

bbr_tc_saved_rate_display() {
    local CURRENT_DEV="$1" SAVED_VALUES SAVED_DEV SAVED_RATE
    SAVED_VALUES=$(bbr_tc_saved_values) || return 1
    SAVED_DEV=${SAVED_VALUES%% *}
    SAVED_RATE=${SAVED_VALUES#* }
    SAVED_RATE=${SAVED_RATE%% *}
    if [ "$SAVED_DEV" = "$CURRENT_DEV" ]; then
        printf '%sMbit（已保存，未生效）\n' "$SAVED_RATE"
    else
        printf '%sMbit（保存于 %s，当前未生效）\n' "$SAVED_RATE" "$SAVED_DEV"
    fi
}

bbr_tc_rate_display() {
    local DEV="$1" TC_BIN="$2" RATE QDISCS LINE TYPE SAVED_RATE
    if bbr_tc_is_owned "$DEV" "$TC_BIN"; then
        RATE=$(bbr_tc_owned_rate "$DEV" "$TC_BIN")
        if [ -n "$RATE" ]; then
            printf '%s\n' "$RATE"
        else
            SAVED_RATE=$(bbr_tc_saved_rate_display "$DEV" 2>/dev/null || true)
            if [ -n "$SAVED_RATE" ]; then
                SAVED_RATE=${SAVED_RATE%%（*}
                printf '%s（已生效，速率读取异常）\n' "$SAVED_RATE"
            else
                printf '已生效（速率读取异常）\n'
            fi
        fi
        return
    fi
    RATE=$(bbr_tc_current_rate "$DEV" "$TC_BIN")
    if [ -z "$RATE" ]; then
        SAVED_RATE=$(bbr_tc_saved_rate_display "$DEV" 2>/dev/null || true)
        [ -z "$SAVED_RATE" ] && echo "未设置" || echo "$SAVED_RATE"
        return
    fi
    QDISCS=$("$TC_BIN" qdisc show dev "$DEV" 2>/dev/null || true)
    LINE=$(bbr_tc_root_line "$QDISCS")
    TYPE=$(bbr_tc_qdisc_type "$LINE")
    if ! bbr_tc_is_owned "$DEV" "$TC_BIN" \
        && ! bbr_tc_is_legacy_owned "$DEV" "$TC_BIN" \
        && ! bbr_tc_root_safe_to_replace "$LINE"; then
        printf '%s（外部 %s）\n' "$RATE" "${TYPE:-未知}"
    else
        printf '%s\n' "$RATE"
    fi
}

bbr_tc_snapshot_foreign() {
    local DEV="$1" TC_BIN="$2" TMP SNAPSHOT STAMP
    echo "$DEV" | grep -qE '^[[:alnum:]_.-]{1,15}$' || return 1
    mkdir -p "$TC_BACKUP_DIR" 2>/dev/null || return 1
    chmod 700 "$TC_BACKUP_DIR" 2>/dev/null || true
    STAMP=$(date '+%Y%m%d_%H%M%S')
    SNAPSHOT="$TC_BACKUP_DIR/${DEV}_${STAMP}_$$.txt"
    TMP="${SNAPSHOT}.tmp"
    {
        printf 'VPS TOOLS foreign tc snapshot\n'
        printf 'Captured: %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')"
        printf 'Device: %s\n\n' "$DEV"
        printf '[qdisc]\n'
        "$TC_BIN" qdisc show dev "$DEV" 2>&1 || true
        printf '\n[class]\n'
        "$TC_BIN" class show dev "$DEV" 2>&1 || true
        printf '\n[filter]\n'
        "$TC_BIN" filter show dev "$DEV" 2>&1 || true
        printf '\n[qdisc-json]\n'
        "$TC_BIN" -j qdisc show dev "$DEV" 2>&1 || true
        printf '\n[class-json]\n'
        "$TC_BIN" -j class show dev "$DEV" 2>&1 || true
        printf '\n[filter-json]\n'
        "$TC_BIN" -j filter show dev "$DEV" 2>&1 || true
    } > "$TMP" || { rm -f "$TMP"; return 1; }
    chmod 600 "$TMP" && mv "$TMP" "$SNAPSHOT" || { rm -f "$TMP"; return 1; }
    printf '%s\n' "$SNAPSHOT"
}

bbr_tc_force_confirm() {
    local DEV="$1" RATE="$2" TC_BIN="$3" QDISCS CLASSES FILTERS CONFIRM
    QDISCS=$("$TC_BIN" qdisc show dev "$DEV" 2>/dev/null || true)
    CLASSES=$("$TC_BIN" class show dev "$DEV" 2>/dev/null || true)
    FILTERS=$("$TC_BIN" filter show dev "$DEV" 2>/dev/null || true)
    echo ""
    menu_div
    warn "强制接管会删除 ${DEV} 的全部 root qdisc、子 class 和 filter"
    warn "现有 QoS 无法通用自动恢复；重启后本工具仍会覆盖外部 qdisc"
    echo -e "  ${DIM}目标限速：${RATE} Mbps${NC}"
    echo -e "  ${DIM}当前 qdisc：${NC}"
    printf '%s\n' "$QDISCS" | sed 's/^/    /'
    [ -z "$CLASSES" ] || { echo -e "  ${DIM}当前 class：${NC}"; printf '%s\n' "$CLASSES" | sed 's/^/    /'; }
    [ -z "$FILTERS" ] || { echo -e "  ${DIM}当前 filter：${NC}"; printf '%s\n' "$FILTERS" | sed 's/^/    /'; }
    menu_div
    echo ""
    read -rp "  输入 FORCE ${DEV} 确认强制覆盖: " CONFIRM
    if [ "$CONFIRM" != "FORCE ${DEV}" ]; then
        warn "确认词不匹配，已取消强制覆盖"
        return 1
    fi
    return 0
}

bbr_tc_remove_confirm() {
    local DEV="$1" TC_BIN="$2" QDISCS CLASSES FILTERS CONFIRM
    QDISCS=$("$TC_BIN" qdisc show dev "$DEV" 2>/dev/null || true)
    CLASSES=$("$TC_BIN" class show dev "$DEV" 2>/dev/null || true)
    FILTERS=$("$TC_BIN" filter show dev "$DEV" 2>/dev/null || true)
    echo ""
    menu_div
    warn "检测到 ${DEV} 仍有非本工具管理的 root qdisc"
    warn "删除会清除该 root qdisc 的全部子 class 和 filter；clsact 不受影响"
    echo -e "  ${DIM}当前 qdisc：${NC}"
    printf '%s\n' "$QDISCS" | sed 's/^/    /'
    [ -z "$CLASSES" ] || { echo -e "  ${DIM}当前 class：${NC}"; printf '%s\n' "$CLASSES" | sed 's/^/    /'; }
    [ -z "$FILTERS" ] || { echo -e "  ${DIM}当前 filter：${NC}"; printf '%s\n' "$FILTERS" | sed 's/^/    /'; }
    menu_div
    echo ""
    read -rp "  输入 DELETE ${DEV} 确认删除外部限速: " CONFIRM
    if [ "$CONFIRM" != "DELETE ${DEV}" ]; then
        warn "确认词不匹配，外部 qdisc 已保留"
        return 1
    fi
    return 0
}

bbr_state_value() {
    local FILE="$1" KEY="$2"
    [ -f "$FILE" ] || return 1
    awk -F= -v key="$KEY" '$1 == key { sub(/^[^=]*=/, ""); print; exit }' "$FILE"
}

bbr_tc_topology_matches() {
    local DEV="$1" TC_BIN="$2" QDISCS CLASSES
    QDISCS=$("$TC_BIN" qdisc show dev "$DEV" 2>/dev/null) || return 1
    CLASSES=$("$TC_BIN" class show dev "$DEV" 2>/dev/null) || return 1
    printf '%s\n' "$QDISCS" | awk '
        $1 == "qdisc" && $2 == "htb" && $3 == "1:" {
            for (i = 4; i <= NF; i++) if ($i == "root") root = 1
        }
        $1 == "qdisc" && $2 == "fq" && $3 == "100:" {
            for (i = 4; i < NF; i++) if ($i == "parent" && $(i + 1) == "1:10") leaf = 1
        }
        END { exit !(root && leaf) }
    ' || return 1
    printf '%s\n' "$CLASSES" | awk '
        $1 == "class" && $2 == "htb" && $3 == "1:10" { found = 1 }
        END { exit !found }
    '
}

bbr_tc_managed_artifact() {
    if [ -f "$SERVICE_TC" ] && grep -qE \
        '^Description=(VPS TOOLS TC egress shaping|TC egress shaping .+htb shape \+ fq pacing for BBR)' \
        "$SERVICE_TC" 2>/dev/null; then
        return 0
    fi
    if [ -f "$TC_HELPER" ] && grep -qF 'STATE=/var/lib/vps-tools/tc-fq.state' "$TC_HELPER" 2>/dev/null; then
        return 0
    fi
    [ -f "$SERVICE_TC_INIT" ] \
        && grep -qE 'VPS TOOLS network tuning|vps-tools-tc-fq' "$SERVICE_TC_INIT" 2>/dev/null
}

bbr_tc_is_owned() {
    local DEV="$1" TC_BIN="$2" STATE_DEV
    STATE_DEV=$(bbr_state_value "$TC_STATE_FILE" DEV 2>/dev/null || true)
    [ "$STATE_DEV" = "$DEV" ] || return 1
    bbr_tc_topology_matches "$DEV" "$TC_BIN"
}

bbr_tc_is_legacy_owned() {
    local DEV="$1" TC_BIN="$2"
    bbr_tc_managed_artifact || return 1
    bbr_tc_topology_matches "$DEV" "$TC_BIN"
}

bbr_tc_restore_owned() {
    if [ -x "$TC_HELPER" ] && "$TC_HELPER" apply >/dev/null 2>&1; then
        return 0
    fi
    if systemd_available && [ -f "$SERVICE_TC" ]; then
        systemctl restart tc-fq >/dev/null 2>&1 && return 0
    elif command -v rc-service >/dev/null 2>&1 && [ -f "$SERVICE_TC_INIT" ]; then
        rc-service tc-fq restart >/dev/null 2>&1 && return 0
    elif command -v service >/dev/null 2>&1 && [ -f "$SERVICE_TC_INIT" ]; then
        service tc-fq restart >/dev/null 2>&1 && return 0
    fi
    return 1
}

bbr_tc_persistence_current() {
    [ -x "$TC_HELPER" ] \
        && grep -qxF '# VPS_TOOLS_TC_HELPER_VERSION=3' "$TC_HELPER" 2>/dev/null
}

bbr_tc_reconcile_saved() {
    local CURRENT_DEV SAVED_VALUES SAVED_REST SAVED_DEV SAVED_RATE SAVED_BURST SAVED_FORCE TC_BIN
    [ "${VPS_TOOLS_TEST_MODE:-0}" != 1 ] || return 2
    [ "${BBR_TUNE_TEST_MODE:-0}" != 1 ] || return 2
    SAVED_VALUES=$(bbr_tc_saved_values) || return 2
    SAVED_DEV=${SAVED_VALUES%% *}
    SAVED_REST=${SAVED_VALUES#* }
    SAVED_RATE=${SAVED_REST%% *}
    SAVED_REST=${SAVED_REST#* }
    SAVED_BURST=${SAVED_REST%% *}
    SAVED_FORCE=${SAVED_REST##* }
    CURRENT_DEV=$(default_iface)
    if [ "$SAVED_DEV" != "$CURRENT_DEV" ]; then
        warn "已保存 ${SAVED_DEV} 的 ${SAVED_RATE}Mbps 限速，但当前默认网卡为 ${CURRENT_DEV:-未知}，未自动迁移"
        return 1
    fi
    TC_BIN=$(command -v tc 2>/dev/null || echo /sbin/tc)
    [ -x "$TC_BIN" ] || { warn "已保存 ${SAVED_RATE}Mbps 限速，但 tc 命令不可用"; return 1; }
    if bbr_tc_is_owned "$SAVED_DEV" "$TC_BIN"; then
        bbr_tc_persistence_current && return 0
        if bbr_tc_write_persistence "$SAVED_DEV" "$SAVED_RATE" "$SAVED_BURST" "$SAVED_FORCE" \
            && bbr_tc_is_owned "$SAVED_DEV" "$TC_BIN"; then
            info "检测到旧版 tc 持久化配置，已自动升级 ✓"
            return 0
        fi
        warn "tc 限速当前有效，但持久化配置升级失败"
        return 1
    fi
    # 自动对账绝不强制覆盖：FORCE 只对用户当时确认的那个 qdisc 有效。
    local CURRENT_QDISCS CURRENT_ROOT
    CURRENT_QDISCS=$("$TC_BIN" qdisc show dev "$SAVED_DEV" 2>/dev/null || true)
    CURRENT_ROOT=$(bbr_tc_root_line "$CURRENT_QDISCS")
    if [ -n "$CURRENT_ROOT" ] && ! bbr_tc_root_safe_to_replace "$CURRENT_ROOT"; then
        warn "已保存 ${SAVED_RATE}Mbps 限速，但 ${SAVED_DEV} 现在有外部队列（$(bbr_tc_qdisc_type "$CURRENT_ROOT")），未自动覆盖；如需接管请在限速菜单重新设置"
        return 1
    fi
    if bbr_tc_persistence_current \
        && bbr_tc_restore_owned \
        && bbr_tc_is_owned "$SAVED_DEV" "$TC_BIN"; then
        info "检测到已保存的 ${SAVED_RATE}Mbps 限速未生效，已自动恢复 ✓"
        return 0
    fi
    if bbr_tc_apply_runtime "$SAVED_DEV" "$SAVED_RATE" "$SAVED_BURST" "$TC_BIN" 0; then
        if bbr_tc_write_persistence "$SAVED_DEV" "$SAVED_RATE" "$SAVED_BURST" "$SAVED_FORCE" \
            && bbr_tc_is_owned "$SAVED_DEV" "$TC_BIN"; then
            info "检测到已保存的 ${SAVED_RATE}Mbps 限速未生效，已自动恢复并升级持久化配置 ✓"
            return 0
        fi
        warn "tc 限速已恢复运行，但持久化配置更新失败"
        return 1
    fi
    warn "已保存 ${SAVED_RATE}Mbps 限速，但自动恢复失败"
    echo -e "  ${DIM}可检查：${TC_HELPER} apply && tc -s qdisc show dev ${SAVED_DEV}${NC}"
    return 1
}

bbr_tc_apply_runtime() {
    local DEV="$1" RATE="$2" BURST_KB="$3" TC_BIN="$4" FORCE="${5:-0}"
    local QDISCS LINE TYPE WAS_OWNED=0 FORCED_FOREIGN=0 SNAPSHOT="" ROOT_ACTION=add
    if ! QDISCS=$("$TC_BIN" qdisc show dev "$DEV" 2>/dev/null); then
        error "无法读取 ${DEV} 的当前 tc 配置，已拒绝修改"
        return 1
    fi
    LINE=$(bbr_tc_root_line "$QDISCS")
    TYPE=$(bbr_tc_qdisc_type "$LINE")
    if bbr_tc_is_owned "$DEV" "$TC_BIN"; then
        WAS_OWNED=1
    elif bbr_tc_is_legacy_owned "$DEV" "$TC_BIN"; then
        WAS_OWNED=1
        info "识别到旧版 VPS Tools tc 限速规则，将自动迁移"
    fi
    if [ "$WAS_OWNED" -eq 0 ] && ! bbr_tc_root_safe_to_replace "$LINE"; then
        if [ "$FORCE" != 1 ]; then
            error "检测到非本工具管理的 root qdisc：${TYPE:-未知}，需要强制确认"
            echo -e "  ${DIM}默认不会覆盖；确认后可由本工具强制接管${NC}"
            return 2
        fi
        SNAPSHOT=$(bbr_tc_snapshot_foreign "$DEV" "$TC_BIN") || {
            error "无法保存现有 tc 诊断快照，已拒绝强制覆盖"
            return 1
        }
        FORCED_FOREIGN=1
        warn "已保存现有 tc 诊断快照：${SNAPSHOT}"
    fi

    if [ -n "$LINE" ]; then
        if [ "$WAS_OWNED" -eq 0 ] && [ "$FORCED_FOREIGN" -eq 0 ]; then
            # mq/noqueue 等内核默认 qdisc 不能可靠 del，replace 可原子接管 root。
            ROOT_ACTION=replace
        elif ! "$TC_BIN" qdisc del dev "$DEV" root 2>/dev/null; then
            error "无法删除 ${DEV} 的现有 root qdisc"
            return 1
        fi
    fi

    if ! "$TC_BIN" qdisc "$ROOT_ACTION" dev "$DEV" root handle 1: htb default 10 2>/dev/null; then
        error "无法在 ${DEV} 安装 HTB root qdisc（内核可能缺 sch_htb 模块）"
        if [ "$WAS_OWNED" -eq 1 ]; then
            bbr_tc_restore_owned || warn "旧 tc 限速规则自动恢复失败"
        elif [ "$FORCED_FOREIGN" -eq 1 ]; then
            warn "外部 qdisc 已删除且无法通用自动恢复，请按原管理工具重建"
            warn "删除前诊断快照：${SNAPSHOT}"
        fi
        return 1
    fi
    if ! "$TC_BIN" class add dev "$DEV" parent 1: classid 1:10 htb \
                rate "${RATE}mbit" ceil "${RATE}mbit" burst "${BURST_KB}kb" cburst "${BURST_KB}kb" 2>/dev/null \
        || ! "$TC_BIN" qdisc add dev "$DEV" parent 1:10 handle 100: fq maxrate "${RATE}mbit" 2>/dev/null; then
        error "tc 规则应用失败（内核可能缺 sch_htb / sch_fq 模块）"
        "$TC_BIN" qdisc del dev "$DEV" root 2>/dev/null || true
        if [ "$WAS_OWNED" -eq 1 ]; then
            bbr_tc_restore_owned || warn "旧 tc 限速规则自动恢复失败"
        elif [ "$FORCED_FOREIGN" -eq 1 ]; then
            warn "外部 qdisc 已删除且无法通用自动恢复，请按原管理工具重建"
            warn "删除前诊断快照：${SNAPSHOT}"
        fi
        return 1
    fi
    [ "$FORCED_FOREIGN" -eq 0 ] || warn "已强制接管 ${DEV} 的 root qdisc"
    return 0
}

bbr_tc_write_persistence() {
    local DEV="$1" RATE="$2" BURST_KB="$3" FORCE="${4:-0}" TMP
    mkdir -p "$(dirname "$TC_HELPER")" "$(dirname "$TC_STATE_FILE")" 2>/dev/null || {
        error "无法创建 tc 持久化目录"
        return 1
    }
    TMP=$(mktemp "${TC_STATE_FILE}.tmp.XXXXXX") || return 1
    printf 'DEV=%s\nRATE=%s\nBURST_KB=%s\nFORCE=%s\n' "$DEV" "$RATE" "$BURST_KB" "$FORCE" > "$TMP" || {
        rm -f "$TMP"
        return 1
    }
    chmod 600 "$TMP" && mv "$TMP" "$TC_STATE_FILE" || { rm -f "$TMP"; return 1; }

    TMP=$(mktemp "${TC_HELPER}.tmp.XXXXXX") || return 1
    cat > "$TMP" << 'TC_HELPER_EOF'
#!/bin/sh
# VPS_TOOLS_TC_HELPER_VERSION=3
STATE=/var/lib/vps-tools/tc-fq.state
state_value() { awk -F= -v key="$1" '$1 == key { sub(/^[^=]*=/, ""); print; exit }' "$STATE"; }
DEV=$(state_value DEV)
RATE=$(state_value RATE)
BURST_KB=$(state_value BURST_KB)
FORCE=$(state_value FORCE)
[ "$FORCE" = 1 ] || FORCE=0
TC=$(command -v tc 2>/dev/null || echo /sbin/tc)
[ -n "$DEV" ] && echo "$RATE" | grep -qE '^[0-9]+$' && echo "$BURST_KB" | grep -qE '^[0-9]+$' || exit 1
QDISCS=$("$TC" qdisc show dev "$DEV" 2>/dev/null)
CLASSES=$("$TC" class show dev "$DEV" 2>/dev/null)
LINE=$(printf '%s\n' "$QDISCS" | awk '$1 == "qdisc" { for (i=4; i<=NF; i++) if ($i == "root") { print; exit } }')
TYPE=$(printf '%s\n' "$LINE" | awk 'NR==1 { print $2 }')
OWNED=0
if printf '%s\n' "$QDISCS" | awk '
    $1 == "qdisc" && $2 == "htb" && $3 == "1:" { for (i=4; i<=NF; i++) if ($i == "root") root=1 }
    $1 == "qdisc" && $2 == "fq" && $3 == "100:" { for (i=4; i<NF; i++) if ($i == "parent" && $(i+1) == "1:10") leaf=1 }
    END { exit !(root && leaf) }
' && printf '%s\n' "$CLASSES" | awk '$1 == "class" && $2 == "htb" && $3 == "1:10" { found=1 } END { exit !found }'; then
    OWNED=1
fi
if [ "${1:-apply}" = remove ]; then
    [ "$OWNED" -eq 0 ] || "$TC" qdisc del dev "$DEV" root
    exit $?
fi
if [ "${1:-apply}" = status ]; then
    [ "$OWNED" -eq 1 ]
    exit $?
fi
ROOT_ACTION=add
case "$TYPE" in
    ""|mq|noqueue|pfifo_fast) ROOT_ACTION=replace ;;
    fq|fq_codel)
        # 带 maxrate 的 fq 是外部限速，未确认强制接管时不能覆盖。
        if printf '%s\n' "$LINE" | grep -qw maxrate && [ "$FORCE" -ne 1 ]; then exit 1; fi
        ROOT_ACTION=replace ;;
    htb) [ "$OWNED" -eq 1 ] || [ "$FORCE" -eq 1 ] || exit 1 ;;
    *) [ "$FORCE" -eq 1 ] || exit 1 ;;
esac
if [ "$OWNED" -eq 1 ] || { [ -n "$LINE" ] && [ "$ROOT_ACTION" != replace ]; }; then
    "$TC" qdisc del dev "$DEV" root 2>/dev/null || exit 1
fi
"$TC" qdisc "$ROOT_ACTION" dev "$DEV" root handle 1: htb default 10 && \
"$TC" class add dev "$DEV" parent 1: classid 1:10 htb rate "${RATE}mbit" ceil "${RATE}mbit" burst "${BURST_KB}kb" cburst "${BURST_KB}kb" && \
"$TC" qdisc add dev "$DEV" parent 1:10 handle 100: fq maxrate "${RATE}mbit"
TC_HELPER_EOF
    chmod 700 "$TMP" && mv "$TMP" "$TC_HELPER" || { rm -f "$TMP"; return 1; }

    if systemd_available; then
        TMP=$(mktemp "${SERVICE_TC}.tmp.XXXXXX") || return 1
        cat > "$TMP" << EOF
[Unit]
Description=VPS TOOLS TC egress shaping
After=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=${TC_HELPER} apply
ExecStop=${TC_HELPER} remove
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
        mv "$TMP" "$SERVICE_TC" || { rm -f "$TMP"; return 1; }
        systemctl daemon-reload >/dev/null 2>&1 \
            && systemctl enable tc-fq --quiet >/dev/null 2>&1 \
            && systemctl restart tc-fq >/dev/null 2>&1 || {
                error "tc 已立即生效，但 systemd 持久化失败"
                return 1
            }
    elif command -v rc-service >/dev/null 2>&1 && command -v rc-update >/dev/null 2>&1; then
        bbr_write_init_script "$SERVICE_TC_INIT" "$TC_HELPER" openrc || return 1
        rc-update add tc-fq default >/dev/null 2>&1 \
            && rc-service tc-fq restart >/dev/null 2>&1 || {
                error "tc 已立即生效，但 OpenRC 持久化失败"
                return 1
            }
    elif command -v update-rc.d >/dev/null 2>&1 && command -v service >/dev/null 2>&1; then
        bbr_write_init_script "$SERVICE_TC_INIT" "$TC_HELPER" sysv || return 1
        update-rc.d tc-fq defaults >/dev/null 2>&1 \
            && service tc-fq restart >/dev/null 2>&1 || {
                error "tc 已立即生效，但 SysV 持久化失败"
                return 1
            }
    else
        error "tc 已立即生效，但未检测到支持的服务管理器，无法设置开机恢复"
        return 1
    fi
}

bbr_write_init_script() {
    local DEST="$1" HELPER="$2" MODE="$3" TMP
    TMP=$(mktemp "${DEST}.tmp.XXXXXX") || return 1
    if [ "$MODE" = openrc ]; then
        cat > "$TMP" << EOF
#!/sbin/openrc-run
description="VPS TOOLS network tuning"
depend() { need net; }
start() { ebegin "Applying VPS TOOLS network tuning"; ${HELPER} apply; eend \$?; }
stop() { ebegin "Stopping VPS TOOLS network tuning"; ${HELPER} remove; eend \$?; }
status() { ${HELPER} status; }
EOF
    else
        cat > "$TMP" << EOF
#!/bin/sh
### BEGIN INIT INFO
# Provides:          $(basename "$DEST")
# Required-Start:    \$network
# Required-Stop:     \$network
# Default-Start:     2 3 4 5
# Default-Stop:      0 1 6
# Short-Description: VPS TOOLS network tuning
### END INIT INFO
case "\${1:-start}" in
    start|restart) ${HELPER} apply ;;
    stop) ${HELPER} remove ;;
    status) ${HELPER} status ;;
    *) echo "Usage: \$0 {start|stop|restart|status}" >&2; exit 2 ;;
esac
EOF
    fi
    chmod 755 "$TMP" && mv "$TMP" "$DEST" || { rm -f "$TMP"; return 1; }
}

bbr_apply_tc() {
    local RATE="$1" FORCE="${2:-0}" APPLY_RC
    local DEV; DEV=$(default_iface)
    [ -z "$DEV" ] && { error "无法确定默认出口网卡"; return 1; }
    local TC_BIN
    TC_BIN=$(command -v tc 2>/dev/null || echo /sbin/tc)
    [ -x "$TC_BIN" ] || { error "tc 命令不可用，请先安装 iproute2"; return 1; }

    # burst/cburst 随速率缩放（约 8ms 量级，≈ RATE KB），下限 32KB。
    # 固定 burst 会在高速率下令牌饥饿，导致跑不满设定速率。
    local BURST_KB=$RATE
    [ "$BURST_KB" -lt 32 ] && BURST_KB=32

    # 状态文件只记录一块网卡：默认网卡变更后，旧网卡上本工具的规则必须
    # 在写入新状态前识别，否则会变成无人管理、无法取消的残留限速。
    local OLD_DEV OLD_OWNED=0
    OLD_DEV=$(bbr_state_value "$TC_STATE_FILE" DEV 2>/dev/null || true)
    if [ -n "$OLD_DEV" ] && [ "$OLD_DEV" != "$DEV" ] && bbr_tc_is_owned "$OLD_DEV" "$TC_BIN"; then
        OLD_OWNED=1
    fi

    bbr_tc_apply_runtime "$DEV" "$RATE" "$BURST_KB" "$TC_BIN" "$FORCE"
    APPLY_RC=$?
    [ "$APPLY_RC" -eq 0 ] || return "$APPLY_RC"
    bbr_tc_write_persistence "$DEV" "$RATE" "$BURST_KB" "$FORCE" || {
        error "tc 已立即生效，但持久化配置未完成"
        return 1
    }
    if [ "$OLD_OWNED" -eq 1 ]; then
        if "$TC_BIN" qdisc del dev "$OLD_DEV" root 2>/dev/null; then
            info "已移除旧网卡 ${OLD_DEV} 上本工具的限速规则 ✓"
        else
            warn "旧网卡 ${OLD_DEV} 上本工具的限速规则移除失败，请手动执行：tc qdisc del dev ${OLD_DEV} root"
        fi
    fi
    info "tc 限速已应用：${RATE}Mbps（htb 聚合整形 + fq pacing，burst ${BURST_KB}KB）✓"
    return 0
}

# 第二个参数指定网卡：首次调用会删除状态文件，强制重试必须沿用首次检测的
# 网卡（BBR_TC_REMOVE_DEV），不能重新取默认网卡。
bbr_remove_tc() {
    local FORCE="${1:-0}" TC_BIN DEV="${2:-}" FAILED=0 FOREIGN=0 QDISCS LINE TYPE SNAPSHOT=""
    TC_BIN=$(command -v tc 2>/dev/null || echo /sbin/tc)
    [ -n "$DEV" ] || DEV=$(bbr_state_value "$TC_STATE_FILE" DEV 2>/dev/null || true)
    [ -n "$DEV" ] || DEV=$(default_iface)
    BBR_TC_REMOVE_DEV="$DEV"
    if [ -x "$TC_BIN" ] && [ -n "$DEV" ]; then
        if bbr_tc_is_owned "$DEV" "$TC_BIN" || bbr_tc_is_legacy_owned "$DEV" "$TC_BIN"; then
            "$TC_BIN" qdisc del dev "$DEV" root 2>/dev/null || FAILED=1
        else
            QDISCS=$("$TC_BIN" qdisc show dev "$DEV" 2>/dev/null || true)
            LINE=$(bbr_tc_root_line "$QDISCS")
            TYPE=$(bbr_tc_qdisc_type "$LINE")
            if [ -n "$LINE" ] && ! bbr_tc_root_safe_to_replace "$LINE"; then
                if [ "$FORCE" = 1 ]; then
                    SNAPSHOT=$(bbr_tc_snapshot_foreign "$DEV" "$TC_BIN") || FAILED=1
                    if [ "$FAILED" -eq 0 ]; then
                        warn "已保存外部 tc 诊断快照：${SNAPSHOT}"
                        "$TC_BIN" qdisc del dev "$DEV" root 2>/dev/null || FAILED=1
                    fi
                else
                    FOREIGN=1
                fi
            fi
        fi
    fi

    if systemd_available; then
        systemctl disable --now tc-fq >/dev/null 2>&1 || true
        rm -f "$SERVICE_TC"
        systemctl daemon-reload >/dev/null 2>&1 || FAILED=1
    elif command -v rc-update >/dev/null 2>&1; then
        rc-service tc-fq stop >/dev/null 2>&1 || true
        rc-update del tc-fq default >/dev/null 2>&1 || true
    elif command -v update-rc.d >/dev/null 2>&1; then
        service tc-fq stop >/dev/null 2>&1 || true
        update-rc.d -f tc-fq remove >/dev/null 2>&1 || true
    fi
    rm -f "$SERVICE_TC_INIT" "$TC_HELPER" "$TC_STATE_FILE"
    if [ "$FAILED" -ne 0 ]; then
        error "取消 tc 限速时发生错误"
        return 1
    fi
    if [ "$FOREIGN" -eq 1 ]; then
        warn "本工具的 tc 持久化已取消，但外部 root qdisc ${TYPE:-未知} 仍在生效"
        return 2
    fi
    [ "$FORCE" != 1 ] || info "外部 root qdisc 已删除 ✓"
    info "已取消本工具管理的 tc 限速 ✓"
}

# ── 生成 sysctl 配置内容 ──────────────────────────────────
bbr_physical_memory_mb() {
    local MEM_KB
    MEM_KB=$(awk '/MemTotal:/ { print $2; exit }' /proc/meminfo 2>/dev/null)
    case "$MEM_KB" in
        ''|*[!0-9]*) echo 0 ;;
        *) echo $(( MEM_KB / 1024 )) ;;
    esac
}

bbr_effective_memory_mb() {
    local REQUESTED_MB="$1" ACTUAL_MB="${2:-}"
    [ -n "$ACTUAL_MB" ] || ACTUAL_MB=$(bbr_physical_memory_mb)
    case "$REQUESTED_MB" in ''|*[!0-9]*) return 1 ;; esac
    case "$ACTUAL_MB" in ''|*[!0-9]*) ACTUAL_MB=0 ;; esac
    if [ "$ACTUAL_MB" -gt 0 ] && [ "$REQUESTED_MB" -gt "$ACTUAL_MB" ]; then
        echo "$ACTUAL_MB"
    else
        echo "$REQUESTED_MB"
    fi
}

# 单连接缓冲上限：tcp_rmem/wmem 的 max 对每条连接都有效，按内存的 1/16 封顶。
bbr_buffer_cap_bytes() {
    local MEM_MB="$1"
    case "$MEM_MB" in ''|*[!0-9]*) return 1 ;; esac
    [ "$MEM_MB" -gt 0 ] || return 1
    echo $(( MEM_MB * 1048576 / 16 ))
}

# 缓冲 = min(2 × BDP, 内存 / 16)，按 4MB 向上取整，下限 8MB（不超过内存上限）。
# BDP(MB) = 带宽(Mbps) × RTT(ms) / 8000。
bbr_buffer_bytes() {
    local BW_MBPS="$1" RTT_MS="$2" MEM_MB="$3" MB CAP
    case "$BW_MBPS$RTT_MS" in ''|*[!0-9]*) return 1 ;; esac
    CAP=$(bbr_buffer_cap_bytes "$MEM_MB") || return 1
    MB=$(( (BW_MBPS * RTT_MS * 2 + 7999) / 8000 ))
    MB=$(( (MB + 3) / 4 * 4 ))
    [ "$MB" -ge 8 ] || MB=8
    if [ $(( MB * 1048576 )) -gt "$CAP" ]; then echo "$CAP"; else echo $(( MB * 1048576 )); fi
}

# fs.file-max 只在原值更低时提高：systemd 240+ 通常已设为极大值，写死会反而降低。
bbr_file_max_needed() {
    local REF
    # 旧安装已写入 fs.file-max 却没有基线：当前值就是本工具设的，不能据此判断“不需要”而丢掉持久化。
    if ! bbr_baseline_value fs.file-max >/dev/null 2>&1 && [ -f "$SYSCTL_FILE" ] \
        && bbr_config_has_key "$(cat "$SYSCTL_FILE")" fs.file-max; then
        return 0
    fi
    REF=$(bbr_baseline_value fs.file-max 2>/dev/null || sysctl -n fs.file-max 2>/dev/null || true)
    case "$REF" in ''|*[!0-9]*) return 0 ;; esac
    [ "${#REF}" -lt 19 ] || return 1
    [ "$REF" -lt "$BBR_FILE_MAX_TARGET" ]
}

# 场景预设把临时端口扩到 10000-65535；当前监听的高位端口加入保留列表，
# 避免出站连接占用面板 / Hysteria 等服务端口。保留已有的保留设置。
bbr_listening_ports_from() {
    local LOW="$1"
    command -v ss >/dev/null 2>&1 || return 0
    ss -H -lntu 2>/dev/null | awk -v low="$LOW" '
        { port=$5; sub(/.*:/, "", port); if (port ~ /^[0-9]+$/ && port+0 >= low && port+0 <= 65535) print port+0 }
    ' | sort -n -u
}

# 输出与内核回读完全一致的规范格式：内核会把连续端口合并成 a-b 区间，
# 写入 "11101,11102" 会读回 "11101-11102"，不规范化会被事务判为写入失败。
bbr_reserved_ports_value() {
    local CURRENT
    CURRENT=$(sysctl -n net.ipv4.ip_local_reserved_ports 2>/dev/null | tr -d '[:space:]' || true)
    { printf '%s\n' "$CURRENT" | tr ',' '\n'; bbr_listening_ports_from "$BBR_SCENE_PORT_MIN"; } \
        | bbr_port_list_canonical
}

bbr_port_list_canonical() {
    awk -F- '
        NF == 2 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ { for (p = $1 + 0; p <= $2 + 0 && p <= 65535; p++) print p; next }
        NF == 1 && $1 ~ /^[0-9]+$/ && $1 + 0 <= 65535 { print $1 + 0 }
    ' | sort -n -u | awk '
        function flush() { out = out sep (start == end ? start : start "-" end); sep = "," }
        NR == 1 { start = end = $1; next }
        $1 == end + 1 { end = $1; next }
        { flush(); start = end = $1 }
        END { if (NR) { flush(); print out } }
    '
}

bbr_conntrack_max_for_memory() {
    local MEM_MB="$1"
    if [ "$MEM_MB" -lt 1024 ]; then
        echo 131072
    elif [ "$MEM_MB" -lt 2048 ]; then
        echo 262144
    elif [ "$MEM_MB" -lt 4096 ]; then
        echo 524288
    else
        echo 1048576
    fi
}

bbr_conntrack_in_use() {
    [ -e "$(bbr_sysctl_path net.netfilter.nf_conntrack_max)" ]
}

# 只要防火墙 / NAT / Docker 加载了 conntrack，每条连接都会占表项；新内核在 1GB 及以下
# 内存时默认上限只有约 内存MB×8（1GB ≈ 7680），代理机很容易打满并丢包，不能只在中转 + 内核转发时调整。
bbr_conntrack_wanted() {
    local PROFILE_NAME="$1" ENABLE_FORWARD="${2:-0}"
    case "$PROFILE_NAME" in relay|landing|line_landing) return 0 ;; esac
    [ "$ENABLE_FORWARD" = 1 ] || bbr_conntrack_in_use
}

bbr_conntrack_current() {
    local VALUE
    VALUE=$(cat "$(bbr_sysctl_path net.netfilter.nf_conntrack_max)" 2>/dev/null) || return 1
    case "$VALUE" in ''|*[!0-9]*) return 1 ;; esac
    echo "$VALUE"
}

# 按内存分档，只升不降：当前已更大（手动或其他程序设置）时沿用当前值。
bbr_conntrack_target() {
    local TARGET CURRENT
    TARGET=$(bbr_conntrack_max_for_memory "$(bbr_physical_memory_mb)")
    CURRENT=$(bbr_conntrack_current 2>/dev/null || true)
    ! bbr_uint_greater "$CURRENT" "$TARGET" || TARGET="$CURRENT"
    echo "$TARGET"
}

BBR_CONNTRACK_HEADING="# ── conntrack（按物理内存分档，只升不降）──"
BBR_CONNTRACK_EST_TIMEOUT=7200
BBR_CONNTRACK_TW_TIMEOUT=30

# 超时只缩不延长：内核默认 established 长达 5 天，断线客户端的表项会一直占位；
# 已手动设得更短的值保留。
bbr_conntrack_timeout() {
    local KEY="$1" LIMIT="$2" VALUE
    VALUE=$(cat "$(bbr_sysctl_path "$KEY")" 2>/dev/null || true)
    case "$VALUE" in ''|*[!0-9]*|0) VALUE="$LIMIT" ;; esac
    ! bbr_uint_greater "$VALUE" "$LIMIT" || VALUE="$LIMIT"
    echo "$VALUE"
}

bbr_conntrack_config() {
    printf '%s\n' \
        "net.netfilter.nf_conntrack_max = $(bbr_conntrack_target)" \
        "net.netfilter.nf_conntrack_tcp_timeout_established = $(bbr_conntrack_timeout net.netfilter.nf_conntrack_tcp_timeout_established "$BBR_CONNTRACK_EST_TIMEOUT")" \
        "net.netfilter.nf_conntrack_tcp_timeout_time_wait = $(bbr_conntrack_timeout net.netfilter.nf_conntrack_tcp_timeout_time_wait "$BBR_CONNTRACK_TW_TIMEOUT")"
}

# 已持久化、运行值一致且开机预加载就绪时无需重复事务（NFT 每次刷新规则都会调用）。
bbr_conntrack_applied() {
    local CONFIG="$1" LINES="$2" KEY VALUE
    [ -f "$BBR_MODULES_LOAD_FILE" ] || return 1
    while IFS='=' read -r KEY VALUE; do
        KEY=$(printf '%s' "$KEY" | awk '{$1=$1; print}')
        VALUE=$(printf '%s' "$VALUE" | awk '{$1=$1; print}')
        [ "$(bbr_config_value "$CONFIG" "$KEY" 2>/dev/null)" = "$VALUE" ] || return 1
        [ "$(cat "$(bbr_sysctl_path "$KEY")" 2>/dev/null)" = "$VALUE" ] || return 1
    done <<< "$LINES"
}

# 单独调整 conntrack：BBR 菜单与 NFT / iptables 转发共用。只替换现有 BBR 配置中的
# conntrack 三项，其余参数、基线与还原流程不变。auto 模式只在失败时输出详情。
bbr_conntrack_tune() {
    local MODE="${1:-}" CONFIG="" ORIGINAL LINES KEYS OUTPUT
    ensure_conntrack_module >/dev/null 2>&1 || true
    if ! bbr_conntrack_in_use; then
        [ "$MODE" = auto ] && return 0
        warn "无法加载 nf_conntrack（容器或内核不支持），无需也无法调整"
        return 1
    fi
    [ ! -f "$SYSCTL_FILE" ] || CONFIG=$(cat "$SYSCTL_FILE")
    ORIGINAL="$CONFIG"
    LINES=$(bbr_conntrack_config)
    if bbr_conntrack_applied "$CONFIG" "$LINES"; then
        [ "$MODE" = auto ] || info "conntrack 参数已是推荐值，无需调整"
        return 0
    fi
    KEYS=$(printf '%s\n' "$LINES" | awk '{print $1}')
    CONFIG=$(printf '%s\n' "$CONFIG" | grep -vE '^[[:space:]]*net\.netfilter\.nf_conntrack_|^# ── conntrack' || true)
    CONFIG=$(printf '%s\n\n%s\n%s\n' "$CONFIG" "$BBR_CONNTRACK_HEADING" "$LINES" | awk 'NF || prev { print } { prev = NF }')
    if [ "$MODE" = auto ]; then
        if ! OUTPUT=$(bbr_apply_sysctl "$CONFIG" preserve '' "$KEYS" "$KEYS" "$ORIGINAL" 2>&1); then
            printf '%s\n' "$OUTPUT"
            warn "conntrack 调整失败，转发连接多时可能丢包；可在 BBR 菜单「c」重试"
            return 1
        fi
        bbr_conntrack_sync_persistence >/dev/null
    else
        bbr_apply_sysctl "$CONFIG" preserve '' "$KEYS" "$KEYS" "$ORIGINAL" || { error "conntrack 调整失败"; return 1; }
        bbr_conntrack_sync_persistence
    fi
    info "conntrack 已调整：上限 $(bbr_config_value "$LINES" net.netfilter.nf_conntrack_max)，established $(bbr_config_value "$LINES" net.netfilter.nf_conntrack_tcp_timeout_established) 秒，time_wait $(bbr_config_value "$LINES" net.netfilter.nf_conntrack_tcp_timeout_time_wait) 秒 ✓"
}

bbr_conntrack_menu() {
    local ANSWER
    print_header "conntrack 调优"
    echo -e "  ${DIM}防火墙、NAT、NFT / iptables 转发和 Docker 会为每条连接占用一个 conntrack 表项。${NC}"
    echo -e "  ${DIM}表满后内核直接丢弃新连接（dmesg: nf_conntrack: table full, dropping packet），${NC}"
    echo -e "  ${DIM}网卡和 CPU 看起来都正常。1GB 内存的新内核默认上限只有约 7680。${NC}"
    echo ""
    if bbr_conntrack_in_use; then
        bbr_conntrack_status_line "确认后即可调整"
    else
        echo -e "  ${DIM}当前未加载 nf_conntrack：没有防火墙 / NAT / 转发时通常无需调整${NC}"
    fi
    echo ""
    echo "  将写入（上限只升不降，超时只缩不延长）："
    bbr_conntrack_config | sed 's/^/    /'
    echo -e "  ${DIM}并开机预加载 nf_conntrack、哈希桶 = 上限 / 4；可用「还原 TCP 配置」恢复${NC}"
    echo ""
    read -rp "  确认应用？(Y/n，默认Y): " ANSWER
    [ -n "$ANSWER" ] || ANSWER=y
    echo "$ANSWER" | grep -qiE '^y(es)?$' || { warn "已取消"; return 0; }
    bbr_conntrack_tune
}

# vm.swappiness 属于内存策略，不再写入网络调优配置（主脚本由 Swap 菜单管理）。
bbr_generate_config() {
    local RMEM=$1 WMEM=$2 PROFILE_NAME="${3:-default}" ENABLE_FORWARD="${4:-0}" BACKLOG
    BACKLOG=$(bbr_queue_limit "$PROFILE_NAME" "${6:-standard}") || return 1
    local TCP_CONFIG NOTSENT="$BBR_NOTSENT_LOWAT"
    if [ "$#" -ge 5 ]; then
        TCP_CONFIG=$(bbr_tcp_config "$5") || return 1
    else
        TCP_CONFIG=$(bbr_tcp_config) || return 1
    fi
    cat << EOF
# BBR TCP 调优配置 — 生成时间：$(date)
# 预设：${PROFILE_NAME}
# ── BBR 核心 ──
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr

# ── 缓冲区 ──
net.core.rmem_max = ${RMEM}
net.core.wmem_max = ${WMEM}
net.ipv4.tcp_rmem = 4096 131072 ${RMEM}
net.ipv4.tcp_wmem = 4096 16384 ${WMEM}
# 只限制尚未发送的数据，不影响在途窗口；128KB 兼顾吞吐与发送端排队延迟。
net.ipv4.tcp_notsent_lowat = ${NOTSENT}

# ── 连接质量 ──
${TCP_CONFIG}

# ── UDP 缓冲（QUIC / Hysteria2 / TUIC 代理）──
net.ipv4.udp_rmem_min = 16384
net.ipv4.udp_wmem_min = 16384
EOF

    # 场景预设的并发参数不依赖内核转发，用户态代理同样受益。
    case "$PROFILE_NAME" in
        relay|landing|line_landing)
            local RESERVED
            RESERVED=$(bbr_reserved_ports_value)
            cat << EOF

# ── 代理并发 ──
net.core.somaxconn = 8192
net.core.netdev_max_backlog = ${BACKLOG}
net.ipv4.tcp_max_syn_backlog = 8192
net.ipv4.ip_local_port_range = ${BBR_SCENE_PORT_MIN} 65535
net.ipv4.tcp_max_tw_buckets = 500000
EOF
            [ -z "$RESERVED" ] || printf 'net.ipv4.ip_local_reserved_ports = %s\n' "$RESERVED"
            ! bbr_file_max_needed || printf 'fs.file-max = %s\n' "$BBR_FILE_MAX_TARGET"
            ;;
    esac

    if [ "$ENABLE_FORWARD" = 1 ]; then
        local IPV6_IFACE
        IPV6_IFACE=$(bbr_default_ipv6_iface)
        IPV6_IFACE=$(printf '%s' "$IPV6_IFACE" | tr '.' '/')
        cat << EOF

# ── 内核路由 / NAT ──
net.ipv6.conf.default.accept_ra = 2
EOF
        if [ -n "$IPV6_IFACE" ]; then
            cat << EOF
net.ipv6.conf.${IPV6_IFACE}.accept_ra = 2
EOF
        fi
        printf '%s\n' 'net.ipv4.ip_forward = 1' 'net.ipv6.conf.all.forwarding = 1'
    fi

    if bbr_conntrack_wanted "$PROFILE_NAME" "$ENABLE_FORWARD"; then
        printf '\n%s\n' "$BBR_CONNTRACK_HEADING"
        bbr_conntrack_config
    fi
}

# ── 确认并应用参数 ────────────────────────────────────────
bbr_preflight() {
    ensure_sysctl || return 1
    if ! has_sysctl_write; then
        error "当前环境无 sysctl 写入权限，无法应用配置"
        echo -e "  ${DIM}如使用容器，请检查宿主机的 sysctl 授权${NC}"
        return 1
    fi
    bbr_check_kernel || return 1
}

# ── 检测常见代理 service 的 LimitNOFILE，偏低则提示写 drop-in ──
# fs.file-max 只是系统总上限，单进程 fd 上限由 systemd 的 LimitNOFILE 决定。
bbr_check_limitnofile() {
    command -v systemctl >/dev/null 2>&1 || return 0   # 非 systemd 跳过
    local SVCS="xray sing-box hysteria hysteria-server tuic v2ray trojan trojan-go mihomo clash"
    local svc found=0
    for svc in $SVCS; do
        systemctl list-unit-files 2>/dev/null | grep -q "^${svc}\.service" || continue
        found=1
        local CUR
        CUR=$(systemctl show -p LimitNOFILE --value "${svc}.service" 2>/dev/null)
        # 默认值通常为 1024 / 524288；低于 1048576 视为偏低
        if [ -n "$CUR" ] && [ "$CUR" -lt 1048576 ] 2>/dev/null; then
            echo ""
            warn "检测到代理服务 ${svc}.service 的 LimitNOFILE=${CUR} 偏低"
            echo -e "  ${DIM}fs.file-max 已抬高，但单进程 fd 上限受 systemd LimitNOFILE 限制${NC}"
            read -rp "  是否为 ${svc} 写入 LimitNOFILE=1048576 的 drop-in？(y/N，默认N): " DOLN
            [ -z "$DOLN" ] && DOLN="n"
            if echo "$DOLN" | grep -qiE '^y(es)?$'; then
                local DROPDIR="/etc/systemd/system/${svc}.service.d" DROPIN TMP
                DROPIN="${DROPDIR}/99-vps-tools-nofile.conf"
                if ! mkdir -p "$DROPDIR" || ! TMP=$(mktemp "${DROPIN}.tmp.XXXXXX"); then
                    error "无法创建 ${DROPDIR}，未写入 LimitNOFILE"
                    continue
                fi
                if ! printf '[Service]\nLimitNOFILE=1048576\n' > "$TMP" || ! chmod 644 "$TMP" || ! mv "$TMP" "$DROPIN"; then
                    rm -f "$TMP"
                    error "写入 ${DROPIN} 失败"
                    continue
                fi
                systemctl daemon-reload 2>/dev/null || warn "systemctl daemon-reload 失败，请手动执行"
                info "已写入 ${DROPIN}，重启 ${svc} 后生效：systemctl restart ${svc}"
            fi
        fi
    done
    [ "$found" -eq 0 ] && return 0
}

bbr_kernel_forwarding_confirm() {
    local ANSWER
    read -rp "  是否启用内核 IPv4/IPv6 转发？仅路由或 NAT 需要 (y/N，默认N): " ANSWER
    [ -z "$ANSWER" ] && ANSWER="n"
    echo "$ANSWER" | grep -qiE '^y(es)?$'
}

bbr_queue_limit() {
    case "$2:$1" in
        scene:line_landing) echo 4096 ;;
        scene:landing) echo 8192 ;;
        scene:relay|standard:*) echo 16384 ;;
        *) return 1 ;;
    esac
}

bbr_confirm_apply() {
    local QUEUE=standard LIMIT CH
    local RMEM=$1 WMEM=$2 LABEL_MODE=$3 LABEL_BUF=$4 PROFILE_NAME="${5:-default}" ENABLE_FORWARD=0

    bbr_preflight || return 1
    case "$PROFILE_NAME" in
        relay|landing|line_landing)
            echo ""
            LIMIT=$(bbr_queue_limit "$PROFILE_NAME" scene) || return 1
            if [ "$LIMIT" != 16384 ]; then
                echo "  接收队列 netdev_max_backlog，较小的队列可能增加突发丢包。"
                menu_item "1" "常规 16384（默认）"
                menu_item "2" "场景试验档 $LIMIT"
                menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
                menu_read CH '选择接收队列 [1-2，默认 1]: ' || return 0
                case "$CH" in
                    1|"") ;; 2) QUEUE=scene ;; 0) return 0 ;;
                    *) warn "无效选项，取消应用"; return 1 ;;
                esac
            fi
            bbr_kernel_forwarding_confirm && ENABLE_FORWARD=1
            ;;
    esac

    echo ""
    echo -e "  ${YELLOW}── 配置摘要 ──────────────────────────────${NC}"
    echo -e "  模式         : ${BOLD}$LABEL_MODE${NC}"
    echo -e "  缓冲区       : ${BOLD}${LABEL_BUF}MB${NC}  (rmem/wmem max，每连接上限)"
    echo -e "  TCP min/default  : ${BOLD}接收 4KB/128KB · 发送 4KB/16KB${NC}"
    echo -e "  未发送队列   : ${BOLD}$(( BBR_NOTSENT_LOWAT / 1024 ))KB${NC}  (tcp_notsent_lowat)"
    echo -e "  全局 TCP 内存    : ${BOLD}由内核自动管理${NC}"
    case "$PROFILE_NAME" in
        relay|landing|line_landing)
            local RESERVED; RESERVED=$(bbr_reserved_ports_value)
            echo "  接收队列 netdev_max_backlog  $(sysctl -n net.core.netdev_max_backlog 2>/dev/null || echo 不可读) → $(bbr_queue_limit "$PROFILE_NAME" "$QUEUE")"
            echo -e "  保留端口     : ${BOLD}${RESERVED:-无（未检测到 ${BBR_SCENE_PORT_MIN} 以上的监听端口）}${NC}"
            [ "$ENABLE_FORWARD" = 1 ] \
                && echo -e "  内核转发     : ${BOLD}启用${NC}" \
                || echo -e "  内核转发     : ${BOLD}不修改${NC}"
            ;;
    esac
    if bbr_conntrack_wanted "$PROFILE_NAME" "$ENABLE_FORWARD"; then
        local CT_TARGET
        CT_TARGET=$(bbr_conntrack_target)
        echo -e "  conntrack    : ${BOLD}上限 $(bbr_conntrack_current 2>/dev/null || echo 未加载) → ${CT_TARGET}${NC}  ${DIM}(哈希桶 $(( CT_TARGET / 4 ))，established 超时 2 小时)${NC}"
    fi
    echo -e "  ${YELLOW}──────────────────────────────────────────${NC}"
    echo ""

    # 先提示备份（默认Y）
    if [ -f "$SYSCTL_FILE" ]; then
        read -rp "  备份当前 sysctl 配置？(Y/n，默认Y): " DO_BAK
        [ -z "$DO_BAK" ] && DO_BAK="y"
        if echo "$DO_BAK" | grep -qiE '^y(es)?$' && ! bbr_backup_sysctl; then
            error "无法安全备份，已取消应用"
            return 1
        fi
        echo ""
    fi
    read -rp "  确认应用以上配置？(Y/n，默认Y): " CONFIRM
    [ -z "${CONFIRM}" ] && CONFIRM="y"
    if ! echo "${CONFIRM}" | grep -qiE '^y(es)?$'; then warn "已取消"; return; fi

    local CONFIG ORIGINAL_CONFIG=""
    [ ! -f "$SYSCTL_FILE" ] || ORIGINAL_CONFIG=$(cat "$SYSCTL_FILE")
    CONFIG=$(bbr_generate_config "$RMEM" "$WMEM" "$PROFILE_NAME" "$ENABLE_FORWARD" "$ORIGINAL_CONFIG" "$QUEUE") || return 1
    ! bbr_conntrack_wanted "$PROFILE_NAME" "$ENABLE_FORWARD" \
        || ensure_conntrack_module \
        || warn "无法预加载 nf_conntrack，将按内核实际支持情况应用"
    local REQUIRED=""
    [ "$QUEUE" != scene ] || REQUIRED=net.core.netdev_max_backlog
    bbr_apply_sysctl "$CONFIG" ask '' "$REQUIRED" '' "$ORIGINAL_CONFIG" || {
        bbr_audit "BBR $PROFILE_NAME 队列 $QUEUE" FAILED
        error "BBR TCP 调优配置应用失败"
        return 1
    }
    bbr_audit "BBR $PROFILE_NAME 队列 $QUEUE" SUCCESS
    bbr_handoff_swappiness "$ORIGINAL_CONFIG"
    bbr_conntrack_sync_persistence
    bbr_refresh_root_qdisc
    # 场景预设（转发机）额外检测代理 service 的 fd 上限
    case "$PROFILE_NAME" in
        relay|landing|line_landing) bbr_check_limitnofile ;;
    esac
    echo ""
    info "BBR TCP 调优配置完成 ✓"
    warn "建议配合限速设置使用，避免 Retr 爆炸"
    return 0
}

# 旧版把 vm.swappiness 写在 BBR 配置里。新配置不再管理它时，把当前运行值交给
# sysctl.conf（swappiness 的常规持久化位置），避免重启后悄悄回到系统默认。
bbr_handoff_swappiness() {
    local OLD="$1" VALUE
    bbr_config_has_key "$OLD" vm.swappiness || return 0
    grep -qE '^[[:space:]]*vm\.swappiness[[:space:]]*=' "$BBR_SYSCTL_MAIN" 2>/dev/null && return 0
    VALUE=$(sysctl -n vm.swappiness 2>/dev/null) || return 0
    case "$VALUE" in ''|*[!0-9]*) return 0 ;; esac
    if printf '\n# 由 VPS TOOLS BBR 配置迁移：swappiness 不再由 BBR 网络调优管理\nvm.swappiness = %s\n' "$VALUE" \
        >> "$BBR_SYSCTL_MAIN" 2>/dev/null; then
        info "swappiness ${VALUE} 已移交 ${BBR_SYSCTL_MAIN} 持久化（BBR 配置不再管理）"
    else
        warn "无法将 swappiness 写入 ${BBR_SYSCTL_MAIN}，重启后可能恢复系统默认"
    fi
}

# net.netfilter.* 只在 nf_conntrack 已加载时存在，而开机时 sysctl 往往早于防火墙
# 加载该模块，参数会被静默跳过。预加载模块并按 max/4 设置哈希桶，避免长链。
bbr_conntrack_sync_persistence() {
    local CONFIG="" MAX HASH FILE
    [ ! -f "$SYSCTL_FILE" ] || CONFIG=$(cat "$SYSCTL_FILE")
    MAX=$(bbr_config_value "$CONFIG" net.netfilter.nf_conntrack_max 2>/dev/null || true)
    case "$MAX" in
        ''|*[!0-9]*)
            for FILE in "$BBR_MODULES_LOAD_FILE" "$BBR_MODPROBE_FILE"; do
                grep -qF 'VPS TOOLS' "$FILE" 2>/dev/null && rm -f "$FILE"
            done
            return 0
            ;;
    esac
    HASH=$(( MAX / 4 ))
    if mkdir -p "$(dirname "$BBR_MODULES_LOAD_FILE")" "$(dirname "$BBR_MODPROBE_FILE")" 2>/dev/null \
        && printf '# VPS TOOLS: 开机先加载 conntrack，确保 sysctl 的 net.netfilter.* 生效\nnf_conntrack\n' > "$BBR_MODULES_LOAD_FILE" \
        && printf '# VPS TOOLS: 哈希桶 = nf_conntrack_max / 4\noptions nf_conntrack hashsize=%s\n' "$HASH" > "$BBR_MODPROBE_FILE"; then
        info "conntrack 已设置开机预加载，哈希桶 ${HASH} ✓"
    else
        warn "无法写入 conntrack 开机加载配置，重启后 nf_conntrack_max 可能不生效"
    fi
    if [ -w "$BBR_CONNTRACK_HASHSIZE" ]; then
        printf '%s\n' "$HASH" > "$BBR_CONNTRACK_HASHSIZE" 2>/dev/null \
            || warn "当前 conntrack 哈希桶调整失败，重启后生效"
    fi
}

# default_qdisc 只作用于之后新建的队列；已有网卡要显式替换才会用上 fq。
# 只替换内核默认队列（fq_codel / pfifo_fast / mq 子队列），不碰限速与外部 QoS。
bbr_refresh_root_qdisc() {
    local DEV TC_BIN QDISCS LINE TYPE PARENTS PARENT ANSWER FAILED=0
    [ "$(sysctl -n net.core.default_qdisc 2>/dev/null)" = fq ] || return 0
    DEV=$(default_iface)
    TC_BIN=$(command -v tc 2>/dev/null || true)
    [ -n "$DEV" ] && [ -n "$TC_BIN" ] || return 0
    ! bbr_tc_is_owned "$DEV" "$TC_BIN" || return 0
    QDISCS=$("$TC_BIN" qdisc show dev "$DEV" 2>/dev/null) || return 0
    LINE=$(bbr_tc_root_line "$QDISCS")
    TYPE=$(bbr_tc_qdisc_type "$LINE")
    case "$TYPE" in
        mq)
            # 只替换 mq 句柄下的内核默认子队列；ingress/clsact（ffff:）和外部 tbf/htb 等不能动。
            local MQ_MAJOR
            MQ_MAJOR=$(bbr_tc_qdisc_handle "$LINE"); MQ_MAJOR=${MQ_MAJOR%%:*}; MQ_MAJOR=${MQ_MAJOR:-0}
            PARENTS=$(awk -v major="$MQ_MAJOR" '$1 == "qdisc" && ($2 == "fq_codel" || $2 == "pfifo_fast") {
                for (i = 4; i < NF; i++) if ($i == "parent") {
                    split($(i + 1), p, ":")
                    m = (p[1] == "" ? "0" : p[1])
                    if (m == major && p[2] ~ /^[0-9a-f]+$/) print $(i + 1)
                }
            }' <<< "$QDISCS")
            [ -n "$PARENTS" ] || return 0 ;;
        fq_codel|pfifo_fast) bbr_tc_root_safe_to_replace "$LINE" || return 0 ;;
        *) return 0 ;;
    esac
    echo ""
    read -rp "  ${DEV} 当前仍使用 ${TYPE} 队列，立即切换为 fq？(Y/n，默认Y): " ANSWER || ANSWER=n
    [ -z "$ANSWER" ] && ANSWER=y
    if ! printf '%s\n' "$ANSWER" | grep -qiE '^y(es)?$'; then
        warn "已保留当前队列；重启或网卡重建后由 default_qdisc=fq 生效"
        return 0
    fi
    if [ "$TYPE" = mq ]; then
        for PARENT in $PARENTS; do
            "$TC_BIN" qdisc replace dev "$DEV" parent "$PARENT" fq 2>/dev/null || FAILED=1
        done
    else
        "$TC_BIN" qdisc replace dev "$DEV" root fq 2>/dev/null || FAILED=1
    fi
    if [ "$FAILED" -eq 0 ]; then
        info "${DEV} 已切换为 fq 队列 ✓"
    else
        warn "部分队列切换失败；重启或网卡重建后由 default_qdisc=fq 生效"
    fi
}

# ── 自动计算模式：根据 BDP 推导缓冲区 ───────────────────
bbr_bdp_mb() {
    awk -v bw="$1" -v lat="$2" 'BEGIN { printf "%.2f", bw * lat / 8000 }'
}

bbr_auto_calc() {
    local MEM_MB=$1 LAT_MS=$2 BW_MBPS=$3 MEM_LBL=$4 LAT_LBL=$5 BW_LBL=$6
    local ACTUAL_MEM_MB EFFECTIVE_MEM_MB
    ACTUAL_MEM_MB=$(bbr_physical_memory_mb)
    EFFECTIVE_MEM_MB=$(bbr_effective_memory_mb "$MEM_MB" "$ACTUAL_MEM_MB") || return 1
    if [ "$EFFECTIVE_MEM_MB" -lt "$MEM_MB" ]; then
        warn "所选内存 ${MEM_MB}MB 超过实际内存 ${ACTUAL_MEM_MB}MB，按实际内存计算"
        MEM_LBL="${MEM_LBL}，按实际 ${ACTUAL_MEM_MB}MB"
    fi
    MEM_MB=$EFFECTIVE_MEM_MB

    local BDP_MB RMEM BUF_MB CAP
    BDP_MB=$(bbr_bdp_mb "$BW_MBPS" "$LAT_MS")
    RMEM=$(bbr_buffer_bytes "$BW_MBPS" "$LAT_MS" "$MEM_MB") || return 1
    CAP=$(bbr_buffer_cap_bytes "$MEM_MB") || return 1
    BUF_MB=$(( RMEM / 1048576 ))
    echo ""
    echo -e "  BDP 估算：${BOLD}${BDP_MB}MB${NC}  →  缓冲区：${BOLD}${BUF_MB}MB${NC}  ${DIM}(2 × BDP，上限为内存 1/16)${NC}"
    [ "$RMEM" -lt "$CAP" ] || warn "已按内存上限 ${BUF_MB}MB 封顶"
    echo -e "  内存：${MEM_LBL}  延迟：${LAT_LBL}  带宽：${BW_LBL}"

    bbr_confirm_apply "$RMEM" "$RMEM" \
        "自动计算（${MEM_LBL} / ${LAT_LBL} / ${BW_LBL}）" "$BUF_MB"
}

# ── 手动选择缓冲区模式 ────────────────────────────────────
# ── 自动模式：带宽子菜单 ─────────────────────────────────
bbr_menu_bandwidth() {
    local MEM_MB=$1 LAT_MS=$2 MEM_LBL=$3 LAT_LBL=$4
    print_header "BBR 自动配置 — 选择带宽"
    echo -e "  内存：${BOLD}${MEM_LBL}${NC}  延迟：${BOLD}${LAT_LBL}${NC}"
    echo ""
    menu_pair "1" "100 Mbps" "2" "200 Mbps"
    menu_pair "3" "500 Mbps" "4" "1 Gbps"
    menu_pair "5" "2 Gbps" "6" "5 Gbps"
    menu_item "7" "10 Gbps"
    menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
    echo ""
    menu_read CH '选择带宽 [0-7]: ' || return 0
    case "$CH" in
        1) bbr_auto_calc "$MEM_MB" "$LAT_MS" 100   "$MEM_LBL" "$LAT_LBL" "100Mbps" ;;
        2) bbr_auto_calc "$MEM_MB" "$LAT_MS" 200   "$MEM_LBL" "$LAT_LBL" "200Mbps" ;;
        3) bbr_auto_calc "$MEM_MB" "$LAT_MS" 500   "$MEM_LBL" "$LAT_LBL" "500Mbps" ;;
        4) bbr_auto_calc "$MEM_MB" "$LAT_MS" 1024  "$MEM_LBL" "$LAT_LBL" "1Gbps" ;;
        5) bbr_auto_calc "$MEM_MB" "$LAT_MS" 2048  "$MEM_LBL" "$LAT_LBL" "2Gbps" ;;
        6) bbr_auto_calc "$MEM_MB" "$LAT_MS" 5120  "$MEM_LBL" "$LAT_LBL" "5Gbps" ;;
        7) bbr_auto_calc "$MEM_MB" "$LAT_MS" 10240 "$MEM_LBL" "$LAT_LBL" "10Gbps" ;;
        0) return ;;
        00) safe_clear; echo -e "${GREEN}已退出。${NC}"; exit 0 ;;
        *) warn "无效选项" ;;
    esac
    ui_pause
}

# ── 自动模式：延迟子菜单 ─────────────────────────────────
bbr_menu_latency() {
    local MEM_MB=$1 MEM_LBL=$2
    while true; do
        print_header "BBR 自动配置 — 选择延迟"
        echo -e "  内存：${BOLD}${MEM_LBL}${NC}"
        echo ""
        menu_item "1" "100ms 以内  ${DIM}国内 / 亚洲${NC}"
        menu_item "2" "100-200ms  ${DIM}跨国线路${NC}"
        menu_item "3" "200ms 以上  ${DIM}跨洲长距离${NC}"
        menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
        echo ""
        menu_read CH '选择延迟 [0-3]: ' || return 0
        case "$CH" in
            1) bbr_menu_bandwidth "$MEM_MB" 50  "$MEM_LBL" "100ms以内" ;;
            2) bbr_menu_bandwidth "$MEM_MB" 150 "$MEM_LBL" "100-200ms" ;;
            3) bbr_menu_bandwidth "$MEM_MB" 250 "$MEM_LBL" "200ms以上" ;;
            0) return ;;
            00) safe_clear; echo -e "${GREEN}已退出。${NC}"; exit 0 ;;
            *) warn "无效选项" ;;
        esac
    done
}

# ── 自动模式：内存子菜单 ─────────────────────────────────
bbr_menu_auto() {
    # 自动检测系统内存并标注推荐档位
    local SYS_MEM_MB
    SYS_MEM_MB=$(bbr_physical_memory_mb)

    while true; do
        print_header "BBR 自动配置 — 选择内存"
        echo -e "  系统检测内存：${BOLD}${SYS_MEM_MB}MB${NC}"
        echo ""
        menu_pair "1" "512 MB" "2" "1 GB"
        menu_pair "3" "2 GB" "4" "4 GB"
        menu_pair "5" "8 GB" "6" "16 GB+"
        menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
        echo ""
        menu_read CH '选择内存 [0-6]: ' || return 0
        local SELECTED_MB SELECTED_LABEL EFFECTIVE_MB
        case "$CH" in
            1) SELECTED_MB=512;   SELECTED_LABEL="512MB" ;;
            2) SELECTED_MB=1024;  SELECTED_LABEL="1GB" ;;
            3) SELECTED_MB=2048;  SELECTED_LABEL="2GB" ;;
            4) SELECTED_MB=4096;  SELECTED_LABEL="4GB" ;;
            5) SELECTED_MB=8192;  SELECTED_LABEL="8GB" ;;
            6) SELECTED_MB=16384; SELECTED_LABEL="16GB+" ;;
            0) return ;;
            00) safe_clear; echo -e "${GREEN}已退出。${NC}"; exit 0 ;;
            *) warn "无效选项"; continue ;;
        esac
        EFFECTIVE_MB=$(bbr_effective_memory_mb "$SELECTED_MB" "$SYS_MEM_MB") || return 1
        if [ "$EFFECTIVE_MB" -lt "$SELECTED_MB" ]; then
            warn "所选内存 ${SELECTED_LABEL} 超过实际内存 ${SYS_MEM_MB}MB，后续按实际内存计算"
            SELECTED_LABEL="${SELECTED_LABEL}（实际 ${SYS_MEM_MB}MB）"
        fi
        bbr_menu_latency "$EFFECTIVE_MB" "$SELECTED_LABEL"
    done
}

# ── 手动模式：内存子菜单 ─────────────────────────────────
bbr_menu_manual() {
    # 自动检测系统内存
    local MEM_MB
    MEM_MB=$(bbr_physical_memory_mb)
    [ "$MEM_MB" -gt 0 ] || { error "无法读取物理内存"; return 1; }

    while true; do
        # ── 第一层：选择用途 ──
        print_header "BBR 手动配置 — 选择用途"
        echo -e "  检测到系统内存：${BOLD}${MEM_MB}MB${NC}"
        echo ""
        menu_div
        echo -e "  ${BOLD}请选择 VPS 用途（决定并发与队列参数）${NC}"
        echo ""
        menu_item "1" "中转机  ${DIM}双向转发 / 大并发${NC}"
        menu_item "2" "落地机  ${DIM}跨境上行 / 大缓冲${NC}"
        menu_item "3" "线路落地机  ${DIM}低延迟优先${NC}"
        menu_item "4" "通用单机  ${DIM}网页 / SSH / 服务${NC}"
        menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
        menu_div
        echo ""
        menu_read SCENE '选择用途 [0-4]: ' || return 0
        local PROFILE SCENE_LABEL
        case "$SCENE" in
            1) PROFILE="relay";        SCENE_LABEL="中转机" ;;
            2) PROFILE="landing";      SCENE_LABEL="落地机" ;;
            3) PROFILE="line_landing"; SCENE_LABEL="线路落地机" ;;
            4) PROFILE="default";      SCENE_LABEL="通用单机" ;;
            0) return ;;
            00) safe_clear; echo -e "${GREEN}已退出。${NC}"; exit 0 ;;
            *) warn "无效选项"; continue ;;
        esac

        bbr_menu_manual_buffers "$MEM_MB" "$PROFILE" "$SCENE_LABEL"
    done
}

bbr_menu_manual_buffers() {
    local MEM_MB="$1" PROFILE="$2" SCENE_LABEL="$3"
    # ── 第二层：根据场景给出推荐档位提示 + 缓冲区选择 ──
    local RECOMMEND
    case "$PROFILE" in
        relay)
            # 中转机：中等缓冲足够，并发为主
            if   [ "$MEM_MB" -le 1024 ]; then RECOMMEND="推荐 4 (32MB) 或 5 (40MB)"
            elif [ "$MEM_MB" -le 2048 ]; then RECOMMEND="推荐 6 (64MB) 或 7 (128MB)"
            elif [ "$MEM_MB" -le 4096 ]; then RECOMMEND="推荐 7 (128MB)"
            else                              RECOMMEND="推荐 8 (256MB)"
            fi ;;
        landing)
            # 落地机：大缓冲吃满带宽
            if   [ "$MEM_MB" -le 1024 ]; then RECOMMEND="推荐 6 (64MB)"
            elif [ "$MEM_MB" -le 2048 ]; then RECOMMEND="推荐 7 (128MB)"
            elif [ "$MEM_MB" -le 4096 ]; then RECOMMEND="推荐 8 (256MB)"
            elif [ "$MEM_MB" -le 8192 ]; then RECOMMEND="推荐 9 (512MB)"
            else                              RECOMMEND="推荐 9 (512MB) 或 10 (1024MB)"
            fi ;;
        line_landing)
            # 线路落地机：低延迟优先，缓冲不用大
            if   [ "$MEM_MB" -le 1024 ]; then RECOMMEND="推荐 3 (20MB) 或 4 (32MB)"
            elif [ "$MEM_MB" -le 2048 ]; then RECOMMEND="推荐 4 (32MB) 或 6 (64MB)"
            else                              RECOMMEND="推荐 6 (64MB) 或 7 (128MB)"
            fi ;;
        default)
            if   [ "$MEM_MB" -le 768 ];  then RECOMMEND="推荐 2 (16MB) 或 3 (20MB)"
            elif [ "$MEM_MB" -le 2048 ]; then RECOMMEND="推荐 4 (32MB) 或 6 (64MB)"
            else                              RECOMMEND="推荐 6 (64MB) 或 7 (128MB)"
            fi ;;
    esac

    print_header "BBR 手动配置 — ${SCENE_LABEL} · 选择缓冲区"
    echo -e "  场景：${BOLD}${SCENE_LABEL}${NC}    内存：${BOLD}${MEM_MB}MB${NC}"
    echo -e "  ${YELLOW}${RECOMMEND}${NC}"
    echo ""
    menu_div
    menu_pair "1" "12 MB · 低带宽" "2" "16 MB · 小内存"
    menu_pair "3" "20 MB · 中低带宽" "4" "32 MB · 跨境推荐"
    menu_pair "5" "40 MB · 1G" "6" "64 MB · 1G+"
    menu_pair "7" "128 MB · 2G" "8" "256 MB · 5G"
    menu_pair "9" "512 MB · 10G" "10" "1024 MB · 极限"
    menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
    menu_div
    echo ""
    menu_read CH '选择缓冲区 [0-10]: ' || return 0

    local RMEM WMEM BUF_LBL
    case "$CH" in
        1)  RMEM=12582912;   BUF_LBL=12   ;;
        2)  RMEM=16777216;   BUF_LBL=16   ;;
        3)  RMEM=20971520;   BUF_LBL=20   ;;
        4)  RMEM=33554432;   BUF_LBL=32   ;;
        5)  RMEM=41943040;   BUF_LBL=40   ;;
        6)  RMEM=67108864;   BUF_LBL=64   ;;
        7)  RMEM=134217728;  BUF_LBL=128  ;;
        8)  RMEM=268435456;  BUF_LBL=256  ;;
        9)  RMEM=536870912;  BUF_LBL=512  ;;
        10) RMEM=1073741824; BUF_LBL=1024 ;;
        0) return ;;
        00) safe_clear; echo -e "${GREEN}已退出。${NC}"; exit 0 ;;
        *) warn "无效选项"; return ;;
    esac
    WMEM=$RMEM

    local BUFFER_CAP
    BUFFER_CAP=$(bbr_buffer_cap_bytes "$MEM_MB") || return 1
    if [ "$RMEM" -gt "$BUFFER_CAP" ]; then
        warn "缓冲区 ${BUF_LBL}MB 超过物理内存 ${MEM_MB}MB 的 1/16（每连接上限），高并发时可能造成内存压力"
        read -rp "  是否继续？(y/N，默认N): " GO
        [ -z "$GO" ] && GO="n"
        echo "$GO" | grep -qiE '^y(es)?$' || { warn "已取消"; return; }
    fi

    bbr_confirm_apply "$RMEM" "$WMEM" \
        "${SCENE_LABEL}（内存 ${MEM_MB}MB）" "$BUF_LBL" "$PROFILE"
    ui_pause
}

# ── tc 限速菜单 ───────────────────────────────────────────
bbr_menu_tc() {
    print_header "限速设置（tc）"

    if is_openvz; then
        echo ""
        warn "检测到当前运行于 ${BOLD}OpenVZ 容器${NC} 中"
        warn "OpenVZ 共享内核，tc 流量控制通常被宿主机限制，无法正常使用"
        echo ""
        echo -e "  ${DIM}如需限速，请联系 VPS 提供商在宿主机层面配置${NC}"
        echo ""
        ui_pause
        return
    fi

    local DEV QDISCS ROOT_LINE
    DEV=$(default_iface)
    QDISCS=$(tc qdisc show dev "$DEV" 2>/dev/null || true)
    ROOT_LINE=$(bbr_tc_root_line "$QDISCS")
    local QTYPE; QTYPE=$(bbr_tc_qdisc_type "$ROOT_LINE")
    [ -z "$QTYPE" ] && QTYPE="未知"
    local CUR; CUR=$(bbr_tc_rate_display "$DEV" "$(command -v tc 2>/dev/null || echo /sbin/tc)")

    echo -e "  网卡：${BOLD}${DEV}${NC}  当前 qdisc：${BOLD}${QTYPE}${NC}  当前限速：${BOLD}${CUR}${NC}"
    echo ""
    menu_div
    menu_pair "1" "200 Mbps" "2" "500 Mbps"
    menu_pair "3" "780 Mbps" "4" "1 Gbps"
    menu_pair "5" "2 Gbps" "6" "自定义输入"
    menu_item "7" "取消限速" "$YELLOW"
    menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
    menu_div
    echo ""
    menu_read CH '选择限速 [0-7]: ' || return 0

    local RATE=0
    case "$CH" in
        1) RATE=200 ;;
        2) RATE=500 ;;
        3) RATE=780 ;;
        4) RATE=1024 ;;
        5) RATE=2048 ;;
        6)
            read -rp "  请输入限速值（Mbps）: " RATE
            if ! echo "$RATE" | grep -qE '^[0-9]+$' || [ "$RATE" -lt 1 ]; then
                error "无效数值"; return
            fi
            ;;
        7) RATE=0 ;;
        0) return ;;
        00) safe_clear; echo -e "${GREEN}已退出。${NC}"; exit 0 ;;
        *) warn "无效选项"; return ;;
    esac

    if [ "$RATE" -eq 0 ]; then
        local REMOVE_RC TC_BIN
        bbr_remove_tc
        REMOVE_RC=$?
        if [ "$REMOVE_RC" -eq 2 ]; then
            TC_BIN=$(command -v tc 2>/dev/null || echo /sbin/tc)
            bbr_tc_remove_confirm "$BBR_TC_REMOVE_DEV" "$TC_BIN" || return
            bbr_remove_tc 1 "$BBR_TC_REMOVE_DEV"
        elif [ "$REMOVE_RC" -ne 0 ]; then
            return "$REMOVE_RC"
        fi
    else
        local APPLY_RC TC_BIN
        bbr_apply_tc "$RATE"
        APPLY_RC=$?
        if [ "$APPLY_RC" -eq 2 ]; then
            TC_BIN=$(command -v tc 2>/dev/null || echo /sbin/tc)
            bbr_tc_force_confirm "$DEV" "$RATE" "$TC_BIN" || return
            bbr_apply_tc "$RATE" 1
        elif [ "$APPLY_RC" -ne 0 ]; then
            return "$APPLY_RC"
        fi
    fi
}

# ── initcwnd 菜单 ─────────────────────────────────────────
# 检测是否在 LXC 容器内

# 检测 OpenVZ / LXC 等受限容器
is_openvz() {
    [ -f /proc/vz/veinfo ] && return 0
    grep -qaE 'openvz|lxc' /proc/1/environ 2>/dev/null && return 0
    grep -qaE 'openvz|lxc' /proc/1/cgroup 2>/dev/null && return 0
    return 1
}

is_lxc() {
    grep -qa "lxc" /proc/1/environ 2>/dev/null     || [ -f /run/systemd/container ]     || grep -qa "container=lxc" /proc/1/environ 2>/dev/null     || { [ -f /proc/1/cgroup ] && grep -qa "lxc" /proc/1/cgroup 2>/dev/null; }
}

bbr_default_route_info() {
    local ROUTE
    ROUTE=$(ip -4 route show default 2>/dev/null | head -1)
    if [ -n "$ROUTE" ]; then
        printf '4|%s\n' "$ROUTE"
        return 0
    fi
    ROUTE=$(ip -6 route show default 2>/dev/null | head -1)
    [ -n "$ROUTE" ] || return 1
    printf '6|%s\n' "$ROUTE"
}

bbr_route_token() {
    local ROUTE="$1" TOKEN="$2"
    awk -v token="$TOKEN" '{ for (i=1; i<=NF; i++) if ($i == token) { print $(i+1); exit } }' <<< "$ROUTE"
}

# ip route show 的输出不能原样回传给 route replace：RA 路由带 expires
# NNNsec，内核状态标记（linkdown/offload 等）也不是合法输入参数。
bbr_route_strip_cwnd() {
    awk '
        {
            out=""
            for (i=1; i<=NF; i++) {
                if ($i == "initcwnd" || $i == "initrwnd" || $i == "expires") { i++; continue }
                if ($i ~ /^(linkdown|dead|offload|trap|rt_offload|rt_trap|rt_offload_failed)$/) continue
                out = out (out == "" ? "" : " ") $i
            }
            print out
        }
    ' <<< "$1"
}

bbr_apply_initcwnd_route() {
    local FAMILY="$1" ROUTE="$2" VAL="$3" BASE_ROUTE
    local -a ROUTE_ARGS
    BASE_ROUTE=$(bbr_route_strip_cwnd "$ROUTE")
    read -r -a ROUTE_ARGS <<< "$BASE_ROUTE"
    [ "${ROUTE_ARGS[0]:-}" = default ] || return 1
    ip "-${FAMILY}" route replace "${ROUTE_ARGS[@]}" initcwnd "$VAL" initrwnd "$VAL"
}

bbr_cwnd_write_persistence() {
    local FAMILY="$1" ROUTE="$2" VAL="$3" TMP
    [ -n "$ROUTE" ] || return 1
    mkdir -p "$(dirname "$CWND_HELPER")" "$(dirname "$CWND_STATE_FILE")" 2>/dev/null || return 1
    TMP=$(mktemp "${CWND_STATE_FILE}.tmp.XXXXXX") || return 1
    printf 'FAMILY=%s\nVALUE=%s\n' "$FAMILY" "$VAL" > "$TMP" || {
        rm -f "$TMP"
        return 1
    }
    chmod 600 "$TMP" && mv "$TMP" "$CWND_STATE_FILE" || { rm -f "$TMP"; return 1; }

    TMP=$(mktemp "${CWND_HELPER}.tmp.XXXXXX") || return 1
    cat > "$TMP" << 'CWND_HELPER_EOF'
#!/bin/sh
STATE=/var/lib/vps-tools/initcwnd.state
state_value() { awk -F= -v key="$1" '$1 == key { sub(/^[^=]*=/, ""); print; exit }' "$STATE"; }
FAMILY=$(state_value FAMILY)
VALUE=$(state_value VALUE)
case "$FAMILY" in 4|6) : ;; *) exit 1 ;; esac
echo "$VALUE" | grep -qE '^[0-9]+$' || exit 1
case "${1:-apply}" in
    remove) exit 0 ;;
    status) ip "-${FAMILY}" route show default 2>/dev/null | grep -q "initcwnd ${VALUE}"; exit $? ;;
esac
ROUTE=$(ip "-${FAMILY}" route show default 2>/dev/null | head -1 | awk '
    {
        out=""
        for (i=1; i<=NF; i++) {
            if ($i == "initcwnd" || $i == "initrwnd" || $i == "expires") { i++; continue }
            if ($i ~ /^(linkdown|dead|offload|trap|rt_offload|rt_trap|rt_offload_failed)$/) continue
            out = out (out == "" ? "" : " ") $i
        }
        print out
    }
')
[ -n "$ROUTE" ] || exit 1
# ROUTE comes from iproute2 and is split back into individual route arguments.
# shellcheck disable=SC2086
set -- $ROUTE
[ "${1:-}" = default ] || exit 1
ip "-${FAMILY}" route replace "$@" initcwnd "$VALUE" initrwnd "$VALUE"
CWND_HELPER_EOF
    chmod 700 "$TMP" && mv "$TMP" "$CWND_HELPER" || { rm -f "$TMP"; return 1; }

    if systemd_available; then
        TMP=$(mktemp "${SERVICE_CWND}.tmp.XXXXXX") || return 1
        cat > "$TMP" << EOF
[Unit]
Description=VPS TOOLS TCP initcwnd
After=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=${CWND_HELPER} apply
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
        mv "$TMP" "$SERVICE_CWND" || { rm -f "$TMP"; return 1; }
        systemctl daemon-reload >/dev/null 2>&1 \
            && systemctl enable initcwnd --quiet >/dev/null 2>&1 \
            && systemctl restart initcwnd >/dev/null 2>&1 || {
                error "initcwnd 已立即生效，但 systemd 持久化失败"
                return 1
            }
    elif command -v rc-service >/dev/null 2>&1 && command -v rc-update >/dev/null 2>&1; then
        bbr_write_init_script "$SERVICE_CWND_INIT" "$CWND_HELPER" openrc || return 1
        rc-update add initcwnd default >/dev/null 2>&1 \
            && rc-service initcwnd restart >/dev/null 2>&1 || {
                error "initcwnd 已立即生效，但 OpenRC 持久化失败"
                return 1
            }
    elif command -v update-rc.d >/dev/null 2>&1 && command -v service >/dev/null 2>&1; then
        bbr_write_init_script "$SERVICE_CWND_INIT" "$CWND_HELPER" sysv || return 1
        update-rc.d initcwnd defaults >/dev/null 2>&1 \
            && service initcwnd restart >/dev/null 2>&1 || {
                error "initcwnd 已立即生效，但 SysV 持久化失败"
                return 1
            }
    else
        error "initcwnd 已立即生效，但未检测到支持的服务管理器，无法设置开机恢复"
        return 1
    fi
}

bbr_menu_initcwnd() {
    print_header "initcwnd 设置"

    # ── LXC 检测 ───────────────────────────────────────────
    if is_lxc; then
        echo ""
        warn "检测到当前运行于 ${BOLD}LXC 容器${NC} 中"
        warn "LXC 容器没有独立网络命名空间权限，无法执行 ip route change"
        echo ""
        echo -e "  ${DIM}initcwnd 需要在宿主机或独立网络命名空间（如 KVM/独立VPS）中设置${NC}"
        echo -e "  ${DIM}如需设置，请在宿主机执行：${NC}"
        echo -e "  ${CYAN}  ip route change default initcwnd 50 initrwnd 50${NC}"
        echo ""
        return
    fi

    local ROUTE_INFO FAMILY ROUTE DEV GW
    ROUTE_INFO=$(bbr_default_route_info) || {
        error "未找到 IPv4 或 IPv6 默认路由"
        return 1
    }
    FAMILY=${ROUTE_INFO%%|*}
    ROUTE=${ROUTE_INFO#*|}
    DEV=$(bbr_route_token "$ROUTE" dev)
    GW=$(bbr_route_token "$ROUTE" via)
    [ -n "$DEV" ] || { error "默认路由缺少出口网卡"; return 1; }
    local CUR; CUR=$(bbr_route_token "$ROUTE" initcwnd)
    CUR="${CUR:-10（默认）}"

    echo -e "  协议：${BOLD}IPv${FAMILY}${NC}  网卡：${BOLD}${DEV}${NC}  网关：${BOLD}${GW:-直连}${NC}  当前 initcwnd：${BOLD}${CUR}${NC}"
    echo ""
    menu_div
    menu_item "1" "10 · 默认保守"
    menu_item "2" "50 · 跨国高延迟推荐"
    menu_item "3" "100 · 激进，可能丢包" "$YELLOW"
    menu_item "4" "自定义输入"
    menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
    menu_div
    echo ""
    menu_read CH '选择 initcwnd [0-4]: ' || return 0

    local VAL
    case "$CH" in
        1) VAL=10 ;;
        2) VAL=50 ;;
        3) VAL=100 ;;
        4)
            read -rp "  请输入 initcwnd 值（1-1000）: " VAL
            if ! echo "$VAL" | grep -qE '^[0-9]+$' || [ "$VAL" -lt 1 ] || [ "$VAL" -gt 1000 ]; then
                error "无效数值"; return
            fi
            ;;
        0) return ;;
        00) safe_clear; echo -e "${GREEN}已退出。${NC}"; exit 0 ;;
        *) warn "无效选项"; return ;;
    esac

    bbr_apply_initcwnd_route "$FAMILY" "$ROUTE" "$VAL" || {
        error "ip route replace 失败，请查看上方 ip 命令的错误信息"
        echo -e "  ${DIM}原默认路由：${ROUTE}${NC}"
        return
    }

    bbr_cwnd_write_persistence "$FAMILY" "$ROUTE" "$VAL" || {
        error "initcwnd 已立即生效，但持久化配置未完成"
        return 1
    }
    info "initcwnd 已设置为 ${VAL}，重启后自动生效 ✓"
}

# ── BBR 主菜单 ────────────────────────────────────────────

# ── 一键 TCP 预设（三种场景）────────────────────────────
# 预设按典型带宽 / RTT 计算 2 × BDP，再受内存 1/16 约束；不再按内存放大缓冲。
volcano_tcp_profile() {
    local PROFILE="${1:-balanced}" BW_MBPS RTT_MS LABEL RMEM BUF_MB MEM_MB
    MEM_MB=$(bbr_physical_memory_mb)
    if [ "$MEM_MB" -le 0 ]; then
        warn "无法读取物理内存，按 512MB 保守计算"
        MEM_MB=512
    fi
    case "$PROFILE" in
        balanced)     BW_MBPS=1000; RTT_MS=150; LABEL="均衡跨境  — 网页/代理/日常综合（推荐）" ;;
        latency)      BW_MBPS=500;  RTT_MS=100; LABEL="低延迟交互 — SSH/游戏/远程桌面/小包优先" ;;
        throughput)   BW_MBPS=2500; RTT_MS=200; LABEL="高吞吐传输 — 大带宽/跨洋/下载上传优先" ;;
        relay)        BW_MBPS=1000; RTT_MS=150; LABEL="中转机 — 双向流量/大并发/均衡延迟与吞吐" ;;
        landing)      BW_MBPS=1000; RTT_MS=250; LABEL="落地机 — 跨境上行/长距离吃满带宽" ;;
        line_landing) BW_MBPS=1000; RTT_MS=60;  LABEL="线路落地机 — CN2/IPLC/直连用户/低延迟优先" ;;
        *) error "未知预设：$PROFILE"; return 1 ;;
    esac

    RMEM=$(bbr_buffer_bytes "$BW_MBPS" "$RTT_MS" "$MEM_MB") || return 1
    BUF_MB=$(( RMEM / 1048576 ))
    LABEL="${LABEL}（按 ${BW_MBPS}Mbps / ${RTT_MS}ms 估算）"
    bbr_confirm_apply "$RMEM" "$RMEM" "$LABEL" "$BUF_MB" "$PROFILE"
}

# ── 智能 TCP 调优向导 ────────────────────────────────────
bbr_recommend_profile() {
    local MEM_MB="$1"
    if [ "$MEM_MB" -lt 768 ]; then
        echo latency
    elif [ "$MEM_MB" -lt 4096 ]; then
        echo balanced
    else
        echo throughput
    fi
}

bbr_smart_wizard() {
    print_header "智能 TCP 调优向导"
    local MEM_MB KERNEL CUR_CC
    MEM_MB=$(bbr_physical_memory_mb)
    KERNEL=$(uname -r 2>/dev/null || echo "未知")
    CUR_CC=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "未知")

    menu_group "当前环境"
    echo -e "  内存：${GREEN}${MEM_MB}MB${NC}  内核：${GREEN}${KERNEL}${NC}  拥塞控制：${GREEN}${CUR_CC}${NC}"
    echo ""
    menu_div
    menu_group "通用预设"
    menu_item "1" "均衡跨境  ${DIM}默认推荐${NC}"
    menu_item "2" "低延迟交互  ${DIM}SSH / 游戏 / 远程桌面${NC}"
    menu_item "3" "高吞吐传输  ${DIM}大带宽优先${NC}"
    echo ""
    menu_group "场景化预设"
    menu_item "4" "中转机  ${DIM}双向转发 / 大并发${NC}"
    menu_item "5" "落地机  ${DIM}跨境上行 / 大缓冲${NC}"
    menu_item "6" "线路落地机  ${DIM}低延迟优先${NC}"
    echo ""
    menu_item "7" "自动推荐  ${DIM}根据内存智能选择${NC}"
    menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
    menu_div
    echo ""
    menu_read CH '选择预设 [0-7]: ' || return 0

    local PROFILE=""
    case "$CH" in
        1) PROFILE="balanced" ;;
        2) PROFILE="latency" ;;
        3) PROFILE="throughput" ;;
        4) PROFILE="relay" ;;
        5) PROFILE="landing" ;;
        6) PROFILE="line_landing" ;;
        7)
            PROFILE=$(bbr_recommend_profile "$MEM_MB")
            case "$PROFILE" in
                latency) warn "小内存机器，推荐低延迟/轻量参数" ;;
                balanced) info "内存低于 4GB，推荐均衡模式" ;;
                throughput) info "内存达到 4GB，推荐高吞吐模式" ;;
            esac
            ;;
        0) return ;;
        00) safe_clear; echo -e "${GREEN}已退出。${NC}"; exit 0 ;;
        *) warn "无效选项"; return ;;
    esac

    volcano_tcp_profile "$PROFILE" || return 1
}


# ── 检测是否有 sysctl 写入权限 ───────────────────────────
has_sysctl_write() {
    local CUR
    CUR=$(sysctl -n net.ipv4.tcp_fin_timeout 2>/dev/null) || return 1
    [ -n "$CUR" ] || return 1
    # 写回原值来测试权限，避免探测动作改变系统 TCP 参数。
    sysctl -w "net.ipv4.tcp_fin_timeout=${CUR}" > /dev/null 2>&1 && return 0
    return 1
}

# ── 检测内核是否支持 BBR ─────────────────────────────────
bbr_check_kernel() {
    # 1. 检测内核版本 >= 4.9
    local KVER KMAJ KMIN
    KVER=$(uname -r 2>/dev/null | grep -oE '^[0-9]+\.[0-9]+')
    KMAJ=$(echo "$KVER" | cut -d. -f1)
    KMIN=$(echo "$KVER" | cut -d. -f2)
    if [ "${KMAJ:-0}" -lt 4 ] || { [ "${KMAJ:-0}" -eq 4 ] && [ "${KMIN:-0}" -lt 9 ]; }; then
        error "内核版本 $(uname -r) 低于 4.9，不支持 BBR"
        echo -e "  ${DIM}Alpine: apk add linux-lts 或升级内核${NC}"
        return 1
    fi

    # 2. 检测 tcp_bbr 模块是否可用
    if lsmod 2>/dev/null | grep -q "tcp_bbr"; then
        return 0  # 已加载
    fi

    # 尝试加载模块
    if modprobe tcp_bbr 2>/dev/null; then
        info "tcp_bbr 模块已加载 ✓"
        return 0
    fi

    # Alpine 上安装/切换内核包通常需要重启，交给用户确认后再动系统包。
    if command -v apk &>/dev/null; then
        warn "tcp_bbr 模块未加载。Alpine 可能需要安装/切换内核包并重启。"
        read -rp "  尝试安装 linux-lts 或 linux-virt？(y/N，默认N): " APK_KERNEL
        [ -z "$APK_KERNEL" ] && APK_KERNEL="n"
        if echo "$APK_KERNEL" | grep -qiE '^y(es)?$'; then
            apk add --no-cache linux-lts 2>/dev/null || apk add --no-cache linux-virt 2>/dev/null || true
            modprobe tcp_bbr 2>/dev/null && { info "tcp_bbr 模块已加载 ✓"; return 0; }
            warn "内核包安装后通常需要 reboot 才会生效"
        fi
    fi

    # 检查 sysctl 是否已设置 bbr（有些内核内置不需要模块）
    if sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null | grep -q bbr; then
        return 0
    fi

    error "当前内核不支持 BBR（tcp_bbr 模块未找到）"
    echo -e "  ${DIM}Alpine 解决方案：${NC}"
    echo -e "  ${DIM}  apk add linux-lts && reboot${NC}"
    echo -e "  ${DIM}或检查：/proc/sys/net/ipv4/tcp_available_congestion_control${NC}"
    return 1
}

# 按 basename 屏蔽低优先级同名文件，再按文件名排序；也识别 /dev/null 掩码。
bbr_sysctl_sources() {
    local DIR FILE
    local -a DIRS
    IFS=: read -r -a DIRS <<< "$BBR_SYSCTL_DIRS"
    for DIR in "${DIRS[@]}"; do
        for FILE in "$DIR"/*.conf; do
            [ -e "$FILE" ] || [ -L "$FILE" ] || continue
            printf '%s\t%s\n' "${FILE##*/}" "$FILE"
        done
    done | awk -F '\t' '!seen[$1]++' | LC_ALL=C sort | cut -f2-
    [ ! -f "$BBR_SYSCTL_MAIN" ] || printf '%s\n' "$BBR_SYSCTL_MAIN"
    return 0
}

bbr_sysctl_conflicts() {
    local FILE RECORD LINE PATTERN VALUE KEY EXPECTED FOUND=0 CONFIG="" LABEL
    [ ! -f "$SYSCTL_FILE" ] || CONFIG=$(cat "$SYSCTL_FILE")
    while IFS= read -r FILE; do
        [ -f "$FILE" ] && [ -r "$FILE" ] || continue
        [ "$FILE" = "$SYSCTL_FILE" ] && continue
        [ ! "$FILE" -ef "$SYSCTL_FILE" ] || continue
        while IFS= read -r RECORD; do
            LINE=${RECORD%%$'\t'*}; RECORD=${RECORD#*$'\t'}
            PATTERN=${RECORD%%$'\t'*}; VALUE=${RECORD#*$'\t'}
            for KEY in $(bbr_config_keys "$CONFIG" | awk '!seen[$0]++'); do
                # shellcheck disable=SC2254 # sysctl 通配符用于匹配，不是字面量
                case "$KEY" in
                    $PATTERN)
                        EXPECTED=$(bbr_config_value "$CONFIG" "$KEY")
                        LABEL="不同值，可能覆盖"
                        [ "$(printf '%s\n' "$EXPECTED" | bbr_sysctl_normalize)" != "$(printf '%s\n' "$VALUE" | bbr_sysctl_normalize)" ] || LABEL="重复同值"
                        printf '  %s: %s = %s\n    来源: %s:%s（匹配 %s）\n' "$LABEL" "$KEY" "$VALUE" "$FILE" "$LINE" "$PATTERN"
                        FOUND=1
                        ;;
                esac
            done
        done < <(awk '
            /^[[:space:]]*[#;]/ || !/=/ {next}
            {key=$0; sub(/=.*/, "", key); gsub(/^[[:space:]]+|[[:space:]]+$/, "", key); sub(/^-/, "", key)
             gsub(/\//, ".", key); value=$0; sub(/^[^=]*=/, "", value); gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
             printf "%d\t%s\t%s\n", NR, key, value}
        ' "$FILE")
    done < <(bbr_sysctl_sources)
    [ "$FOUND" -ne 0 ] || echo "  未发现其他有效配置文件重复定义本工具的参数。"
    echo "  以上为冲突线索；通配符/发行版加载器可能影响最终结果。"
    echo "  procps sysctl --system 最后读取 sysctl.conf；systemd 取决于发行版是否链接该文件。"
}

bbr_sysctl_drift() {
    local CONFIG KEY EXPECTED ACTUAL FOUND=0
    [ -f "$SYSCTL_FILE" ] || { echo "  尚未保存本工具的 sysctl 配置。"; return 0; }
    CONFIG=$(cat "$SYSCTL_FILE")
    for KEY in $(bbr_config_keys "$CONFIG" | awk '!seen[$0]++'); do
        EXPECTED=$(bbr_config_value "$CONFIG" "$KEY")
        ACTUAL=$(sysctl -n "$KEY" 2>/dev/null || echo 不支持或不可读)
        if [ "$(printf '%s\n' "$EXPECTED" | bbr_sysctl_normalize)" != "$(printf '%s\n' "$ACTUAL" | bbr_sysctl_normalize)" ]; then
            printf '  %s: 已保存 %s / 当前 %s\n' "$KEY" "$EXPECTED" "$ACTUAL"
            FOUND=1
        fi
    done
    [ "$FOUND" -ne 0 ] || echo "  已保存参数与当前运行值一致。"
}

# 输出“名称 数值”，累计诊断和时间窗口采样共用同一解析器。
bbr_counter_snapshot() {
    local FILE
    for FILE in "$BBR_PROC_NET/snmp" "$BBR_PROC_NET/netstat"; do
        [ -r "$FILE" ] || continue
        awk '
            $1=="Tcp:" || $1=="TcpExt:" {
                if ($2 !~ /^[0-9-]+$/) { for(i=2;i<=NF;i++) names[$1,i]=$i; next }
                for(i=2;i<=NF;i++) {
                    name=names[$1,i]
                    if(name ~ /^(OutSegs|RetransSegs|TCPSynRetrans|TCPTimeouts|ListenOverflows|ListenDrops|TCPFastOpenActive|TCPFastOpenActiveFail|TCPFastOpenPassive|TCPFastOpenPassiveFail)$/ && $i ~ /^[0-9]+$/)
                        print name, $i
                }
            }
        ' "$FILE" 2>/dev/null || true
    done
    if [ -r "$BBR_PROC_NET/softnet_stat" ]; then
        awk '
            function hex(s, n,i) { n=0; s=tolower(s); for(i=1;i<=length(s);i++) n=n*16+index("0123456789abcdef",substr(s,i,1))-1; return n }
            NF>=3 && $2~/^[0-9a-fA-F]+$/ && $3~/^[0-9a-fA-F]+$/ {drops+=hex($2); squeezed+=hex($3); rows++}
            END {if(rows && rows==NR) printf "SoftDrops %.0f\nSoftSqueeze %.0f\n", drops, squeezed}
        ' "$BBR_PROC_NET/softnet_stat" 2>/dev/null || true
    fi
}

bbr_network_counters() {
    echo "  TCP 累计计数（当前网络命名空间）："
    bbr_counter_snapshot | awk '
        $1=="SoftDrops" {drops=$2; next}
        $1=="SoftSqueeze" {print "  softnet 累计: 接收队列丢包 " drops " / 轮询预算耗尽 " $2; next}
        {print "    " $1 ": " $2}
        END {if(!NR) print "  不可用（缺少计数文件）"}
    '
    echo "  softnet 的可见范围随内核和容器变化，累计值不能直接归因于 BBR。"
}

bbr_sample_snapshot() {
    local KEY VALUE
    bbr_counter_snapshot
    for KEY in count max; do
        VALUE=$(cat "$BBR_PROC_SYS/net/netfilter/nf_conntrack_$KEY" 2>/dev/null) || continue
        case "$VALUE" in ''|*[!0-9]*) continue ;; esac
        echo "ct_$KEY $VALUE"
    done
    if [ -r "$BBR_MEMINFO" ]; then
        awk '$1=="MemAvailable:" && $2~/^[0-9]+$/ {print "Available", $2}' "$BBR_MEMINFO" 2>/dev/null || true
    fi
}

# 每个窗口分别计算增量，计数器回退或字段缺失时不推测数值。
bbr_sample_report() {
    printf '%s\n' "$1" WINDOW "$2" WINDOW "${3:-}" WINDOW "${4:-}" |
    LC_ALL=C awk -v compare="${3:+yes}" '
        $1=="WINDOW" {slot++; next}
        NF==2 && $2~/^[0-9]+$/ {val[slot+0,$1]=$2}
        function delta(i,k) {
            if(!((i,k) in val) || !((i+1,k) in val) || val[i+1,k]+0 < val[i,k]+0) return -1
            return val[i+1,k]-val[i,k]
        }
        function num(n) {return n<0 ? "--" : sprintf("%.0f",n)}
        function ratio(a,b) {return a<0 || b<=0 ? "--" : sprintf("%.2f%%",100*a/b)}
        function tfo(i,k,ok,bad) {
            ok=delta(i,k); bad=delta(i,k "Fail")
            return bad<0 ? "--" : ratio(ok,ok+bad)
        }
        function load(i) {
            if(!((i,"ct_count") in val) || !((i,"ct_max") in val)) return "--"
            return ratio(val[i,"ct_count"],val[i,"ct_max"])
        }
        function metrics(i,n) {
            m[i,1]=ratio(delta(i,"RetransSegs"),delta(i,"OutSegs"))
            m[i,2]=num(delta(i,"RetransSegs"))
            m[i,3]=num(delta(i,"TCPSynRetrans"))
            m[i,4]=num(delta(i,"TCPTimeouts"))
            m[i,5]=num(delta(i,"SoftDrops"))
            m[i,6]=num(delta(i,"SoftSqueeze"))
            m[i,7]=num(delta(i,"ListenOverflows"))
            m[i,8]=num(delta(i,"ListenDrops"))
            m[i,9]=tfo(i,"TCPFastOpenActive")
            m[i,10]=tfo(i,"TCPFastOpenPassive")
            m[i,11]=load(i) " → " load(i+1)
            m[i,12]=((i,"Available") in val && (i+1,"Available") in val) ? sprintf("%+.2f MiB",(val[i+1,"Available"]-val[i,"Available"])/1024) : "--"
            m[i,13]=num(delta(i,"OutSegs"))
        }
        END {
            split("TCP重传比例 TCP重传段 SYN重传 TCP超时 接收队列丢包 轮询预算耗尽 监听队列溢出 监听丢弃 TFO主动成功率 TFO被动成功率 conntrack占用 可用内存变化 TCP发出段",label)
            metrics(0)
            if(compare) metrics(2)
            for(j=1;j<=13;j++)
                print "  " label[j] "  " m[0,j] (compare ? "  |  " m[2,j] : "")
        }
    '
    echo "  重传比例按 RetransSegs / OutSegs 估算，TFO 按成功 /（成功 + 失败）估算。"
    echo "  -- 表示缺少数据、计数回退或分母为零。请在相近负载下对比。"
}

bbr_sample_window() {
    local MODE=$1 START END
    START=$(bbr_sample_snapshot)
    [ -n "$START" ] || { warn "没有可读的采样数据"; return 1; }
    echo "  正在采样 60 秒，请保持正常业务流量。"
    sleep 60 || { warn "采样中断"; return 1; }
    END=$(bbr_sample_snapshot)
    [ -n "$END" ] || { warn "无法读取结束数据"; return 1; }
    if [ "$MODE" = before ]; then
        BBR_SAMPLE_BEFORE="$START"
        BBR_SAMPLE_END="$END"
        echo "  已记录调优前 60 秒。可返回调优，再进入诊断对比。"
        bbr_sample_report "$START" "$END"
    else
        echo "  调优前 60 秒  |  调优后 60 秒"
        bbr_sample_report "$BBR_SAMPLE_BEFORE" "$BBR_SAMPLE_END" "$START" "$END"
    fi
}

bbr_diagnostic_menu() {
    local CH
    while true; do
        bbr_diagnose
        menu_item "1" "应用 TCP 基础推荐值（预览差异）"
        menu_item "2" "恢复已管理的基础项到首次基线"
        menu_item "3" "记录调优前 60 秒（仅本次会话）"
        menu_item "4" "采样调优后 60 秒并对比"
        menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
        menu_read CH '选择诊断操作 [0-4]: ' || return 0
        case "$CH" in
            0|"") return 0 ;;
            1) bbr_tcp_change on $BBR_BASIC_GROUPS || warn "基础设置未应用" ;;
            2) bbr_tcp_change system $BBR_BASIC_GROUPS || warn "基础设置未恢复" ;;
            3) bbr_sample_window before || true ;;
            4) if [ -n "$BBR_SAMPLE_BEFORE" ]; then
                   bbr_sample_window after || true
               else
                   warn "请先选 3 记录调优前数据"
               fi ;;
            *) warn "无效选项" ;;
        esac
        ui_pause
    done
}

bbr_diagnose() {
    print_header "BBR 诊断"
    local DEV TC_BIN KERNEL CC AVAIL QDISC RATE SYSCTL_WRITABLE SERVICE_STATE
    DEV=$(default_iface)
    TC_BIN=$(command -v tc 2>/dev/null || true)
    KERNEL=$(uname -r 2>/dev/null || echo "未知")
    CC=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "未知")
    AVAIL=$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null || echo "未知")
    QDISC=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo "未知")
    RATE="未设置"

    if [ -n "$DEV" ] && [ -n "$TC_BIN" ]; then
        RATE=$(bbr_tc_rate_display "$DEV" "$TC_BIN")
    fi

    SYSCTL_WRITABLE="文件只读或不存在"
    [ ! -w "$(bbr_sysctl_path net.ipv4.tcp_congestion_control)" ] || SYSCTL_WRITABLE="文件权限可写（内核/容器仍可能限制）"

    SERVICE_STATE="未安装"
    if systemd_available && [ -f "$SERVICE_TC" ]; then
        SERVICE_STATE=$(systemctl is-enabled tc-fq 2>/dev/null || echo "已安装未启用")
    elif [ -f "$SERVICE_TC_INIT" ]; then
        if command -v rc-service >/dev/null 2>&1 && rc-service tc-fq status >/dev/null 2>&1; then
            SERVICE_STATE="已启用"
        else
            SERVICE_STATE="已安装未运行"
        fi
    fi

    echo -e "  内核版本: ${BOLD}${KERNEL}${NC}"
    echo -e "  默认网卡: ${BOLD}${DEV:-未知}${NC}"
    echo -e "  tc 命令: ${BOLD}${TC_BIN:-未安装}${NC}"
    echo -e "  拥塞算法: ${BOLD}${CC}${NC}"
    echo -e "  可用算法: ${BOLD}${AVAIL}${NC}"
    echo -e "  默认队列: ${BOLD}${QDISC}${NC}"
    echo -e "  tc 限速: ${BOLD}${RATE}${NC}"
    echo -e "  tc-fq 服务: ${BOLD}${SERVICE_STATE}${NC}"
    echo -e "  sysctl 可写: ${BOLD}${SYSCTL_WRITABLE}${NC}"

    [ "$CC" = "bbr" ] || warn "当前未启用 BBR 拥塞算法"
    echo "$AVAIL" | grep -qw bbr || warn "可用拥塞算法里没有 bbr，可能需要升级/切换内核"
    echo ""
    echo "  实际网卡队列（默认队列值不代表现有网卡已切换）："
    if [ -n "$DEV" ] && [ -n "$TC_BIN" ]; then
        "$TC_BIN" -s qdisc show dev "$DEV" 2>/dev/null || warn "无法读取实际队列"
    else
        echo "  不可用（缺少网卡或 tc）"
    fi
    echo "  fq 可提供 pacing；其他队列下现代内核可使用 TCP 内部 pacing。"
    echo ""
    bbr_tcp_status
    echo ""
    echo "  配置与运行值："
    bbr_sysctl_drift
    echo ""
    echo "  sysctl 配置来源："
    bbr_sysctl_conflicts
    echo ""
    bbr_network_counters
    echo ""
    bbr_basic_status
    if [ -f "$SYSCTL_FILE" ] && grep -q '^# skipped unsupported:' "$SYSCTL_FILE"; then
        warn "检测到不支持的 sysctl 参数已被注释："
        grep '^# skipped unsupported:' "$SYSCTL_FILE" | sed 's/^/    /'
    fi
}

bbr_menu() {
    # 浏览菜单和诊断时不写回内核参数。应用时再做权限探测。
    local _BBR_NO_SYSCTL=0
    if [ ! -w "$(bbr_sysctl_path net.ipv4.tcp_congestion_control)" ]; then
        _BBR_NO_SYSCTL=1
    fi
    [ ! -s "$TC_STATE_FILE" ] || bbr_tc_reconcile_saved || true
    while true; do
        print_header "BBR TCP 调优"
        bbr_print_status
        if [ "$_BBR_NO_SYSCTL" -eq 1 ]; then
            echo ""
            echo -e "  ${RED}${BOLD}⚠ 当前环境无 sysctl 写入权限${NC}"
            echo -e "  ${DIM}当前环境下无法写入拥塞控制参数${NC}"
            echo -e "  ${DIM}可进入诊断查看 TCP 状态或采样${NC}"
            echo -e "  ${DIM}请联系 VPS 提供商开启 sysctl 权限，或使用 KVM/独立VPS${NC}"
        fi
        echo ""
        menu_div
        menu_group "调优"
        menu_item "1" "智能向导  ${DIM}推荐${NC}"
        menu_pair "2" "自动配置" "3" "手动配置"
        menu_pair "4" "限速设置" "5" "initcwnd 设置"
        menu_item "9" "TCP 增强（TFO / ECN / MTU / 空闲慢启动）"
        menu_item "c" "conntrack 调优  ${DIM}转发 / NAT 连接表${NC}"
        echo ""
        menu_group "维护"
        menu_pair "6" "备份 TCP 配置" "7" "还原 TCP 配置"
        menu_item "8" "BBR 诊断 / 基础检查 / 60 秒对比"
        menu_pair "0" "返回主菜单" "00" "退出脚本" "$RED" "$RED"
        menu_div
        echo ""
        menu_read CH '选择操作 [0-9/c]: ' || return 0

        case "$CH" in
            1) bbr_smart_wizard ;;
            2) bbr_menu_auto ;;
            3) bbr_menu_manual ;;
            4) bbr_menu_tc ;;
            5) bbr_menu_initcwnd ;;
            6) bbr_backup_sysctl ;;
            7) bbr_restore_sysctl ;;
            8) bbr_diagnostic_menu; continue ;;
            9) bbr_tcp_menu ;;
            c|C) bbr_conntrack_menu ;;
            0) return ;;
            00) safe_clear; echo -e "${GREEN}已退出。${NC}"; exit 0 ;;
            *) warn "无效选项"; sleep 1; continue ;;
        esac

        [ "${CH}" != "0" ] && ui_pause
    done
}
