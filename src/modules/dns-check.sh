# 只读诊断。与 STUN 模块一样，内嵌 Python 标准库处理地址、并发与结构化响应。
dns_check_probe() {
    local NETWORK=unknown
    if command -v ip >/dev/null && command -v sysctl >/dev/null; then
        NETWORK=$(dns_detect_network) || NETWORK=unknown
    fi
    python3 -I - "$1" "$NETWORK" <<'DNS_CHECK_PY'
import ipaddress
import json
import queue
import secrets
import socket
import subprocess
import sys
import threading
import time

PROVIDERS = {
    "Cloudflare": ("cloudflare-dns.com", "dns-query", "1.1.1.1", "[2606:4700:4700::1111]"),
    "Google": ("dns.google", "resolve", "8.8.8.8", "[2001:4860:4860::8888]"),
}
TYPES = {"A": 4, "AAAA": 6}
NAT64 = ipaddress.ip_network("64:ff9b::/96")


def system_lookup(name):
    # 末尾加点，避免本机 search 域将随机名称变成内网名称。
    try:
        records = socket.getaddrinfo(name + ".", None, 0, socket.SOCK_STREAM)
        return {ipaddress.ip_address(r[4][0].split("%")[0]) for r in records}
    except socket.gaierror as exc:
        if exc.errno in (socket.EAI_NONAME, getattr(socket, "EAI_NODATA", None)):
            return set()
        return "系统解析失败"


def decode(body, name, kind):
    data = json.loads(body)
    expected = 1 if kind == "A" else 28
    question, = data["Question"]
    if (question["name"].lower().rstrip(".") != name or question["type"] != expected
            or data.get("TC") or data["Status"] not in (0, 3)):
        return "响应异常"
    answers = data.get("Answer", [])
    if data["Status"] == 3:
        if any(r["type"] in (1, 28) for r in answers):
            return "响应矛盾"
        return "NXDOMAIN"
    # 跟随本次响应中的别名，忽略不属于问题或别名链的附加地址。
    aliases = {r["name"].lower().rstrip("."): r["data"].lower().rstrip(".")
               for r in answers if r["type"] == 5}
    seen = set()
    while name in aliases:
        if name in seen:
            return "别名循环"
        seen.add(name)
        name = aliases[name]
    ips = {ipaddress.ip_address(r["data"]) for r in answers
           if r["type"] == expected and r["name"].lower().rstrip(".") == name}
    if not ips and not any(r["type"] == 6 and ("." + name).endswith("." + r["name"].lower().rstrip("."))
                           for r in data.get("Authority", [])):
        return "缺少否定记录"
    if any(ip.version != TYPES[kind] for ip in ips):
        return "响应不完整"
    return ips


def reference(provider, name, kind):
    host, path, v4, v6 = PROVIDERS[provider]
    url = "https://{}/{}?name={}&type={}".format(host, path, name, kind)
    # 禁用 curlrc、代理和重定向。指定连接 IP，HTTPS 仍以原域名验证证书。
    for addr in (v4, v6):
        result = subprocess.run([
            "curl", "-q", "-fs", "--noproxy", "*", "--proto", "=https",
            "--connect-timeout", "3", "--max-time", "5", "--max-filesize", "65536",
            "--resolve", "{}:443:{}".format(host, addr), "-H", "Accept: application/dns-json", url,
        ], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=6)
        if result.returncode in (51, 60, 77):
            return "证书校验失败"
        if not result.returncode:
            try:
                return decode(result.stdout, name, kind)
            except (KeyError, TypeError, ValueError, AttributeError, RecursionError):
                return "无效响应"
    return "DoH 不可达"


def collect(names):
    results = queue.Queue()

    def worker(key, func, args):
        try:
            value = func(*args)
        except (OSError, ValueError, subprocess.TimeoutExpired):
            value = "查询失败"
        results.put((key, value))

    tasks = [((name, "system"), system_lookup, (name,)) for name in names]
    for name in names:
        for kind in TYPES:
            for provider in PROVIDERS:
                tasks.append(((name, kind, provider), reference, (provider, name, kind)))
    deadline = time.monotonic() + 13
    for key, func, args in tasks:
        threading.Thread(target=worker, args=(key, func, args), daemon=True).start()
    values = {}
    for _ in tasks:
        try:
            key, value = results.get(timeout=max(0, deadline - time.monotonic()))
        except queue.Empty:
            break
        values[key] = value
    return values


def hosts_entries(path="/etc/hosts"):
    entries = set()
    try:
        with open(path, encoding="utf-8", errors="replace") as source:
            for line in source:
                entries.update(field.lower().rstrip(".") for field in line.split("#")[0].split()[1:])
    except OSError:
        return None
    return entries


def public(ip):
    return ip.is_global and not ip.is_multicast and not ip.is_reserved


def compare(local, left, right, negative, override, anchor):
    if override:
        return "check", "命中 /etc/hosts，先核对本地映射"
    if not isinstance(local, set):
        return "unknown", "系统解析失败或超时"
    if negative:
        if not all(ref == "NXDOMAIN" or ref == set() for ref in (left, right)):
            return "unknown", "两家未能共同确认随机域名无地址"
        if local:
            return "risk", "两家均无地址，系统却为随机域名返回地址，疑似重定向"
        return "ok", "未发现随机域名重定向"
    if left == right == "NXDOMAIN":
        if local:
            return "risk", "两家均返回域名不存在，系统却返回地址，疑似重定向"
        return "unknown", "域名不存在，请核对域名"
    if not isinstance(left, set) or not isinstance(right, set):
        return "unknown", "加密对照不完整或两家状态不同"
    if local and all(ip.version == 6 and ip in NAT64 for ip in local):
        return "check", "可能由 DNS64 合成，请核对 NAT64 配置"
    if not left and not right and not local:
        return "empty", "均无此类记录"
    if not left or not right:
        return "unknown", "缺少同类加密对照记录"
    if not local:
        return "check", "系统缺少此类记录，请检查协议栈和过滤规则"
    if all(public(ip) for ip in left | right) and any(not public(ip) and ip not in NAT64 for ip in local):
        return "risk", "系统额外返回非公网地址，请排查内网分流、过滤或劫持"
    if local <= (left | right):
        return "ok", "系统地址均在加密对照中"
    if anchor and left == right and not local.intersection(left):
        return "check", "固定测试域名与两家对照均不同，请换网络复核"
    return "check", "地址有差异，可能受 CDN、地域、缓存或分流影响"


def describe(value):
    if not isinstance(value, set):
        return value
    return ", ".join(str(ip) for ip in sorted(value)) or "无地址"


def report(names, values, hosts, network):
    levels = set()
    # 两个独立固定样本被引向同一地址，且都与双重对照完全不相交。
    unexpected = {}
    families = dict(zip(TYPES, network.split(":")))
    if hosts is None:
        print("  无法读取 /etc/hosts，本地映射未排除")
        levels.add("unknown")
    for name in names:
        print("\n  " + name)
        result = values.get((name, "system"), "超时")
        for kind, version in TYPES.items():
            local = ({ip for ip in result if ip.version == version}
                     if isinstance(result, set) else result)
            refs = [values.get((name, kind, p), "超时") for p in PROVIDERS]
            level, reason = compare(local, refs[0], refs[1], name == names[-1],
                                    name in (hosts or ()), name in ("one.one.one.one", "dns.google"))
            if (families.get(kind) == "false" and local == set() and name != names[-1]
                    and all(isinstance(r, set) and r for r in refs) and name not in (hosts or ())):
                level, reason = "skip", "未检测到对应网络地址，跳过缺失记录"
            if (level == "check" and name != names[-1] and local and hosts is not None
                    and name not in hosts and all(isinstance(r, set) and r for r in refs)
                    and local.isdisjoint(refs[0] | refs[1]) and all(public(ip) for ip in local)):
                for ip in local:
                    if ip in unexpected and unexpected[ip].isdisjoint(refs[0] | refs[1]):
                        level, reason = "risk", "两个独立测试域名指向同一异常地址，疑似重定向"
                    unexpected[ip] = refs[0] | refs[1]
            levels.add(level)
            print("    {}  {}".format(kind, reason))
            if level not in ("ok", "empty", "skip") or local:
                print("      系统        " + describe(local))
            if level not in ("ok", "empty", "skip"):
                for provider, value in zip(PROVIDERS, refs):
                    print("      {:12}{}".format(provider, describe(value)))
    if "risk" in levels:
        return 2, "疑似 DNS 重定向或过滤，需进一步核实"
    if "unknown" in levels:
        return 3, "证据不足，无法判断"
    if "check" in levels:
        return 1, "有解析差异，尚不能判定劫持"
    if not all(values.get((n, "system")) for n in names[:-1]):
        return 3, "证据不足，无法判断"
    return 0, "本次样本未发现明显劫持迹象"


def main(custom, network):
    names = [custom] if custom else ["one.one.one.one", "dns.google"]
    names.append("vps-check-" + secrets.token_hex(8) + ".example.com")
    code, summary = report(names, collect(names), hosts_entries(), network)
    print("\n  检测结论  " + summary)
    return code


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1], sys.argv[2]))
    except (OSError, RuntimeError):
        print("  检测未完成，请检查本机资源和依赖。")
        sys.exit(3)
