#!/usr/bin/env bash
# Tlania PBX
# Open Source IP Telephony and Unified Communications
# https://github.com/tlaniapbx
# Based on Issabel 5
#
# Copyright (C) 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
#
# SPDX-FileCopyrightText: 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
# SPDX-License-Identifier: GPL-2.0-or-later

# Phase 9 functional test T1: install on a clean snapshot. Run from the repo
# root on the operator machine (steps in tests/functional/T1.md):
#   tests/lab/functional-t1.sh [--checks-only]
#
# Full run (default):
#   1. tests/lab/lab.sh fresh (rollback to the clean snapshot + install -l);
#      PASS when it exits 0
#   2. the dialer unit is active
#   3. every menuid/parent pair of the synced menu.xml is registered in the
#      Tlania menu DB (/var/www/db/menu.db), without duplicates
#   4. tests/lab/web-smoke.sh agent_console campaign_out: HTTP 200 and no new
#      Notice/Warning/Deprecated/Fatal lines
#   5. a second tests/lab/lab.sh install exits 0, the dialer is still active
#      and the menu row count is unchanged (idempotent)
# --checks-only skips the rollback and both installs and runs checks 2-4 on
# the VM as it is (used to show a FAIL, e.g. with T1_UNIT=no-such-unit).
#
# Environment (same as tests/lab/lab.sh; no secrets):
#   LAB_VM / LAB_VMID  test VM (default: tlania-vm206 / 206)
#   LAB_SRC            source dir on the VM (default: /usr/src/callcenter-tlania)
#   T1_UNIT            dialer unit (default: tlania-dialer)
# No credential is read or printed. Exit 0 only when every check passes.
set -uo pipefail

export LAB_VM=${LAB_VM:-tlania-vm206}
export LAB_VMID=${LAB_VMID:-206}
[ -d "$HOME/.config/tlania/bin" ] && export PATH="$HOME/.config/tlania/bin:$PATH"
LAB_SRC=${LAB_SRC:-/usr/src/callcenter-tlania}
UNIT=${T1_UNIT:-tlania-dialer}
REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
LAB="$REPO_ROOT/tests/lab/lab.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

CHECKS_ONLY=0
case "${1:-}" in
    '') ;;
    --checks-only) CHECKS_ONLY=1 ;;
    *) sed -n '12,35p' "$0"; exit 2 ;;
esac

rc=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; rc=1; }
indent() { sed 's/^/     | /'; }

# Checks 2 and 3 on the VM. Prints PASS/FAIL lines and "MENU_ROWS <n>".
remote_checks() {
    "$LAB" exec "bash -s -- '$UNIT' '$LAB_SRC'" <<'EOF'
set -uo pipefail
UNIT=$1
SRC=$2
DB=/var/www/db/menu.db
XML=$SRC/menu.xml
state="$(systemctl is-active "$UNIT" 2>/dev/null)"
if [ "$state" = active ]; then
    echo "PASS dialer: systemctl is-active $UNIT = active"
else
    echo "FAIL dialer: systemctl is-active $UNIT = ${state:-unknown}"
fi
if [ ! -f "$XML" ] || [ ! -f "$DB" ]; then
    echo "FAIL menu: missing $XML or $DB"
    exit 0
fi
pairs="$(sed -n 's/.*menuid="\([^"]*\)".*parent="\([^"]*\)".*/\1|\2/p' "$XML")"
total=0
missing=()
while IFS='|' read -r id parent; do
    [ -n "$id" ] || continue
    total=$(( total + 1 ))
    n="$(sqlite3 "$DB" "SELECT COUNT(*) FROM menu WHERE id = '$id' AND IFNULL(IdParent, '') = '$parent'")"
    [ "$n" = 1 ] || missing+=("$id($n)")
done <<<"$pairs"
if [ "$total" -gt 0 ] && [ ${#missing[@]} -eq 0 ]; then
    echo "PASS menu: $total/$total menu.xml entries (call_center and its modules) registered once in $DB"
else
    echo "FAIL menu: $(( total - ${#missing[@]} ))/$total menu.xml entries registered once in $DB; wrong count: ${missing[*]}"
fi
echo "MENU_ROWS $(sqlite3 "$DB" 'SELECT COUNT(*) FROM menu')"
EOF
}

web_smoke() {
    local out
    if out="$("$LAB" exec "bash $LAB_SRC/tests/lab/web-smoke.sh agent_console campaign_out" 2>&1)"; then
        pass "web-smoke: agent_console and campaign_out HTTP 200, no new PHP error lines"
        printf '%s\n' "$out" | indent
    else
        fail "web-smoke: agent_console/campaign_out"
        printf '%s\n' "$out" | indent
    fi
}

run_checks() {
    local out
    out="$(remote_checks 2>&1)" || true
    printf '%s\n' "$out" | grep -E '^(PASS|FAIL) ' || true
    grep -q '^FAIL ' <<<"$out" && rc=1
    # Both checks must report PASS (a lost SSH session prints neither).
    [ "$(grep -cE '^PASS (dialer|menu):' <<<"$out")" -eq 2 ] || { echo "FAIL remote checks incomplete"; rc=1; }
    MENU_ROWS="$(sed -n 's/^MENU_ROWS \([0-9]*\)$/\1/p' <<<"$out")"
    web_smoke
}

echo "== T1 on $LAB_VM (VMID $LAB_VMID), dialer unit $UNIT"
MENU_ROWS=

if [ "$CHECKS_ONLY" -eq 0 ]; then
    t0=$(date +%s)
    if "$LAB" fresh > "$WORK/fresh.log" 2>&1; then
        pass "install: tests/lab/lab.sh fresh exit 0 ($(( $(date +%s) - t0 )) s)"
    else
        fail "install: tests/lab/lab.sh fresh exit non-zero; last lines:"
        tail -n 20 "$WORK/fresh.log" | indent
        echo "FAIL T1"
        exit 1
    fi
fi

run_checks
first_rows=$MENU_ROWS

if [ "$CHECKS_ONLY" -eq 0 ]; then
    t0=$(date +%s)
    if "$LAB" install > "$WORK/install2.log" 2>&1; then
        pass "reinstall: second tests/lab/lab.sh install exit 0 ($(( $(date +%s) - t0 )) s)"
    else
        fail "reinstall: second tests/lab/lab.sh install exit non-zero; last lines:"
        tail -n 20 "$WORK/install2.log" | indent
    fi
    out="$(remote_checks 2>&1)" || true
    if grep -q '^PASS dialer:' <<<"$out"; then
        pass "reinstall: $UNIT active after the second install"
    else
        fail "reinstall: $UNIT not active after the second install"
    fi
    second_rows="$(sed -n 's/^MENU_ROWS \([0-9]*\)$/\1/p' <<<"$out")"
    if [ -n "$first_rows" ] && [ "$first_rows" = "$second_rows" ] && grep -q '^PASS menu:' <<<"$out"; then
        pass "reinstall: menu rows unchanged ($first_rows), entries still registered once"
    else
        fail "reinstall: menu rows ${first_rows:-?} before, ${second_rows:-?} after, or entries not registered once"
    fi
fi

[ "$rc" -eq 0 ] && echo "PASS T1" || echo "FAIL T1"
exit "$rc"
