# ══════════════════════════════════════════════════════════
#  Linux 内核更新
# ══════════════════════════════════════════════════════════
# 通用内核使用发行版官方软件源，ophub stable 6.12 走独立的板卡升级流程。
#   Debian / Ubuntu  内核元包（跟随当前运行的内核系列），可切换到 backports / HWE 较新系列
#   RHEL 系          dnf / yum 的 kernel 软件包
#   Alpine           linux-virt / linux-lts
# 内核装坏了机器起不来，比锁死 SSH 更难救，所以：容器（共用宿主机内核）不处理；空间不够不安装；
# 装完核对内核文件、initramfs、模块目录和引导项，不完整就明确提示不要重启；
# 不删除正在运行的内核；重启必须输入 REBOOT。

KERNEL_BOOT_DIR="${KERNEL_BOOT_DIR:-/boot}"
KERNEL_MODULES_DIR="${KERNEL_MODULES_DIR:-/lib/modules}"
KERNEL_STATE_FILE="${KERNEL_STATE_FILE:-$VPS_DATA_DIR/kernel-update.state}"
KERNEL_BACKPORTS_LIST="${KERNEL_BACKPORTS_LIST:-/etc/apt/sources.list.d/vps-tools-backports.list}"
KERNEL_OS_RELEASE="${KERNEL_OS_RELEASE:-/etc/os-release}"
KERNEL_ARMBIAN_RELEASE="${KERNEL_ARMBIAN_RELEASE:-/etc/armbian-release}"
KERNEL_ARMBIAN_IMAGE_RELEASE="${KERNEL_ARMBIAN_IMAGE_RELEASE:-/etc/armbian-image-release}"
KERNEL_OPHUB_API_URL="https://api.github.com/repos/ophub/kernel/releases/tags/kernel_stable"
KERNEL_OPHUB_RELEASE=/etc/ophub-release
KERNEL_OPHUB_TOOL=/usr/sbin/armbian-update
KERNEL_OPHUB_BACKUP=/ddbr/backup
KERNEL_GRUB_DEFAULT_FILE="${KERNEL_GRUB_DEFAULT_FILE:-/etc/default/grub}"
KERNEL_BOOT_ID_FILE="${KERNEL_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}"
KERNEL_MEMINFO="${KERNEL_MEMINFO:-/proc/meminfo}"
KERNEL_PLAN=""
KERNEL_PLAN_REMOVE=""
KERNEL_SIM_ERROR=""

kernel_running_release() { uname -r; }

kernel_pkg_manager() {
    if command -v apt-get >/dev/null 2>&1 && command -v dpkg-query >/dev/null 2>&1; then echo apt
    elif command -v dnf >/dev/null 2>&1; then echo dnf
    elif command -v yum >/dev/null 2>&1; then echo yum
    elif command -v apk >/dev/null 2>&1; then echo apk
    elif command -v opkg >/dev/null 2>&1; then echo opkg
    elif command -v pacman >/dev/null 2>&1; then echo pacman
    else echo none
    fi
}

kernel_is_container() { reinstall_is_container; }

# Armbian and ophub kernels are maintained outside the Debian/Ubuntu kernel
# package streams. Installing a distribution kernel over them can break the
# board-specific boot setup, so refuse before refreshing package indexes.
kernel_is_armbian() {
    [ -e "$KERNEL_OPHUB_RELEASE" ] || [ -e "$KERNEL_ARMBIAN_RELEASE" ] || [ -e "$KERNEL_ARMBIAN_IMAGE_RELEASE" ] || \
        grep -Eiq '(^|[[:space:];])armbian([[:space:];]|$)' "$KERNEL_OS_RELEASE" 2>/dev/null || \
        grep -Eiq '(^|[-+])ophub([-.+]|$)' <(kernel_running_release) 2>/dev/null || \
        grep -Eiq '(^|[-+])armbian([-.+]|$)' <(kernel_running_release) 2>/dev/null
}

# Return the newest 6.12.x asset published in ophub/kernel's kernel_stable
# release.  Only an exact 6.12.N.tar.gz asset is accepted.  This keeps the
# check read-only and prevents selecting a different kernel family or a
# package archive with a similar name.
kernel_ophub_latest_612() {
    local JSON NAME VERSION LATEST=0
    command -v curl >/dev/null 2>&1 || return 1
    JSON=$(curl -q -fsSL --proto '=https' --connect-timeout 8 --max-time 20 \
        -H 'Accept: application/vnd.github+json' \
        -H 'User-Agent: VPS-Tools-ophub-check' "$KERNEL_OPHUB_API_URL" 2>/dev/null) || return 1
    while IFS= read -r NAME; do
        VERSION=${NAME#6.12.}
        VERSION=${VERSION%.tar.gz}
        [[ "$VERSION" =~ ^[1-9][0-9]{0,5}$ ]] || continue
        [ "$VERSION" -gt "$LATEST" ] && LATEST=$VERSION
    done < <(printf '%s' "$JSON" | grep -oE '"name"[[:space:]]*:[[:space:]]*"6\.12\.[0-9]+\.tar\.gz"' \
        | sed -E 's/.*"(6\.12\.[0-9]+\.tar\.gz)"/\1/')
    [ "$LATEST" -gt 0 ] || return 1
    echo "6.12.${LATEST}"
}

kernel_ophub_current_612() {
    local RUN VERSION
    RUN=$(kernel_running_release)
    VERSION=${RUN#6.12.}
    VERSION=${VERSION%%[-+]*}
    [[ "$RUN" =~ ^6\.12\.(0|[1-9][0-9]{0,5})-ophub$ ]] || return 1
    echo "6.12.${VERSION}"
}

# 只读取配置字段，不在当前 shell 中执行板卡配置。
kernel_ophub_field() {
    sed -n "s/^$1=//p" "$KERNEL_OPHUB_RELEASE" 2>/dev/null | tr -d "\"'"
}

# 上游工具优先使用工作目录里的本地安装包，且成功后直接 reboot。
# 在空目录运行本机工具的临时副本，只接受能明确去掉末尾重启的版本。
kernel_ophub_prepare() {
    [ -x "$KERNEL_OPHUB_TOOL" ] && [ -f "$KERNEL_OPHUB_TOOL" ] || return 1
    awk '
        NR == 1 && !/^#!\/bin\/bash/ {bad=1}
        /^[[:space:]]*#/ {print; next}
        count && !/^[[:space:]]*(fi)?[[:space:]]*$/ {bad=1}
        /^[[:space:]]*reboot[[:space:]]*$/ {count++; print "    exit 0"; next}
        /Kernel update completed successfully[.] Rebooting the system[.][.][.]"$/ && /^[[:space:]]*echo / {next}
        /(^|[^[:alnum:]_])(reboot|shutdown|poweroff|halt|telinit|kexec|init[[:space:]]+6)([^[:alnum:]_]|$)/ {bad=1}
        /(^|[[:space:]])backup_kernel[[:space:]]*$/ {backup=1}
        /^[[:space:]]*check_kernel[[:space:]]*$/ {check=1}
        {print}
        END {if (bad || count != 1 || !backup || !check) exit 1}
    ' "$KERNEL_OPHUB_TOOL" > "$1" && bash -n "$1"
}

kernel_ophub_boot_check() {
    local REL="$1" BOOT="$KERNEL_BOOT_DIR" IMAGE=zImage CFG DTB PLATFORM
    [ -s "$BOOT/vmlinuz-$REL" ] || echo "E:缺少内核文件 vmlinuz-$REL"
    [ -s "$KERNEL_MODULES_DIR/$REL/modules.dep" ] || echo "E:缺少 $REL 的模块依赖文件"
    PLATFORM=$(kernel_ophub_field PLATFORM)
    case "$PLATFORM" in
        amlogic) ;;
        rockchip|allwinner) IMAGE=Image ;;
        *) echo "E:无法确认板卡平台"; return 0 ;;
    esac
    cmp -s "$BOOT/$IMAGE" "$BOOT/vmlinuz-$REL" || echo "E:$IMAGE 未指向目标内核"
    if ! cmp -s "$BOOT/uInitrd" "$BOOT/uInitrd-$REL" && ! cmp -s "$BOOT/uInitrd" "$BOOT/initrd.img-$REL"; then
        echo "E:uInitrd 与目标内核不匹配"
    fi
    [ -s "$BOOT/uInitrd" ] || echo "E:缺少 uInitrd"
    CFG=$(kernel_ophub_field BOOT_CONF)
    case "$CFG" in
        extlinux.conf) CFG=extlinux/extlinux.conf ;;
        uEnv.txt|armbianEnv.txt|extlinux/extlinux.conf) ;;
        *) echo "E:无法确认板卡引导配置"; return 0 ;;
    esac
    DTB=$(kernel_ophub_field FDTFILE)
    if ! [[ "$DTB" =~ ^[[:alnum:]_.+-]+\.dtb$ ]] || ! grep -Fq -- "$DTB" "$BOOT/$CFG" 2>/dev/null ||
        [ ! -s "$BOOT/dtb/$PLATFORM/$DTB" ]; then
        echo "E:板卡设备树或引导配置不完整"
    fi
    return 0
}