DNS_CHECK_PY
}

dns_check_advice() {
    local RESULT="$1" MODE="$2"
    echo ""
    echo "  防劫持建议"
    case "$RESULT" in
        0) ui_hint "无需仅因本次检测更换 DNS。结果仅覆盖上述样本。" ;;
        1|2)
            ui_hint "先核对 /etc/hosts、VPN 分流、广告过滤和 DHCP 下发的 DNS。"
            ui_hint "若仅代理或浏览器异常，请检查 Xray 或浏览器自己的 DNS 设置。"
            ui_hint "换一条可信网络复测同一域名，核对站点证书，勿跳过 HTTPS 验证。"
            ;;
        *) ui_hint "检查域名、系统时间、CA 证书和两家 DoH 的 TCP 443 连通性后重试。" ;;
    esac
    case "$MODE" in
        yes) ui_hint "已启用严格 DoT。若异常持续，请检查网卡路由域、上游和应用独立 DNS。" ;;
        mixed) ui_hint "用 resolvectl dnsovertls 和 resolvectl domain 排查网卡覆盖或分流。" ;;
        unsupported) ui_hint "请在当前 DNS 后端配置可信 DoH / DoT。OpenWrt 可由 dnsmasq 转交本地加密解析器。" ;;
        unknown) ui_hint "先核对 resolvectl status，确认系统实际使用的解析服务。" ;;
        *)
            ui_hint "DNS 菜单选 8 可启用严格 DoT，验证证书和 TCP 853，成功后再次检测。"
            ui_hint "保留原 SSH 会话并用新连接确认网络。未确认会在 180 秒后回滚。"
            ui_hint "若 853 受限，可在受信任的本地解析器中配置 DoH（HTTPS 443）。"
            ;;
    esac
}

