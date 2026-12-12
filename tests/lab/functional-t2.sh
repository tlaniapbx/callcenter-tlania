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

# Phase 9 functional test T2: agent login/logout of a PJSIP agent. Run from
# the repo root on the operator machine (steps in tests/functional/T2.md):
#   tests/lab/functional-t2.sh [--fresh]
#
# Default: tests/lab/lab.sh sync (copies the checkout, including
# tests/lab/sip-agent-login.sh, to the VM; the installed module is not
# touched), then the checks on the module as installed. --fresh runs
# tests/lab/lab.sh fresh first (rollback to the clean snapshot + install).
#
# On the VM it runs tests/lab/sip-agent-login.sh with QUEUE_CHECK=1, which
# seeds the PJSIP endpoint 9902 (self-registered), Asterisk queue 9890 with
# the dynamic member key QPENALTY/9890/agents/S9902, the call_center agent
# SIP/9902 (decision D5: SIP maps to PJSIP) and a temporary ECCP client with a
# random password that is never printed, restarts the dialer and, over ECCP
# (TLS, port 20005):
#   - loginagent SIP/9902 on extension 9902, getagentstatus reports online;
#   - asterisk -rx 'queue show 9890' lists the member SIP/9902;
#   - logoutagent, the member is gone from queue 9890, getagentstatus reports
#     offline and the call_center audit row of the session has datetime_end;
#   - no PHP Warning/Notice/Deprecated/Fatal in dialerd.log or the journal.
# Around that run this script also checks:
#   - tlania-dialer active before and after, NRestarts unchanged (no crash);
#   - no PHP Warning/Notice/Deprecated/Fatal line in journalctl -u
#     tlania-dialer and no new ERROR line in /var/log/asterisk/full since the
#     start of the test.
# The seeded rows and config are removed by sip-agent-login.sh on exit.
#
# Environment (same as tests/lab/lab.sh; no secrets):
#   LAB_VM / LAB_VMID  test VM (default: tlania-vm206 / 206)
#   LAB_SRC            source dir on the VM (default: /usr/src/callcenter-tlania)
#   T2_UNIT            dialer unit (default: tlania-dialer)
#   T2_POST_WAIT       seconds to watch the logs after logout (default: 30)
# No credential is read by this script; the ones on the VM stay there.
# Exit 0 only when every check passes.
set -uo pipefail

export LAB_VM=${LAB_VM:-tlania-vm206}
export LAB_VMID=${LAB_VMID:-206}
[ -d "$HOME/.config/tlania/bin" ] && export PATH="$HOME/.config/tlania/bin:$PATH"
LAB_SRC=${LAB_SRC:-/usr/src/callcenter-tlania}
UNIT=${T2_UNIT:-tlania-dialer}
POST_WAIT=${T2_POST_WAIT:-30}
REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
LAB="$REPO_ROOT/tests/lab/lab.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

FRESH=0
case "${1:-}" in
    '') ;;
    --fresh) FRESH=1 ;;
    *) sed -n '12,46p' "$0"; exit 2 ;;
esac
case "$POST_WAIT" in ''|*[!0-9]*) echo "T2_POST_WAIT must be a number of seconds" >&2; exit 2 ;; esac
case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T2_UNIT" >&2; exit 2 ;; esac

indent() { sed 's/^/     | /'; }

echo "== T2 on $LAB_VM (VMID $LAB_VMID), dialer unit $UNIT"
t0=$(date +%s)
if [ "$FRESH" -eq 1 ]; then
    step=fresh
    "$LAB" fresh > "$WORK/prep.log" 2>&1
else
    step=sync
    "$LAB" sync > "$WORK/prep.log" 2>&1
fi
if [ $? -eq 0 ]; then
    echo "PASS prepare: tests/lab/lab.sh $step exit 0 ($(( $(date +%s) - t0 )) s)"
else
    echo "FAIL prepare: tests/lab/lab.sh $step exit non-zero; last lines:"
    tail -n 20 "$WORK/prep.log" | indent
    echo "FAIL T2"
    exit 1
fi

out="$("$LAB" exec "bash -s -- '$UNIT' '$LAB_SRC' '$POST_WAIT'" 2>&1 <<'EOF'
set -uo pipefail
UNIT=$1
SRC=$2
POST_WAIT=$3
FULL=/var/log/asterisk/full
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Notice:|Fatal error|TypeError|Uncaught'
rc=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; rc=1; }

