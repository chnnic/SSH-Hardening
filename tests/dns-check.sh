#!/usr/bin/env bash
# Execute the bundled probe with isolated fixtures. No DNS or HTTPS queries leave CI.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export VPS_TOOLS_TEST_MODE=1 NO_COLOR=1 LC_ALL=C
# shellcheck source=/dev/null
source "$ROOT/SSH-Hardening.sh"
fail() { echo "DNS check: $*" >&2; exit 1; }
python3 -I - "$ROOT/SSH-Hardening.sh" <<'PY'
import contextlib
import io
import ipaddress
import json
import pathlib
import socket
import subprocess
import sys
import tempfile
from unittest import mock

src = pathlib.Path(sys.argv[1]).read_text(encoding="utf8")
code = src.split("<<'DNS_CHECK_PY'\n", 1)[1].split("\nDNS_CHECK_PY\n", 1)[0]
probe = {"__name__": "fixture"}
exec(compile(code, "dns-check", "exec"), probe)

def ips(*items):
    return {ipaddress.ip_address(i) for i in items}

names = ["one.one.one.one", "dns.google", "vps-check-00.example.com"]
values = {}
for n, ip, ip6 in zip(names, ("1.1.1.1", "8.8.8.8"), ("2606:4700:4700::1111", "2001:4860:4860::8888")):
    values[n, "system"] = ips(ip, ip6)
    for provider in probe["PROVIDERS"]:
        values[n, "A", provider] = ips(ip)
        values[n, "AAAA", provider] = ips(ip6)
values[names[-1], "system"] = set()
for kind in ("A", "AAAA"):
    values[names[-1], kind, "Google"] = "NXDOMAIN"
    values[names[-1], kind, "Cloudflare"] = set()

def check(expected, phrase, changes, hosts=(), network="true:true"):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        status, label = probe["report"](names, {**values, **changes}, hosts, network)
    assert status == expected and phrase in out.getvalue()+label, (out.getvalue(), status, label)

first, second, random = names
check(0, "未发现明显", {})
check(0, "跳过缺失", {(first, "system"): ips("1.1.1.1")}, network="true:false")
check(1, "缺少此类", {(first, "system"): ips("1.1.1.1")})
check(1, "DNS64", {(first, "system"): ips("1.1.1.1", "64:ff9b::101:101")})
check(1, "/etc/hosts", {(first, "system"): ips("127.0.0.1")}, (first,))
check(1, "固定测试", {(first, "system"): ips("9.9.9.9")})
check(2, "非公网", {(first, "system"): ips("1.1.1.1", "10.0.0.1")})
check(2, "非公网", {(second, "system"): ips("::1")})
check(2, "随机域名返回地址", {(random, "system"): ips("9.9.9.9")})
check(2, "同一异常地址", {(first, "system"): ips("9.9.9.9"), (second, "system"): ips("9.9.9.9")})
check(3, "无法判断", {(random, "A", "Google"): "证书校验失败"})
check(3, "系统解析失败", {(first, "system"): "超时"})
check(3, "无法判断", {(first, "A", "Google"): "DoH 不可达"})
assert probe["compare"](ips("9.9.9.9"), ips("1.1.1.1"), ips("8.8.8.8"), False, False, False)[0] == "check"
assert probe["compare"](ips("9.9.9.9"), "NXDOMAIN", "NXDOMAIN", False, False, False)[0] == "risk"

with tempfile.TemporaryDirectory() as tmp:
    file = pathlib.Path(tmp) / "hosts"
    file.write_text("127.0.0.1 alias ONE.ONE.ONE.ONE. # dns.google\n")
    assert probe["hosts_entries"](file) == {"alias", first}

payload = {"Status":0, "Question":[{"name":"a.example.org.", "type":1}],
           "Answer":[{"name":"a.example.org", "type":5, "data":"b.example.org."},
                     {"name":"b.example.org", "type":1, "data":"1.1.1.1"},
                     {"name":"other", "type":1, "data":"127.0.0.1"}]}
