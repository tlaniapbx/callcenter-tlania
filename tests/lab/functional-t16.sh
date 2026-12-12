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

# Phase 9 functional test T16: update keeps data, remove leaves the Asterisk
# configuration clean. Run from the repo root on the operator machine
# (steps in tests/functional/T16.md):
#   tests/lab/functional-t16.sh
#
# It composes the VM-side step scripts tests/lab/remove-test.sh and
# tests/lab/update-test.sh and adds the end-to-end checks they lack:
#   0. baseline   if the module is installed (e.g. after lab.sh fresh), roll
#                 the VM back to the clean snapshot; sync the working tree
#   1. snapshot   remove-test.sh snapshot: copy the four Asterisk files the
#                 module edits and the menu row count, before any install
#   2. install    install-tlania-callcenter.sh -l exits 0, dialer active
#   3. prepare    update-test.sh prepare: seed an agent, a campaign with a
#                 calls row, a queue with a call_entry row, change a
#                 valor_config value, record counts/hashes
#   4. update     update-test.sh update, then update-test.sh again: both
#                 exit 0, data/db.conf/ECCP certificate/menu rows unchanged,
#                 dialer active, no new Warning/Deprecated/Fatal lines
#   5. remove     remove-test.sh remove (no --purge): no artifact left,
#                 Asterisk files byte-identical to the snapshot, database
#                 and user kept; update-test.sh kept: seeded data still in
#                 the database; no marker block left; asterisk -rx
#                 'core reload' logs no error from the module's contexts,
#                 parking lot or modules
#   6. reinstall  install-tlania-callcenter.sh -l exits 0; update-test.sh
#                 verify: seeded data, db.conf, certificate, menu rows
#                 unchanged and the dialer active
#   7. purge      remove-test.sh purge: database and user dropped
#                 (skipped with T16_PURGE=0)
#
# Environment (same as tests/lab/lab.sh; no secrets):
#   LAB_VM / LAB_VMID  test VM (default: tlania-vm206 / 206)
#   T16_ROLLBACK       auto (default: roll back only when the module is
#                      installed), always, or never
#   T16_PURGE          1 (default) runs step 7, 0 skips it
# No credential is read or printed (MariaDB is reached as root over the unix
# socket on the VM). Exit 0 only when every check passes.
set -uo pipefail

export LAB_VM=${LAB_VM:-tlania-vm206}
export LAB_VMID=${LAB_VMID:-206}
[ -d "$HOME/.config/tlania/bin" ] && export PATH="$HOME/.config/tlania/bin:$PATH"
ROLLBACK=${T16_ROLLBACK:-auto}
PURGE=${T16_PURGE:-1}
REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
LAB="$REPO_ROOT/tests/lab/lab.sh"
SRC=/usr/src/callcenter-tlania

case "$ROLLBACK" in auto|always|never) ;; *) sed -n '12,50p' "$0"; exit 2 ;; esac
case "$PURGE" in 0|1) ;; *) echo "T16_PURGE must be 0 or 1" >&2; exit 2 ;; esac
case "${1:-}" in '') ;; *) sed -n '12,50p' "$0"; exit 2 ;; esac

FAILED=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; FAILED=1; }

# Run a VM-side command through lab.sh exec, prefix its output with the step
# name and fail the step when it exits non-zero or prints a FAIL line.
step() {
    local name=$1 out rc=0
    shift
    echo "-- $name"
    out="$("$LAB" exec "$@" 2>&1)" || rc=$?
    printf '%s\n' "$out" | sed -E "s/^(PASS|FAIL):? /\\1 $name: /"
    if [ "$rc" -ne 0 ] || grep -qE '^FAIL' <<<"$out"; then
        fail "$name: step exited $rc"
        return 1
    fi
    return 0
}

installed() { "$LAB" exec 'test -e /etc/systemd/system/tlania-dialer.service || test -d /opt/tlania/dialer || test -d /usr/share/tlania/callcenter' >/dev/null 2>&1; }

# Run the installer from the synced checkout (not lab.sh install: a re-sync
# would drop the update-test marker from the source tree).
install_step() {
    step "$1" "bash -s" <<EOF
rc=0
cd $SRC && bash build/tlania/install-tlania-callcenter.sh -l > /root/cc-t16-$1.log 2>&1 || rc=\$?
tail -n 5 /root/cc-t16-$1.log | sed 's/^/  | /'
if [ "\$rc" -eq 0 ]; then echo "PASS: install-tlania-callcenter.sh -l exits 0"; else echo "FAIL: install-tlania-callcenter.sh -l exits \$rc"; fi
for _ in \$(seq 1 30); do systemctl is-active --quiet tlania-dialer && break; sleep 2; done
if systemctl is-active --quiet tlania-dialer; then echo "PASS: tlania-dialer active"; else echo "FAIL: tlania-dialer \$(systemctl is-active tlania-dialer)"; fi
EOF
}

echo "== T16 on $LAB_VM (VMID $LAB_VMID), rollback $ROLLBACK, purge $PURGE"

# 0. Baseline: the snapshot must be taken before the module is installed.
echo "-- baseline"
if [ "$ROLLBACK" = always ] || { [ "$ROLLBACK" = auto ] && installed; }; then
    "$LAB" rollback || { fail "baseline: lab.sh rollback failed"; echo "FAIL T16"; exit 1; }