[ "$(id -u)" -eq 0 ] || { echo "FAIL run as root"; echo "REMOTE_RC 1"; exit 0; }
state="$(systemctl is-active "$UNIT" 2>/dev/null)"
if [ "$state" != active ]; then
    fail "precondition: systemctl is-active $UNIT = ${state:-unknown} (expected active)"
    echo "REMOTE_RC $rc"
    exit 0
fi
pass "precondition: $UNIT active"
nr0="$(systemctl show -p NRestarts --value "$UNIT")"
full0=$(( $(wc -l < "$FULL" 2>/dev/null || echo 0) + 1 ))
ts="$(date '+%Y-%m-%d %H:%M:%S')"

echo "-- tests/lab/sip-agent-login.sh (QUEUE_CHECK=1, POST_WAIT=$POST_WAIT)"
if QUEUE_CHECK=1 POST_WAIT="$POST_WAIT" bash "$SRC/tests/lab/sip-agent-login.sh" > /tmp/t2-login.out 2>&1; then
    login_rc=0
else
    login_rc=$?
fi
sed 's/^/     | /' /tmp/t2-login.out
for want in 'loginagent SIP/9902' 'getagentstatus SIP/9902: online' \
    'queue show 9890 lists member after login' 'queue show 9890 no longer lists' \
    'getagentstatus SIP/9902 after logout: offline' 'audit datetime_end'; do
    if grep -q "^OK   $want" /tmp/t2-login.out; then
        pass "login/logout: $want"
    else
        fail "login/logout: no OK line for '$want'"
    fi
done
if [ "$login_rc" -eq 0 ] && ! grep -q '^FAIL ' /tmp/t2-login.out; then
    pass "sip-agent-login.sh exit 0, every check OK"
else
    fail "sip-agent-login.sh exit $login_rc"
fi
rm -f /tmp/t2-login.out

# sip-agent-login.sh restarts the dialer on exit; let it come up again.
for _ in $(seq 1 30); do [ "$(systemctl is-active "$UNIT")" = active ] && break; sleep 1; done
state="$(systemctl is-active "$UNIT" 2>/dev/null)"
nr1="$(systemctl show -p NRestarts --value "$UNIT")"
if [ "$state" = active ] && [ "$nr1" = "$nr0" ]; then
    pass "dialer: $UNIT active after the test, NRestarts $nr0 -> $nr1 (no crash restart)"
else
    fail "dialer: $UNIT ${state:-unknown}, NRestarts $nr0 -> $nr1"
fi
sleep 3
journalctl -u "$UNIT" --since "$ts" --no-pager -o cat > /tmp/t2-journal.log
nj=$(grep -cE "$PATTERN" /tmp/t2-journal.log)
if [ "$nj" -eq 0 ]; then
    pass "journal: no PHP Warning/Notice/Deprecated/Fatal lines in journalctl -u $UNIT since $ts ($(wc -l < /tmp/t2-journal.log) lines)"
else
    fail "journal: $nj PHP error lines since $ts:"
    grep -E "$PATTERN" /tmp/t2-journal.log | sort | uniq -c | sort -rn | head -n 20
fi
tail -n +"$full0" "$FULL" > /tmp/t2-full.log
ne=$(grep -c ' ERROR\[' /tmp/t2-full.log)
np=$(grep -cE "$PATTERN" /tmp/t2-full.log)
if [ "$ne" -eq 0 ] && [ "$np" -eq 0 ]; then
    pass "asterisk: no new ERROR or PHP error lines in $FULL ($(wc -l < /tmp/t2-full.log) new lines)"
else
    fail "asterisk: $ne new ERROR and $np PHP error lines in $FULL:"
    grep -E " ERROR\[|$PATTERN" /tmp/t2-full.log | sed -E 's/^\[[^]]*\] //' | sort | uniq -c | sort -rn | head -n 20
fi
rm -f /tmp/t2-journal.log /tmp/t2-full.log
echo "REMOTE_RC $rc"
EOF
)"
printf '%s\n' "$out" | grep -v '^REMOTE_RC '
if grep -qx 'REMOTE_RC 0' <<<"$out" && ! grep -q '^FAIL ' <<<"$out"; then
    echo "PASS T2"
    exit 0
fi
echo "FAIL T2"
exit 1
