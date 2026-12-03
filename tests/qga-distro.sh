#!/usr/bin/env bash
# Real-package QEMU Guest Agent test: installs qemu-guest-agent, runs a real qemu-ga on a unix
# socket, compares the module's RPC verdicts with the agent's own guest-info answer, then removes
# and restores the package. It changes installed packages, so it only runs in the disposable
# containers of distro-smoke.yml and on the CI runner itself, which adds a real systemd
# (QGA_REAL_PACKAGE_TEST=1).
set -euo pipefail

[ "${QGA_REAL_PACKAGE_TEST:-}" = 1 ] || { echo "QGA distro test skipped (QGA_REAL_PACKAGE_TEST is not 1)."; exit 0; }
[ "$(id -u)" = 0 ] || { echo "QGA distro test needs root" >&2; exit 1; }

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
AGENT_PID=""
stop_agent() {
    local TRIES=50
    [ -n "$AGENT_PID" ] || return 0
    kill "$AGENT_PID" 2>/dev/null || true
    while kill -0 "$AGENT_PID" 2>/dev/null && [ "$TRIES" -gt 0 ]; do
        TRIES=$((TRIES - 1))
        sleep 0.1
    done
    kill -9 "$AGENT_PID" 2>/dev/null || true
    AGENT_PID=""
}
cleanup() { stop_agent; rm -rf "$TMP"; }
trap cleanup EXIT
export VPS_TOOLS_TEST_MODE=1 VPS_AUDIT_LOG="$TMP/audit.log" DEBIAN_FRONTEND=noninteractive
# shellcheck source=/dev/null
source "$ROOT/SSH-Hardening.sh"
fail() { echo "QGA distro: $*" >&2; exit 1; }
MISMATCHES=0

case "${EXPECTED_PM:-}" in
    apt) apt-get update -qq >/dev/null; apt-get install -y qemu-guest-agent >/dev/null ;;
    apk) apk add --no-cache qemu-guest-agent >/dev/null ;;
    dnf) dnf install -y qemu-guest-agent >/dev/null ;;
    *) fail "unknown EXPECTED_PM=${EXPECTED_PM:-}" ;;
esac

BIN=$(command -v qemu-ga) || fail 'qemu-ga not on PATH after install'
BIN=$(readlink -f "$BIN")
HELP=$("$BIN" --help 2>&1 || true)
echo "== $("$BIN" --version)"
for FILE in /lib/systemd/system/qemu-guest-agent.service /usr/lib/systemd/system/qemu-guest-agent.service \
    /etc/default/qemu-guest-agent /etc/sysconfig/qemu-ga /etc/conf.d/qemu-guest-agent /etc/qemu/qemu-ga.conf; do
    [ -f "$FILE" ] && [ ! -L "$FILE" ] || continue
    echo "-- $FILE"; grep -vE '^[[:space:]]*(#|$)' "$FILE" || true
done

cat > "$TMP/truth.py" << 'TRUTH_EOF'
import json, socket, sys
s = socket.socket(socket.AF_UNIX)
s.settimeout(10)
s.connect(sys.argv[1])
s.sendall(b'{"execute":"guest-info"}\n')
buf = b''
while b'\n' not in buf:
    chunk = s.recv(65536)
    if not chunk:
        break
    buf += chunk
reply = json.loads(buf.split(b'\n')[0])
if 'return' not in reply:
    # guest-info itself is disabled: there is nothing to compare against.
    sys.exit(3)
commands = reply['return']['supported_commands']
enabled = {c['name'] for c in commands if c['enabled']}
print(' '.join(r for r in sys.argv[2:] if r in enabled))
TRUTH_EOF

# Returns 1 when this qemu-ga version refuses the arguments or configuration.
start_agent() {
    local TRIES=50
    stop_agent
    rm -f "$TMP/qga.sock" "$TMP/qga.pid"
    "$BIN" -m unix-listen -p "$TMP/qga.sock" -t "$TMP" -f "$TMP/qga.pid" -l "$TMP/qga.log" -d "$@" \
        >/dev/null 2>&1 || return 1
    while [ "$TRIES" -gt 0 ]; do
        [ -S "$TMP/qga.sock" ] && [ -s "$TMP/qga.pid" ] && break
        TRIES=$((TRIES - 1))
        sleep 0.1
    done
    [ -s "$TMP/qga.pid" ] || return 1
    AGENT_PID=$(cat "$TMP/qga.pid")
    kill -0 "$AGENT_PID" 2>/dev/null
}