kernel_ophub_install() (
    local CURRENT="$1" LATEST="$2" NEWREL="$2-ophub" WORK BACKUP CHECK
    exec 9<"$KERNEL_BOOT_DIR" || return 1
    flock -n 9 || { error "无法取得升级锁，请检查 flock 和其他升级任务"; return 1; }
    [ ! -e "$KERNEL_STATE_FILE" ] && [ ! -d "$KERNEL_MODULES_DIR/$NEWREL" ] || return 1
    BACKUP="$KERNEL_OPHUB_BACKUP/$CURRENT"
    WORK=$(mktemp -d /tmp/vps-ophub.XXXXXXXX) || return 1
    trap 'rm -f "$WORK/armbian-update"; rmdir "$WORK" 2>/dev/null || true' EXIT
    cd "$WORK" || return 1
    kernel_ophub_prepare "$WORK/armbian-update" || {
        error "本机 armbian-update 缺失或无法安全禁用自动重启，未执行升级"
        return 1
    }
    # 在调用前记录未验证状态，避免升级中断后仍从菜单发起重启。
    kernel_state_write "$NEWREL" "$CURRENT-ophub" unverified || { error "无法记录内核升级状态"; return 1; }
    if ! bash "$WORK/armbian-update" -u stable -k "$LATEST" -b yes -d deb -r ophub/kernel </dev/null; then
        error "armbian-update 升级失败"
        return 1
    fi
    [ -s "$BACKUP/boot-$CURRENT-ophub.tar.gz" ] && [ -s "$BACKUP/modules-$CURRENT-ophub.tar.gz" ] &&
        [ -s "$BACKUP/dtb-$(kernel_ophub_field PLATFORM)-$CURRENT-ophub.tar.gz" ] &&
        (cd "$BACKUP" && sha256sum -c sha256sums) || {
        error "未找到完整的旧内核备份 $BACKUP"; return 1
    }
    CHECK=$(kernel_boot_check "$NEWREL") || return 1
    [ -z "$CHECK" ] || { error "$CHECK"; return 1; }
    kernel_state_write "$NEWREL" "$CURRENT-ophub" || return 1
    info "新内核 $NEWREL 已安装，旧内核备份在 $BACKUP"
    ui_hint "请确认救援介质可用，再从菜单选择 4 并输入 REBOOT"
)

kernel_ophub_update() {
    local CURRENT LATEST TAGS REPO AVAIL DIR CHECK
    if kernel_is_container; then
        error "当前是容器，不能在容器内升级宿主机的 ophub 内核"
        return 1
    fi
    CURRENT=$(kernel_ophub_current_612) || { error "仅支持正在运行的 6.12.x-ophub 内核"; return 1; }
    info "正在查询 ophub/kernel 的 stable 6.12 最新版本..."
    LATEST=$(kernel_ophub_latest_612) || {
        error "无法查询 ophub/kernel 最新 6.12 版本，请检查 curl、网络和 GitHub API"
        return 1
    }
    info "当前运行 $CURRENT-ophub，stable 6.12 最新版本 $LATEST"
    if [ "$CURRENT" = "$LATEST" ]; then
        info "当前内核已是最新"
        return 0
    fi
    if [ "${CURRENT#6.12.}" -gt "${LATEST#6.12.}" ]; then
        warn "当前内核高于 stable 查询结果，不会降级"
        return 0
    fi
    [ -r "$KERNEL_OPHUB_RELEASE" ] || { error "缺少 /etc/ophub-release，仅显示查询结果"; return 1; }
    TAGS=$(kernel_ophub_field KERNEL_TAGS)
    [ -n "$TAGS" ] || TAGS=$(kernel_ophub_field KERNEL_BRANCH)
    REPO=$(kernel_ophub_field KERNEL_REPO)
    if [ "${TAGS#kernel_}" != stable ] || [ "${REPO#https://github.com/}" != ophub/kernel ]; then
        error "无法确认本机使用 ophub/kernel stable，已停止，避免覆盖专用内核"
        return 1
    fi
    if [ -e "$KERNEL_STATE_FILE" ] || [ -d "$KERNEL_MODULES_DIR/$LATEST-ophub" ]; then
        error "已有待核对的升级记录或目标内核，请先检查上次安装结果"
        return 1
    fi
    CHECK=$(kernel_boot_check "$CURRENT-ophub") || return 1
    [ -z "$CHECK" ] || { error "当前板卡引导文件无法核验，已停止升级。$CHECK"; return 1; }
    for DIR in / "$KERNEL_BOOT_DIR"; do
        AVAIL=$(kernel_fs_avail_kb "$DIR")
        [[ "$AVAIL" =~ ^[0-9]+$ ]] || { error "无法确认 $DIR 可用空间"; return 1; }
    done
    kernel_space_check 262144 1048576 || return 1
    kernel_low_memory_warn
    confirm_change_preview "安全升级 Armbian / ophub 内核" \
        "当前运行 $CURRENT-ophub → 目标 $LATEST-ophub（stable 6.12）" \
        "执行 armbian-update -u stable -k $LATEST -b yes -d deb -r ophub/kernel" \
        "由板卡工具备份旧内核并替换引导文件，请确认已准备好救援介质" \
        "使用关闭末尾自动重启的临时副本，升级后请从菜单手动重启" || { warn "已取消"; return 0; }
    if ! kernel_ophub_install "$CURRENT" "$LATEST"; then
        error "升级未完成或无法验证，请勿重启。请核对 /boot 和 $KERNEL_OPHUB_BACKUP 下的备份"
        audit_action "ophub 内核 $LATEST 升级" FAILED
        return 1
    fi
    audit_action "ophub 内核 $LATEST 升级" SUCCESS
}

kernel_os_field() {
    sed -n "s/^$1=//p" "$KERNEL_OS_RELEASE" 2>/dev/null | sed -n '1p' | tr -d "\"'"
}

# 内核系列 = 版本号里第一个不以数字开头的段及其后面的部分：
#   6.1.0-28-cloud-amd64 → cloud-amd64；6.12.38+deb13-amd64 → amd64；6.8.0-45-generic → generic
# RHEL 的 5.14.0-427.13.1.el9_4.x86_64 没有这样的段，返回 1。
kernel_flavour() {
    local REST="$1" PART
    while [ -n "$REST" ]; do
        PART=${REST%%-*}
        case "$PART" in [0-9]*) ;; *) echo "$REST"; return 0 ;; esac
        [ "$REST" != "$PART" ] || break
        REST=${REST#*-}
    done
    return 1
}

# 返回 0 表示可以在本机管理内核；否则说明原因。
kernel_guard() {
    if kernel_is_container; then
        error "当前是容器（LXC / OpenVZ / Docker），与宿主机共用内核，无法在机器内更新内核"
        ui_hint "需要新内核请联系服务商，或更换 KVM 机型"
        return 1
    fi
    if kernel_is_armbian; then
        error "检测到 Armbian / ophub 内核：$(kernel_running_release)"
        ui_hint "此内核由 Armbian 或 ophub 管理，不属于 Debian 官方内核软件包"
        ui_hint "请使用 armbian-config、armbian-update 或 ophub 的升级工具管理内核"
        return 1
    fi
    case "$(kernel_pkg_manager)" in
        apt|dnf|yum|apk) return 0 ;;
        opkg) error "OpenWrt 的内核随固件发布，不能单独更新；请用 sysupgrade 升级固件" ;;
        pacman) error "Arch 系不支持只升级内核（部分升级会破坏系统）；请执行 pacman -Syu 整体升级" ;;
        *) error "未识别到支持的包管理器" ;;
    esac
    return 1
}

# ── 引导文件与空间 ────────────────────────────────────────

# Alpine 的内核文件名不带版本号（vmlinuz-virt / initramfs-virt）。
kernel_image_path() {
    local REL="$1" F CANDIDATES=()
    CANDIDATES=("$KERNEL_BOOT_DIR/vmlinuz-$REL" "$KERNEL_BOOT_DIR/vmlinux-$REL")
    [ "$(kernel_pkg_manager)" != apk ] || CANDIDATES+=("$KERNEL_BOOT_DIR/vmlinuz-${REL##*-}")
    for F in "${CANDIDATES[@]}"; do
        [ -s "$F" ] && { echo "$F"; return 0; }
    done
    return 1
}

kernel_initrd_path() {
    local REL="$1" F CANDIDATES=()
    CANDIDATES=("$KERNEL_BOOT_DIR/initrd.img-$REL" "$KERNEL_BOOT_DIR/initramfs-$REL.img" "$KERNEL_BOOT_DIR/initrd-$REL")
    [ "$(kernel_pkg_manager)" != apk ] || CANDIDATES+=("$KERNEL_BOOT_DIR/initramfs-${REL##*-}")
    for F in "${CANDIDATES[@]}"; do
        [ -s "$F" ] && { echo "$F"; return 0; }
    done
    return 1
}

