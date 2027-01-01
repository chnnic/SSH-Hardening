# VPS 开荒脚本 V3.13.22

> **银趴火山帮** 出品 · SSH · BBR · DDNS · Caddy · Firewall · NFT 转发

一键式 VPS 初始化与管理工具，覆盖安全加固、网络调优、服务部署、端口转发全流程。支持 Debian / Ubuntu / CentOS / Alpine / OpenWrt 等主流系统。

> **运行依赖：** 脚本需 **bash** 运行（使用了数组 / `[[ ]]` / here-string 等特性）。Debian/Ubuntu/CentOS 默认自带；**Alpine 需 `apk add bash`，OpenWrt 需 `opkg install bash`**。脚本头部带解释器守卫：非 bash 环境会自动尝试切到 bash，缺失时给出清晰安装提示而非报一堆语法错。

---

## 快速开始

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/chnnic/SSH-Hardening/refs/heads/main/SSH-Hardening.sh)
```

### 离线安装包

适合不能访问 GitHub 的中国内地 VPS。以下下载与当前脚本一致的 **V3.13.22** 离线包。每次脚本版本更新都会一并构建、校验和发布对应离线包，并同步本节的下载链接。

**方式一：中国内地 VPS 通过加速链接直接下载**

在原始 GitHub 下载链接前加上 `https://gh-proxy.org/` 即可使用第三方加速下载。安装包和 SHA256 校验文件都使用相同前缀。以 root 用户登录 VPS 后执行：

```bash
cd /root
curl -fLO https://gh-proxy.org/https://github.com/chnnic/SSH-Hardening/releases/download/v3.13.22/vps-tools-offline-V3.13.22.tar.gz
curl -fLO https://gh-proxy.org/https://github.com/chnnic/SSH-Hardening/releases/download/v3.13.22/vps-tools-offline-V3.13.22.tar.gz.sha256
sha256sum -c vps-tools-offline-V3.13.22.tar.gz.sha256
```

也可以点击下载：[离线安装包（加速）](https://gh-proxy.org/https://github.com/chnnic/SSH-Hardening/releases/download/v3.13.22/vps-tools-offline-V3.13.22.tar.gz) · [SHA256 校验文件（加速）](https://gh-proxy.org/https://github.com/chnnic/SSH-Hardening/releases/download/v3.13.22/vps-tools-offline-V3.13.22.tar.gz.sha256)。

> 加速服务由第三方提供，可用性取决于当地网络；若不可用，请使用下方直连下载后上传的方式。SHA256 用于完整性核验；包和校验文件都来自同一镜像时，不能独立证明来源可信，安全要求较高时应从 GitHub 或其他可信渠道另行获取校验值。校验失败时不要继续安装。

**方式二：GitHub 直连下载后上传**

先在一台可以访问 GitHub 的电脑或跳板机下载：

```bash
curl -fLO https://github.com/chnnic/SSH-Hardening/releases/download/v3.13.22/vps-tools-offline-V3.13.22.tar.gz
curl -fLO https://github.com/chnnic/SSH-Hardening/releases/download/v3.13.22/vps-tools-offline-V3.13.22.tar.gz.sha256
sha256sum -c vps-tools-offline-V3.13.22.tar.gz.sha256
```

再通过 `scp`、SFTP 或 WinSCP 将两个文件传到 VPS。Linux/macOS 示例：

```bash
scp vps-tools-offline-V3.13.22.tar.gz* root@你的VPS地址:/root/
```

方式一直接下载或方式二上传完成后，确认两个文件都在 VPS 的 `/root` 目录，登录 VPS 后离线安装：

```bash
cd /root
sha256sum -c vps-tools-offline-V3.13.22.tar.gz.sha256
tar -xzf vps-tools-offline-V3.13.22.tar.gz
cd vps-tools-offline-V3.13.22
bash install.sh
v
```

安装阶段不会访问网络。安装包包含完整脚本、内部 SHA256 和独立安装器；不会覆盖其他程序已经占用的 `v` / `V` 命令。安装第三方软件、DDNS、自更新等功能仍需要相应网络连接。

已安装脚本也可在「脚本管理 → 从离线包安装」中直接选择上述 `.tar.gz`，无需先解压。菜单同时兼容旧版平铺包；归档必须含主脚本及其 SHA256，安装前检查语法、版本标记与校验和，拒绝链接或异常路径。替换采用同目录临时文件和原子重命名，失败保留原脚本；已有版本备份到 `/var/lib/vps-tools/versions`。裸 `.sh` 也会检查语法和版本，但没有附带校验和，应自行确认来源可信。安装后退出并重新运行 `v` 加载新版本。

首页更新提示以当前运行的 `APP_VERSION` 为准，按数字分段比较版本；即使断网或后台检查尚未完成，也不会把相同或更旧的缓存版本显示为新版本。新版本使用 `/var/lib/vps-tools/update/latest-version` 缓存，不再读取旧的 `/tmp/.vps_new_version`。

开发者也可以从仓库源码自行构建同样的安装包：

```bash
./build-offline-package.sh
```

## 命令行合集

所有入口都可以直接从 GitHub 调用，也可以在安装到本地后用 `v --命令` 调用。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/chnnic/SSH-Hardening/refs/heads/main/SSH-Hardening.sh) --help
```

| 命令 | 功能 |
|------|------|
| `--ssh-menu` | SSH 工具集 |
| `--fail2ban-menu` | Fail2ban 管理 |
| `--bbr-menu` | BBR TCP 调优 |
| `--firewall-menu` | 防火墙管理 |
| `--dns-menu` | DNS 优化 |
| `--dns-check [公开域名]` | 只读检测 DNS 劫持迹象，并给出防护建议 |
| `--ddns-menu` | DDNS 菜单（Cloudflare / 华为云 DNS） |
| `--ddns-install` | 安装 / 配置 DDNS |
| `--ddns-run` | 立即更新 DDNS |
| `--ddns-status` | 查看 DDNS 状态 |
| `--ddns-log` | 查看 DDNS 日志 |
| `--ddns-link` | 用当前 IPv4 / IPv6 DDNS 域名替换代理分享链接地址 |
| `--mirror-menu` | 系统换源 |
| `--ip-menu` | IPv4 / IPv6 配置 |
| `--caddy-menu` | Caddy 管理 |
| `--nft-menu` | NFT 转发 |
| `--time-menu` | 时间与时区 |
| `--swap-menu` | Swap 管理 |
| `--system-toolbox-menu` | 安全与诊断 |
| `--stun-test` | STUN、多端口 UDP 与 NAT 类型检测 |
| `--qga-menu` | QEMU Guest Agent 检测 / 卸载 |
| `--kernel-menu` | Linux 内核更新 |
| `--hostname-menu` | 修改系统 hostname |
| `--docker-menu` | Docker 管理 |
| `--software-menu` | 软件与重装 |
| `--self-manage-menu` | 脚本管理 |
| `--monitor-home` | 监控告警中心 |
| `--monitor-config` | 监控告警配置 |
| `--config-backup-menu` | 配置备份 |
| `--config-transfer-menu` | 配置迁移 |
| `--rollback-center-menu` | 回滚中心 |
| `--monitor-alert` | 监控告警定时任务入口 |
| `--nft-refresh-ddns` | NFT DDNS 刷新内部入口 |

**安装到本地后用快捷键 `v` / `V` 呼出：**

进入脚本 → `m) 脚本管理` → `1) 安装脚本 + 设置快捷键`

之后任意终端输入 `v` 即可启动。快捷键基于 `/usr/local/bin/` 软链接，不会污染 alias，与其他脚本（如 `volss`）完全隔离。

---

## 主界面

```
██╗███╗   ███╗██████╗  █████╗ ██████╗ ████████╗     ██████╗ ██████╗ ███████╗
██║████╗ ████║██╔══██╗██╔══██╗██╔══██╗╚══██╔══╝    ██╔═══██╗██╔══██╗██╔════╝
██║██╔████╔██║██████╔╝███████║██████╔╝   ██║       ██║   ██║██████╔╝███████╗
██║██║╚██╔╝██║██╔═══╝ ██╔══██║██╔══██╗   ██║       ██║   ██║██╔═══╝ ╚════██║
██║██║ ╚═╝ ██║██║     ██║  ██║██║  ██║   ██║       ╚██████╔╝██║     ███████║
╚═╝╚═╝     ╚═╝╚═╝     ╚═╝  ╚═╝╚═╝  ╚═╝   ╚═╝        ╚═════╝ ╚═╝     ╚══════╝

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  VPS TOOLS  ·  V3.12.1
  VPS 开荒脚本 · 银趴火山帮