# The module must report exactly the dangerous RPCs the running agent says are enabled.
check_case() {
    local LABEL="$1" WANT RC=0
    # shellcheck disable=SC2086 # the RPC list is split on purpose
    WANT=$(python3 "$TMP/truth.py" "$TMP/qga.sock" $QGA_DANGER_RPCS) || RC=$?
    [ "$RC" != 3 ] || { echo "skip $LABEL: guest-info is disabled, nothing to compare"; return 0; }
    [ "$RC" = 0 ] || fail "$LABEL: agent did not answer guest-info"
    qga_detect
    [ "$QGA_PIDS" = "$AGENT_PID" ] || fail "$LABEL: process not detected (module: '$QGA_PIDS', real: $AGENT_PID)"
    [ "$QGA_BIN" = "$BIN" ] || fail "$LABEL: binary '$QGA_BIN' differs from $BIN"
    if [ "$QGA_EXPOSED" = "$WANT" ]; then
        echo "ok   $LABEL: [${WANT:-none}]"
    else
        echo "FAIL $LABEL: module says [$QGA_EXPOSED], agent says [$WANT]"
        MISMATCHES=$((MISMATCHES + 1))
    fi
}
run_case() {
    local LABEL="$1"; shift
    if start_agent "$@"; then check_case "$LABEL"; else echo "skip $LABEL: this qemu-ga rejects it"; fi
}

run_case 'default'
[ -n "$AGENT_PID" ] || fail 'qemu-ga does not start with default options'
[[ "$QGA_VERSION" =~ ^[0-9] ]] || fail "package version not parsed: '$QGA_VERSION'"
qga_status_print

run_case '-b LIST' -b guest-exec,guest-file-open
run_case '-bLIST' -bguest-set-user-password
case "$HELP" in *--block-rpcs*) run_case '--block-rpcs=LIST' --block-rpcs=guest-exec,guest-set-user-password ;; esac
case "$HELP" in *--blacklist*) run_case '--blacklist=LIST' --blacklist=guest-exec,guest-set-user-password ;; esac
case "$HELP" in *--allow-rpcs*)
    run_case '--allow-rpcs=LIST' --allow-rpcs=guest-info,guest-ping,guest-sync,guest-sync-delimited,guest-set-user-password
    run_case '-a LIST' -a guest-info,guest-ping,guest-sync,guest-sync-delimited,guest-file-open ;;
esac

# Configuration file keys and separators, through both QGA_CONF and -c/--config.
for KEY in block-rpcs blacklist allow-rpcs; do
    for SEP in ',' ', ' ';'; do
        LIST="guest-exec${SEP}guest-file-open"
        [ "$KEY" != allow-rpcs ] || LIST="guest-info${SEP}guest-ping${SEP}guest-sync${SEP}guest-sync-delimited${SEP}guest-exec"
        printf '[general]\n%s = %s\n' "$KEY" "$LIST" > "$TMP/qga.conf"
        QGA_CONF="$TMP/qga.conf" run_case "QGA_CONF $KEY with '$SEP'"
    done
done
printf '[general]\nblock-rpcs = guest-exec \n' > "$TMP/qga.conf"
QGA_CONF="$TMP/qga.conf" run_case 'QGA_CONF value with trailing space'
printf '[other]\nblock-rpcs=guest-exec\n' > "$TMP/qga.conf"
QGA_CONF="$TMP/qga.conf" run_case 'QGA_CONF key outside [general]'
printf '  [general]\n  block-rpcs=guest-exec\n' > "$TMP/qga.conf"
QGA_CONF="$TMP/qga.conf" run_case 'QGA_CONF indented lines'
printf '[general]\nblock-rpcs=guest-set-user-password\n' > "$TMP/qga.conf"
case "$HELP" in *--config*) run_case '-c FILE' -c "$TMP/qga.conf" ;; esac

# The distribution's own service defaults (RHEL family filters RPCs through /etc/sysconfig).
if [ -f /etc/sysconfig/qemu-ga ]; then
    DISTRO_ARGS=$(
        # shellcheck source=/dev/null
        . /etc/sysconfig/qemu-ga
        if [ -n "${FILTER_RPC_ARGS:-}" ]; then echo "$FILTER_RPC_ARGS"
        elif [ -n "${BLOCK_RPCS:-}" ]; then echo "--block-rpcs=$BLOCK_RPCS"
        elif [ -n "${BLACKLIST_RPC:-}" ]; then echo "--blacklist=$BLACKLIST_RPC"
        fi
    )
    # shellcheck disable=SC2086 # service arguments are split like systemd does
    [ -z "$DISTRO_ARGS" ] || run_case 'distribution service defaults' $DISTRO_ARGS