kernel_boot_configs() {
    local F
    for F in "$KERNEL_BOOT_DIR"/grub/grub.cfg "$KERNEL_BOOT_DIR"/grub2/grub.cfg "$KERNEL_BOOT_DIR"/efi/EFI/*/grub.cfg \
        "$KERNEL_BOOT_DIR"/loader/entries/*.conf "$KERNEL_BOOT_DIR"/efi/loader/entries/*.conf \
        "$KERNEL_BOOT_DIR"/extlinux/extlinux.conf "$KERNEL_BOOT_DIR"/extlinux.conf "$KERNEL_BOOT_DIR"/syslinux/syslinux.cfg; do
        [ -f "$F" ] && echo "$F"
    done
    return 0
}

# 后面的文件覆盖前面的，与 grub-mkconfig 读取 /etc/default/grub.d 的顺序一致。
kernel_grub_default() {
    local F VALUE="" LINE
    for F in "$KERNEL_GRUB_DEFAULT_FILE" "$KERNEL_GRUB_DEFAULT_FILE".d/*.cfg; do
        [ -f "$F" ] || continue
        LINE=$(sed -n 's/^[[:space:]]*GRUB_DEFAULT=//p' "$F" 2>/dev/null | tail -1)
        [ -z "$LINE" ] || VALUE=$LINE
    done
    VALUE=${VALUE#[\"\']}; VALUE=${VALUE%[\"\']}
    echo "$VALUE"
}

# 核对某个内核能否被引导。每行一条：E: 开头的是会导致无法开机的问题，W: 开头的是提醒。
kernel_boot_check() {
    local REL="$1" RUN IMG="" CFG HAVE_CFG=0 FOUND=0 DEF GRUB_DEF
    RUN=$(kernel_running_release)
    if [[ "$REL" == 6.12.*-ophub ]]; then
        kernel_ophub_boot_check "$REL"
        return
    fi
    IMG=$(kernel_image_path "$REL") || echo "E:缺少内核文件 ${KERNEL_BOOT_DIR}/vmlinuz-${REL}"
    if ! kernel_initrd_path "$REL" >/dev/null && kernel_initrd_path "$RUN" >/dev/null; then
        echo "E:缺少 initramfs（当前内核有，新内核的没有生成）"
    fi
    [ -d "$KERNEL_MODULES_DIR/$REL" ] || echo "E:缺少模块目录 ${KERNEL_MODULES_DIR}/${REL}"
    while IFS= read -r CFG; do
        [ -n "$CFG" ] || continue
        HAVE_CFG=1
        if grep -qF -e "$REL" "$CFG" 2>/dev/null; then FOUND=1; break; fi
        if [ -n "$IMG" ] && grep -qF -e "$(basename "$IMG")" "$CFG" 2>/dev/null; then FOUND=1; break; fi
    done < <(kernel_boot_configs)
    if [ "$HAVE_CFG" = 0 ]; then
        echo "W:没有找到 GRUB / extlinux 引导配置，无法确认重启后会进入新内核（可能由服务商在宿主机直接引导内核）"
    elif [ "$FOUND" = 0 ]; then
        echo "E:引导配置里没有新内核 ${REL} 的启动项"
    fi
    if command -v grubby >/dev/null 2>&1; then
        DEF=$(grubby --default-kernel 2>/dev/null || true)
        [ -z "$DEF" ] || [ -z "$IMG" ] || [ "$DEF" = "$IMG" ] || echo "W:默认引导的内核是 ${DEF}，不是新内核"
    else
        GRUB_DEF=$(kernel_grub_default)
        case "$GRUB_DEF" in ''|0) ;; *) echo "W:GRUB_DEFAULT=${GRUB_DEF}，默认启动项可能不是新内核" ;; esac
    fi
    return 0
}

kernel_fs_avail_kb() { df -Pk "$1" 2>/dev/null | awk 'NR == 2 {print $4}'; }
kernel_fs_id() { df -Pk "$1" 2>/dev/null | awk 'NR == 2 {print $1 "|" $NF}'; }

kernel_paths_kb() {
    local TOTAL
    TOTAL=$(du -sk "$@" 2>/dev/null | awk '{s += $1} END {print s + 0}')
    echo "${TOTAL:-0}"
}

# 新内核在 /boot 里大约要占多少：按当前内核的内核文件 + initramfs 估算，留 30% 余量。
kernel_boot_need_kb() {
    local RUN FILES=() F KB=0
    RUN=$(kernel_running_release)
    F=$(kernel_image_path "$RUN") && FILES+=("$F")
    F=$(kernel_initrd_path "$RUN") && FILES+=("$F")
    [ "${#FILES[@]}" -eq 0 ] || KB=$(kernel_paths_kb "${FILES[@]}")
    if [ "$KB" -gt 0 ]; then echo $((KB * 13 / 10 + 16384)); else echo 131072; fi
}

# 包管理器不报告体积时的估算：下载量、安装占用（KB）。
kernel_estimate_kb() {
    local KB=0 DIR
    DIR="$KERNEL_MODULES_DIR/$(kernel_running_release)"
    [ ! -d "$DIR" ] || KB=$(kernel_paths_kb "$DIR")
    if [ "$KB" -gt 0 ]; then echo "$((KB / 2)) $((KB * 11 / 10))"; else echo "102400 409600"; fi
}

# 参数：下载量、安装占用（KB）。空间不足时说明差多少并返回 1。
kernel_space_check() {
    local DL="${1:-0}" INST="${2:-0}" MARGIN=51200 BOOT_NEED ROOT_NEED ROOT_AVAIL BOOT_AVAIL
    BOOT_NEED=$(kernel_boot_need_kb)
    ROOT_AVAIL=$(kernel_fs_avail_kb /)
    BOOT_AVAIL=$(kernel_fs_avail_kb "$KERNEL_BOOT_DIR")
    case "$ROOT_AVAIL" in ''|*[!0-9]*) warn "无法读取磁盘可用空间，已跳过空间检查"; return 0 ;; esac
    case "$BOOT_AVAIL" in ''|*[!0-9]*) BOOT_AVAIL=$ROOT_AVAIL ;; esac
    if [ "$(kernel_fs_id "$KERNEL_BOOT_DIR")" = "$(kernel_fs_id /)" ]; then
        ROOT_NEED=$((DL + INST + BOOT_NEED + MARGIN))
    else
        ROOT_NEED=$((DL + INST + MARGIN))
        if [ "$BOOT_AVAIL" -lt "$BOOT_NEED" ]; then
            error "${KERNEL_BOOT_DIR} 分区空间不足：需要约 $((BOOT_NEED / 1024)) MB，可用 $((BOOT_AVAIL / 1024)) MB"
            ui_hint "/boot 写满会导致 initramfs 生成失败、新内核无法引导；请先清理旧内核"
            return 1
        fi
    fi
    if [ "$ROOT_AVAIL" -lt "$ROOT_NEED" ]; then
        error "磁盘空间不足：需要约 $((ROOT_NEED / 1024)) MB，可用 $((ROOT_AVAIL / 1024)) MB"
        ui_hint "请先清理旧内核或释放磁盘空间"
        return 1
    fi
    return 0
}

kernel_low_memory_warn() {
    local KB
    KB=$(awk '/^MemAvailable:|^SwapFree:/ {s += $2} END {print s + 0}' "$KERNEL_MEMINFO" 2>/dev/null)
    case "$KB" in ''|*[!0-9]*|0) return 0 ;; esac
    [ "$KB" -ge 262144 ] || warn "可用内存加 swap 只有 $((KB / 1024)) MB，生成 initramfs 时可能因内存不足失败；建议先在「Swap 管理」里添加 swap"
    return 0
}

# ── 已安装的内核 ──────────────────────────────────────────

# 本模块里读外部命令输出的管道一律把输入读完（不用 grep -q / head / awk exit）：
# 提前退出会让上游命令收到 SIGPIPE，在 pipefail 下被当成失败。
kernel_apt_pkg_installed() {
    [ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" = "install ok installed" ]
}

# 每行：内核版本 包名 包版本；按版本从旧到新。
kernel_apt_installed_kernels() {
    local PKG VER REL I J N TMP_VALUE
    local PKGS=() VERS=()
    while IFS=$'\t' read -r PKG VER; do
        [ -n "$PKG" ] || continue
        case "$PKG" in *-dbg) continue ;; esac
        PKGS+=("$PKG"); VERS+=("$VER")
    done < <(dpkg-query -W -f='${Status}\t${Package}\t${Version}\n' 'linux-image-[0-9]*' 'linux-image-unsigned-[0-9]*' 2>/dev/null \
        | awk -F'\t' '$1 == "install ok installed" {print $2 "\t" $3}')
    N=${#PKGS[@]}
    for ((I = 1; I < N; I++)); do
        for ((J = I; J > 0; J--)); do
            dpkg --compare-versions "${VERS[J]}" lt "${VERS[J-1]}" || break
            TMP_VALUE=${VERS[J]}; VERS[J]=${VERS[J-1]}; VERS[J-1]=$TMP_VALUE
            TMP_VALUE=${PKGS[J]}; PKGS[J]=${PKGS[J-1]}; PKGS[J-1]=$TMP_VALUE
        done
    done
    for ((I = 0; I < N; I++)); do
        REL=${PKGS[I]#linux-image-}; REL=${REL#unsigned-}
        printf '%s %s %s\n' "$REL" "${PKGS[I]}" "${VERS[I]}"
    done
    return 0
}

# 拥有内核文件的 rpm 包名：kernel-core（EL8+）、kernel（EL7）、kernel-uek-core、kernel-ml-core 等。
kernel_rpm_core() {
    local RUN NAME="" F
    RUN=$(kernel_running_release)
    for F in "$KERNEL_BOOT_DIR/vmlinuz-$RUN" "$KERNEL_MODULES_DIR/$RUN/vmlinuz"; do
        [ -e "$F" ] || continue
        NAME=$(rpm -qf --qf '%{NAME}\n' "$F" 2>/dev/null | sed -n '1p')
        case "$NAME" in kernel|kernel-*) break ;; *) NAME="" ;; esac
    done
    if [ -z "$NAME" ]; then
        if rpm -q kernel-core >/dev/null 2>&1; then NAME=kernel-core
        elif rpm -q kernel >/dev/null 2>&1; then NAME=kernel
        else return 1
        fi
    fi
    echo "$NAME"
}

kernel_rpm_installed_kernels() {
    local CORE
    CORE=$(kernel_rpm_core) || return 0
    rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH} %{NAME}-%{VERSION}-%{RELEASE}.%{ARCH} %{VERSION}-%{RELEASE}\n' "$CORE" 2>/dev/null \
        | grep -v 'is not installed' | sort -V
    return 0
}

# 同一系列里已安装的相关包名（kernel / kernel-core / kernel-modules ...）。
kernel_rpm_family_names() {
    local CORE="$1" BASE N
    BASE=${CORE%-core}
    for N in "$BASE" "$BASE-core" "$BASE-modules" "$BASE-modules-core" "$BASE-modules-extra"; do
        rpm -q "$N" >/dev/null 2>&1 && echo "$N"
    done
    return 0
}

kernel_apk_pkg() {
    local RUN P
    RUN=$(kernel_running_release)
    for P in "linux-${RUN##*-}" linux-virt linux-lts linux-stable linux-edge; do
        apk info -e "$P" >/dev/null 2>&1 && { echo "$P"; return 0; }
    done
    return 1
}

kernel_apk_pkg_version() {
    apk info -v 2>/dev/null | sed -n "s/^$1-\([0-9].*\)\$/\1/p" | sed -n '1p'
}

# Alpine 包版本 6.6.58-r0 对应的内核版本是 6.6.58-0-virt。
kernel_apk_release() {
    local VER="$1" PKG="$2"
    echo "${VER%-r*}-${VER##*-r}-${PKG#linux-}"
}

kernel_apk_installed_kernels() {
    local PKG VER
    PKG=$(kernel_apk_pkg) || return 0
    VER=$(kernel_apk_pkg_version "$PKG")
    [ -n "$VER" ] || return 0
    echo "$(kernel_apk_release "$VER" "$PKG") $PKG $VER"
}

kernel_installed_list() {
    case "$(kernel_pkg_manager)" in
        apt) kernel_apt_installed_kernels ;;
        dnf|yum) kernel_rpm_installed_kernels ;;
        apk) kernel_apk_installed_kernels ;;
    esac
    return 0
}

kernel_newest_installed() {
    kernel_installed_list | awk 'END {print $1}'
}

kernel_running_is_installed() {
    kernel_installed_list | awk -v r="$(kernel_running_release)" '$1 == r {found = 1} END {exit !found}'
}

# 已安装但还没启动到的新内核。Alpine 每个系列只留一个内核，装了新的旧的就不在列表里了。
kernel_pending_release() {
    local RUN NEWEST
    RUN=$(kernel_running_release)
    NEWEST=$(kernel_newest_installed)
    [ -n "$NEWEST" ] && [ "$NEWEST" != "$RUN" ] || return 0
    if [ "$(kernel_pkg_manager)" = apk ]; then
        [ "${NEWEST##*-}" = "${RUN##*-}" ] && echo "$NEWEST"
    elif kernel_running_is_installed; then
        echo "$NEWEST"
    fi
    return 0
}

# ── 状态记录与重启 ────────────────────────────────────────

kernel_state_write() {
    local DIR TMP_FILE
    DIR=$(dirname "$KERNEL_STATE_FILE")
    mkdir -p "$DIR" 2>/dev/null || return 1
    TMP_FILE=$(mktemp "$DIR/.kernel-state.XXXXXX") || return 1
    if printf 'expected=%s\nprevious=%s\nverification=%s\nboot_id=%s\ntime=%s\n' "$1" "$2" "${3:-verified}" \
        "$(cat "$KERNEL_BOOT_ID_FILE" 2>/dev/null)" "$(date '+%Y-%m-%d %H:%M:%S')" > "$TMP_FILE" \
        && mv -f "$TMP_FILE" "$KERNEL_STATE_FILE"; then
        return 0
    fi
    rm -f "$TMP_FILE"
    return 1
}

kernel_state_get() {
    sed -n "s/^$1=//p" "$KERNEL_STATE_FILE" 2>/dev/null | sed -n '1p'
}

# 上次安装的结果只报告一次：进了新内核，或者重启后仍是旧内核。
kernel_state_report() {
    local EXPECTED PREVIOUS SAVED_BOOT BOOT RUN
    [ -f "$KERNEL_STATE_FILE" ] || return 0
    EXPECTED=$(kernel_state_get expected)
    PREVIOUS=$(kernel_state_get previous)
    SAVED_BOOT=$(kernel_state_get boot_id)
    BOOT=$(cat "$KERNEL_BOOT_ID_FILE" 2>/dev/null)
    RUN=$(kernel_running_release)
    if [ "$(kernel_state_get verification)" = unverified ] && [ "$RUN" != "$EXPECTED" ]; then
        error "上次 ophub 升级未通过核验，请勿重启。请先核对板卡引导文件与备份"
        return 0
    fi
    [ -n "$EXPECTED" ] || { rm -f "$KERNEL_STATE_FILE"; return 0; }
    if [ "$RUN" = "$EXPECTED" ]; then
        info "已启动到新内核 ${EXPECTED} ✓"
        if [[ "$EXPECTED" == *-ophub ]]; then
            ui_hint "请核对板卡功能，旧内核备份目录为 $KERNEL_OPHUB_BACKUP"
        else
            [ -z "$PREVIOUS" ] || [ "$PREVIOUS" = "$EXPECTED" ] || ui_hint "上一个内核 ${PREVIOUS} 仍保留，确认运行正常后可在「清理旧内核」中删除"
        fi
        rm -f "$KERNEL_STATE_FILE"
    elif [ -n "$BOOT" ] && [ -n "$SAVED_BOOT" ] && [ "$BOOT" != "$SAVED_BOOT" ]; then
        warn "系统已重启，但仍在运行 ${RUN}，没有进入新内核 ${EXPECTED}"
        if [[ "$EXPECTED" == *-ophub ]]; then
            ui_hint "请检查板卡启动介质、引导配置与 $KERNEL_OPHUB_BACKUP 下的备份"
        else
            ui_hint "请检查引导默认项（GRUB_DEFAULT），或服务商是否在宿主机直接引导内核"
        fi
        rm -f "$KERNEL_STATE_FILE"
    else
        ui_hint "新内核 ${EXPECTED} 已安装，等待重启生效"
    fi
    echo ""
    return 0
}

kernel_reboot_prompt() {
    local CONFIRM RUN PENDING CHECK
    RUN=$(kernel_running_release)
    if [ "$(kernel_state_get verification)" = unverified ]; then
        error "上次 ophub 升级未通过核验，已阻止重启。请先核对引导文件与备份"
        return 1
    fi
    if kernel_is_armbian; then
        PENDING=$(kernel_state_get expected || true)
        if [[ "$PENDING" == *-ophub ]]; then
            CHECK=$(kernel_boot_check "$PENDING") || return 1
            [ -z "$CHECK" ] || { error "无法核验板卡引导文件，已阻止重启。$CHECK"; return 1; }
            warn "将切换到 $PENDING，请确认板卡救援介质可用"
        fi
        PENDING=""
    else
        PENDING=$(kernel_pending_release)
    fi
    echo ""
    if [ -n "$PENDING" ]; then
        warn "重启会断开 SSH，并切换到新内核 ${PENDING}；起不来时，需要到服务商面板的 VNC 控制台，在引导菜单里改用旧内核 ${RUN}"
    else
        warn "重启会断开 SSH"
    fi
    read -rp "$(ui_prompt '输入 REBOOT 立即重启（回车跳过，稍后自行重启）: ')" CONFIRM || return 0
    if [ "$CONFIRM" != REBOOT ]; then
        info "没有重启；之后执行 reboot 即可"
        return 0
    fi
    safety_resolve_pending || return 1
    audit_action "内核更新：用户确认重启系统" DANGER
    sync 2>/dev/null || true
    if reinstall_request_reboot; then
        info "重启请求已提交，SSH 即将断开"
        return 0
    fi
    audit_action "内核更新：重启请求失败" FAILED
    error "重启请求失败，请手动执行 reboot"
    return 1
}

# 安装成功后的收尾。参数：新内核版本、boot 检查里的提醒行。
kernel_finish_install() {
    local NEWREL="$1" WARNS="${2:-}" RUN LINE
    RUN=$(kernel_running_release)
    echo ""
    if [ "$NEWREL" = "$RUN" ]; then
        # 同一个版本号的软件包重新构建：uname -r 不变，重启前后无法靠版本号区分，不记录待核对状态。
        info "当前内核 ${RUN} 已原地升级（版本号不变），重启后运行新的构建"
        rm -f "$KERNEL_STATE_FILE"
    else
        info "新内核已安装：${NEWREL}（当前仍在运行 ${RUN}，重启后生效）"
        kernel_state_write "$NEWREL" "$RUN" || warn "无法记录本次更新状态"
    fi
    while IFS= read -r LINE; do
        [ -z "$LINE" ] || warn "${LINE#W:}"
    done <<< "$WARNS"
    audit_action "安装内核 ${NEWREL}" SUCCESS
    kernel_reboot_prompt
}

# 包管理器报错且新内核的文件一个都没落地（比如下载失败）：系统没有改动，不必按“装了一半”处理。
kernel_nothing_installed() {
    local REL="$1"
    ! kernel_image_path "$REL" >/dev/null && [ ! -d "$KERNEL_MODULES_DIR/$REL" ]
}

kernel_report_not_installed() {
    echo ""
    error "安装失败：新内核 $1 没有装上，引导配置没有改动（上方有包管理器的详细输出）"
    audit_action "安装内核 $1：安装失败" FAILED
}

# 参数：新内核版本、E: 行。
kernel_report_broken() {
    local NEWREL="$1" ERRS="${2:-}" LINE
    echo ""
    error "新内核 ${NEWREL} 没有安装完整，现在重启可能无法开机："
    while IFS= read -r LINE; do
        [ -z "$LINE" ] || echo -e "    ${RED}✗${NC} ${LINE#E:}"
    done <<< "$ERRS"
    ui_hint "常见原因：磁盘或 /boot 空间不足、内存不足、软件源中断"
    ui_hint "当前运行的内核 $(kernel_running_release) 没有改动；排除原因后可重新执行本功能"
    audit_action "安装内核 ${NEWREL}：安装不完整" FAILED
}

# ── Debian / Ubuntu ───────────────────────────────────────

kernel_apt_refresh() {
    info "正在刷新软件包索引..."
    LC_ALL=C apt-get update -qq -o DPkg::Lock::Timeout=60
}

kernel_apt_candidate() {
    LC_ALL=C apt-cache policy "$1" 2>/dev/null | awk '$1 == "Candidate:" && $2 != "(none)" && !found {print $2; found = 1} END {exit !found}'
}

# 元包依赖的带版本号的内核包名。
kernel_apt_meta_kernel() {
    dpkg-query -W -f='${Pre-Depends}, ${Depends}\n' "$1" 2>/dev/null \
        | grep -oE 'linux-image-(unsigned-)?[0-9][^ ,()|]*' | sed -n '1p'
}

# 已安装的内核元包（不带版本号的 linux-image-*）。
kernel_apt_meta_list() {
    dpkg-query -W -f='${Status}\t${Package}\n' 'linux-image-*' 2>/dev/null \
        | awk -F'\t' '$1 == "install ok installed" && $2 !~ /^linux-image-(unsigned-)?[0-9]/ {print $2}'
    return 0
}

# 所有已安装元包依赖的内核版本，每行一个。切到 HWE 后原来的元包还在，它依赖的内核不能当旧内核清掉。
kernel_apt_meta_releases() {
    local META DEP
    while IFS= read -r META; do
        [ -n "$META" ] || continue
        DEP=$(kernel_apt_meta_kernel "$META")
        [ -n "$DEP" ] || continue
        DEP=${DEP#linux-image-}
        echo "${DEP#unsigned-}"
    done < <(kernel_apt_meta_list)
    return 0
}

# 输出跟随当前运行内核的元包。已安装返回 0；没有安装时输出按内核系列推断的包名并返回 1；
# 无法判断内核系列返回 2。Ubuntu 的 linux-image-virtual 装的是 generic 内核，所以要看依赖而不是包名。
kernel_apt_tracked_meta() {
    local RUN FLAV META DEP VER BEST="" BEST_VER=""
    RUN=$(kernel_running_release)
    FLAV=$(kernel_flavour "$RUN") || return 2
    while IFS= read -r META; do
        [ -n "$META" ] || continue
        DEP=$(kernel_apt_meta_kernel "$META")
        [ -n "$DEP" ] || continue
        DEP=${DEP#linux-image-}; DEP=${DEP#unsigned-}
        [ "$(kernel_flavour "$DEP")" = "$FLAV" ] || continue
        VER=$(dpkg-query -W -f='${Version}' "$META" 2>/dev/null)
        if [ -z "$BEST" ] || dpkg --compare-versions "$VER" gt "$BEST_VER"; then
            BEST=$META; BEST_VER=$VER
        fi
    done < <(kernel_apt_meta_list)
    if [ -n "$BEST" ]; then
        echo "$BEST"
        return 0
    fi
    echo "linux-image-$FLAV"
    return 1
}

# 与内核元包成套的包：Ubuntu 的 linux-virtual 精确依赖同版本的 linux-image-virtual；
# 装了内核头文件元包的（DKMS 模块需要）也要一起升级。参数：现有元包、目标元包。
kernel_apt_companions() {
    local OLD="${1#linux-image-}" NEW="${2#linux-image-}" PREFIX
    for PREFIX in linux- linux-headers-; do
        kernel_apt_pkg_installed "${PREFIX}${OLD}" || continue
        kernel_apt_candidate "${PREFIX}${NEW}" >/dev/null || continue
        echo "${PREFIX}${NEW}"
    done
    return 0
}

# 模拟安装。KERNEL_PLAN 每行：包名 旧版本（新装为 -） 新版本；KERNEL_PLAN_REMOVE 是会被删除的包。
# 参数：目标发行版（可空）、包名...
kernel_apt_simulate() {
    local TARGET="$1" OUT ARGS=()
    shift
    [ -z "$TARGET" ] || ARGS=(-t "$TARGET")
    KERNEL_PLAN=""; KERNEL_PLAN_REMOVE=""; KERNEL_SIM_ERROR=""
    if ! OUT=$(LC_ALL=C apt-get -s ${ARGS[@]+"${ARGS[@]}"} install "$@" 2>&1); then
        KERNEL_SIM_ERROR=$OUT
        return 1
    fi
    KERNEL_PLAN=$(printf '%s\n' "$OUT" | awk '$1 == "Inst" {
        old = "-"; new = $3
        if ($3 ~ /^\[/) { old = $3; new = $4 }
        gsub(/[][()]/, "", old); gsub(/[][()]/, "", new)
        print $2, old, new }')
    KERNEL_PLAN_REMOVE=$(printf '%s\n' "$OUT" | awk '$1 == "Remv" || $1 == "Purg" {print $2}')
    return 0
}

# 输出：下载量 安装占用（KB）。
kernel_apt_plan_sizes() {
    local TARGET="$1" DL INST=0 PKG OLD NEW SIZE ARGS=()
    shift
    [ -z "$TARGET" ] || ARGS=(-t "$TARGET")
    DL=$(LC_ALL=C apt-get -qq --print-uris ${ARGS[@]+"${ARGS[@]}"} install "$@" 2>/dev/null \
        | awk '{s += $3} END {printf "%d\n", s / 1024}')
    while read -r PKG OLD NEW; do
        [ -n "$PKG" ] || continue
        SIZE=$(apt-cache show "${PKG}=${NEW}" 2>/dev/null | awk '/^Installed-Size:/ && !seen {print $2; seen = 1}')
        case "$SIZE" in ''|*[!0-9]*) SIZE=0 ;; esac
        INST=$((INST + SIZE))
    done <<< "$KERNEL_PLAN"
    echo "${DL:-0} $INST"
}

# 没装完整的新内核留在引导菜单里是隐患：下次重启会默认进它。移除后引导项回到原来的内核。
kernel_apt_remove_broken() {
    local PKG="$1" RUN OUT NAMES NAME ANSWER
    RUN=$(kernel_running_release)
    kernel_apt_pkg_installed "$PKG" || dpkg-query -W "$PKG" >/dev/null 2>&1 || return 0
    read -rp "$(ui_prompt "是否现在移除没装完整的 ${PKG}，让系统继续用当前内核引导？(y/N): ")" ANSWER || return 1
    grep -qiE '^y(es)?$' <<< "$ANSWER" || { warn "已保留。修复前请不要重启"; return 1; }
    if ! OUT=$(LC_ALL=C apt-get -s purge "$PKG" 2>&1); then
        error "apt 无法计算移除方案，请手动处理：apt-get purge ${PKG}"
        return 1
    fi
    NAMES=$(printf '%s\n' "$OUT" | awk '$1 == "Remv" || $1 == "Purg" {print $2}' | sort -u)
    while IFS= read -r NAME; do
        case "$NAME" in
            "linux-image-${RUN}"|"linux-image-unsigned-${RUN}")
                error "移除会连带删除正在运行的内核，已停止"; return 1 ;;
            linux-*|'') ;;
            *) error "移除会连带删除其他软件包（${NAME}），已停止；请手动处理"; return 1 ;;
        esac
    done <<< "$NAMES"
    echo -e "  ${DIM}将移除：$(printf '%s' "$NAMES" | paste -sd' ' -)${NC}"
    if DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 apt-get -y -o DPkg::Lock::Timeout=120 purge "$PKG"; then
        info "已移除 ${PKG}；内核元包也被一并移除，修复后重新执行「检查并更新内核」即可装回"
        audit_action "移除未装完整的内核包 ${PKG}" SUCCESS
        return 0
    fi
    error "移除失败，请手动处理：apt-get purge ${PKG}"
    audit_action "移除未装完整的内核包 ${PKG}" FAILED
    return 1
}

# 安装或升级内核元包。参数：目标发行版（可空）、预览标题、包名...（第一个是内核元包）
# 返回：0 已安装；1 开始安装前失败；2 没有需要安装的；3 用户取消；4 安装过程失败或新内核不完整。
kernel_apt_install() {
    local TARGET="$1" TITLE="$2" RUN NEWPKG NEWREL="" NEWVER="" DL INST COUNT OTHERS RC CHECK ERRS WARNS
    local PLAN=() ARGS=()
    shift 2
    RUN=$(kernel_running_release)
    [ -z "$TARGET" ] || ARGS=(-t "$TARGET")
    if ! kernel_apt_simulate "$TARGET" "$@"; then
        error "apt 无法计算安装方案："
        printf '%s\n' "$KERNEL_SIM_ERROR" | grep -E '^(E|W):' | sed -n '1,6p'
        return 1
    fi
    if [ -n "$KERNEL_PLAN_REMOVE" ]; then
        error "安装会连带删除其他软件包，已停止：$(printf '%s' "$KERNEL_PLAN_REMOVE" | paste -sd' ' -)"
        return 1
    fi
    [ -n "$KERNEL_PLAN" ] || return 2
    NEWPKG=$(printf '%s\n' "$KERNEL_PLAN" | awk '$1 ~ /^linux-image-(unsigned-)?[0-9]/ && $1 !~ /-dbg$/ {pkg = $1; ver = $3} END {print pkg, ver}')
    NEWVER=${NEWPKG#* }; NEWPKG=${NEWPKG%% *}
    if [ -n "$NEWPKG" ]; then
        NEWREL=${NEWPKG#linux-image-}; NEWREL=${NEWREL#unsigned-}
    fi

    read -r DL INST <<< "$(kernel_apt_plan_sizes "$TARGET" "$@")"
    kernel_space_check "${DL:-0}" "${INST:-0}" || return 1
    kernel_low_memory_warn
    kernel_image_path "$RUN" >/dev/null \
        || warn "当前运行的内核不在 ${KERNEL_BOOT_DIR} 里（可能由服务商在宿主机直接引导）：装了新内核，重启后也不一定生效"

    COUNT=$(printf '%s\n' "$KERNEL_PLAN" | grep -c .)
    OTHERS=$(printf '%s\n' "$KERNEL_PLAN" | awk -v p="$NEWPKG" '$1 != p {print $1}' | paste -sd' ' -)
    PLAN+=("当前运行：${RUN}")
    if [ -n "$NEWPKG" ] && [ "$NEWREL" = "$RUN" ]; then
        PLAN+=("原地升级当前内核：${NEWPKG}（${NEWVER}），内核版本号不变")
    elif [ -n "$NEWPKG" ]; then
        PLAN+=("安装内核：${NEWPKG}（${NEWVER}）")
    else
        PLAN+=("没有新的内核版本，只更新内核元包")
    fi
    [ -z "$OTHERS" ] || PLAN+=("同时安装 / 升级：${OTHERS}")
    [ -z "$TARGET" ] || PLAN+=("来源：${TARGET}")
    PLAN+=("共 ${COUNT} 个软件包，下载约 $((${DL:-0} / 1024)) MB，安装后占用约 $((${INST:-0} / 1024)) MB")
    if [ -n "$NEWPKG" ] && [ "$NEWREL" = "$RUN" ]; then
        PLAN+=("当前内核的文件会被替换；重启后生效")
    elif [ -n "$NEWPKG" ]; then
        PLAN+=("当前内核保留，新内核起不来时可在引导菜单里改回")
        PLAN+=("新内核在重启后生效")
    fi
    confirm_change_preview "$TITLE" "${PLAN[@]}" || { warn "已取消"; return 3; }

    DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 \
        apt-get -y -o DPkg::Lock::Timeout=120 ${ARGS[@]+"${ARGS[@]}"} install "$@"
    RC=$?
    if [ -z "$NEWREL" ]; then
        if [ "$RC" = 0 ]; then
            info "内核元包已更新（没有新的内核版本，无需重启）"
            audit_action "更新内核元包 $1" SUCCESS
            return 0
        fi
        error "软件包安装失败"
        audit_action "更新内核元包 $1" FAILED
        return 4
    fi
    if [ "$RC" != 0 ] && ! dpkg-query -W "$NEWPKG" >/dev/null 2>&1 && kernel_nothing_installed "$NEWREL"; then
        kernel_report_not_installed "$NEWREL"
        return 4
    fi
    CHECK=$(kernel_boot_check "$NEWREL")
    ERRS=$(printf '%s\n' "$CHECK" | grep '^E:' || true)
    WARNS=$(printf '%s\n' "$CHECK" | grep '^W:' || true)
    if [ "$RC" != 0 ] || ! kernel_apt_pkg_installed "$NEWPKG"; then
        ERRS=$(printf 'E:%s\n%s' "apt 安装 ${NEWPKG} 时报错（上方有详细输出）" "$ERRS")
    fi
    if [ -n "$ERRS" ]; then
        kernel_report_broken "$NEWREL" "$ERRS"
        kernel_apt_remove_broken "$NEWPKG" || true
        return 4
    fi
    kernel_finish_install "$NEWREL" "$WARNS"
    return 0
}

kernel_pending_notice() {
    local PENDING
    PENDING=$(kernel_pending_release)
    [ -n "$PENDING" ] || return 0
    warn "已安装的新内核 ${PENDING} 还没有生效（当前运行 $(kernel_running_release)），需要重启"
    kernel_reboot_prompt
}

kernel_update_apt() {
    local META META_RC NAMES=() NAME RC
    kernel_apt_refresh || { error "软件包索引刷新失败，已停止"; return 1; }
    META=$(kernel_apt_tracked_meta); META_RC=$?
    case "$META_RC" in
        0) ;;
        1)
            if ! kernel_apt_candidate "$META" >/dev/null; then
                error "当前运行的内核 $(kernel_running_release) 不是发行版内核元包管理的（第三方内核或服务商定制内核），本功能不处理"
                return 1
            fi
            warn "没有安装内核元包 ${META}：系统不会自动获得内核更新，下面会安装它"
            ;;
        *) error "无法从内核版本 $(kernel_running_release) 判断内核系列"; return 1 ;;
    esac
    NAMES=("$META")
    while IFS= read -r NAME; do
        [ -z "$NAME" ] || NAMES+=("$NAME")
    done < <(kernel_apt_companions "$META" "$META")
    kernel_apt_install "" "更新内核" "${NAMES[@]}"; RC=$?
    if [ "$RC" = 2 ]; then
        info "内核元包 ${META} 已是最新"
        kernel_pending_notice
        return 0
    fi
    [ "$RC" = 0 ] || [ "$RC" = 3 ]
}

# 每行：发行版 仓库地址（来自当前生效的软件源，兼容 sources.list 和 deb822）。
kernel_apt_index_releases() {
    LC_ALL=C apt-get indextargets 2>/dev/null | awk '
        /^Release:/ {rel = $2}
        /^Repo-URI:/ {uri = $2}
        /^$/ { if (rel != "") print rel, uri; rel = ""; uri = "" }
        END { if (rel != "") print rel, uri }' | sort -u
}

kernel_apt_release_enabled() {
    kernel_apt_index_releases | awk -v r="$1" '$1 == r {found = 1} END {exit !found}'
}

kernel_apt_mirror() {
    local URI
    URI=$(kernel_apt_index_releases | awk -v r="$1" '$1 == r && $2 !~ /security/ && !seen {print $2; seen = 1}')
    URI=${URI%/}
    echo "${URI:-http://deb.debian.org/debian}"
}

kernel_backports_source_remove() {
    rm -f "$KERNEL_BACKPORTS_LIST"
    LC_ALL=C apt-get update -qq >/dev/null 2>&1 || true
    info "已撤销刚才添加的 backports 软件源"
}

kernel_newer_debian() {
    local CODENAME TARGET META META_RC MIRROR ADDED=0 TMP_FILE NAMES=() NAME RC
    CODENAME=$(kernel_os_field VERSION_CODENAME)
    [ -n "$CODENAME" ] || { error "无法识别 Debian 版本代号（testing / sid 没有 backports）"; return 1; }
    TARGET="${CODENAME}-backports"
    META=$(kernel_apt_tracked_meta); META_RC=$?
    [ "$META_RC" != 2 ] || { error "无法从内核版本 $(kernel_running_release) 判断内核系列"; return 1; }

    if ! kernel_apt_release_enabled "$TARGET"; then
        MIRROR=$(kernel_apt_mirror "$CODENAME")
        confirm_change_preview "启用 Debian backports 软件源" \
            "写入 ${KERNEL_BACKPORTS_LIST}" \
            "deb ${MIRROR} ${TARGET} main" \
            "backports 里的软件包不会自动替换现有软件，只有指定安装的才会使用" || { warn "已取消"; return 0; }
        TMP_FILE=$(mktemp "$(dirname "$KERNEL_BACKPORTS_LIST")/.vps-tools-backports.XXXXXX") || { error "无法写入软件源目录"; return 1; }
        if ! printf '# 由 VPS 开荒脚本写入：内核更新 - 较新内核系列\ndeb %s %s main\n' "$MIRROR" "$TARGET" > "$TMP_FILE" \
            || ! chmod 644 "$TMP_FILE" || ! mv -f "$TMP_FILE" "$KERNEL_BACKPORTS_LIST"; then
            rm -f "$TMP_FILE"
            error "无法写入 ${KERNEL_BACKPORTS_LIST}"
            return 1
        fi
        ADDED=1
    fi
    if ! kernel_apt_refresh; then
        error "软件包索引刷新失败（${TARGET} 可能已经归档下线）"
        [ "$ADDED" = 0 ] || kernel_backports_source_remove
        return 1
    fi
    if ! LC_ALL=C apt-cache madison "$META" 2>/dev/null | grep -F -e "$TARGET" >/dev/null; then
        error "${TARGET} 里没有 ${META}"
        [ "$ADDED" = 0 ] || kernel_backports_source_remove
        return 1
    fi
    NAMES=("$META")
    while IFS= read -r NAME; do
        [ -z "$NAME" ] || NAMES+=("$NAME")
    done < <(kernel_apt_companions "$META" "$META")
    kernel_apt_install "$TARGET" "切换到 Debian backports 内核" "${NAMES[@]}"; RC=$?
    case "$RC" in
        0) ui_hint "以后「检查并更新内核」会继续跟随 backports 系列" ;;
        2) info "backports 里没有比当前更新的内核" ;;
    esac
    # 没有装上任何东西时不留下多余的软件源；安装中途失败的保留，修复时还要用。
    case "$RC" in 1|2|3) [ "$ADDED" = 0 ] || kernel_backports_source_remove ;; esac
    [ "$RC" = 0 ] || [ "$RC" = 2 ] || [ "$RC" = 3 ]
}

kernel_newer_ubuntu() {
    local VERSION_ID VERSION_TEXT META META_RC HWE NAMES=() NAME RC
    VERSION_ID=$(kernel_os_field VERSION_ID)
    VERSION_TEXT=$(kernel_os_field VERSION)
    case "$VERSION_TEXT" in
        *LTS*) ;;
        *) error "只有 Ubuntu LTS 版本提供 HWE 内核；当前是 ${VERSION_TEXT:-未知版本}"; return 1 ;;
    esac
    META=$(kernel_apt_tracked_meta); META_RC=$?
    [ "$META_RC" != 2 ] || { error "无法从内核版本 $(kernel_running_release) 判断内核系列"; return 1; }
    case "$META" in
        *-hwe-*)
            info "已经在 HWE 系列（${META}），用「检查并更新内核」即可获得更新"
            return 0 ;;
        linux-image-generic|linux-image-virtual) HWE="${META}-hwe-${VERSION_ID}" ;;
        *)
            error "内核系列 ${META} 没有对应的 HWE 版本（云厂商定制内核本身就是滚动更新的）"
            return 1 ;;
    esac
    kernel_apt_refresh || { error "软件包索引刷新失败，已停止"; return 1; }
    kernel_apt_candidate "$HWE" >/dev/null || { error "软件源里没有 ${HWE}"; return 1; }
    NAMES=("$HWE")
    while IFS= read -r NAME; do
        [ -z "$NAME" ] || NAMES+=("$NAME")
    done < <(kernel_apt_companions "$META" "$HWE")
    kernel_apt_install "" "切换到 Ubuntu HWE 内核" "${NAMES[@]}"; RC=$?
    case "$RC" in
        0) ui_hint "以后「检查并更新内核」会继续跟随 HWE 系列" ;;
        2) info "HWE 内核目前与当前内核相同，无需切换" ;;
    esac
    [ "$RC" = 0 ] || [ "$RC" = 2 ] || [ "$RC" = 3 ]
}

kernel_cleanup_apt() {
    local RUN LIST NEWEST HELD REL P OUT EXTRA="" KB=0 RC
    local RELS=() PKGS=() PLAN=() HELD_RELS=()
    RUN=$(kernel_running_release)
    LIST=$(kernel_apt_installed_kernels)
    NEWEST=$(printf '%s\n' "$LIST" | awk 'END {print $1}')
    if ! printf '%s\n' "$LIST" | awk -v r="$RUN" '$1 == r {found = 1} END {exit !found}'; then
        error "当前运行的内核 ${RUN} 不在已安装的内核包里，无法判断哪些可以安全删除，已停止"
        return 1
    fi
    HELD=$(kernel_apt_meta_releases)
    while read -r REL _; do
        [ -n "$REL" ] || continue
        [ "$REL" != "$RUN" ] && [ "$REL" != "$NEWEST" ] || continue
        if grep -qFx -e "$REL" <<< "$HELD"; then
            HELD_RELS+=("$REL")
            continue
        fi
        RELS+=("$REL")
        while IFS= read -r P; do
            [ -z "$P" ] || PKGS+=("$P")
        done < <(dpkg-query -W -f='${Status}\t${Package}\n' "linux-*-${REL}" 2>/dev/null \
            | awk -F'\t' '$1 == "install ok installed" {print $2}')
        KB=$((KB + $(kernel_paths_kb "$KERNEL_MODULES_DIR/$REL" "$KERNEL_BOOT_DIR"/*-"$REL")))
    done <<< "$LIST"
    if [ "${#PKGS[@]}" -eq 0 ]; then
        info "没有可清理的旧内核（正在运行的和最新的都会保留）"
        [ "${#HELD_RELS[@]}" -eq 0 ] || ui_hint "${HELD_RELS[*]} 由已安装的内核元包管理，不作为旧内核清理"
        return 0
    fi
    if ! OUT=$(LC_ALL=C apt-get -s purge "${PKGS[@]}" 2>&1); then
        error "apt 无法计算移除方案："
        printf '%s\n' "$OUT" | grep -E '^(E|W):' | sed -n '1,6p'
        return 1
    fi
    while IFS= read -r P; do
        [ -n "$P" ] || continue
        grep -qFx -e "$P" <<< "$(printf '%s\n' "${PKGS[@]}")" || EXTRA="${EXTRA} ${P}"
    done < <(printf '%s\n' "$OUT" | awk '$1 == "Remv" || $1 == "Purg" {print $2}' | sort -u)
    if [ -n "$EXTRA" ]; then
        error "清理会连带删除其他软件包，已停止：${EXTRA# }"
        return 1
    fi
    PLAN+=("保留：正在运行的 ${RUN}")
    [ "$NEWEST" = "$RUN" ] || PLAN+=("保留：最新安装的 ${NEWEST}（重启后生效）")
    [ "${#HELD_RELS[@]}" -eq 0 ] || PLAN+=("保留：由内核元包管理的 ${HELD_RELS[*]}")
    PLAN+=("删除内核：${RELS[*]}")
    PLAN+=("删除软件包：${PKGS[*]}")
    PLAN+=("预计释放约 $((KB / 1024)) MB")
    [ "$NEWEST" != "$RUN" ] || [ "${#HELD_RELS[@]}" -gt 0 ] || PLAN+=("清理后只剩当前内核，没有可回退的旧内核")
    confirm_change_preview "清理旧内核" "${PLAN[@]}" || { warn "已取消"; return 0; }
    DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 apt-get -y -o DPkg::Lock::Timeout=120 purge "${PKGS[@]}"
    RC=$?
    for P in "${PKGS[@]}"; do
        ! kernel_apt_pkg_installed "$P" || RC=1
    done
    if [ "$RC" = 0 ]; then
        info "旧内核已清理：${RELS[*]}"
        audit_action "清理旧内核 ${RELS[*]}" SUCCESS
        return 0
    fi
    error "清理没有全部完成，请查看上方输出"
    audit_action "清理旧内核 ${RELS[*]}" FAILED
    return 1
}

# ── RHEL 系 ───────────────────────────────────────────────

kernel_update_rpm() {
    local PM="$1" RUN CORE OUT RC NEWVR ARCH NEWREL DL INST CHECK ERRS WARNS N
    local NAMES=() PLAN=()
    RUN=$(kernel_running_release)
    CORE=$(kernel_rpm_core) || { error "没有找到已安装的内核软件包"; return 1; }
    while IFS= read -r N; do
        [ -z "$N" ] || NAMES+=("$N")
    done < <(kernel_rpm_family_names "$CORE")
    info "正在检查内核更新..."
    OUT=$(LC_ALL=C "$PM" -q check-update "${NAMES[@]}" 2>&1); RC=$?
    case "$RC" in
        0)
            info "内核 ${CORE} 已是最新"
            kernel_pending_notice
            return 0 ;;
        100) ;;
        *)
            error "检查更新失败："
            printf '%s\n' "$OUT" | sed -n '1,6p'
            return 1 ;;
    esac
    read -r ARCH NEWVR <<< "$(printf '%s\n' "$OUT" | awk -v p="$CORE" 'index($1, p ".") == 1 {
        if (!seen) { arch = $1; sub(/^.*\./, "", arch); print arch, $2; seen = 1 } }')"
    NEWVR=${NEWVR#*:}
    [ -n "$NEWVR" ] && [ -n "$ARCH" ] || { error "无法解析可用的内核版本"; return 1; }
    NEWREL="${NEWVR}.${ARCH}"

    read -r DL INST <<< "$(kernel_estimate_kb)"
    kernel_space_check "$DL" "$INST" || return 1
    kernel_low_memory_warn
    kernel_image_path "$RUN" >/dev/null \
        || warn "当前运行的内核不在 ${KERNEL_BOOT_DIR} 里（可能由服务商在宿主机直接引导）：装了新内核，重启后也不一定生效"
    PLAN+=("当前运行：${RUN}")
    PLAN+=("安装内核：${CORE} ${NEWVR}")
    PLAN+=("升级软件包：${NAMES[*]}")
    PLAN+=("当前内核保留，新内核起不来时可在引导菜单里改回")
    PLAN+=("新内核在重启后生效")
    confirm_change_preview "更新内核" "${PLAN[@]}" || { warn "已取消"; return 0; }

    "$PM" -y upgrade "${NAMES[@]}"; RC=$?
    if [ "$RC" != 0 ] && ! rpm -q "${CORE}-${NEWVR}" >/dev/null 2>&1 && kernel_nothing_installed "$NEWREL"; then
        kernel_report_not_installed "$NEWREL"
        return 1
    fi
    CHECK=$(kernel_boot_check "$NEWREL")
    ERRS=$(printf '%s\n' "$CHECK" | grep '^E:' || true)
    WARNS=$(printf '%s\n' "$CHECK" | grep '^W:' || true)
    if [ "$RC" != 0 ] || ! rpm -q "${CORE}-${NEWVR}" >/dev/null 2>&1; then
        ERRS=$(printf 'E:%s\n%s' "${PM} 安装 ${CORE}-${NEWVR} 时报错（上方有详细输出）" "$ERRS")
    fi
    if [ -n "$ERRS" ]; then
        kernel_report_broken "$NEWREL" "$ERRS"
        ui_hint "移除没装完整的内核：${PM} remove ${CORE}-${NEWVR}"
        return 1
    fi
    kernel_finish_install "$NEWREL" "$WARNS"
}

kernel_cleanup_rpm() {
    local PM="$1" RUN CORE LIST NEWEST REL N OUT KB=0 RC P
    local RELS=() PKGS=() PLAN=()
    RUN=$(kernel_running_release)
    CORE=$(kernel_rpm_core) || { error "没有找到已安装的内核软件包"; return 1; }
    LIST=$(kernel_rpm_installed_kernels)
    NEWEST=$(printf '%s\n' "$LIST" | awk 'END {print $1}')
    if ! printf '%s\n' "$LIST" | awk -v r="$RUN" '$1 == r {found = 1} END {exit !found}'; then
        error "当前运行的内核 ${RUN} 不在已安装的内核包里，无法判断哪些可以安全删除，已停止"
        return 1
    fi
    while read -r REL _; do
        [ -n "$REL" ] || continue
        [ "$REL" != "$RUN" ] && [ "$REL" != "$NEWEST" ] || continue
        RELS+=("$REL")
        while IFS= read -r N; do
            [ -n "$N" ] || continue
            ! rpm -q "${N}-${REL}" >/dev/null 2>&1 || PKGS+=("${N}-${REL}")
        done < <(kernel_rpm_family_names "$CORE")
        KB=$((KB + $(kernel_paths_kb "$KERNEL_MODULES_DIR/$REL" "$KERNEL_BOOT_DIR"/*"$REL"*)))
    done <<< "$LIST"
    if [ "${#PKGS[@]}" -eq 0 ]; then
        info "没有可清理的旧内核（正在运行的和最新的都会保留）"
        return 0
    fi
    if ! OUT=$(LC_ALL=C rpm -e --test "${PKGS[@]}" 2>&1); then
        error "有其他软件包依赖这些内核，已停止："
        printf '%s\n' "$OUT" | sed -n '1,6p'
        return 1
    fi
    PLAN+=("保留：正在运行的 ${RUN}")
    [ "$NEWEST" = "$RUN" ] || PLAN+=("保留：最新安装的 ${NEWEST}（重启后生效）")
    PLAN+=("删除内核：${RELS[*]}")
    PLAN+=("删除软件包：${PKGS[*]}")
    PLAN+=("预计释放约 $((KB / 1024)) MB")
    [ "$NEWEST" != "$RUN" ] || PLAN+=("清理后只剩当前内核，没有可回退的旧内核")
    confirm_change_preview "清理旧内核" "${PLAN[@]}" || { warn "已取消"; return 0; }
    "$PM" -y remove "${PKGS[@]}"; RC=$?
    for P in "${PKGS[@]}"; do
        ! rpm -q "$P" >/dev/null 2>&1 || RC=1
    done
    if [ "$RC" = 0 ]; then
        info "旧内核已清理：${RELS[*]}"
        audit_action "清理旧内核 ${RELS[*]}" SUCCESS
        return 0
    fi
    error "清理没有全部完成，请查看上方输出"
    audit_action "清理旧内核 ${RELS[*]}" FAILED
    return 1
}

# ── Alpine ────────────────────────────────────────────────

kernel_apk_diskless() {
    local TYPE
    TYPE=$(awk '$2 == "/" {t = $3} END {print t}' /proc/mounts 2>/dev/null)
    case "$TYPE" in tmpfs|ramfs|rootfs) return 0 ;; esac
    return 1
}

kernel_update_apk() {
    local RUN PKG OLDVER NEWVER NEWREL SIM OTHERS DL INST RC CHECK ERRS WARNS
    local PLAN=()
    RUN=$(kernel_running_release)
    PKG=$(kernel_apk_pkg) || { error "没有找到已安装的内核软件包（linux-virt / linux-lts）"; return 1; }
    if kernel_apk_diskless; then
        error "系统运行在内存盘（diskless 模式），内核在启动介质上；请按 Alpine 文档用 update-kernel 更新"
        return 1
    fi
    info "正在刷新软件包索引..."
    apk update >/dev/null || { error "软件包索引刷新失败，已停止"; return 1; }
    OLDVER=$(kernel_apk_pkg_version "$PKG")
    SIM=$(LC_ALL=C apk add --simulate --upgrade "$PKG" 2>&1) || { error "apk 无法计算升级方案："; printf '%s\n' "$SIM" | sed -n '1,6p'; return 1; }
    NEWVER=$(printf '%s\n' "$SIM" | sed -n "s/.*Upgrading ${PKG} (\([^ ]*\) -> \([^)]*\)).*/\2/p" | sed -n '1p')
    if [ -z "$NEWVER" ]; then
        info "内核 ${PKG} ${OLDVER} 已是最新"
        kernel_pending_notice
        return 0
    fi
    NEWREL=$(kernel_apk_release "$NEWVER" "$PKG")
    OTHERS=$(printf '%s\n' "$SIM" | sed -n 's/^([0-9]*\/[0-9]*) [A-Z][a-z]* \([^ ]*\) .*/\1/p' | grep -vFx -e "$PKG" | paste -sd' ' -)

    read -r DL INST <<< "$(kernel_estimate_kb)"
    kernel_space_check "$DL" "$INST" || return 1
    kernel_low_memory_warn
    PLAN+=("当前运行：${RUN}")
    PLAN+=("升级内核：${PKG} ${OLDVER} → ${NEWVER}")
    [ -z "$OTHERS" ] || PLAN+=("同时变更：${OTHERS}")
    PLAN+=("Alpine 每个内核系列只保留一个版本：升级后旧内核被替换，没有可回退的旧内核")
    PLAN+=("升级后到重启前，尚未加载的内核模块无法再加载（例如新开防火墙、WireGuard、BBR）")
    PLAN+=("新内核在重启后生效，建议升级后尽快重启")
    confirm_change_preview "更新内核" "${PLAN[@]}" || { warn "已取消"; return 0; }

    apk add --upgrade "$PKG"; RC=$?
    if [ "$RC" != 0 ] && [ "$(kernel_apk_pkg_version "$PKG")" = "$OLDVER" ]; then
        kernel_report_not_installed "$NEWREL"
        return 1
    fi
    CHECK=$(kernel_boot_check "$NEWREL")
    ERRS=$(printf '%s\n' "$CHECK" | grep '^E:' || true)
    WARNS=$(printf '%s\n' "$CHECK" | grep '^W:' || true)
    if [ "$RC" != 0 ] || [ "$(kernel_apk_pkg_version "$PKG")" != "$NEWVER" ]; then
        ERRS=$(printf 'E:%s\n%s' "apk 升级 ${PKG} 时报错（上方有详细输出）" "$ERRS")
    fi
    if [ -n "$ERRS" ]; then
        kernel_report_broken "$NEWREL" "$ERRS"
        ui_hint "修复后可执行 apk fix ${PKG} 重新生成内核文件"
        return 1
    fi
    kernel_finish_install "$NEWREL" "$WARNS"
}