────────────────────────────────────────────────────────────────
  SSH · BBR · DDNS · Caddy · Firewall · NFT · Monitor

  ◆ 系统概览
  ● SSH  22 · 1 公钥          ● 认证  仅密钥
  ● BBR  bbr · 无限速        ● Fail2ban  运行中
  ● 防火墙  ufw active       ● Caddy  运行中
  ● DDNS  运行中             ● Docker  运行中
  ● 时间  16:30:00

  ◆ 安全与网络
    1  SSH 工具集              2  Fail2ban 管理
    3  BBR TCP 调优            4  防火墙管理
    5  DNS 优化                6  DDNS

  ◆ 系统与服务
    7  系统换源                8  IPv4 / IPv6
    9  Caddy 管理              n  NFT 转发
    t  时间与时区              s  Swap 管理
    h  安全与诊断              a  软件与重装
    d  Docker 管理             m  脚本管理
    g  监控告警中心            k  内核更新
    0  退出脚本                00  退出脚本
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
```

---

## 功能详解

菜单导航：各级子菜单统一 `0` 返回上一级、`00` 退出整个脚本；主菜单没有上一级，`0` 和 `00` 都退出。密码、端口、阈值等普通数据输入不使用菜单导航规则。返回时不再额外要求按 Enter；结果页也支持 `0` 返回、`00` 退出。

主界面按 UTF-8 终端单元计算中英文宽度，无需 Python。宽屏固定双列起点；窄屏或一对内容放不下时自动分行，避免右列错位。

### 1. SSH 工具集

| 功能 | 说明 |
|------|------|
| 查看已有公钥 | 列出所有已授权公钥（支持 ed25519/rsa/ecdsa/sk-ssh/sk-ecdsa/dss） |
| 添加公钥 | 粘贴公钥添加，自动去重 |
| 删除公钥 | 按编号删除，匹配公钥主体不受备注/末尾空格影响 |
| 生成密钥对 | Ed25519 或 RSA-4096，可直接加入服务器（去重） |
| 设置登录方式 | 仅密钥 / 密码+密钥 / 仅密码 |
| 修改 SSH 端口 | 自动备份、语法验证、防火墙同步放行 |

**root 用户固定使用 `/root/.ssh/authorized_keys`**，兼容系统预装公钥。

「仅密钥」同时关闭普通密码和 keyboard-interactive 认证（通过兼容指令 `ChallengeResponseAuthentication no`），保留 PAM 的账户及会话功能。升级脚本本身不会改写现有 SSH 策略；已有安装需重新选择一次「仅密钥」才会应用该设置。

---

### 2. Fail2ban 管理

自动封禁 SSH 暴力破解 IP。安装时自动检测 backend，支持 `python3-systemd` / `rsyslog` / `auto` 多种方式。

| 功能 | 说明 |
|------|------|
| 查看封禁 IP | 当前所有被封禁的 IP |
| 手动解封 | 立即解封指定 IP |
| 实时日志 | 彩色显示（UTF-8 兼容） |
| 基础参数配置 | bantime / findtime / maxretry / 监控端口 |
| 编辑配置 | 自动选择编辑器（nano → vi → vim） |
| 安装 / 更新 / 卸载 | 一键操作 |

**快速预设：**

| 预设 | bantime | findtime | maxretry |
|------|---------|----------|----------|
| 严格 | 1 天 | 10 分钟 | 3 |
| 标准 | 1 小时 | 10 分钟 | 5 |
| 宽松 | 30 分钟 | 5 分钟 | 10 |
| 永久 | 永久 | 10 分钟 | 3 |

---

### 3. BBR TCP 调优

**智能向导（推荐）** — 自动检测内存推荐预设：

| 内存 | 推荐 |
|------|------|
| < 768 MB | `latency` 低延迟 |
| < 4 GB | `balanced` 均衡 |
| ≥ 4 GB | `throughput` 高吞吐 |

**三种预设：**

| 预设 | 估算依据 | 缓冲区（≥1GB 内存） | 适用 |
|------|----------|--------|------|
| `latency` | 500Mbps / 100ms | 16 MB | SSH / 游戏 / 远程桌面 |
| `balanced` | 1Gbps / 150ms | 40 MB | 网页 / 代理 / 日常 |
| `throughput` | 2.5Gbps / 200ms | 128 MB（需 ≥2GB 内存） | 大带宽 / 跨洋 |
| 中转 `relay` | 1Gbps / 150ms | 40 MB | 双向转发 / 大并发 |
| 落地 `landing` | 1Gbps / 250ms | 64 MB | 跨境上行 |
| 线路落地 `line_landing` | 1Gbps / 60ms | 16 MB | CN2 / IPLC / 低延迟 |

缓冲区 = min(2 × BDP, 物理内存 / 16)，按 4MB 向上取整、下限 8MB。`tcp_rmem/wmem` 的上限对每条连接分别生效，因此按内存 1/16 封顶，而不是按内存放大。

**自动配置（BDP 三维计算）：**
- 内存：512MB / 1G / 2G / 4G / 8G / 16G+
- 延迟：100ms 以内 / 100-200ms / 200ms 以上
- 带宽：100M / 200M / 500M / 1G / 2G / 5G / 10G

**手动配置（两步式：选用途 → 选缓冲）：** 12 / 16 / 20 / **32** / 40 / 64 / 128 / 256 / 512 / 1024 MB 共 10 档（新增 32MB 为 1G 跨境甜点区）

**安全保护：**
- 自动配置与智能预设的每连接缓冲上限为实际物理内存的 1/16；手动配置超过该值时二次确认
- 自动配置误选高内存档位时按实际物理内存计算，例如 512MB 机器选择 16GB 仍按 512MB 限制
- TCP 每连接初始/默认缓冲保持内核保守值（接收 4KB/128KB、发送 4KB/16KB），仅提高自动扩展上限
- `tcp_mem`、`min_free_kbytes`、`tcp_adv_win_scale` 及高风险全局连接参数交还内核管理；升级时恢复首次调优前基线
- 无 sysctl 写入权限（无特权容器）自动检测并提示
- 内核 BBR 支持检测（kernel ≥ 4.9）
- 首次调优保存运行参数基线，每次应用保存运行快照；失败时自动回滚
- 切换预设时检测上一场景遗留的转发/conntrack 参数，并恢复到首次调优前基线（`ip_forward` 单独警告）
- 中转/落地场景默认不修改内核转发；仅在用户确认路由/NAT 用途后启用，并同时设置默认与当前出口 `accept_ra=2`
- 所有待应用参数逐项写入、回读并在提交前整体复核；支持的参数写入失败、值不一致或持久化失败时回滚本次修改
- 内核不存在的非核心参数注释跳过；明确选择的 TCP 增强参数以及 BBR/`fq` 不允许静默跳过。权限不足与不支持分别报告
- 运行应用和持久化文件均先设置 `accept_ra=2`，再开启 IPv6 转发，避免清掉出口的 RA 默认路由；支持接口名含点号（如 `eth0.100`）
- 转发事务的回滚快照覆盖 default/各接口的 forwarding、受影响的 IPv4 redirects、IPv6 force_forwarding 与 RA；恢复按依赖顺序执行并最终整体回读，独立 TCP 开关不会扩大写入范围
- 同一配置文件通过 `flock` 内核锁防止同时写入，缺少时安装 `util-linux`；INT/TERM/HUP 中断触发回滚，回滚失败时保留快照。SIGKILL/断电仍不保证参数自动恢复，但锁会随进程退出/重启释放；锁文件保留不表示正在运行，不能删除正在使用的锁文件
- 从 V3.12.6 升级若遇到遗留的 `.lock` **目录**，脚本会明确提示：确认旧进程已结束后，手动 `rmdir /etc/sysctl.d/99-vps-bbr.conf.lock` 再重试；不会擅自删除无法辨认所有者的旧锁
- 旧内核参数或已消失接口的恢复项会提示后跳过；仍然存在的恢复项若无权限则失败回滚。预设生成使用一致的配置快照，提交时发现其他操作已更改配置会取消并提示重试

**BBR 诊断与对比（菜单 `8`）**

- 同时查看默认 qdisc 和 `tc -s qdisc` 显示的实际网卡队列；现代内核在其他队列下可使用 TCP 内部 pacing
- 比较已保存与运行参数；按文件名优先级过滤被屏蔽的 sysctl 文件，列出重复/不同值的来源及行号（包括简单通配符线索），不修改其他配置
- 显示 TCP 重传、SYN 重传、超时、监听队列溢出及 softnet 丢包/预算耗尽累计计数。计数不是本次调优的增量，也不能单凭累计值归因于 BBR
- 进入诊断只读取状态。检查时间戳、SACK、DSACK、窗口缩放、接收缓冲自动调整（建议均为 `1`）、`tcp_no_metrics_save`（`0`）和 `tcp_reordering`（`3`）。自定义值可能有意设置，请先核对用途。
- `1` 预览差异并确认，只接管可读且偏离建议的基础项。`2` 预览并恢复这些项的首次基线，退出管理。缺少基线时拒绝猜测。切换预设保留已确认的选择。
- `3` 记录调优前 60 秒，返回调优后再进入 `8 → 4`，在相近负载下采样 60 秒并左右对照。重选 `3` 会替换前一次记录，退出脚本即清空。采样不主动发流量。
- 对比 TCP 重传段数与发出段数之比、SYN 重传、超时、接收队列丢包、轮询预算耗尽、监听溢出和丢弃、主动与被动 TFO 成功率估算、conntrack 占用和可用内存变化。缺失、计数回退或分母为零显示 `--`。TCP 与 conntrack 取自当前网络命名空间，softnet 和内存可能反映宿主机负载。重传比例不能直接当作链路丢包率。

**可选参数**

- TCP 增强 `5` 可单独开启或关闭空闲后慢启动，或恢复首次基线。默认跟随系统，`4` 一键推荐不改此项。关闭可能增大空闲后突发流量。
- 智能向导和手动配置的代理场景保留 `net.core.netdev_max_backlog=16384` 默认值。落地机可试用 `8192`，线路落地机可试用 `4096`，中转机仍用 `16384`。每次应用落地场景时选择，回车使用常规档。较小的队列可能增加突发丢包，建议对比实测。监听和 SYN 队列上限仍为 `8192`。

**TCP 增强（BBR 菜单 → `9`）：**
- TFO、ECN + fallback、MTU 黑洞探测分别提供启用、关闭、恢复首次基线并退出管理
- `4` 一键推荐：同时设置 TFO=`3`、ECN=`1` + fallback=`1`、MTU=`1`；先列出每项当前值与目标值再确认，三项在同一事务内写入，任一参数不支持或写入失败都整体回滚
- 预设默认只管理 MTU（`1`，按需探测）；TFO 与 ECN 默认保留系统策略，需在本菜单明确启用后才写入。ECN 启用时同时设置 `tcp_ecn=1`、`tcp_ecn_fallback=1`，缺少任一参数则整次取消
- 独立开关只修改所选参数；增强偏好与 sysctl 写在同一文件，切换自动/手动/场景预设后仍然保留
- 恢复原值后写入退出管理标记，后续预设不会重新启用该项；旧安装若缺少真实基线则拒绝猜测原值
- 界面显示当前值及中文开关状态、推荐值、保存值和首次基线；操作项也标明将要写入的值。浏览或升级脚本不会自动修改这些参数
- 本工具手动增强建议：TFO=`3`（客户端 + 服务端，需应用支持），ECN 主动启用时=`1`（入站 + 出站）并配合 fallback=`1`（异常回退），MTU=`1`（检测到黑洞后按需探测，不是关闭）。TFO、ECN 默认仍保留系统策略
- “开启”表示内核配置允许，不代表每条连接已实际使用或一定提速。TFO 仍需要应用配合；ECN 需对端及链路兼容。取值含义见 [Linux 内核文档](https://kernel.org/doc/html/latest/networking/ip-sysctl.html)

**conntrack 调优（BBR 菜单 → `c`）：**
- 防火墙、NAT、NFT / iptables 转发和 Docker 会为每条连接占一个 conntrack 表项；表满后内核日志出现 `nf_conntrack: table full, dropping packet` 并直接丢弃新连接，网卡和 CPU 看起来都正常。新内核在 1GB 及以下内存时默认上限约为 内存MB×8（1GB 只有约 7680，2GB 也只有 65536）
- 单独调整三项：`nf_conntrack_max` 按内存分档（1GB → 131072）、`established` 超时 2 小时（内核默认 5 天）、`time_wait` 30 秒；上限只升不降，超时只缩不延长
- 写入 BBR 配置文件 `/etc/sysctl.d/99-vps-bbr.conf`，只替换 conntrack 三项、保留其余参数；记录首次基线，可用「还原 TCP 配置」恢复；开机预加载 `nf_conntrack` 并按 `max / 4` 设置哈希桶
- NFT 转发和 iptables 本地转发在规则生效后（以及进入 NFT 菜单时）自动调用此功能；已是推荐值时不做任何改动
- BBR 状态栏和 NFT 菜单显示 conntrack 使用率（如 `7480 / 7680（97%）`），超过 90% 或上限偏小时提示

**其他功能：**
- tc 限速（200M / 500M / 780M / 1G / 2G / 自定义）：`htb` 聚合整形 + `fq` 叶子保留 BBR pacing；兼容不可直接删除的默认 `mq`；默认拒绝外部 QoS，输入精确确认词后可接管或删除 `tbf` / CAKE / HTB 等 root qdisc，操作前诊断快照保存到 `/var/lib/vps-tools/tc-backups/`
- tc 限速状态保存在 `/var/lib/vps-tools/tc-fq.state`；网卡重建导致运行规则丢失时，更新脚本、应用 BBR 配置或进入 BBR 菜单会自动恢复。若默认网卡名称变化，只显示保存状态并提示人工确认，不会静默迁移
- initcwnd（10 / 50 / 100 / 自定义），支持 IPv4/IPv6、无网关默认路由和 systemd/OpenRC/SysV 持久化
- 备份 / 还原 sysctl（按时间戳）

**代理专项参数：**
- 通用核心含 UDP 缓冲（`udp_rmem_min/wmem_min`），优化 QUIC / Hysteria2 / TUIC；`tcp_notsent_lowat` 统一为 128KB（只限制未发送数据，不影响在途窗口）
- 场景预设（中转/落地）额外扩大出站端口范围（10000-65535）并提高 `tcp_max_tw_buckets`；应用时把当前监听的 10000 以上端口加入 `ip_local_reserved_ports`，避免出站连接占用面板 / Hysteria 等服务端口（保留已有设置）
- `fs.file-max` 只在原值低于 1048576 时提高；systemd 通常已设为极大值，不会被写死降低
- 中转 / 落地 / 线路落地预设都写入 conntrack 参数（默认预设仅在 conntrack 已加载时写入），取值同「conntrack 调优」；同时写入 `/etc/modules-load.d/` 开机预加载 `nf_conntrack`（否则开机时 sysctl 早于模块加载会被跳过），并按 `max / 4` 设置哈希桶
- `vm.swappiness` 不再写入 BBR 网络配置，由 Swap 菜单管理；旧配置中的值在下次应用时移交 `/etc/sysctl.conf`
- 应用后若默认网卡仍是 `fq_codel` / `pfifo_fast` / `mq` 默认子队列，提示立即切换为 `fq`（`default_qdisc` 只影响之后新建的队列）；限速规则与外部 QoS 不受影响
- 应用场景预设后自动检测代理 service 的 `LimitNOFILE`，偏低时询问写入 drop-in

**写入位置：** `/etc/sysctl.d/99-vps-bbr.conf`（不污染主配置）

---

### 4. 防火墙管理

自动检测 **ufw**（Debian/Ubuntu）和 **firewalld**（CentOS/Rocky）。

| 功能 | 说明 |
|------|------|
| 开启 / 关闭 | 一键切换 |
| 查看规则 | 列出所有规则 |
| 添加 / 删除端口 | 支持端口段，按编号循环删除 |
| 拉黑 / 放行 IP | ufw deny / firewalld rich rule |
| 一键放行常用端口 | SSH + 80 + 443 |
| 安装 / 卸载 | 完整安装 + iptables 残留清理 |

**安全保护：** 卸载防火墙前显示警告（清空规则会暴露主机，2 秒确认延迟）

---

### 5. DNS 优化

启动时自动检测 IPv4/IPv6，无 IPv6 的机器只显示 IPv4 选项。

使用 `systemd-resolved` 时，菜单、变更预览和保存结果会通过 `resolvectl dns` 读取全局和各网卡的上游地址。列表及顺序相同的网卡会合并显示。若查询失败，界面会回退到 `/etc/resolv.conf`，并将 `127.0.0.53` 或 `127.0.0.54` 标为本地解析入口。其他系统继续显示文件中的 DNS 地址。

| 选项 | IPv4 | IPv6 |
|------|------|------|
| Cloudflare | 1.1.1.1 / 1.0.0.1 | 2606:4700:4700::1111 |
| Google | 8.8.8.8 / 8.8.4.4 | 2001:4860:4860::8888 |
| 混合推荐 | CF + Google | 双栈 |
| 阿里云 | 223.5.5.5 / 223.6.6.6 | 2400:3200::1 |
| 腾讯 DNSpod | 119.29.29.29 / 183.60.83.19 | — |
| 114 DNS | 114.114.114.114 / 114.114.115.115 | — |
| 手动编辑 | 自动选择编辑器 | — |

#### DNS 劫持检测与防护

选择 `5 → 10`。选 `1` 快速检测，选 `2` 查询指定公开域名，选 `3` 只看防护建议。也可以直接运行以下命令。

```bash
vps-tools --dns-check
vps-tools --dns-check captive.apple.com
```

检测只读，需要 Python 3.6 以上、curl 和 CA 证书。检测会向系统解析器以及 [Cloudflare](https://developers.cloudflare.com/1.1.1.1/encryption/dns-over-https/make-api-requests/dns-json/) 和 [Google](https://developers.google.com/speed/public-dns/docs/doh/json) 的公共 DoH 服务查询域名。**请勿输入内部或敏感域名。** 两家 DoH 均直连预设 IP，校验 HTTPS 证书，不走环境代理。检测不会安装依赖或更改 DNS。

快速检测比较 `one.one.one.one` 与 `dns.google` 的 IPv4 和 IPv6 结果。两种检测都额外查询 `example.com` 下的随机名称，检查无地址查询是否被重定向。系统结果包含本机缓存和 hosts 等因素，仅代表当前样本，无法覆盖使用独立 DNS 的应用。

| 退出码 | 结果 | 建议 |
|---|---|---|
| 0 | 本次未见明显异常 | 可保留当前设置。若只在代理或浏览器中出现异常，请检查应用的 DNS。 |
| 1 | 有差异 | 核对 hosts、VPN、DNS64、CDN 和缓存。同一域名可能有多个合法公网地址。 |
| 2 | 疑似重定向或过滤 | 检查广告过滤、内网分流、DHCP 和网卡 DNS，用另一条可信网络复测。遇到站点证书错误时不要继续登录。 |
| 3 | 证据不足、依赖缺失或输入无效 | 检查域名、系统时间、CA 证书和到两家 DoH 的 TCP 443 连通性。 |

排除有意的本地覆盖后，支持 systemd-resolved 的机器可通过 `5 → 8` 启用严格 DoT，确认连接正常后复测。若 TCP 853 受限，可在可信的本地解析器中配置 DoH。OpenWrt 可由 dnsmasq 转发到本地加密解析器。加密只保护到所选解析服务的传输，仍需选择可信上游。

#### 加密 DNS（DNS over TLS）

在主菜单选择 `5`。顶部显示 `systemd-resolved` 当前的全局和网卡加密策略，区分严格加密、普通模式、机会式加密、策略不一致和无法判断。该状态只反映系统解析器，使用独立 DNS 的代理或浏览器可能走其他路径。

- 选择 `8` 启用或更换严格加密上游。可选 Cloudflare + Google、单独的 Cloudflare、Google、Quad9、阿里云，或自定义 1 至 4 个 `IP#证书域名`，用空格分隔。自定义支持 IPv4 和 IPv6，例如 `1.1.1.1#cloudflare-dns.com 8.8.8.8#dns.google`。
- 选择 `9` 切回普通 DNS。确认后移除符合模板的 `/etc/systemd/resolved.conf.d/zz-dot.conf`，重启服务并验证恢复的解析策略。如果原配置仍要求加密，脚本会回滚并给出提示。普通模式下可继续用 `1` 至 `7` 修改 DNS。
- 仅适用于运行 `systemd-resolved` 且 `/etc/resolv.conf` 的 nameserver 只有 `127.0.0.53` 的系统。需要支持 `dnsovertls`、无缓存查询及传输标志的 `resolvectl`、`timeout`、`cmp`，开启时还需要 OpenSSL 和 CA 证书。OpenWrt 不适用。
- 仅操作上述一个文件。可识别已有的六行模板，遇到额外配置、符号链接会停止。保留其他文件和网卡 DNS，网卡的路由域可能影响实际选用的上游。启用前逐个检查 TCP 853 连接与证书。严格模式下加密上游不可达可能导致解析失败，不自动降级到明文。
- 切换后向 `captive.apple.com` 发起无缓存查询，核对网络响应与传输标志。重启、运行策略或查询校验失败会立即回滚。通过后请用新连接核对 SSH 和网络，180 秒未确认将自动恢复。