fi
if installed; then
    fail "baseline: the module is installed; the pre-install snapshot needs a clean VM (T16_ROLLBACK=auto or always)"
    echo "FAIL T16"
    exit 1
fi
pass "baseline: module not installed on $LAB_VM"
"$LAB" sync >/dev/null || { fail "baseline: lab.sh sync failed"; echo "FAIL T16"; exit 1; }
pass "baseline: working tree synced to $SRC"

# 1-2. Snapshot the Asterisk files and menu rows, then install.
step snapshot "bash $SRC/tests/lab/remove-test.sh snapshot" \
    && install_step install \
    && step prepare "bash $SRC/tests/lab/update-test.sh prepare" \
    || { echo "FAIL T16"; exit 1; }

# 4. Update twice.
step update "bash $SRC/tests/lab/update-test.sh update"
step update-again "bash $SRC/tests/lab/update-test.sh again"

# 5. Remove without --purge, then the end-to-end checks remove-test lacks.
if step remove "bash $SRC/tests/lab/remove-test.sh remove"; then
    step remove-kept "bash $SRC/tests/lab/update-test.sh kept"
    step remove-clean "bash -s" <<'EOF'
FILES=(/etc/asterisk/extensions_custom.conf /etc/asterisk/res_parking_custom_general.conf
       /etc/asterisk/modules_custom.conf /etc/asterisk/modules.conf)
SNAP=/root/cc-remove-pre
CONTEXTS=(llamada_agendada agent-login atxfer-hold atxfer-consult cbxfer-consult cbxfer-done)
PATTERN='extensions_custom|res_parking_custom|modules_callcenter|modules_custom|agents\.conf|app_agent_pool|callcenter|CALL-CENTER|llamada_agendada|agent-login|atxfer-|cbxfer-'
for f in "${FILES[@]}"; do
    n=$(grep -c 'ISSABEL CALL-CENTER' "$f" 2>/dev/null)
    if [ "${n:-0}" -eq 0 ]; then echo "PASS: no ISSABEL CALL-CENTER marker line in $f"; else echo "FAIL: $n ISSABEL CALL-CENTER marker lines in $f"; fi
    d="$(diff "$SNAP/$(basename "$f")" "$f" 2>&1)"
    if [ -z "$d" ]; then echo "PASS: diff against the pre-install copy of $(basename "$f") is empty"; else echo "FAIL: $(basename "$f") differs from the pre-install copy:"; printf '%s\n' "$d" | head -n 20 | sed 's/^/  ! /'; fi
done
LOG=/var/log/asterisk/full
[ -f "$LOG" ] || LOG=/var/log/asterisk/messages
off=$(stat -c %s "$LOG")
out="$(asterisk -rx 'core reload' 2>&1)"; rc=$?
sleep 5
if [ "$rc" -eq 0 ] && ! grep -qiE 'error|fail|unable' <<<"$out"; then
    echo "PASS: asterisk -rx 'core reload' exits 0 without error output"
else
    echo "FAIL: asterisk -rx 'core reload' exit $rc: $out"
fi
errs="$(tail -c +"$(( off + 1 ))" "$LOG" | grep -E '(ERROR|WARNING)\[')"
mod="$(grep -E "$PATTERN" <<<"$errs")"
if [ -z "$mod" ]; then
    echo "PASS: no ERROR/WARNING line about the module's files, contexts, parking lot or modules in $LOG after core reload"
else
    echo "FAIL: core reload logged module-related ERROR/WARNING lines:"
    printf '%s\n' "$mod" | head -n 20 | sed 's/^/  ! /'
fi
other=$(grep -c . <<<"$errs")
[ "$other" -eq 0 ] || { echo "     (core reload logged $other ERROR/WARNING lines in total, none module-related:)"; printf '%s\n' "$errs" | head -n 10 | sed 's/^/       /'; }
for c in "${CONTEXTS[@]}"; do
    if asterisk -rx "dialplan show $c" 2>&1 | grep -q "There is no existence of '$c' context"; then
        echo "PASS: context $c not loaded after core reload"
    else
        echo "FAIL: context $c still loaded after core reload"
    fi
done
if asterisk -rx 'parking show' 2>&1 | grep -q callcenter_hold; then echo "FAIL: parking lot callcenter_hold still loaded"; else echo "PASS: parking lot callcenter_hold not loaded after core reload"; fi
if asterisk -rx 'module show like app_agent_pool' 2>&1 | grep -q '^app_agent_pool'; then echo "FAIL: app_agent_pool.so still loaded"; else echo "PASS: app_agent_pool.so not loaded after core reload"; fi
EOF

    # 6. Reinstall: the kept data is picked up again.
    install_step reinstall \
        && step reinstall-verify "bash $SRC/tests/lab/update-test.sh verify"

    # 7. Purge.
    if [ "$PURGE" = 1 ]; then
        step purge "bash $SRC/tests/lab/remove-test.sh purge"
    else
        echo "-- purge skipped (T16_PURGE=0)"
    fi
fi

if [ "$FAILED" -eq 0 ]; then
    echo "PASS T16"
    exit 0
fi
echo "FAIL T16"
exit 1