# ── 入口 ──────────────────────────────────────────────────

kernel_update() {
    local PM
    kernel_guard || return 1
    PM=$(kernel_pkg_manager)
    case "$PM" in
        apt) kernel_update_apt ;;
        dnf|yum) kernel_update_rpm "$PM" ;;
        apk) kernel_update_apk ;;
    esac
}

kernel_newer_track() {
    kernel_guard || return 1
    if [ "$(kernel_pkg_manager)" != apt ]; then
        error "只有 Debian（backports）和 Ubuntu LTS（HWE）有官方的较新内核系列"
        ui_hint "RHEL 系的 ELRepo、各发行版的 XanMod 等属于第三方内核，本功能不集成"
        return 1
    fi
    case "$(kernel_os_field ID)" in
        debian) kernel_newer_debian ;;
        ubuntu) kernel_newer_ubuntu ;;
        *)
            error "只有 Debian（backports）和 Ubuntu LTS（HWE）有官方的较新内核系列；当前系统是 $(kernel_os_field ID)"
            return 1 ;;
    esac
}

kernel_cleanup() {
    local PM
    kernel_guard || return 1
    PM=$(kernel_pkg_manager)
    case "$PM" in
        apt) kernel_cleanup_apt ;;
        dnf|yum) kernel_cleanup_rpm "$PM" ;;
        apk) info "Alpine 每个内核系列只保留一个版本，没有旧内核需要清理" ;;
    esac
}