---

### 6. DDNS（Cloudflare / 华为云 DNS）

将动态公网 IP 自动同步到 DNS 服务商。当前支持 Cloudflare 和华为云 DNS。

**安装前准备：**
1. 域名托管到 Cloudflare 或华为云 DNS
2. 准备 API 凭据：Cloudflare 使用 API Token；华为云使用 AK/SK，账号需有 DNS 写权限
3. 准备 IPv4 / IPv6 使用的子域名

**支持配置：**
- IPv4 A 与 IPv6 AAAA 可分别启用、分别设置域名，也可以明确选择同域名双栈更新
- 双栈默认使用独立域名；例如 IPv4 子域名 `hktv4` 会自动建议 IPv6 子域名 `hktv6`
- Cloudflare 会严格按域名和类型匹配记录；检测到交叉残留记录时列出内容，确认后才会删除
- 支持仅 IPv4、仅 IPv6、IPv4+IPv6 双栈
- Cloudflare 支持代理（橙云）开关
- 华为云使用 AK/SK 签名调用 DNS API
- 自定义 TTL（Cloudflare 支持自动 `1` 或 60-86400 秒；开启代理时强制自动，华为云支持 300-2147483647 秒）
- 华为云 Endpoint 仅接受官方 `https://dns[.区域].myhuaweicloud.com` 地址
- 自定义检测间隔（1-59 分钟，默认 5 分钟，常用 1/2/5）
- 分享链接地址替换：保留协议、凭据、端口、参数和备注，按当前配置生成 IPv4 / IPv6 DDNS 链接
- 支持 SIP002/旧式 Shadowsocks、VMess，以及 VLESS、Trojan、Hysteria2、TUIC 等标准 URI

**运行机制：**
- crontab 按配置间隔执行，默认每 5 分钟
- IP 未变化时仅记录日志，不请求 API
- IP 多源备用：`ipify.org → ifconfig.me → ip.sb`
- IPv6 外部探测失败时，会从可用 IPv6 路由选择公网源地址，不发布 ULA、链路本地或无路由地址
- 并发更新优先使用 `flock`；无 `flock` 时使用可恢复的 PID 锁，手动运行会提示已有任务
- 修改服务商或配置时先快照脚本、凭据、配置和 root crontab，测试或安装失败自动恢复
- cron 条目和服务状态分别检测；暂停、卸载或启动失败不会再静默报告成功
- 手动更新分别展示本次 IPv4 A 与 IPv6 AAAA 结果，不再只显示最后执行的 IPv6 日志
- 手动更新前核对运行脚本与当前配置，A/AAAA 开关或域名漂移时停止并提示重新生成
- **IPv4 格式严格校验**：纯 IPv6 机器自动识别不会误发
- **IPv6 独立运行**：仅启用 AAAA 时不会因为无 IPv4 而退出
- **二次校验**：检测到 IP 变化时再查询一次，防止误推
- **日志自动轮转**：超过 500 行自动只保留最近 500 条
- 日志：`/var/log/ddns.log`

**Telegram 通知：**

IP 真实变化时推送通知，实时读取 `/root/.cf_tg`，兼容 crontab 环境（PATH 注入）。

**通知格式：**
```
🌐 DDNS IP 已更新
域名：home.example.com
类型：A
旧IP：1.2.3.4
新IP：5.6.7.8
时间：2026-05-22 16:30:00
```

**菜单：**

| 功能 | 说明 |
|------|------|
| 手动立即更新 | 立即触发同步 |
| 查看日志 | 彩色显示 + 实时跟踪 + UTF-8 完整查看 |
| 修改配置 | 更换服务商 / 域名 / 凭据 / 模式 |
| 暂停 / 恢复 | 临时停用不删除配置 |
| 卸载 | 完整清理 |
| Telegram 通知 | 配置 Bot + Chat ID，发测试消息 |
| 替换分享链接地址 | 将已有节点中的 IP/主机替换为当前 IPv4、IPv6 或同域名双栈 DDNS 地址 |
| 查看凭据 | 默认只显示首尾 4 位，确认后显示完整 Token / AK/SK；Cloudflare 可只读检测 Token 是否有效；凭据文件不是 600 时提示修复 |

**状态显示：**
- `运行中` — crontab 正常
- `已停止（cron任务未设置）` — 有 ddns.sh 但 crontab 未写入
- `已停止（cron未安装）` — 系统无 cron，自动安装入口
- `已停止（cron服务未运行）` — 定时任务存在但 cron 守护进程未运行

---

### 7. 系统换源

| 系统 | 支持的源 |
|------|---------|
| Ubuntu | 阿里 / 腾讯 / 清华 / 中科大 / 官方 |
| Debian | 阿里 / 腾讯 / 清华 / 中科大 / 官方 |
| CentOS / Rocky | 阿里 / 清华 / 默认 |

换源前自动备份，换源后自动 `apt update`。

---

### 8. IPv4/IPv6 配置

| 功能 | 说明 |
|------|------|
| 查看详细状态 | IP 地址 / 优先级 / 默认路由 |
| 设置 IPv4 优先 | 写入 `/etc/gai.conf` 立即生效 |
| 设置 IPv6 优先 | 移除 IPv4 优先规则，恢复系统默认 IPv6 优先 |
| 关闭 IPv6 | sysctl 持久化 |
| 开启 IPv6 | 恢复 sysctl + 等待 SLAAC |
| 多 IP 出口切换 | 在同一默认网卡的多个稳定 IPv4 或 IPv6 地址之间切换默认路由首选源地址 |

多 IP 出口切换只修改运行时默认路由，不直接重写 Netplan、NetworkManager、systemd-networkd 或发行版网络配置。脚本会拒绝多默认路由和 ECMP 环境，切换后同时验证路由选源与绑定地址的 HTTPS 出口；失败立即恢复，成功后仍保留 180 秒防断联自动回滚。网络服务重启或 VPS 重启后，地址选择可能恢复为系统配置。

---

### 9. Caddy 管理

自动 HTTPS 的现代 Web 服务器。

| 功能 | 说明 |
|------|------|
| 查看所有站点 | 列出 Caddyfile 中所有站点 |
| 添加反向代理 | 域名 → 后端，自动判断 SSL 策略 |
| 添加静态网站 | 域名 → 本地目录，自动 HTTPS |
| 删除站点 | 按编号删除，自动重载 |
| SSL 证书状态 | 查看证书及到期时间 |
| 查看访问日志 | 彩色解析 JSON，实时跟踪 |
| 编辑 Caddyfile | 自动选择编辑器，保存后验证并重载 |
| 重载 / 安装 / 卸载 | 完整管理 |

---

### n. NFT 转发管理（端口转发 / DDNS / 访问控制）

**V3.4.0 新增模块**，基于 **nftables** 的现代端口转发，比旧版 iptables NAT 更强大、规则可持久化。

**菜单结构：**
```
  nftables : 已安装    规则数: 3
  访问控制 : 关闭
  DDNS 定时刷新 : 运行中
  ──────────────────────────────────────
  当前规则：
  [1] [ipv4] [单端口] 0.0.0.0:443 → 1.2.3.4:443
  [2] [ipv4] [端口段1:1] 0.0.0.0:10000-10100 → 5.6.7.8:10000-10100
  [3] [ipv6] [单端口] [::]:80 → home.example.com:8080 (2001:db8::1)
  ──────────────────────────────────────
  1) 添加单端口转发     2) 添加端口段转发
  3) 查看所有规则       4) 删除规则
  5) 清空所有规则
  ──────────────────────────────────────
  6) 立即刷新 DDNS
  7) 启用 DDNS 自动刷新
  8) 访问控制（白/黑名单）
```

