# ══════════════════════════════════════════════════════════
#  QEMU Guest Agent 检测与卸载
# ══════════════════════════════════════════════════════════
# QGA 通过 virtio 串口接收宿主机指令。默认放行时，宿主机可以：
#   guest-exec 以 root 执行命令；guest-file-* 读写任意文件；guest-set-user-password 修改密码；
#   guest-ssh-add-authorized-keys 写入 SSH 公钥。
# 服务商面板的重置密码、一致性快照（fsfreeze）、正常关机等也依赖它。

QGA_PKG="qemu-guest-agent"
QGA_UNIT="qemu-guest-agent"
QGA_CHANNEL="org.qemu.guest_agent.0"
QGA_PROC_DIR="${QGA_PROC_DIR:-/proc}"
QGA_VIRTIO_DIR="${QGA_VIRTIO_DIR:-/dev/virtio-ports}"
QGA_SYS_VIRTIO_DIR="${QGA_SYS_VIRTIO_DIR:-/sys/class/virtio-ports}"
QGA_CONF_FILE="${QGA_CONF_FILE:-/etc/qemu/qemu-ga.conf}"
QGA_BIN_PATHS="${QGA_BIN_PATHS:-/usr/bin/qemu-ga /usr/sbin/qemu-ga /usr/local/bin/qemu-ga /usr/local/sbin/qemu-ga}"
QGA_APT_PIN_FILE="${QGA_APT_PIN_FILE:-/etc/apt/preferences.d/vps-tools-no-qemu-guest-agent}"
QGA_DANGER_RPCS="guest-exec guest-file-open guest-set-user-password guest-ssh-add-authorized-keys"

qga_pkg_manager() {
    if command -v dpkg-query >/dev/null 2>&1; then echo apt
    elif command -v rpm >/dev/null 2>&1; then echo rpm
    elif command -v apk >/dev/null 2>&1; then echo apk
    elif command -v opkg >/dev/null 2>&1; then echo opkg
    elif command -v pacman >/dev/null 2>&1; then echo pacman
    else echo none
    fi
}

# 同一个代理的包名：OpenWrt 叫 qemu-ga；Ubuntu 26.04 起另有 qemu-guest-agent-hwe，
# 它提供 qemu-guest-agent，只屏蔽原名时 apt 会改装它。
qga_pkg_candidates() {
    case "$(qga_pkg_manager)" in
        opkg) echo qemu-ga ;;
        apt) echo "$QGA_PKG ${QGA_PKG}-hwe" ;;
        *) echo "$QGA_PKG" ;;
    esac
}

# 指定包已安装时输出版本号并返回 0。dpkg 的 config-files 残留不算已安装。
qga_pkg_version_of() {
    local NAME="$1" VER=""
    case "$(qga_pkg_manager)" in
        apt)
            dpkg-query -W -f='${Status}\n' "$NAME" 2>/dev/null | grep -q 'install ok installed' || return 1
            VER=$(dpkg-query -W -f='${Version}' "$NAME" 2>/dev/null) ;;
        rpm)
            rpm -q "$NAME" >/dev/null 2>&1 || return 1
            VER=$(rpm -q --qf '%{VERSION}-%{RELEASE}' "$NAME" 2>/dev/null) ;;
        apk)
            apk info -e "$NAME" >/dev/null 2>&1 || return 1
            VER=$(apk info -v 2>/dev/null | sed -n "s/^${NAME}-\([0-9].*\)\$/\1/p" | head -1) ;;
        opkg)
            VER=$(opkg list-installed 2>/dev/null | awk -v n="$NAME" '$1 == n {print $3; exit}')
            [ -n "$VER" ] || return 1 ;;
        pacman)
            VER=$(pacman -Q "$NAME" 2>/dev/null | awk '{print $2}')
            [ -n "$VER" ] || return 1 ;;
        *) return 1 ;;
    esac
    echo "${VER:-未知版本}"
}