fi

[ "$MISMATCHES" = 0 ] || fail "$MISMATCHES RPC verdict(s) differ from the running agent"

# Removal: a running agent, the real package manager, then restore.
start_agent || fail 'qemu-ga does not restart with default options'
if systemd_available; then
    qga_detect
    case "$QGA_SVC" in
        static|enabled|indirect|disabled) echo "ok   systemd unit state before removal: $QGA_SVC" ;;
        *) fail "unexpected unit state before removal: $QGA_SVC" ;;
    esac
fi
BLOCKERS=$(qga_removal_blockers)
[ -z "$BLOCKERS" ] || fail "unexpected removal blockers: $BLOCKERS"
REMOVED_PID="$AGENT_PID"
OUTPUT=$(qga_remove <<< y 2>&1) || fail "removal failed: $OUTPUT"
AGENT_PID=""
[[ "$OUTPUT" = *'已卸载并屏蔽'* ]] || fail "removal summary missing: $OUTPUT"
kill -0 "$REMOVED_PID" 2>/dev/null && fail 'agent still running after removal'
[ -z "$(qga_pkg_version || true)" ] || fail 'package still installed after removal'
command -v qemu-ga >/dev/null 2>&1 && fail 'qemu-ga binary left behind'
if [ "$EXPECTED_PM" = apt ]; then
    [ -f "$QGA_APT_PIN_FILE" ] || fail 'apt pin missing'
    POLICY=$(apt-cache policy qemu-guest-agent 2>&1)
    grep -qiE '^(W|E):' <<< "$POLICY" && fail "apt complains about the pin file: $POLICY"
    # Nothing may bring the agent back: neither the package itself nor a package providing it
    # (Ubuntu 26.04 has qemu-guest-agent-hwe).
    for PKG in qemu-guest-agent qemu-guest-agent-hwe; do
        if apt-get -s install "$PKG" >/dev/null 2>&1; then
            apt-cache policy qemu-guest-agent qemu-guest-agent-hwe 2>&1 || true
            apt-get -s install "$PKG" 2>&1 | tail -8
            fail "apt pin does not block installing $PKG"
        fi
    done
fi
if systemd_available; then
    # The mask must survive the package purge and be what detection reports.
    [ "$(systemctl is-enabled qemu-guest-agent 2>/dev/null || true)" = masked ] || fail 'unit not masked after removal'
    [ "$(qga_service_state)" = masked ] || fail "masked unit reported as $(qga_service_state)"
    systemctl start qemu-guest-agent >/dev/null 2>&1 && fail 'masked unit can still be started'
    echo "ok   systemd mask"
fi
OUTPUT=$(qga_remove <<< y 2>&1)
[[ "$OUTPUT" = *'无需卸载'* ]] || fail "second removal did not report a clean system: $OUTPUT"
echo "ok   removal"

OUTPUT=$(qga_restore <<< y 2>&1) || fail "restore failed: $OUTPUT"
[ -n "$(qga_pkg_version || true)" ] || fail "package not reinstalled: $OUTPUT"
[ ! -e "$QGA_APT_PIN_FILE" ] || fail 'restore left the apt pin'
if systemd_available; then
    case "$(qga_service_state)" in
        masked|absent) fail "unit still $(qga_service_state) after restore" ;;
    esac
fi
echo "ok   restore"

# The same agent under its other package name, where the archive has it.
if [ "$EXPECTED_PM" = apt ] && apt-cache show qemu-guest-agent-hwe >/dev/null 2>&1; then
    apt-get install -y qemu-guest-agent-hwe >/dev/null
    qga_detect
    [ -n "$QGA_VERSION" ] && [ "$(qga_pkg_name)" = qemu-guest-agent-hwe ] || fail '-hwe package not detected'
    OUTPUT=$(qga_remove <<< y 2>&1) || fail "-hwe removal failed: $OUTPUT"
    [ -z "$(qga_pkg_version || true)" ] || fail '-hwe package still installed'
    OUTPUT=$(qga_restore <<< y 2>&1) || fail "-hwe restore failed: $OUTPUT"
    [ "$(qga_pkg_name)" = qemu-guest-agent-hwe ] && [ -n "$(qga_pkg_version || true)" ] || fail "-hwe not restored: $OUTPUT"
    echo "ok   -hwe package"
fi

echo "QGA distro test passed for $EXPECTED_PM."