**核心功能：**

| 功能 | 说明 |
|------|------|
| **单端口转发** | 一个监听端口转发到一个目标端口 |
| **端口段 1:1 映射** | `10000-10100` → 目标 `10000-10100` |
| **端口段偏移映射** | `10000-10100` → 目标 `20000-20100` |
| **双栈支持** | 同一菜单管理 IPv4 + IPv6 规则 |
| **域名目标** | 支持目标填域名，自动 DNS 解析 |

**DDNS 域名目标：**
- 添加规则时目标可填域名（如 `home.example.com`）
- 脚本自动解析为 IP 并记录
- **立即刷新** — 重新解析所有域名目标，IP 变化时更新规则
- **自动刷新** — systemd timer 定时执行（10s ~ 24h 任意间隔）
- 解析失败保留旧 IP，避免规则丢失

**访问控制：**

| 模式 | 行为 |
|------|------|
| 白名单 | 仅允许名单内 IP/CIDR 访问转发端口 |
| 黑名单 | 拒绝名单内 IP/CIDR 访问 |
| 关闭 | 不限制 |

支持 IPv4/IPv6 + CIDR 网段（如 `1.2.3.0/24`、`2001:db8::/32`）。

**关键安全防护：**
- 启用白名单时自动检测 `$SSH_CONNECTION` 当前 SSH 来源 IP
- 不包含时主动询问是否自动加入，**防止自我封锁**
- 仅影响 NFT 转发端口，不影响 SSH 等其他服务

**持久化与跨发行版：**
- 规则数据：`/etc/nft-port-forward/rules.db`
- 访问控制：`/etc/nft-port-forward/access.conf`
- nftables 主配置：`/etc/nftables.conf`（保留用户规则，只加入 VPS Tools include）
- VPS Tools 托管规则：`/etc/nftables.d/vps-tools-nftpf.nft`（仅包含 `nftpf_*` 表，事务应用）
- 自动安装 nftables（apt / apk / yum / dnf）
- 自动开启 IP 转发
- 自动调整 conntrack（交给 BBR 模块，见 BBR「conntrack 调优」）：规则生效后以及进入 NFT 菜单时按内存调大上限、缩短超时并开机预加载，菜单显示当前使用率；iptables 本地转发同样生效
- 服务自启：systemd / OpenRC 双支持

---

### t. 时间同步

| 功能 | 说明 |
|------|------|
| 强制同步时间 | timesyncd → chrony → ntpdate → 多来源 HTTPS 兜底 |
| 设置北京时区 | Asia/Shanghai UTC+8 |
| 一键同步+北京时区 | 两步合一 |
| 其他时区 | 含常用时区参考 |
| 开启 NTP 自动同步 | timesyncd / chrony 自动选择 |
| HTTPS 时间同步 | 使用 TCP/443，适合 UDP/123 被封锁；支持立即同步及每 1/3/6/12/24 小时自动同步 |

HTTPS 同步保持证书验证开启，不使用 `curl -k`；依次探测 Cloudflare、阿里云、Microsoft、GitHub、Google，最多采纳 3 个有效来源，并拒绝相差超过 10 秒的结果。自动同步优先使用 systemd timer，无 systemd 时回退 root crontab，默认推荐每 6 小时；如果系统时间偏差大到 TLS 证书无法验证，需要先通过 VPS 控制台粗略校时。

---

### s. Swap 管理

| 功能 | 说明 |
|------|------|
| 创建 / 更换 Swap | 512MB / 1G / 2G / 4G / 自定义 |
| 删除 Swap | 按编号删除，同步 fstab |
| Swappiness | 10 / 30 / 60 / 自定义 |

LXC / OpenVZ 容器自动提示可能不支持。

---

### h. 安全与诊断工具箱

| 功能 | 说明 |
|------|------|
| 系统安全体检 | 检查 SSH 登录策略、配置语法、防火墙、Fail2ban、QEMU Guest Agent、等待重启生效的新内核、UID 0 账户、监听端口及待更新软件包 |
| 登录安全日志 | 查看成功/失败登录、当前会话、SSH 日志和 Fail2ban 状态 |
| 网络诊断 | 地址、路由、DNS、Ping、公网出口和路径 MTU 检测 |
| STUN / NAT 检测 | 多 STUN 端点与 UDP 443 / 3478 / 19302 探测，输出公网 IPv4 映射、Mapping / Filtering Behavior、传统 NAT 类型及动态结果解释；支持自定义主机与多端口 |
| QEMU Guest Agent | 识别宿主机通道、软件包、进程与服务，并判断宿主机能否经 QGA 以 root 执行命令（`guest-exec`）、读写文件（`guest-file-*`）、修改密码（`guest-set-user-password`）或写入 SSH 公钥（`guest-ssh-add-authorized-keys`）；可卸载（停止进程、卸载软件包、屏蔽 systemd 服务、apt 系写入 Pin 阻止重装），也可一键恢复。卸载后面板的重置密码、一致性快照可能失效，面板关机 / 重启可能超时或变为强制断电；宿主机仍能直接读取磁盘与内存，卸载不等于对服务商保密 |
| 配置备份恢复 | 统一备份 SSH、防火墙、DNS、sysctl、Caddy、DDNS 和 NFT 配置 |
| 操作记录 | 将关键操作、来源 IP 和结果写入 `/var/log/vps-tools-audit.log` |
| 系统资源健康 | CPU、负载、内存、磁盘、inode、连接、进程及失败服务 |
| 系统更新管理 | 检查更新、安全更新、完整更新、自动安全更新和缓存清理 |
| 修改系统 Hostname | 修改系统 hostname，并同步 `/etc/hostname` 与 `/etc/hosts`；用于改变 `root@主机名` 里的系统名 |
| 配置体检中心 | 汇总检查本地脚本、SSH、Fail2ban、监控 Bot、流量监控、日报、备份与历史版本 |
| 生成诊断包 | 导出脱敏诊断包，包含系统概览、服务状态、路由、资源、最近审计记录和关键配置快照 |

SSH、防火墙、DNS、IP 优先级及 IPv6 修改会启动 180 秒防断联保护。用户未确认新连接正常时，脚本自动恢复修改前配置和服务状态。

高风险配置修改会先显示变更计划或逐行差异；配置备份默认保留最近 20 份，可通过环境变量 `VPS_BACKUP_KEEP` 调整。

恢复前会固定所选归档并保留恢复前快照，清理旧备份时跳过正在使用的归档和回滚快照。恢复会先校验 SSH 配置，应用归档中的 UFW、运行中的 firewalld 和本工具托管的 NFT 规则，再重启 SSH 并检查监听端口；任何一步失败立即回滚，成功仍需在 180 秒内确认新连接正常。已运行的 DNS 后端同步重载；sysctl、Caddy、Fail2ban、DDNS 等仅恢复配置文件，需在对应菜单检查后应用。

DNS 设置会自动识别 `systemd-resolved`、NetworkManager、openresolv/resolvconf 或静态 `/etc/resolv.conf`，使用对应后端覆盖并持久化配置；openresolv 会移除 DHCP/网卡自动 DNS，再写入所选 DNS，避免旧服务器地址被继续追加。

### g. 监控告警中心

| 功能 | 说明 |
|------|------|
| 快速启用 | 按通知、主机名、日报、流量、续费和后台监控顺序完成首次配置 |
| 通知设置 | 单独配置 Telegram Bot Token / Chat ID、主机显示名和测试推送，告警、日报和续费提醒共用 |
| 后台监控 | 集中显示监控 cron、日报 cron 和下次日报时间，已配置但未启用时会明确提示 |
| 资源告警 | 磁盘、内存、负载、SSH、Fail2ban、Docker、Caddy 状态检查 |
| 流量监控 | 今日流量、周期流量、重置日、下行/上行校准和日阈值告警 |
| 每日日报 | 每天固定时间推送主机、今日流量、周期流量、24h/7d 趋势、周期起点和续费信息；启用日报时会自动安装对应分钟的独立 cron |
| 续费提醒 | 支持固定日期、按周期循环、每月固定日和提前提醒天数；可手动确认已续费，也可选择到期次日机器仍存活时自动顺延周期（默认关闭） |

到期存活自动顺延仅适用于“按周期循环”和“每月固定日”。例如续费日为每月 10 日，后台监控在 11 日仍正常运行时，会推定本期已续费并把日期推进到下月 10 日，同时写入历史和审计记录。服务商可能提供停机宽限期，因此该选项默认关闭，启用前会显示误判风险。
| 高级策略 | 可设置冷却时间、静默时段和恢复通知 |
| 最近告警记录 | 本地保留最近 80 条告警、静默和恢复记录，方便回看触发原因 |

告警冷却用于避免同一问题重复刷屏；静默时段会记录但不推送普通告警，恢复通知可在问题消失后主动推送。

---

### k. Linux 内核更新

普通发行版使用官方软件源。ophub 板卡有独立的升级入口。CLI：`--kernel-menu`。

| 功能 | 说明 |
|------|------|
| 状态 | 运行中的内核、已安装的内核、内核元包与本机索引里的可用版本、等待重启生效的新内核、`/boot` 可用空间。检测到 Armbian / ophub 时显示板卡内核来源，并提供 stable 6.12 检查入口 |
| 检查并更新内核 | 跟随当前运行的内核系列：Debian / Ubuntu 升级对应的内核元包（如 `linux-image-cloud-amd64`、`linux-image-virtual`，没装元包时先装上；成套的 `linux-virtual`、内核头文件元包一起升级），RHEL 系升级 `kernel` 软件包，Alpine 升级 `linux-virt` / `linux-lts` |
| 切换到较新的内核系列 | Debian 切到 backports 内核（软件源里没有时自动添加，沿用当前镜像地址；没装上内核时撤销添加的软件源），Ubuntu LTS 切到 HWE 内核；之后的更新继续跟随新系列 |
| 清理旧内核 | 保留正在运行的、最新安装的和仍由内核元包管理的内核，其余连同模块、头文件一起卸载；会连带删除其他软件包时停止 |
| 重启系统 | 必须输入 `REBOOT`；有未确认的防断联回滚时先处理 |

安全措施：

- **容器不处理**：LXC / OpenVZ / Docker 与宿主机共用内核。OpenWrt（内核随固件）和 Arch（不支持只升级内核）给出说明后退出。
- **安装前**：显示将安装的内核、软件包、下载量和占用空间；会连带删除其他软件包时停止；磁盘或 `/boot` 空间不足时不安装；可用内存过低时提醒先加 swap。
- **安装后核对**：内核文件、initramfs、模块目录和引导配置（GRUB / BLS / extlinux）里的启动项。不完整时提示不要重启，Debian / Ubuntu 可当场移除没装完整的内核包。
- **重启后**：再次进入菜单会报告是否已经进入新内核；重启后仍是旧内核时提示检查引导默认项。
- **回退**：Debian / Ubuntu / RHEL 系保留旧内核，新内核起不来时在服务商面板的 VNC 控制台从引导菜单选旧内核。Alpine 每个系列只保留一个内核，没有可回退的旧内核，升级前会说明。

#### ophub 6.12 板卡升级