# 已安装的那个包名；都没装时输出默认包名（供安装使用）。
qga_pkg_name() {
    local NAME FIRST=""
    for NAME in $(qga_pkg_candidates); do
        [ -n "$FIRST" ] || FIRST="$NAME"
        qga_pkg_version_of "$NAME" >/dev/null && { echo "$NAME"; return 0; }
    done
    echo "$FIRST"
}

qga_pkg_version() {
    local NAME
    for NAME in $(qga_pkg_candidates); do
        qga_pkg_version_of "$NAME" && return 0
    done
    return 1
}

# 按进程名扫描 /proc，不依赖 pgrep（BusyBox / 精简系统可能没有）。
# 只认 root 进程：普通用户可以把任意进程命名为 qemu-ga。
qga_pids() {
    local DIR COMM OUT=""
    for DIR in "$QGA_PROC_DIR"/[0-9]*; do
        [ -r "$DIR/comm" ] || continue
        COMM=$(cat "$DIR/comm" 2>/dev/null) || continue
        [ "$COMM" = qemu-ga ] || continue
        [ "$(awk '/^Uid:/ {print $2; exit}' "$DIR/status" 2>/dev/null)" = 0 ] || continue
        OUT="${OUT:+$OUT }${DIR##*/}"
    done
    [ -n "$OUT" ] && echo "$OUT"
}

qga_binary() {
    local PID P
    for PID in $(qga_pids); do
        P=$(readlink "$QGA_PROC_DIR/$PID/exe" 2>/dev/null) && [ -n "$P" ] && { echo "${P% (deleted)}"; return 0; }
    done
    for P in $QGA_BIN_PATHS; do
        [ -x "$P" ] && { echo "$P"; return 0; }
    done
    return 1
}

