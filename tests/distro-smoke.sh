#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
bash -n "$ROOT/SSH-Hardening.sh"
"$ROOT/tests/smoke.sh"

case "${EXPECTED_PM:-}" in
    apt) command -v apt-get >/dev/null ;;
    apk) command -v apk >/dev/null ;;
    dnf) command -v dnf >/dev/null ;;
    *) echo "Unknown EXPECTED_PM=${EXPECTED_PM:-}" >&2; exit 1 ;;
esac

# These install and remove real packages: only inside the disposable CI containers.
[ "${QGA_REAL_PACKAGE_TEST:-}" != 1 ] || bash "$ROOT/tests/qga-distro.sh"
[ "${KERNEL_REAL_PACKAGE_TEST:-}" != 1 ] || bash "$ROOT/tests/kernel-distro.sh"

echo "Distribution smoke test passed for $EXPECTED_PM."