kernel_status_print() {
    local RUN PM LIST NEWEST REL PKG VER TAG PENDING META CAND INSTALLED AVAIL
    RUN=$(kernel_running_release)
    PM=$(kernel_pkg_manager)
    echo -e "  运行内核   : ${BOLD}${RUN}${NC}  ${DIM}$(uname -m)${NC}"
    if kernel_is_container; then
        echo -e "  环境       : ${YELLOW}容器（与宿主机共用内核，无法在机器内更新）${NC}"
        return 0
    fi
    if kernel_is_armbian; then
        echo -e "  内核来源   : ${YELLOW}Armbian / ophub（由板卡工具管理）${NC}"
        ui_hint "本工具不会安装或删除 Debian 内核包，避免覆盖板卡专用引导配置"
        case "$(kernel_ophub_current_612 2>/dev/null || true)" in
            6.12.*) ui_hint "菜单 5 可检查 ophub/kernel stable 的最新 6.12，并在确认后安全升级" ;;
            *) ui_hint "请使用板卡配套工具管理当前内核" ;;
        esac
        AVAIL=$(kernel_fs_avail_kb "$KERNEL_BOOT_DIR")
        case "$AVAIL" in ''|*[!0-9]*) ;; *) echo -e "  /boot 可用 : ${BOLD}$((AVAIL / 1024)) MB${NC}" ;; esac
        return 0
    fi
    case "$PM" in
        apt|dnf|yum|apk) ;;
        *) echo -e "  软件包管理 : ${YELLOW}${PM}（本功能不支持）${NC}"; return 0 ;;
    esac
    LIST=$(kernel_installed_list)
    if [ -z "$LIST" ]; then
        echo -e "  已安装内核 : ${YELLOW}没有发现内核软件包${NC}"
    else
        NEWEST=$(printf '%s\n' "$LIST" | awk 'END {print $1}')
        echo "  已安装内核 :"
        while read -r REL PKG VER; do
            [ -n "$REL" ] || continue
            TAG=""
            [ "$REL" != "$RUN" ] || TAG="运行中"
            [ "$REL" != "$NEWEST" ] || TAG="${TAG:+$TAG · }最新"
            echo -e "    ${BOLD}${REL}${NC}  ${DIM}${VER}${NC}${TAG:+  ${GREEN}${TAG}${NC}}"
        done <<< "$LIST"
        if [ "$PM" != apk ] && ! printf '%s\n' "$LIST" | awk -v r="$RUN" '$1 == r {found = 1} END {exit !found}'; then
            echo -e "  ${YELLOW}当前运行的内核不在已安装的内核包里（第三方内核，或由服务商在宿主机直接引导）${NC}"
        fi
    fi
    if [ "$PM" = apt ] && META=$(kernel_apt_tracked_meta); then
        INSTALLED=$(dpkg-query -W -f='${Version}' "$META" 2>/dev/null)
        CAND=$(kernel_apt_candidate "$META" || true)
        echo -e "  内核元包   : ${BOLD}${META}${NC}  ${DIM}${INSTALLED}${NC}"
        if [ -n "$CAND" ] && [ "$CAND" != "$INSTALLED" ]; then
            echo -e "  可用更新   : ${YELLOW}${CAND}${NC}  ${DIM}按本机已有的软件包索引${NC}"
        fi
    fi
    PENDING=$(kernel_pending_release)
    [ -z "$PENDING" ] || echo -e "  待重启     : ${YELLOW}已安装 ${PENDING}，重启后生效${NC}"
    AVAIL=$(kernel_fs_avail_kb "$KERNEL_BOOT_DIR")
    case "$AVAIL" in ''|*[!0-9]*) ;; *) echo -e "  /boot 可用 : ${BOLD}$((AVAIL / 1024)) MB${NC}" ;; esac
    return 0
}