# 宿主机是否给本机配置了 QGA 通道；没有通道时即使装了代理也收不到指令。
qga_channel_present() {
    local F
    [ -e "$QGA_VIRTIO_DIR/$QGA_CHANNEL" ] && return 0
    for F in "$QGA_SYS_VIRTIO_DIR"/*/name; do
        [ -r "$F" ] && [ "$(cat "$F" 2>/dev/null)" = "$QGA_CHANNEL" ] && return 0
    done
    return 1
}

qga_virt_label() {
    local V=""
    command -v systemd-detect-virt >/dev/null 2>&1 && V=$(systemd-detect-virt 2>/dev/null || true)
    if [ -z "$V" ] || [ "$V" = none ]; then
        grep -qiE 'qemu|kvm' /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name 2>/dev/null && V=kvm
    fi
    echo "${V:-未知}"
}

# 输出 enabled / static / disabled / masked / absent，OpenRC 下为 enabled / disabled / absent。
qga_service_state() {
    local STATE
    if systemd_available; then
        STATE=$(systemctl is-enabled "$QGA_UNIT" 2>/dev/null || true)
        case "$STATE" in
            masked|masked-runtime) echo masked ;;
            enabled|enabled-runtime|static|indirect|alias|generated) echo "$STATE" ;;
            disabled) echo disabled ;;
            *) echo absent ;;
        esac
    elif command -v rc-update >/dev/null 2>&1; then
        if rc-update show 2>/dev/null | awk '{print $1}' | grep -qx "$QGA_UNIT"; then echo enabled
        elif [ -e "/etc/init.d/$QGA_UNIT" ]; then echo disabled
        else echo absent
        fi
    else
        echo absent
    fi
}

# 向 qemu-ga 程序本身查询版本和支持的选项（只在代理运行时调用；程序路径来自 root 进程
# 或系统目录）。不同版本认的配置键不同，靠猜会把没生效的禁用项报成“已禁用”。
qga_probe_binary() {
    QGA_AGENT_VERSION=""; QGA_HELP=""
    if [ -n "${QGA_BIN:-}" ] && [ -x "$QGA_BIN" ]; then
        QGA_HELP=$("$QGA_BIN" --help 2>&1 || true)
        QGA_AGENT_VERSION=$("$QGA_BIN" --version 2>/dev/null |
            sed -n 's/^QEMU Guest Agent \([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' | head -1)
    fi
    if [ -z "$QGA_AGENT_VERSION" ] && [ -n "${QGA_VERSION:-}" ]; then
        QGA_AGENT_VERSION=$(printf '%s\n' "${QGA_VERSION#*:}" | sed -n 's/^\([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p')
    fi
    return 0
}

# 代理版本不低于 主.次 时返回 0，低于返回 1，版本未知返回 2。
qga_version_at_least() {
    local MAJOR="${QGA_AGENT_VERSION:-}" MINOR
    MINOR="${MAJOR#*.}"; MAJOR="${MAJOR%%.*}"
    case "$MAJOR" in ''|*[!0-9]*) return 2 ;; esac
    case "$MINOR" in ''|*[!0-9]*) return 2 ;; esac
    [ "$MAJOR" -gt "$1" ] && return 0
    [ "$MAJOR" -eq "$1" ] && [ "$MINOR" -ge "$2" ] && return 0
    return 1
}

# guest-ssh-* 自 QEMU 5.2 起才有；版本未知时按存在处理。
qga_rpc_supported() {
    local RC=0
    [ "$1" = guest-ssh-add-authorized-keys ] || return 0
    qga_version_at_least 5 2 || RC=$?
    [ "$RC" != 1 ]
}

# 配置文件里的键是否被当前版本采纳（不认的键会被 qemu-ga 静默忽略）：
#   block-rpcs / allow-rpcs 以 --help 是否列出同名选项为准；
#   blacklist 是旧名，9.1 起移除，只在版本已知且更低时算数。
# 拿不到 --help 或版本时一律按未采纳处理，宁可多报风险。
qga_conf_key_honored() {
    local RC=0
    case "$1" in
        block-rpcs|allow-rpcs) case "${QGA_HELP:-}" in *"--$1"*) return 0 ;; esac; return 1 ;;
        blacklist) qga_version_at_least 9 1 || RC=$?; [ "$RC" = 1 ] ;;
        *) return 1 ;;
    esac
}

# 判断运行中的代理是否放行某个 RPC：读取进程参数（-b/--block-rpcs/--blacklist、
# -a/--allow-rpcs、-c/--config）、环境变量 QGA_CONF 与配置文件。白名单优先；列表只以逗号
# 分隔（qemu-ga 不接受分号）。RHEL 系默认用白名单，不含 guest-exec 与 guest-file-*。
# 依赖 qga_probe_binary 得到的 QGA_HELP / QGA_AGENT_VERSION 判断配置键是否生效。
qga_rpc_allowed() {
    local PID="$1" RPC="$2" ARGS ARG NEXT="" BLOCK="" ALLOW="" CONF="$QGA_CONF_FILE" LINE KEY VALUE SECTION=""
    ARGS=$(tr '\0' '\n' 2>/dev/null < "$QGA_PROC_DIR/$PID/cmdline") || return 0
    ARG=$(tr '\0' '\n' 2>/dev/null < "$QGA_PROC_DIR/$PID/environ" | sed -n 's/^QGA_CONF=//p' | head -1) || true
    [ -z "$ARG" ] || CONF="$ARG"
    while IFS= read -r ARG; do
        case "$NEXT" in
            block) BLOCK="$BLOCK,$ARG"; NEXT=""; continue ;;
            allow) ALLOW="$ALLOW,$ARG"; NEXT=""; continue ;;
            conf) CONF="$ARG"; NEXT=""; continue ;;
        esac
        case "$ARG" in
            -b|--block-rpcs|--blacklist) NEXT=block ;;
            --block-rpcs=*|--blacklist=*) BLOCK="$BLOCK,${ARG#*=}" ;;
            -b*) BLOCK="$BLOCK,${ARG#-b}" ;;
            -a|--allow-rpcs) NEXT=allow ;;
            --allow-rpcs=*) ALLOW="$ALLOW,${ARG#*=}" ;;
            -a*) ALLOW="$ALLOW,${ARG#-a}" ;;
            -c|--config) NEXT=conf ;;
            --config=*) CONF="${ARG#*=}" ;;
        esac
    done <<< "$ARGS"
    if [ -r "$CONF" ]; then
        # 与 qemu-ga 的解析保持一致：只读 [general] 段，只去掉键两侧和值开头的空白，
        # 列表项不再修剪。"a, b" 里的 " b" 代理并不认，这里也不能算作已禁用。
        while IFS= read -r LINE || [ -n "$LINE" ]; do
            LINE="${LINE%$'\r'}"
            LINE="${LINE#"${LINE%%[![:space:]]*}"}"
            case "$LINE" in
                '['*']'*) SECTION="${LINE#[}"; SECTION="${SECTION%%]*}"; continue ;;
                ''|'#'*) continue ;;
                *=*) ;;
                *) continue ;;
            esac
            [ "$SECTION" = general ] || continue
            KEY="${LINE%%=*}"; VALUE="${LINE#*=}"
            KEY="${KEY%"${KEY##*[![:space:]]}"}"
            VALUE="${VALUE#"${VALUE%%[![:space:]]*}"}"
            qga_conf_key_honored "$KEY" || continue
            case "$KEY" in
                block-rpcs|blacklist) BLOCK="$BLOCK,$VALUE" ;;
                allow-rpcs) ALLOW="$ALLOW,$VALUE" ;;
            esac
        done < "$CONF"
    fi
    BLOCK=",$BLOCK,"
    if [ -n "${ALLOW//,/}" ]; then
        ALLOW=",$ALLOW,"
        case "$ALLOW" in *",$RPC,"*) return 0 ;; *) return 1 ;; esac
    fi
    case "$BLOCK" in *",$RPC,"*) return 1 ;; esac
    return 0
}

# 汇总检测结果到全局变量，供菜单、体检与测试使用。
qga_detect() {
    QGA_VERSION=$(qga_pkg_version || true)
    QGA_PIDS=$(qga_pids || true)
    QGA_BIN=$(qga_binary || true)
    QGA_SVC=$(qga_service_state)
    if qga_channel_present; then QGA_HAS_CHANNEL=1; else QGA_HAS_CHANNEL=0; fi
    QGA_EXPOSED=""; QGA_AGENT_VERSION=""; QGA_HELP=""
    if [ -n "$QGA_PIDS" ]; then
        local RPC
        qga_probe_binary
        for RPC in $QGA_DANGER_RPCS; do
            qga_rpc_supported "$RPC" || continue
            if qga_rpc_allowed "${QGA_PIDS%% *}" "$RPC"; then
                QGA_EXPOSED="${QGA_EXPOSED:+$QGA_EXPOSED }$RPC"
            fi
        done
    fi
    return 0
}

qga_found() {
    [ -n "$QGA_VERSION" ] || [ -n "$QGA_PIDS" ] || [ -n "$QGA_BIN" ] ||
        { [ "$QGA_SVC" != absent ] && [ "$QGA_SVC" != masked ]; }
}

qga_rpc_label() {
    case "$1" in
        guest-exec) echo "以 root 执行命令" ;;
        guest-file-open) echo "读写任意文件" ;;
        guest-set-user-password) echo "修改用户密码" ;;
        guest-ssh-add-authorized-keys) echo "写入 SSH 公钥" ;;
        *) echo "$1" ;;
    esac
}

qga_status_print() {
    local RPC SVC_LABEL
    qga_detect
    echo -e "  虚拟化       : $(qga_virt_label)"
    if [ "$QGA_HAS_CHANNEL" = 1 ]; then
        echo -e "  宿主机通道   : ${YELLOW}存在${NC}  ${DIM}（${QGA_CHANNEL}）${NC}"
    else
        echo -e "  宿主机通道   : ${GREEN}不存在${NC}"
    fi
    if [ -n "$QGA_VERSION" ]; then
        echo -e "  软件包       : ${YELLOW}已安装${NC} $(qga_pkg_name) ${QGA_VERSION}"
    else
        echo -e "  软件包       : ${GREEN}未安装${NC}"
    fi
    [ -z "$QGA_BIN" ] || echo -e "  程序         : $QGA_BIN"
    if [ -n "$QGA_PIDS" ]; then
        echo -e "  进程         : ${RED}运行中${NC}（PID $QGA_PIDS）"
    else
        echo -e "  进程         : ${GREEN}未运行${NC}"
    fi
    case "$QGA_SVC" in
        masked) SVC_LABEL="${GREEN}已屏蔽${NC}" ;;
        absent) SVC_LABEL="${DIM}无${NC}" ;;
        disabled) SVC_LABEL="${GREEN}未启用${NC}" ;;
        static) SVC_LABEL="${YELLOW}随通道自动启动${NC}" ;;
        *) SVC_LABEL="${YELLOW}开机自启${NC}" ;;
    esac
    echo -e "  服务         : $SVC_LABEL"
    if [ -n "$QGA_PIDS" ]; then
        echo ""
        echo "  宿主机经 QGA 可以："
        for RPC in $QGA_DANGER_RPCS; do
            qga_rpc_supported "$RPC" || continue
            case " $QGA_EXPOSED " in
                *" $RPC "*) echo -e "    ${RED}●${NC} $(qga_rpc_label "$RPC")  ${DIM}${RPC}${NC}" ;;
                *) echo -e "    ${GREEN}○${NC} $(qga_rpc_label "$RPC")（已禁用）  ${DIM}${RPC}${NC}" ;;
            esac
        done
    fi
    echo ""
    if [ -n "$QGA_EXPOSED" ]; then
        warn "QGA 运行中，宿主机无需登录即可操作本机"
    elif [ -n "$QGA_PIDS" ]; then
        info "QGA 运行中，但高危指令已禁用"
    elif qga_found; then
        info "QGA 已安装但未运行"
    elif [ "$QGA_HAS_CHANNEL" = 1 ]; then
        info "宿主机配置了通道，但本机没有代理在监听"
    else
        info "未发现 QEMU Guest Agent"
    fi
}

# 安全体检用的一行结论：返回 1 表示需要关注。
qga_audit_line() {
    local R
    qga_detect
    if [ -n "$QGA_EXPOSED" ]; then
        warn "QEMU Guest Agent 运行中，宿主机可$(for R in $QGA_EXPOSED; do printf '%s、' "$(qga_rpc_label "$R")"; done | sed 's/、$//')（安全与诊断 → 15）"
        return 1
    elif [ -n "$QGA_PIDS" ]; then
        info "QEMU Guest Agent 运行中，高危指令已禁用"
    else
        info "未运行 QEMU Guest Agent"
    fi
}

# apt 卸载前确认不会连带删除其他软件包；rpm 检查反向依赖。
qga_removal_blockers() {
    local NAME
    NAME=$(qga_pkg_name)
    case "$(qga_pkg_manager)" in
        apt)
            apt-get -s purge "$NAME" 2>/dev/null | awk '$1 == "Purg" || $1 == "Remv" {print $2}' | grep -vx "$NAME" || true ;;
        rpm)
            rpm -q --whatrequires "$NAME" 2>/dev/null | grep -v '^no package requires' | grep -v "^${NAME}-" || true ;;
    esac
}

qga_pkg_purge() {
    local NAME
    NAME=$(qga_pkg_name)
    case "$(qga_pkg_manager)" in
        apt) DEBIAN_FRONTEND=noninteractive apt-get purge -y "$NAME" ;;
        rpm)
            if command -v dnf >/dev/null 2>&1; then dnf remove -y "$NAME"
            else yum remove -y "$NAME"
            fi ;;
        apk) apk del "$NAME" ;;
        opkg) opkg remove "$NAME" ;;
        pacman) pacman -Rns --noconfirm "$NAME" ;;
        *) return 1 ;;
    esac
}

qga_kill_leftovers() {
    local PID TRY
    for PID in $(qga_pids); do kill "$PID" 2>/dev/null || true; done
    for TRY in 1 2 3 4 5; do
        [ -z "$(qga_pids)" ] && return 0
        sleep 1
    done
    for PID in $(qga_pids); do kill -9 "$PID" 2>/dev/null || true; done
    sleep 1
    [ -z "$(qga_pids)" ]
}

# Package 用通配符覆盖 -hwe 等同功能的包；说明用 Explanation 行（旧版 apt 不认 # 注释），
# 并记下被卸载的包名供恢复时使用。
qga_write_apt_pin() {
    local NAME="$1" DIR TMP
    DIR=$(dirname "$QGA_APT_PIN_FILE")
    [ -d "$DIR" ] || return 0
    TMP=$(mktemp "$DIR/.vps-tools-qga.XXXXXX") || return 1
    printf '%s\n' \
        "Explanation: 由 VPS 开荒脚本写入，阻止 qemu-guest-agent 被重新安装。" \
        "Explanation: 在脚本「安全与诊断 - QEMU Guest Agent - 恢复」中会自动删除本文件。" \
        "Explanation: removed-package=${NAME}" \
        "Package: ${QGA_PKG}*" \
        "Pin: release *" \
        "Pin-Priority: -1" > "$TMP"
    chmod 644 "$TMP" && mv -f "$TMP" "$QGA_APT_PIN_FILE" || { rm -f "$TMP"; return 1; }
}

# 恢复时装回被卸载的那个包；记录缺失或不是已知包名时用默认包名。
qga_restore_pkg_name() {
    local SAVED NAME
    SAVED=$(sed -n 's/^Explanation: removed-package=//p' "$QGA_APT_PIN_FILE" 2>/dev/null | head -1)
    for NAME in $(qga_pkg_candidates); do
        [ "$NAME" = "$SAVED" ] && { echo "$NAME"; return 0; }
    done
    qga_pkg_name
}

qga_remove() {
    local BLOCKERS PLAN=() FAILED=0 NAME
    qga_detect
    NAME=$(qga_pkg_name)
    if ! qga_found; then
        info "未发现 QEMU Guest Agent，无需卸载"
        return 0
    fi
    echo ""
    warn "卸载后服务商面板的以下功能可能失效："
    echo -e "    ${DIM}重置密码 / 注入公钥、一致性快照与备份（fsfreeze）、面板显示内网 IP 与监控数据；${NC}"
    echo -e "    ${DIM}面板关机 / 重启可能超时失败或变为强制断电。重装系统、VNC 控制台不受影响。${NC}"
    echo -e "  ${DIM}卸载只阻止宿主机经代理操作系统；宿主机仍能直接读取磁盘与内存。${NC}"

    if [ -n "$QGA_VERSION" ]; then
        BLOCKERS=$(qga_removal_blockers)
        if [ -n "$BLOCKERS" ]; then
            error "卸载会连带删除其他软件包，已停止：$(printf '%s' "$BLOCKERS" | paste -sd' ' -)"
            audit_action "卸载 QEMU Guest Agent：存在依赖包" FAILED
            return 1
        fi
    fi

    [ -z "$QGA_PIDS" ] || PLAN+=("停止进程 qemu-ga（PID $QGA_PIDS）")
    [ "$QGA_SVC" = absent ] || [ "$QGA_SVC" = masked ] || PLAN+=("关闭 ${QGA_UNIT} 服务自启")
    [ -z "$QGA_VERSION" ] || PLAN+=("卸载软件包 ${NAME} ${QGA_VERSION}（含配置）")
    systemd_available && PLAN+=("屏蔽 ${QGA_UNIT}.service，防止通道出现时被自动拉起")
    [ "$(qga_pkg_manager)" != apt ] || PLAN+=("写入 ${QGA_APT_PIN_FILE}，阻止以后被重新安装")
    confirm_change_preview "卸载 QEMU Guest Agent" "${PLAN[@]}" || { warn "已取消"; return 0; }

    svc_stop "$QGA_UNIT" >/dev/null 2>&1 || true
    svc_disable "$QGA_UNIT" >/dev/null 2>&1 || true
    if [ -n "$(qga_pids)" ] && ! qga_kill_leftovers; then
        error "qemu-ga 进程无法结束"
        FAILED=1
    fi
    if [ -n "$QGA_VERSION" ]; then
        if qga_pkg_purge; then info "软件包已卸载"
        else error "软件包卸载失败"; FAILED=1
        fi
    fi
    if systemd_available; then
        systemctl mask "${QGA_UNIT}.service" >/dev/null 2>&1 || { warn "无法屏蔽 ${QGA_UNIT}.service"; FAILED=1; }
        svc_daemon_reload
    fi
    if [ "$(qga_pkg_manager)" = apt ]; then
        qga_write_apt_pin "$NAME" || { warn "无法写入 ${QGA_APT_PIN_FILE}"; FAILED=1; }
    fi

    qga_detect
    [ -z "$QGA_PIDS" ] || { error "仍有 qemu-ga 进程在运行：PID $QGA_PIDS"; FAILED=1; }
    [ -z "$QGA_VERSION" ] || { error "软件包仍然存在"; FAILED=1; }
    if [ -z "$QGA_VERSION" ] && [ -n "$QGA_BIN" ]; then
        warn "仍有非包管理器安装的程序：${QGA_BIN}（进程已停止，请确认来源后手动删除）"
    fi
    if [ "$FAILED" = 0 ]; then
        info "QEMU Guest Agent 已卸载并屏蔽 ✓"
        audit_action "卸载 QEMU Guest Agent" SUCCESS
    else
        audit_action "卸载 QEMU Guest Agent" FAILED
        return 1
    fi
}

qga_restore() {
    local NAME
    NAME=$(qga_restore_pkg_name)
    confirm_change_preview "恢复 QEMU Guest Agent" \
        "删除 ${QGA_APT_PIN_FILE}（如存在）" \
        "取消屏蔽 ${QGA_UNIT}.service" \
        "安装软件包 ${NAME} 并启动服务" || { warn "已取消"; return 0; }
    rm -f "$QGA_APT_PIN_FILE"
    if systemd_available; then
        systemctl unmask "${QGA_UNIT}.service" >/dev/null 2>&1 || true
        svc_daemon_reload
    fi
    if [ -z "$(qga_pkg_version || true)" ]; then
        local OK=0
        if [ "$(qga_pkg_manager)" = opkg ]; then
            opkg update >/dev/null 2>&1; opkg install "$NAME" && OK=1
        else
            pkg_install "$NAME" && OK=1
        fi
        [ "$OK" = 1 ] && [ -n "$(qga_pkg_version || true)" ] || {
            error "安装 ${NAME} 失败"
            audit_action "恢复 QEMU Guest Agent" FAILED
            return 1
        }
    fi
    svc_enable "$QGA_UNIT" >/dev/null 2>&1 || true
    if ! qga_channel_present; then
        warn "宿主机未配置 QGA 通道，服务不会运行；需在服务商面板开启 QEMU Guest Agent"
    elif svc_start "$QGA_UNIT" >/dev/null 2>&1 || svc_restart "$QGA_UNIT" >/dev/null 2>&1; then
        info "QEMU Guest Agent 已恢复并启动 ✓"
    else
        warn "已安装，但服务启动失败；可重启系统后再查看"
    fi
    audit_action "恢复 QEMU Guest Agent" SUCCESS
}

qga_menu() {
    while true; do
        print_header "QEMU Guest Agent 检测 / 卸载"
        qga_status_print
        echo ""
        ui_hint "QGA 让宿主机直接向本机发指令（面板重置密码、快照、关机都靠它）"
        echo ""
        menu_item "1" "卸载并阻止自动恢复" "$RED"
        menu_item "2" "重新安装 / 恢复" "$GREEN"
        menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
        menu_read CH '选择操作 [0-2]: ' || return 0
        case "$CH" in
            1) qga_remove ;;
            2) qga_restore ;;
            0) return ;;
            *) warn "无效选项"; sleep 1; continue ;;
        esac
        ui_pause
    done
}