decode = probe["decode"]
assert decode(json.dumps(payload), "a.example.org", "A") == ips("1.1.1.1")
assert decode(json.dumps(payload), first, "A") == "响应异常"
assert decode(json.dumps(payload), "a.example.org", "AAAA") == "响应异常"
assert decode(json.dumps(dict(payload, Status=2)), "a.example.org", "A") == "响应异常"
assert decode(json.dumps(dict(payload, Status=3)), "a.example.org", "A") == "响应矛盾"
assert decode(json.dumps(dict(payload, Status=3, Answer=[])), "a.example.org", "A") == "NXDOMAIN"
assert decode(json.dumps(dict(payload, Answer=[], Authority=[{"type":6,"name":"example.org."}])), "a.example.org", "A") == set()
assert decode(json.dumps(dict(payload, Answer=[])), "a.example.org", "A") == "缺少否定记录"
reference = probe["reference"]
with mock.patch.object(subprocess, "run") as run:
    run.return_value = subprocess.CompletedProcess([], 60, b"")
    assert reference("Google", first, "A") == "证书校验失败"
    assert run.call_count == 1
    run.return_value = subprocess.CompletedProcess([], 0, b"<html>")
    assert reference("Google", first, "A") == "无效响应"
    run.side_effect = [subprocess.CompletedProcess([], 7, b""),
                       subprocess.CompletedProcess([], 0, json.dumps(payload).encode())]
    assert reference("Cloudflare", "a.example.org", "A") == ips("1.1.1.1")
    for args, kwargs in run.call_args_list:
        cmd = args[0]
        assert cmd[:2] == ["curl", "-q"] and "--noproxy" in cmd and "--resolve" in cmd
        assert "-k" not in cmd and "-L" not in cmd and kwargs["timeout"] > 0
        assert cmd[-1].startswith("https://")
    assert "cloudflare-dns.com:443:[2606:4700:4700::1111]" in cmd
with mock.patch.object(socket, "getaddrinfo", side_effect=socket.gaierror(socket.EAI_AGAIN, "retry")):
    assert probe["system_lookup"](first) == "系统解析失败"
with mock.patch.object(socket, "getaddrinfo", side_effect=socket.gaierror(socket.EAI_NONAME, "none")):
    assert probe["system_lookup"](first) == set()
with mock.patch.object(socket, "getaddrinfo", return_value=[]), mock.patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 60, b"")):
    result = probe["collect"](names)
    assert len(result) == 15 and result[first, "A", "Google"] == "证书校验失败"
PY
safe_clear() { :; }
print_header() { echo "$1"; }
dns_show_current() { :; }
dns_detect_network() { echo true:true; }
dns_dot_status() { :; }
dns_dot_mode() { echo no; }
dns_dot_switch() { fail 'diagnosis changed resolver'; }
safety_arm() { fail 'unexpected write'; }
curl() { fail 'unexpected live request'; }
dns_check_probe() { echo "tested $1"; return 2; }
OUT=$(dns_menu <<< $'10\n1\n\n0\n0')
[[ "$OUT" = *劫持检测*tested*防劫持建议*严格* ]] || fail 'quick check navigation'
OUT=$(dns_check_menu <<< $'2\nGitHub.COM.\n\n0')
[[ "$OUT" = *'tested github.com'* ]] || fail 'domain normalization'
OUT=$(dns_check_menu <<< $'2\n0\n0'; echo BACK)
[[ "$OUT" = *BACK* && "$OUT" != *tested* ]] || fail '0 back'
OUT=$(dns_check_menu <<< 00; echo SURVIVED)
[[ "$OUT" != *SURVIVED* ]] || fail '00 exit'
for BAD in 'a.lan' 'test.local.' '10.0.0.1' 'single' 'https://github.com' 'a.com&cmd=x' '-example.com' 'foo.internal' 'a..org'; do
    RC=0
    OUT=$(dns_hijack_check "$BAD") || RC=$?
    [[ "$RC" = 3 && "$OUT" != *tested* ]] || fail "invalid input $BAD"
done
[[ "$(dns_check_advice 2 yes)" = *应用独立* ]] || fail 'strict advice'
[[ "$(dns_check_advice 3 unsupported)" = *OpenWrt* ]] || fail 'unsupported advice'
[[ "$(dns_check_advice 0 mixed)" = *resolvectl* ]] || fail 'mixed advice'
echo 'DNS hijack detection, DoH comparison, recommendations and navigation passed.'