运行 `6.12.x-ophub` 时，进入 **k → 5** 查询 [ophub/kernel stable](https://github.com/ophub/kernel/releases/tag/kernel_stable) 的最新 6.12 补丁版本。查询需要联网。只有 `/etc/ophub-release` 指向 ophub/kernel stable，且本机板卡引导文件和可用空间检查通过后，才会显示升级预览。回车默认取消。其他 Armbian 内核继续由板卡配套工具管理。

确认后，脚本在独立目录中运行本机 [armbian-update](https://github.com/ophub/amlogic-s9xxx-armbian/blob/main/build-armbian/armbian-files/common-files/usr/sbin/armbian-update) 的临时副本，去掉末尾的自动重启，固定仓库、stable 分支和目标版本，要求备份并优先使用 deb 包。无法识别工具的重启方式时停止。原工具文件保持不变。

升级前请准备可启动的救援介质。升级后会核对 `/ddbr/backup` 中的备份和校验文件，以及内核映像、uInitrd、模块、设备树和板卡引导配置。核验通过后可选 **4** 并输入 `REBOOT`。核验失败时内核菜单会阻止重启，请先检查引导文件和备份，按 [ophub 救援说明](https://github.com/ophub/amlogic-s9xxx-armbian/tree/main/documents) 处理。

---

### a. 软件与系统重装

**常用软件安装：**

| 分类 | 主要软件 |
|------|----------|
| 基础工具 | curl、wget、git、jq、压缩工具、编辑器、tmux、screen |
| 网络诊断 | iproute、DNS 工具、mtr、traceroute、tcpdump、socat、nmap |
| 系统监控 | htop、iftop、iotop、sysstat、lsof、ncdu |
| 开发环境 | 编译工具、Python、pip |

支持 apt、dnf、yum、apk、opkg 和 pacman，可同时选择多个分类；软件包按发行版映射并逐个安装，单个软件缺失不会中断整组。

**一键 DD / 系统重装：**

**Secure Boot（安全启动）**：所有重装目标都会在要求输入 `ERASE-ALL-DATA` 之前检查。UEFI 环境下只读检查固件变量、已有的 `mokutil` 和本次启动日志。检测到启用就停止，不收集登录凭据、不下载重装工具、不设置重装引导。无法确定时会提醒，保留上游工具的检查。仅下载工具的选项不受影响。

若显示 `Please disable secure boot first.`，无需为这次失败重启。可优先用服务商面板提供的兼容系统镜像重装。必须使用 DD 时，请先备份并确认救援控制台可用，再向服务商核实是否允许关闭安全启动。Hyper-V 的开关由宿主机或云平台管理，脚本不会修改固件设置。变更生效后可用 `mokutil --sb-state` 核实，再重新进入重装菜单。

界面同时显示中文和英文。官方工具成功完成重装准备后，会提供 `1 立即重启 / 0 稍后重启返回 / 00 退出`。选择重启后必须再次输入 `REBOOT`；准备失败、仅下载工具、取消或直接回车都不会自动重启。重启会断开 SSH，请通过商家控制台/VNC查看进度。看到 `Reinstalling...`、BusyBox 或 `~ #` 时，表示仍在安装环境，不是新系统已经安装完成。后续日志由官方工具生成，可能只显示英文；停在 `~ #` 时可查看 `tail -fn+1 /var/log/syslog`。

**注意：稍后重启或退出脚本不会撤销重装准备，下次重启仍会进入安装环境。** 如果改变主意，应先按官方工具说明运行 `bash /root/reinstall.sh reset` 取消准备。

The bilingual reinstall screen offers reboot only after successful preparation, and requires typing `REBOOT` before requesting it. Returning or exiting leaves preparation in place; use `bash /root/reinstall.sh reset` before rebooting if you want to cancel. Reboot disconnects SSH and enters a temporary installer, so `Reinstalling...`, BusyBox, or `~ #` does not mean the new system is ready. Use the provider console or `tail -fn+1 /var/log/syslog` for diagnostics.

- 支持 Debian 12/13、Ubuntu 22.04/24.04、Alpine 3.20/3.22、Rocky Linux 9
- 支持自定义 RAW/VHD 镜像直链
- Debian 13 请从 `a → 2 → 2` 启动。脚本从 [bin456789/reinstall 的固定提交](https://github.com/bin456789/reinstall/tree/52b2feb001a36b028baab2eee35a3cb92b309e37) 获取重装工具、`debian.cfg` 和辅助文件，直连失败时尝试 gh-proxy.org，逐个核对内置 SHA256。校验失败会停止，不会启动重装工具。
- Debian 13 默认使用 `root`，无需另填用户名。安装器从 Debian 软件源安装 `ca-certificates` 和 `curl`，首次登录即可使用 `curl` 验证 HTTPS 证书。SSH 端口、公钥确认和密码设置流程保持不变。
- 准备时将预配置和日志页面放进安装环境（initrd），回读核验后才继续设置引导。重启后安装器在配置网络后从 `file:///configs/debian.cfg` 加载，仍需访问 Debian 软件源。旧版已生成的安装环境不会随脚本更新而改变。如果还在原系统且尚未重启，先取消旧准备，再用新版重新准备。已进入安装器时，先从控制台确认当前磁盘状态，勿重复执行重装。
- 其他系统和「仅下载 / 更新重装工具」使用 [bin456789/reinstall](https://github.com/bin456789/reinstall) 原版工具，下载后检查 Bash 语法并显示 SHA256。单独运行 `/root/reinstall.sh` 不包含本菜单的预配置修复。
- 自动继承当前 SSH 端口；列出指纹并确认后迁移全部受支持的普通登录公钥（RSA / Ed25519 / ECDSA）。带 `command`、`from`、`restrict` 等授权选项的公钥会明确跳过，避免丢失限制后扩大权限；只有受限或不支持的公钥时取消重装，需先添加自己的普通登录公钥。完全没有公钥时才提示设置新系统 root 密码
- 拒绝 OpenVZ、LXC、Docker 等容器环境
- 执行前显示根分区、系统磁盘和虚拟化类型，并要求输入 `ERASE-ALL-DATA`

> 系统重装会清空整块系统盘。执行前必须确认商家控制台/VNC可用，并在异地保存所有必要数据。第三方重装工具会在执行时从其官方仓库及系统镜像源继续下载资源。

---

### m. 脚本管理

| 功能 | 说明 |
|------|------|
| 安装 + 设置快捷键 | `/usr/local/bin/vps-tools` + `v` / `V` 软链接 |
| 从 GitHub 更新 | Manifest / SHA256 + Bash 语法校验、保存旧版本、覆盖并自动重启 |
| 回滚脚本版本 | 从 `/var/lib/vps-tools/versions` 选择更新前版本恢复 |
| 从离线包安装 | 支持官方版本目录包及旧平铺包；校验和、语法和版本检查，备份旧版本并原子替换 |
| 删除本地脚本 | 仅删除指向本脚本的软链接，不影响其他脚本 |

**快捷键设计（V3.0.4+）：**
- 只用 `/usr/local/bin/v` 和 `/V` 软链接
- **不写 alias**，避免拦截 `v` 开头的其他命令（如 `volss`）
- 更新时自动清理历史遗留 alias

**自动检测新版本：** 后台请求 GitHub，新版本时主界面显示 🔔 提示。

---

## 安全增强

| 项 | 说明 |
|----|------|
| DDNS 脚本权限 | `chmod 700`，仅 root 可执行；API 凭据文件 `chmod 600` |
| 防火墙卸载警告 | 清空规则会暴露主机，2 秒延迟 + 警告 |
| pf_flush 警告 | 清空所有 NAT 规则会影响其他应用 |
| HTTPS 时间同步 | 强制校验证书并使用多来源时间共识，来源不足或差异过大时拒绝改时 |
| 内核支持检测 | BBR 应用前检测内核版本和模块 |
| 容器权限检测 | 自动识别无特权容器，sysctl 操作受限时友好提示 |
| 防断联保护 | 高风险网络修改 180 秒未确认自动回滚 |
| 更新完整性 | 下载脚本必须匹配仓库中的 SHA256 校验文件 |

---

## 兼容性

| 特性 | 说明 |
|------|------|
| 发行版 | Debian / Ubuntu / CentOS / Alpine / OpenWrt |
| 架构 | x86_64 / aarch64 / armv7 |
| 服务管理 | systemd / OpenRC / SysV init |
| 容器 | KVM / LXC / OpenVZ / 无特权容器 |
| 终端 | 36-76 列响应式布局；标准 / dumb / tmux / OpenWrt；支持 `NO_COLOR=1` |
| Shell | **bash 必需**（Alpine: `apk add bash`，OpenWrt: `opkg install bash`；非 bash 环境自动切换 / fail-fast 提示） |

---

## 关键文件路径

| 文件 | 说明 |
|------|------|
| `/usr/local/bin/vps-tools` | 主脚本 |
| `/usr/local/bin/v` `/V` | 快捷命令（软链接） |
| `/var/lib/vps-tools/backups` | 统一配置备份与防断联快照 |
| `/var/lib/vps-tools/versions` | 更新前的历史脚本版本 |
| `/var/log/vps-tools-audit.log` | 脚本操作审计日志（600） |
| `SSH-Hardening.sh.sha256` | 自更新完整性校验值 |
| `/etc/sysctl.d/99-vps-bbr.conf` | BBR TCP 配置 |
| `/var/lib/vps-tools/bbr-sysctl-baseline.conf` | BBR 首次调优前运行参数基线（600） |
| `/var/lib/vps-tools/kernel-update.state` | 上次安装的内核与安装时的启动标识，用于重启后核对 |
| `/etc/apt/sources.list.d/vps-tools-backports.list` | 切换 Debian backports 内核时添加的软件源 |
| `/etc/nftables.conf` | nftables 主配置（保留用户规则） |
| `/etc/nftables.d/vps-tools-nftpf.nft` | VPS Tools 托管的 NFT 转发规则 |
| `/etc/nft-port-forward/rules.db` | NFT 转发规则数据库 |
| `/etc/nft-port-forward/access.conf` | NFT 访问控制配置 |
| `/etc/systemd/system/nftpf-ddns.timer` | NFT DDNS 自动刷新 timer |
| `/root/.cf_token` | Cloudflare API Token（600） |
| `/root/.hw_dns_aksk` | 华为云 DNS AK/SK（600） |
| `/root/.cf_zone` | DDNS 服务商、域名、模式、Endpoint、TTL、检测间隔配置 |
| `/root/.cf_tg` | Telegram Bot 配置（600） |
| `/root/ddns.sh` | DDNS 执行脚本（700） |
| `/var/log/ddns.log` | DDNS 日志（自动轮转 500 行） |
| `/etc/fail2ban/jail.local` | Fail2ban 用户配置 |
| `/etc/caddy/Caddyfile` | Caddy 站点配置 |

---

## 开源地址

```
https://github.com/chnnic/SSH-Hardening
```

```bash
# 一行安装
bash <(curl -fsSL https://raw.githubusercontent.com/chnnic/SSH-Hardening/refs/heads/main/SSH-Hardening.sh)
```

### 开发与构建

仓库源码位于 `src/lib/` 和 `src/modules/`。用户安装的 `SSH-Hardening.sh` 是由模块生成的完整单文件，运行时不下载任何模块：

```bash
./build.sh          # 生成单文件并刷新 SHA256
./build.sh --check  # 检查发行文件是否与模块源码一致
tests/smoke.sh
tests/fault-injection.sh
sudo bash tests/nft-syntax.sh   # 需要 root 和 nft：用 nft -c 校验生成的转发规则
```

GitHub Actions 还会在 Debian、Ubuntu、Alpine、Rocky Linux 容器中加载生成脚本并执行冒烟测试。

### BBR 独立仓同步

`src/modules/bbr.sh` 同时发布到 [chnnic/BBR-tune](https://github.com/chnnic/BBR-tune)。修改 BBR 行为或其依赖的 core helper 后，必须在同一批工作中同步并推送独立仓：

```bash
cd ../BBR-tune
scripts/sync-from-upstream.sh ../SSH-Hardening
scripts/sync-from-upstream.sh --check ../SSH-Hardening
tests/smoke.sh
```

详细规则见独立仓 `SYNC_BBR.md`。

---

## 版本沿革（近期）

| 版本 | 主要变更 |
|------|---------|
| **V3.13.22** | 新增 DNS 劫持检测与防护建议。支持快速检测和公开域名查询，对比系统与 Cloudflare、Google 的 DoH 结果，区分疑似重定向、解析差异和证据不足。 |
| **V3.13.21** | DNS 菜单、预览和保存结果按全局和网卡显示上游。新增加密状态、严格 DNS over TLS 和切回普通 DNS，切换时校验证书、运行策略与实际解析，失败立即回滚。 |
| **V3.13.20** | BBR 诊断新增七项 TCP 基础检查、按差异修复与基线恢复、两段 60 秒采样对比。空闲慢启动可单独设置，落地和线路落地可选接收队列档位，保留原有默认值。 |
| **V3.13.19** | 一键 DD 在输入清盘确认词、收集 SSH 凭据及下载工具前检查 Secure Boot。启用时停止并提示处理方法，Hyper-V 额外提示宿主机设置。 |
| **V3.13.18** | Armbian/ophub 内核页新增 ophub/kernel stable 最新 6.12 检查。确认后调用 `armbian-update`，固定目标版本、自动备份当前内核、检查引导文件，核验备份和板卡引导文件后由用户手动重启。 |
| **V3.13.17** | Armbian/ophub 内核会被识别为板卡专用内核。脚本不再刷新 APT 或安装 Debian 内核，提示使用 Armbian/ophub 官方工具管理，避免覆盖专用引导配置。 |
| **V3.13.16** | Debian 13 DD 重装默认使用 root，避免将菜单输入误作用户名。新系统自动安装 ca-certificates 和 curl。更新离线包。 |
| **V3.13.15** | Debian 13 DD 重装提前下载并校验同一版本的重装工具与辅助文件，将 debian.cfg 和安装日志页面写入 initrd 并回读核验，避免重启后因无法访问 GitHub 而退回手动安装。更新离线包。 |
| **V3.13.14** | 审计修复：DD 跳过带授权限制的公钥，避免去掉限制后授予完整 root 权限；仅密钥模式同时关闭 keyboard-interactive/PAM 密码通道；配置恢复同步防火墙运行规则并检查 SSH 重启和监听，失败立即回滚，保留策略不再删除当前恢复源及活动快照；菜单离线安装兼容官方目录包，统一校验 SHA256、语法和版本，拒绝链接/异常路径，保存旧版本并原子替换，写入失败或中断不损坏原脚本。新增隔离回归测试并同步离线包 |
| **V3.13.13** | 主菜单新增「k 内核更新」（CLI `--kernel-menu`），只使用发行版官方软件源：按当前运行的内核系列更新内核（Debian / Ubuntu 内核元包、RHEL 系 `kernel`、Alpine `linux-virt` / `linux-lts`），可切换到 Debian backports / Ubuntu HWE 较新系列，清理旧内核，重启需输入 `REBOOT`。容器、OpenWrt、Arch 不处理；安装前预览软件包与体积并检查磁盘和 `/boot` 空间；安装后核对内核文件、initramfs、模块目录和引导项，不完整时提示不要重启并可移除；重启后报告是否进入新内核。系统安全体检同步提示等待重启生效的新内核 |
| **V3.13.12** | 安全与诊断新增「15 QEMU Guest Agent」（CLI `--qga-menu`）：识别宿主机 QGA 通道、软件包、进程和服务，解析进程参数与 `/etc/qemu/qemu-ga.conf` 的 RPC 黑白名单，标出宿主机能否以 root 执行命令、读写文件、修改密码、写入 SSH 公钥；卸载时先检查不会连带删除其他软件包，停止进程并卸载软件包，屏蔽 systemd 服务防止通道出现时被拉起，apt 系写入 Pin 阻止重装（含 Ubuntu 26.04 的 `qemu-guest-agent-hwe`）；可一键恢复。配置项是否生效按 qemu-ga 实际支持的选项和版本判断，拿不准时按“未禁用”提示。系统安全体检同步显示 QGA 状态 |
| **V3.13.11** | 修复 conntrack 表满丢包：NFT 转发和 iptables 本地转发此前从不调整 conntrack，新内核 1GB 内存默认上限仅约 7680，连接一多就 `table full, dropping packet`。BBR 菜单新增「c conntrack 调优」：按内存调大上限（1GB → 131072，只升不降）、established 超时缩短为 2 小时、time_wait 30 秒（只缩不延长），写入 BBR 配置并记录基线、开机预加载 `nf_conntrack`；NFT / iptables 转发规则生效后（以及进入 NFT 菜单时）自动调用。BBR 落地机、线路落地机和未开内核转发的中转机预设也会调整（此前只有中转机 + 内核转发才调整），默认预设在 conntrack 已加载时同样调整；BBR 与 NFT 菜单显示 conntrack 使用率并在接近满载时警告。升级后进入一次 NFT 菜单或在 BBR 菜单选 `c` 即可生效 |
| **V3.13.10** | DDNS 菜单新增「8 查看凭据」：默认打码显示已保存的 Cloudflare Token 或华为云 AK/SK，确认后才显示完整值；Cloudflare 可用只读请求检测 Token 是否有效、能否访问主域名；凭据文件权限不是 600 时给出修复命令；未安装但保留历史配置时同样可查看 |
| **V3.13.9** | 零散问题收尾：SELinux 启用时改 SSH 端口前先用 semanage 放行（缺少时自动安装），OpenWrt + openssh 用 init 脚本重启 sshd；chrony 只有选中时间源才算同步成功，HTTPS 校时偏差在 2 秒内不再改时；时区必须是 zoneinfo 下真实的 TZif 文件，timedatectl 失败时回退并如实报告；Caddy 二进制回退下载改用带版本号的资产并校验 SHA-512；Compose 默认按项目分目录，覆盖已有文件前显示差异并备份；Debian resolvconf 改写 head（原先的 -x 无效），静态 DNS 同步写入 dhclient supersede；EL8 使用 PowerTools，恢复默认源时只启用原本启用的仓库，换源增加预览和审计；Swap 状态改读 /proc/swaps，兼容 BusyBox |
| **V3.13.8** | DDNS：已存在的记录也会同步配置的代理（橙云）/ TTL，IP 不变时同样生效（开启代理时只比较代理开关）；更新改用 PATCH，不再清空记录备注和标签；Cloudflare API 出错或 Token 失效时如实记为查询失败，不再误报“记录不存在”，Zone 查询失败也写入状态；运行时拒绝内网 IPv4；OpenRC / OpenWrt 上的 cron 同时设为开机自启。监控告警：启用前确认本地执行脚本存在（缺失时自动安装）并检查 python3，安装失败不再显示“已启用”；定时任务带完整 PATH（RHEL 的 ip 在 /usr/sbin）；SSH 检查兼容 ssh.socket 和 dropbear，查不到服务状态时以实际监听为准，无法判断时不再误报严重告警；算不出流量周期起点时不再每次重置月流量。修改主机名时不再替换 localhost 等回环名 |
| **V3.13.7** | Fail2ban：安装时把回环地址和当前 SSH 客户端 IP 加入 ignoreip（保留已有白名单），运行中改用 restart 并不再另起不受管理的 fail2ban-server，配置验证失败恢复原 jail.local；用户自行安装、没有 jail.local 时改 SSH 端口也会同步监控端口；编辑配置后先校验再重启。防火墙：放行 sshd 的全部端口和当前会话端口，菜单开启 ufw 前先放行；ufw 拉黑改为插到规则最前（原先追加在末尾，挡不住已放行端口）；firewalld 先布防再安装。NFT 转发：只伪装本工具 DNAT 的连接（ct mark），Docker 端口映射不再丢失客户端 IP；白名单只拦新连接；监听 IP 必须是合法本机地址；IPv6 目标不再接受 ::ffff: 映射地址；RHEL 系写入 /etc/sysconfig/nftables.conf。IPv4 优先：识别单空格规则，写入失败立即回滚，出口仍为 IPv6 时如实提示，musl 系统直接说明不支持。CI 新增 nft -c 语法校验 |
| **V3.13.6** | 可用性与安全修复：Caddy 添加/删除站点后沿用原 Caddyfile 权限（原先变成 0600，以 caddy 用户运行的服务重启后读不到配置），校验错误改写私有临时文件；Ubuntu 默认的相对路径 resolv.conf 链接不再被当成越界链接，备份恢复和配置导入恢复可用；DDNS 的 Cloudflare Token 与 Telegram Bot Token 改由标准输入传给 curl，不再出现在进程参数中；Ubuntu arm64 等非 x86 架构换源改用 ubuntu-ports，apt update 后确认基础包有候选版本才算成功；fstab 追加前补换行并原子替换；swappiness 写入独立的 /etc/sysctl.d/99-vps-swappiness.conf（Debian 13 起不再读取 sysctl.conf），并同步 sysctl.conf 中已有的生效行 |
| **V3.13.5** | BBR 修复：还原不含转发参数的旧备份时，不再把当前已持久化的转发 / RA 自动恢复为基线；重跑预设一路回车不再从持久化文件删掉转发设置（不恢复时按当前值继续持久化）；还原模式下需要恢复转发 / RA 时改为单独确认；内核默认为空的 `ip_local_reserved_ports` 备份可正常还原（运行时清空，不持久化空值）；mq 网卡切换 fq 时只替换内核默认子队列，不再触碰 ingress/clsact 和外部 tbf/htb；事务回滚期间屏蔽信号，不再半途中断；旧安装缺少基线的参数被标记为“原值未知”，不再把调优值补采成基线；旧安装写入的 fs.file-max 不再被静默丢弃；限速自动对账不再强制覆盖新出现的外部队列；LimitNOFILE drop-in 改为原子写入独立文件并检查结果。同步 BBR 独立版和离线包 |
| **V3.13.4** | 防断联回滚改造：回滚时删除快照之后新增的 drop-in（sshd_config.d、resolved.conf.d、NetworkManager 等）和本工具新建的 gai.conf、sysctl 文件；ufw 原本启用时用 reload 重新加载规则（原先 enable 不会生效）；DNS 回滚同时恢复 NetworkManager 连接 DNS、systemd-resolved 链路 DNS 并移除 resolvconf 记录；SSH 改端口/登录方式在写入失败、语法错误或重启失败时立即回滚，不再留下 180 秒后覆盖其它修改的计时器，写入 sshd_config 失败不再误报成功；有未确认的回滚时，按 00 退出或更新/回滚脚本前先询问确认 |
| **V3.13.3** | 防锁死修复：SSH 改端口超过 180 秒才确认时，识别已自动回滚，不再同步 Fail2ban 或关闭旧端口（回滚一旦开始不可被中断）；通过 IPv6 登录或无 IPv4 默认路由时拒绝关闭 IPv6，回滚会恢复 IPv6 运行状态；DD 重装带上全部受支持的公钥并列出指纹确认；公钥识别支持 ECDSA / FIDO 与带选项前缀的行，生成密钥追加前补换行并原子写入；删除公钥需二次确认，删除当前会话公钥或最后一把公钥（且无法密码登录）时须输入 DELETE，并纳入防断联回滚；导出配置填目录时在目录内生成文件，不再改目录权限；卸载 ufw/firewalld 不再删除 SSH 放行规则；NFT/本地转发拒绝覆盖 SSH 端口，内核转发改为确认后按协议族开启，开启 IPv6 转发前把依赖 RA 的网卡设为 accept_ra=2 |
| **V3.13.2** | TCP 增强新增“一键推荐”：TFO=3、ECN=1 + fallback=1、MTU=1 同一事务写入，先显示当前值与目标值并确认，任一项不支持则整体回滚；同步 BBR 独立版和离线包 |
| **V3.13.1** | 修复场景预设在监听端口含连续端口时整次失败：`ip_local_reserved_ports` 按内核回读格式合并区间后写入；`fs.file-max` 原值更大时自动恢复，不再询问；“不再管理的场景参数”提示显示当前值与原值；swappiness 仅在配置应用成功后才移交 sysctl.conf。同步 BBR 独立版和离线包 |
| **V3.13.0** | BBR 配置内容重整：缓冲改为 min(2×BDP, 内存/16)，预设按典型带宽/RTT 估算；`tcp_notsent_lowat` 统一 128KB；TFO 默认跟随系统；swappiness 移交 Swap 菜单管理；`fs.file-max` 只升不降；场景预设保留监听中的高位端口；conntrack 开机预加载并设置哈希桶；应用后可将默认网卡切换为 fq。修复：还原备份前单独确认转发 / RA 改动；initcwnd 支持 IPv6 RA 路由；带 maxrate 的 root fq 识别为外部限速；换默认网卡后清理旧网卡限速；强制删除外部限速沿用检测到的网卡。同步 BBR 独立版和离线包 |
| **V3.12.11** | 安全审查修复：移除可被本机用户替换的 /tmp 安装缓存，自更新改用私有临时目录；SSH 改端口时注释原有 Port 行并核对实际监听，支持 Ubuntu 22.10+ ssh.socket；防断联回滚改为只重载脚本托管的 nft 表（不再清空 ufw/Docker 规则）、兼容 OpenRC，且不会覆盖或悄悄取消上一项未确认的回滚；Fail2ban 跟随实际 SSH 端口；粘贴多把公钥时逐行校验去重 |
| **V3.12.10** | 修复无 Python / C locale 下中英文双列错位，过长内容自动分行；补齐菜单 0 返回、00 退出及 EOF 处理，修复 BBR / Fail2ban 多级返回；DD 准备成功后增加二次确认重启；同步 README、BBR 独立版和离线包 |
| **V3.12.9** | TCP 增强界面增加中文开关状态、推荐值和操作目标值，明确 TFO 双端开启、ECN 协商/回退与 MTU 按需探测含义；仅改显示，不改变现有参数或默认策略；同步 BBR 独立仓及离线包 |
| **V3.12.8** | 修复离线安装后同版本仍提示更新：显示前与当前运行版本做数字比较，断网时过滤过期缓存；更新缓存迁入工具数据目录并原子写入，拒绝异常版本和不完整下载；新增首页及离线安装回归测试 |
| **V3.12.7** | 修复 IPv6 RA/转发运行及持久化顺序，回滚恢复转发连带修改的接口状态并最终复核；使用可自动释放的 flock 锁；跳过消失的旧恢复项；防止预设覆盖并发 TCP 偏好；增加隔离模拟与真实 Linux 网络命名空间回归测试 |
| **V3.12.6** | 新增 TFO / ECN + fallback / MTU 独立增强设置，保留跨预设偏好及恢复原值；扩展全部参数回读、失败与中断回滚；诊断实际队列、配置漂移/来源及 TCP/softnet 累计计数 |
| **V3.12.5** | 一键 DD / 系统重装界面增加中英文双语菜单、风险提示、确认提示、认证说明和临时安装环境说明；补充 BusyBox / `~ #` 状态解释 |
| **V3.12.4** | 修复 Debian 12 同时运行 systemd-resolved 与 resolvconf 时后端误判：仅在 `/etc/resolv.conf` 真正链接到 systemd-resolved 时使用该后端，否则使用 openresolv 覆盖模式；避免全局 DNS 写入成功但实际解析文件仍保留旧 DNS |
| **V3.12.3** | 修复 DNS 优化在 openresolv 上只写入 `head` 导致旧 DHCP/网卡 DNS 继续存在的问题：现在使用持久化覆盖配置，重载网络或重启后仍保持所选 DNS，并校验实际 `/etc/resolv.conf` |
| **V3.12.2** | 修复 Cloudflare 双栈 DDNS 使用独立 A / AAAA 域名时旧交叉类型记录残留：配置时默认删除 IPv4 域名上的 AAAA 与 IPv6 域名上的 A，输入 `n` 可保留；补充故障注入测试 |
| **V3.12.1** | 修复首页 BBR 状态误判：当本工具管理的 HTB + FQ 限速拓扑已经存在时，按实际 `class` / `maxrate` 显示“已生效”，不再显示“已保存，未生效”；进入首页时自动恢复确实丢失的已保存规则，并补充对应冒烟测试 |
| **V3.12.0** | IPv4/IPv6 模块新增同网卡多 IP 出口切换：分别列出默认网卡上的稳定 IPv4、IPv6 地址并标记当前出口源地址，通过默认路由 `src` 切换；应用后验证内核选源及绑定地址的 HTTPS 出口，失败立即恢复原路由，成功后保留 180 秒防断联回滚；拒绝多默认路由和 ECMP，不修改发行版持久网络配置 |
| **V3.11.9** | 修复双栈 DDNS 手动更新只显示最后一条 IPv6 日志、容易误判 IPv4 未执行的问题：现在分别展示本次 IPv4 A 与 IPv6 AAAA 结果；执行前校验 `/root/ddns.sh` 与当前配置的开关和域名，旧版或损坏脚本缺少 IPv4 域名时停止并提示重新生成，定时脚本也拒绝静默跳过启用的记录 |
| **V3.11.8** | DDNS 配置中的 Cloudflare API Token、华为云 Secret Access Key 和 Telegram Bot Token 输入统一明文显示，便于检查粘贴内容；确认页仍只显示凭据前缀，凭据文件继续使用 600 权限 |
| **V3.11.7** | DDNS 加固：Cloudflare / 华为云修改配置改为事务式快照，脚本测试、语法校验或 cron 安装失败自动恢复原脚本、凭据、配置与 root crontab；并发改用 `flock` 或可恢复 PID 锁并区分运行中；严格校验域名归属、华为云官方 HTTPS Endpoint 和 TTL；IPv6 本地回退只发布有路由的公网源地址；cron 状态、暂停/卸载错误和 Telegram API 失败均准确报告 |
| **V3.11.6** | 修复更新或网卡重建后 tc 运行规则丢失却显示“无限速”：区分活动规则与“已保存、未生效”状态，更新完成、应用 BBR 配置及进入 BBR 菜单时按状态文件自动恢复；更新器通过新安装脚本的内部入口执行，首次升级即可生效，并自动刷新旧版 tc 持久化助手；默认网卡变化时拒绝静默迁移 |
| **V3.11.5** | BBR 自动/智能配置按实际物理内存计算并将缓冲上限收紧至 25%，TCP 每连接默认缓冲恢复保守值；停止覆盖内核计算的 `tcp_mem`、`min_free_kbytes` 及过时/高风险全局参数，升级时恢复原始基线；场景转发改为按需确认，补齐默认网卡 IPv6 RA，conntrack 按内存分档，并对 BBR 与 `fq` 执行写后回读及失败回滚 |
| **V3.11.4** | 修复多队列网卡默认 `mq` 无法通过 `tc qdisc del` 删除而导致限速应用失败，改用 `replace` 原子安装 HTB，持久化辅助脚本同步修复；取消限速时会识别并标注外部 qdisc，输入 `DELETE <网卡>` 后可保存快照并明确删除 |
| **V3.11.3** | tc 限速新增外部 root qdisc 强制接管：默认仍拒绝覆盖，展示现有 qdisc/class/filter 并要求输入 `FORCE <网卡>`；覆盖前保存文本与 JSON 诊断快照，持久化记录授权以便重启后继续接管 |
| **V3.11.2** | HTTPS 时间同步新增自动定时管理，支持每 1/3/6/12/24 小时执行；优先使用 systemd timer、无 systemd 时回退 root crontab，记录最近结果并使用进程锁防止任务重叠 |
| **V3.11.1** | 新增自包含离线安装包构建器和 GitHub Release 附件：归档包含完整脚本、SHA256、独立安装器与说明文档，可通过 SCP/SFTP/WinSCP 传入无法访问 GitHub 的 VPS 安装 |
| **V3.11.0** | 时间菜单新增 HTTPS 时间同步，使用 TCP/443 适配 UDP/123 被封锁的 VPS；从 Cloudflare、阿里云、Microsoft、GitHub、Google 获取经 TLS 验证的 `Date` 响应，至少两个来源在 10 秒内达成共识才设置系统时间，并作为普通强制同步的最终兜底 |
| **V3.10.9** | 修复未配置公钥时首页和 SSH 工具集显示 `0` 后又换行显示第二个 `0`：保留 `grep -c` 的零计数输出，空文件或文件不存在时统一返回单个 `0` |
| **V3.10.8** | 修复 Caddy 站点列表在 Tab 缩进或嵌套 `reverse_proxy` / `header_up` / `transport` 块下误把内部指令当作站点、真实后端显示不完整及站点计数错误；查看、删除与计数统一按顶层配置块解析，并正确保留多域名站点标题 |
| **V3.10.7** | 续费提醒新增可选的“到期次日存活自动顺延”：每月固定日或循环续费到期后，后台监控仍运行即推定已续费，按原周期推进日期并记录历史、审计，已配置 Telegram 时发送通知；默认关闭且明确提示服务商宽限期可能造成误判 |
| **V3.10.6** | DDNS 新增分享链接地址替换工具：粘贴已有 SS、VMess、VLESS、Trojan、Hysteria2、TUIC 等节点 URI，保留凭据、端口、参数和备注，自动生成当前 IPv4 / IPv6 或同域名双栈 DDNS 链接 |
| **V3.10.5** | 修复 DDNS 双栈配置容易把 AAAA 默认放到 IPv4 子域名的问题：新增共用/独立域名明确选择，默认独立并将 `hktv4` 建议为 `hktv6`；Cloudflare 严格复核记录域名与类型，拒绝同类型重复记录，并可在用户确认后清理 IPv4 域名上的旧 AAAA 或 IPv6 域名上的旧 A |
| **V3.10.4** | 首页 `IMPART OPS` 品牌标题改为 ANSI Shadow 块状字幅；76 列终端同行完整展示，47-75 列终端上下分行，更窄终端自动回退为居中纯文字，避免手机终端折行错位 |
| **V3.10.3** | STUN 检测结果下方新增动态解释区，分别说明 UDP 连通性、NAT 类型、映射行为、过滤行为、判定置信度和使用建议；覆盖公网直连、UDP 过滤、各类锥型、对称型、细分未知及无响应结果 |
| **V3.10.2** | STUN 快速检测移除频繁超时的 Sipgate 3478/3479，改用 Nextcloud 443/3478、Cloudflare 3478、Google 19302 和 MiWiFi 3478；保留同地址跨端口映射判定，并同步更新自定义检测默认值 |
| **V3.10.1** | Cloudflare DDNS 配置时 API Token 改为明文回显，便于确认是否输入及检查粘贴内容；确认页仍只显示前 8 位，凭据文件继续使用 600 权限 |
| **V3.10.0** | 新增 STUN 检测、多端口 UDP 探测和 NAT 类型判定；同一 UDP socket 探测多个端点，支持 RFC 5389 / RFC 5780 地址与过滤行为分析、自定义 STUN 主机和最多 12 个端口，并在证据不足时降低置信度而不强行判型 |
| **V3.9.48** | 修复升级到 V3.9.45 后，旧版生成的 `htb 1:` + `fq 100:` 限速因缺少状态文件被误判为外部 QoS；通过完整 tc 拓扑与持久化文件标记安全迁移，仍拒绝覆盖真正的第三方规则 |
| **V3.9.47** | 修复通过 `bash <(curl ...)` 运行时安装函数复制 `/dev/fd` 流导致本地脚本被截断；安装前后增加语法与版本标记校验，失效快捷键自动修复，测试改用隔离目录且不再污染宿主机 `/usr/local/bin/v` |
| **V3.9.46** | 修复 UFW 放行失败仍启用导致断联、配置导入可覆盖任意路径、NFT 覆盖用户规则及失败无回滚、Swap 关闭失败仍删除、DDNS 占位记录与 cron 假成功、Caddy/Fail2ban/DNS/IPv6/NTP 错误传播；换源支持 deb822 并为 RPM 仓库增加验证回滚 |
| **V3.9.45** | 修复 BBR 场景切换写入危险默认值、智能向导绕过预检和应用失败误报；增加运行参数回滚、IPv6 RA 保护、tc 规则所有权、跨 init 持久化、无网关/IPv6 initcwnd 路由解析，并修正 BDP 与 4GB 推荐逻辑 |
| **V3.9.44** | 修复监控告警通知失败仍标记成功、续费日期未经确认自动推进、冷却签名随指标变化失效、cron 并发重复推送、多网卡流量重复统计和阈值输入缺少校验 |
| **V3.9.43** | 修复 DDNS 二次确认分支无法触发、失败状态覆盖最近成功 IP、短间隔并发执行、华为云查询失败误创建及 cron 误匹配；敏感凭据输入不再回显 |
| **V3.9.42** | DDNS 检测到本机公网 IP 变化时，即使 DNS 记录已同步，也会记录 `IP变化` 并推送 Telegram |
| **V3.9.41** | 修复 DDNS 首页变更记录可能显示旧 IP 状态的问题，按最新状态过滤并比较日志/状态时间 |
| **V3.9.40** | 自更新优先锁定 GitHub main commit 下载脚本、manifest 和 SHA256，避免 raw/CDN 缓存不一致导致校验失败 |
| **V3.9.39** | DDNS 支持自定义检测间隔分钟数，安装、修改和恢复自动更新时写入对应 cron，可设 1 / 2 / 5 分钟等 |
| **V3.9.38** | DDNS IPv6 外部探测失败时回退读取本机全局 IPv6，避免有公网 IPv6 但 `curl -6` 不通时报“无法获取公网 IPv6” |
| **V3.9.37** | DDNS 新增华为云 DNS 服务商，支持 AK/SK 签名调用华为云 DNS API 更新 A / AAAA 记录，并保留 Cloudflare 旧配置兼容 |
| **V3.9.36** | 流量监控记录上次网卡计数，VPS 重启或网卡计数重置后把已用流量滚入持久 offset，避免今日/周期统计回到 0 |
| **V3.9.35** | 修复监控配置被 `source` 执行的风险；SSH 加固写入置顶托管块避免被 `Include` 覆盖；NFT 转发不再 `flush ruleset` 清空宿主机规则；修复 Telegram HTML 转义 |
| **V3.9.34** | 修复 VPS 重启或网卡计数重置后，流量监控当前周期被旧基线钳成 0、长期不增长的问题 |
| **V3.9.33** | DDNS 首页按 IPv4 A / IPv6 AAAA 分别展示最新状态和最后变更，避免双栈时只看到最后执行的 AAAA |
| **V3.9.32** | 修复 DDNS 菜单最后变更时间变量误用 `LC_TIME` 导致的 locale warning |
| **V3.9.31** | DDNS 支持 IPv4 A 与 IPv6 AAAA 分别设置，可同域名或不同子域名同时更新；仅启用 IPv6 时不再依赖 IPv4 |
| **V3.9.30** | 修正 SSH 改端口流程：先确认新端口可登录，再决定是否关闭旧端口，避免关闭旧连接后才发现新端口不可用 |
| **V3.9.29** | 修复每日日报和续费提醒同日重复推送；Telegram 推送中的主机显示名增加 HTML 转义，避免 `<`、`&` 等字符破坏消息格式 |
| **V3.9.28** | 首页采用清爽运维风，缩小 `IMPART OPS` 字幅，并增加 `VPS 开荒脚本 · 银趴火山帮` 副标题 |
| **V3.9.27** | 统一所有交互界面标题为 `VPS TOOLS · 版本号` 与当前模块名，主菜单和特殊模块不再使用不同标题风格 |
| **V3.9.26** | 流量监控启用时新增“是否清除旧记录”确认，可保留旧统计或从当前流量重新统计 |
| **V3.9.25** | 安全与诊断工具箱新增“修改系统 Hostname”，支持校验后写入 `/etc/hostname` 并同步 `/etc/hosts`，用于修改 SSH 提示符中的系统主机名 |
| **V3.9.24** | 续费提醒新增“我已续费”，确认后跳过当前周期并从下一周期继续提醒 |
| **V3.9.23** | 日报、流量、续费和资源告警子页统一增加“立即发送一次”，可手动推送对应模块的实时快照 |
| **V3.9.22** | 重排监控告警中心流程，新增快速启用、通知、日报、流量、续费、资源、高级策略和后台监控独立页面，保留旧配置兼容 |
| **V3.9.21** | 每日日报启用 / 改时间时自动安装独立 cron，按 `23:59` 这类精确分钟推送，避免被 10 分钟监控轮询错过 |
| **V3.9.20** | 监控日报和测试快照新增 24h / 7d 趋势摘要，资源 / 流量 / 续费告警支持提醒、警告和严重分级 |
| **V3.9.19** | 监控告警中心增强，支持冷却时间、静默时段、恢复通知、检查项开关和最近告警记录 |
| **V3.9.18** | 新增配置体检与诊断包入口，并引入 manifest 支撑更新校验 |
| **V3.9.17** | 服务管理统一使用 `systemd_available` 检测，减少 cron / 容器环境下的 systemd 误判 |
| **V3.9.16** | 流量监控阈值设置与启用逻辑拆分，修改阈值不再重置今日与周期累计 |
| **V3.9.15** | 监控告警 SSH 状态同时兼容 `ssh` / `sshd`，并移除 cron 环境下易误判的 `pidof systemd` 依赖 |
| **V3.9.14** | 整理 README 版本沿革为单一倒序表，去除 V3.9.x 重复追加导致的排序混乱 |
| **V3.9.13** | 新增全模块 CLI 菜单入口和 `--help` 命令，并在 README 汇总命令行合集 |
| **V3.9.12** | 新增 DDNS 独立 CLI 入口，支持从 GitHub 直接拉起 DDNS 菜单、安装、运行和日志查看 |
| **V3.9.11** | 续费提醒页面按模式显示字段，避免每月固定日与周期天数同时出现 |
| **V3.9.10** | 流量重置日遇到短月时顺延到下月 `1` 日，避免 `31` 被提前到月底 |
| **V3.9.9** | 流量重置日限制为 `1-31`，并明确 `31` 遇到短月时按当月月底计算 |
| **V3.9.8** | 周期流量校准支持大于网卡累计值的人工修正，避免显示被当前计数器上限截断 |
| **V3.9.7** | 周期流量校准支持分别设置下行/上行，并避免旧合计基线误补分项导致下行归零 |
| **V3.9.6** | 修复旧流量基线科学计数法导致的 Bash 算术错误；流量监控子页统一 `↓1.45G ↑1.81G ↓↑3.26G` 显示 |
| **V3.9.5** | 更新器增加多源重试和 hash 诊断；终端与 Telegram 的流量显示统一为 `↓1.45G ↑1.81G ↓↑3.26G` 简洁格式 |
| **V3.9.4** | 监控流量统计拆分为下行、上行和合计，并同步显示到监控首页、每日日报、测试告警和流量超限告警 |
| **V3.9.3** | 日报时间支持 `23:59` / `2359`，续费日期支持 `2026-05-15` / `20260515`；测试告警改为发送当前系统状态快照 |
| **V3.9.2** | 监控首页保留唯一 Bot 配置入口；每日日报改为真正分段文本，避免 Telegram 显示成一行 |
| **V3.9.1** | 强制更新加入重试与缓存失效参数，降低 GitHub raw 拉取和 SHA256 校验的误报 |
| **V3.9.0** | 监控首页新增共用 Bot 配置入口；流量统计输出改为纯整数，避免部分环境出现科学计数法导致的算术错误 |
| **V3.8.9** | 监控推送支持自定义主机显示名，便于多台机器区分，默认仍使用 hostname |
| **V3.8.8** | 监控告警中心独立到首页，新增每日日报、流量重置日和当前周期流量统计，可按月固定日重置并手动校准当前周期消耗 |
| **V3.8.7** | 新增离线安装包与监控告警中心，支持本地打包安装脚本、生成离线安装包，并通过定时检查对磁盘、负载和关键服务状态进行告警 |
| **V3.8.6** | 新增配置导出/导入与统一回滚中心入口，集中管理配置备份恢复、脚本版本回滚和迁移操作 |
| **V3.8.5** | 新增从 URL 拉取 Compose 文件、自动校验并部署的入口，支持先预览再落盘执行 `docker compose up -d --pull always` |
| **V3.8.4** | 新增 Docker Engine 与 Compose 插件一键安装；新增容器查看、详情、启停、重启、日志、Shell 和删除管理；Compose 容器可拉取新镜像并按原配置重建，普通容器采用无损镜像更新检查，避免丢失启动参数 |
| **V3.8.3** | 新增常用软件多选安装，适配 apt/dnf/yum/apk/opkg/pacman；新增使用官方重装工具的一键 DD/Linux 重装向导，包含容器拒绝、目标磁盘展示、脚本语法检查与 SHA256 展示、SSH 参数继承及固定确认词保护 |
| **V3.8.2** | 统一剩余子页面：BBR 多级向导、Fail2ban 参数页、Swap、换源、DNS、日志、NFT 访问控制和安装向导全面接入响应式菜单、统一输入提示与返回行为 |
| **V3.8.1** | 全面重构终端 UI：响应式宽度、窄屏单列/宽屏双列、统一状态仪表盘与操作提示、紧凑页面标题、主要模块菜单规范化，并支持 `NO_COLOR` 与非交互终端无 ANSI 输出 |
| **V3.8.0** | 源码拆分为 core 和功能模块，由 `build.sh` 生成单文件发行版；新增 Debian/Ubuntu/Alpine/Rocky 冒烟测试与故障注入测试；新增备份保留策略、配置变更预览、资源健康检查和系统更新管理 |
| **V3.7.0** | 新增安全体检、登录安全日志、网络诊断、统一配置备份恢复、操作审计；SSH/防火墙/DNS/IP 修改加入 180 秒防断联回滚；DNS 自动适配 resolved/NetworkManager/resolvconf；脚本更新增加 SHA256 校验、旧版本留存和一键回滚 |
| **V3.6.3** | IPv4/IPv6 配置菜单新增“设置 IPv6 优先”，可移除 `/etc/gai.conf` 中的 IPv4 优先规则并恢复系统默认地址选择策略 |
| **V3.6.2** | BBR 模块增强：sysctl 权限探测不再改变 TCP 参数；tc 限速服务运行时动态识别 `tc` 路径和默认网卡；不支持的 sysctl 参数会在持久化文件中注释；Alpine 内核包安装改为确认后执行；新增 BBR 诊断入口 |
| **V3.6.1** | 修复删除最后一个 SSH 公钥不生效；DDNS 在 `/var/log/ddns.log` 不可写时正确使用备用日志路径；nftables 配置应用失败时不再误报成功；BBR `initcwnd` 支持无网关默认路由 |
| **V3.6.0** | Fail2ban 修正：jail 加 `mode = aggressive`（纯公钥机/禁密码下也能抓扫描者并封禁，解决 `Total failed` 恒为 0）；`journalmatch` 显式双服务名 `ssh.service + sshd.service`（兼容 Debian/RedHat，不改系统 filter）；`jail.local` 已存在由「跳过」改为「备份后重写」（否则脚本更新的配置永不生效） |
| **V3.5.9** | 安全加固一批：SSH 改端口/配置失败**自动回滚**到备份；改端口**延后删旧端口**（先确认新端口可连，防锁死）；防火墙卸载**不再 flush 全表/改默认策略**（只删本脚本规则，避免裸奔与误删 NFT/代理规则）；DDNS IPv4 **严格校验**每段 0-255；服务操作统一 `svc_start/stop/restart` 封装（OpenRC/sysvinit 兼容）；默认网卡改用 `ip route get`；Caddy 配置**临时验证通过才写入**（失败自动还原） |
| **V3.5.8** | 修复 `bbr-tune.sh` 独立版缺失 4 个辅助函数（`ensure_conntrack_module` / `svc_daemon_reload` / `svc_enable` / `svc_disable`，提取时遗漏），独立运行限速 / 场景预设 / initcwnd 不再中断（主脚本不受影响） |
| **V3.5.7** | DDNS 状态区增加「最后一次 IP 变更时间 + 新旧 IP」显示（记录于 `/root/.cf_last_change`，PUT 成功时写入，卸载时清理） |
| **V3.5.6** | 新增 UDP 缓冲（`udp_rmem_min/wmem_min`，优化 QUIC/Hysteria2/TUIC）；场景预设加扩大出站端口范围 + `tcp_max_tw_buckets` + `fs.file-max`，防高并发端口/fd 耗尽；应用场景预设后自动检测代理 service 的 `LimitNOFILE`，偏低时询问写入 drop-in |
| **V3.5.5** | BBR 限速改 htb 整形 + fq pacing（多队列网卡保留 BBR pacing，旧 tbf 会废 pacing）；burst 随速率缩放；切换预设复位残留场景键；新增 32MB 缓冲档；修 BDP 双截断；line_landing ADV_WIN 1→2；UI 全面美化对齐（统一 menu_div/menu_group/menu_item，分隔线对齐 40 宽） |
| **V3.5.4** | bash-first：脚本头部加解释器守卫（非 bash 自动切换 / fail-fast 提示）；修复 DDNS 自动创建 A/AAAA 记录时内联 JSON 引号拼接错误（改用 printf 构建，原写法发出非法 JSON 导致建记录失败） |
| V3.5.3 | NFT 新增规则修改功能（逐项交互修改，应用失败自动回滚） |
| V3.5.2 | BBR 手动配置加场景选择前置层（中转/落地/线路落地/通用） |
| V3.5.1 | 场景预设注入转发参数（5 项）+ 仅中转追加 conntrack（3 项），自动 modprobe nf_conntrack |
| V3.5.0 | 智能向导菜单分组，新增 3 个场景化预设（relay/landing/line_landing） |
| V3.4.5 | DDNS 日志查看内部循环，按 0 立即返回 |
| V3.4.4 | 新增 iptables 本地端口转发子菜单 |
| V3.4.3 | NFT 菜单加安装/卸载，未安装时只显安装入口 |
| V3.4.2 | 修复 grep -c 返回 `0\n0` 导致 integer expression 报错 |
| V3.4.1 | BBR sysctl 精简到 15 个核心参数，按 4 组分类 |
| **V3.4.0** | 新增 NFT 转发管理模块（替代 iptables NAT 端口转发 + 整合入站白名单） |
| V3.3.5 | 清理 7 个死代码函数 + 提取重复的 iptables 清理逻辑 |
| V3.3.4 | DDNS 二次校验，避免查询失败误推 Telegram 通知 |
| V3.3.3 | less / 日志显示强制 UTF-8，避免中文乱码 |
| V3.3.2 | DDNS 日志按行数限制（500 条） |
| V3.2.5 | BBR 支持万兆 / 4G+ 内存（256/512/1024MB 缓冲区） |
| V3.2.3 | 修复 DDNS 模块定义两遍导致所有修复失效的 Bug |
| V3.2.1 | 无特权容器 sysctl 权限检测 |
| V3.2.0 | BBR sysctl 逐行写入，跳过 Alpine 不支持的参数 |
| V3.1.6 | Alpine ash 兼容（去除 bash 专属语法） |
| V3.0.4 | 快捷键改用纯软链接，不写 alias，避免冲突其他脚本 |
| V3.0.0 | 主菜单与 fork 同步，整合 BBR 智能向导 + DDNS 双栈 + Telegram |
