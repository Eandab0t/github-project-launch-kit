#!/usr/bin/env bash
# The kit's value is precision, so this repository has to survive its own scan.
#
# Fails on any finding the scan reports with severity "error", whatever detector
# produced it and whatever category it lands in: a detector added later needs no
# entry here. Warnings stay advisory on purpose -- they are the machine-specific
# paths this README prints to show what the check looks for, the missing-manifest
# note a shell-only tool gets, and fixture paths the suites create -- so they are
# listed with a count rather than failing the build.
#
# Reads either port's JSON: the Bash side writes one finding per line, the
# PowerShell side writes one field per line, so every match is whitespace-tolerant.
#
# Read-only: no network, no secrets, no gh. Pass a JSON report as $1 to check a
# saved scan instead of running one.
set -u

root=$(cd "$(dirname "$0")/.." && pwd)
report=${1:-}
scratch=""
if [ -z "$report" ]; then
    scratch=$(mktemp "${TMPDIR:-/tmp}/launch-kit-self-scan.XXXXXX") || exit 2
    trap 'rm -f "$scratch"' EXIT
    # A non-zero exit is the tool's normal dry-run verdict, not this gate's.
    bash "$root/launch-kit.sh" --json >"$scratch" 2>&1 || true
    report=$scratch
fi

if [ ! -f "$report" ]; then
    echo "::error::no self-scan report at $report"
    exit 1
fi

# An empty or broken report must not pass as "clean": that is what a crashed
# scan looks like, and a gate that cannot read its input proves nothing.
if ! grep -Eq '"tool"[[:space:]]*:[[:space:]]*"github-project-launch-kit"' "$report" ||
   ! grep -Eq '"findings"[[:space:]]*:' "$report"; then
    echo "::error::the self-scan produced no readable JSON report"
    cat "$report"
    exit 1
fi

errors=$(grep -Ec '"severity"[[:space:]]*:[[:space:]]*"error"' "$report" || true)
warnings=$(grep -Ec '"severity"[[:space:]]*:[[:space:]]*"warning"' "$report" || true)

if [ "${errors:-0}" -gt 0 ]; then
    echo "::error::the scan reports ${errors} error finding(s) in this repository"
    grep -E '"severity"[[:space:]]*:[[:space:]]*"error"' "$report"
    exit 1
fi

printf 'self-scan: 0 error findings, %s advisory warning(s)\n' "${warnings:-0}"
if [ "${warnings:-0}" -gt 0 ]; then
    # One finding per line (the Bash port) can be shown whole; a field-per-line
    # report (the PowerShell port) can only be counted without a JSON parser.
    if grep -Eq '"category".*"severity"|"severity".*"category"' "$report"; then
        grep -E '"severity"[[:space:]]*:[[:space:]]*"warning"' "$report" |
            sed 's/^[[:space:]]*/  advisory: /'
    else
        echo '  (report prints one field per line; advisory warnings counted only)'
    fi
fi
exit 0