dns_hijack_check() {
    local DOMAIN="${1:-}" MODE RESULT=0 CMD
    for CMD in python3 curl; do
        command -v "$CMD" >/dev/null || { error "缺少 $CMD，检测需要 Python 3、curl 和 CA 证书"; return 3; }
    done
    python3 -I -c 'import sys; sys.exit(sys.version_info < (3, 6))' 2>/dev/null ||
        { error "检测需要 Python 3.6 或更高版本"; return 3; }
    if [ -n "$DOMAIN" ]; then
        DOMAIN=$(ddns_domain_normalize "$DOMAIN") &&
            [[ "$DOMAIN" =~ \.[a-z][a-z0-9-]*$ && ! "$DOMAIN" =~ \.(local|localhost|lan|internal|corp|home|test|invalid|onion|arpa)$ ]] ||
            { error "请输入公开域名，勿输入 IP、网址或内网名称"; return 3; }
    fi
    MODE=$(dns_dot_mode)
    dns_dot_status
    dns_show_current "  当前 DNS"
    ui_hint "只读检测，向系统、Cloudflare 和 Google 查询 A / AAAA，最多等待约 13 秒。"
    dns_check_probe "$DOMAIN" || RESULT=$?
    case "$RESULT" in
        0|1|2|3) ;;
        *) error "检测未完成"; RESULT=3 ;;
    esac
    dns_check_advice "$RESULT" "$MODE"
    return "$RESULT"
}

dns_check_menu() {
    local CH DOMAIN
    while true; do
        print_header "DNS 劫持检测与防护"
        ui_hint "系统解析与 Cloudflare、Google 的 HTTPS 加密解析对比。"
        ui_hint "附测 example.com 随机子域名。仅查询公开域名，不修改系统配置。"
        menu_item "1" "快速检测（one.one.one.one / dns.google）"
        menu_item "2" "指定公开域名检测"
        menu_item "3" "查看防劫持建议"
        menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
        menu_read CH '选择检测 [0-3]: ' || return 0
        case "$CH" in
            0) return 0 ;;
            1) dns_hijack_check || true ;;
            2)
                ui_hint "域名会发送给两家公共 DoH 服务，请勿输入内部或敏感域名。"
                menu_pair "0" "返回上级" "00" "退出脚本" "$RED" "$RED"
                menu_read DOMAIN '公开域名（如 github.com）: ' || return 0
                case "$DOMAIN" in 0|"") continue ;; esac
                dns_hijack_check "$DOMAIN" || true ;;
            3) dns_dot_status; dns_check_advice 1 "$(dns_dot_mode)" ;;
            *) warn "无效选项"; continue ;;
        esac
        ui_pause
    done
}