# 系统安全体检用：装了新内核但没重启，安全修复就还没生效。
kernel_audit_line() {
    local PENDING
    kernel_is_container && return 0
    case "$(kernel_pkg_manager)" in apt|dnf|yum|apk) ;; *) return 0 ;; esac
    [ -n "$(kernel_installed_list)" ] || return 0
    PENDING=$(kernel_pending_release)
    if [ -n "$PENDING" ]; then
        warn "已安装新内核 ${PENDING}，尚未重启生效（当前运行 $(kernel_running_release)）"
        return 1
    fi
    info "没有等待重启生效的新内核"
    return 0
}

kernel_menu() {
    local CH MAX_CH
    while true; do
        print_header "Linux 内核更新"
        kernel_state_report
        kernel_status_print
        echo ""
        MAX_CH=0-4
        if kernel_is_armbian && ! kernel_is_container; then
            ui_hint "操作前请确认已准备好板卡救援介质"
            MAX_CH="0 / 4"
            menu_item "4" "重启系统" "$RED"
            if kernel_ophub_current_612 >/dev/null; then
                MAX_CH="0 / 4 / 5"
                menu_item "5" "检查并安全升级 ophub 6.12 内核" "$GREEN"
            fi
        else
            ui_hint "只使用发行版官方软件源。内核装坏会导致无法开机，操作前请确认服务商面板的 VNC 控制台可用"
            echo ""
            menu_item "1" "检查并更新内核" "$GREEN"
            menu_item "2" "切换到较新的内核系列  ${DIM}Debian backports / Ubuntu HWE${NC}" "$YELLOW"
            menu_item "3" "清理旧内核" "$YELLOW"
            menu_item "4" "重启系统" "$RED"
        fi
        menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
        menu_read CH "选择操作 [$MAX_CH]: " || return 0
        case "$CH" in
            1) kernel_update ;;
            2) kernel_newer_track ;;
            3) kernel_cleanup ;;
            4) kernel_reboot_prompt ;;
            5) kernel_ophub_update ;;
            0) return ;;
            *) warn "无效选项"; sleep 1; continue ;;
        esac
        ui_pause
    done
}
