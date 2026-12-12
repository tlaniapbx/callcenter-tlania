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

# Phase 9 functional test T15: Asterisk restart, the dialer reconnects to AMI.
# Run from the repo root on the operator machine with the module installed
# and the dialer active (steps in tests/functional/T15.md):
#   tests/lab/functional-t15.sh [all|inprocess|systemctl]
#
# Two ways of restarting Asterisk, both run by default:
#   inprocess  asterisk -rx 'core restart now': Asterisk re-executes under the
#              same systemd unit, so only the dialer's own reconnect code can
#              bring the AMI sessions back. The dialer must not be restarted
#              (same MainPID) and must log "Asterisk connection restored".
#   systemctl  systemctl restart asterisk (what sudo /usr/sbin/tlania-service
#              asterisk restart runs). tlania-dialer.service has
#              Requires=asterisk.service, so systemd restarts the dialer with
#              Asterisk; the new dialer must log in to AMI again.
# For each one, within T15_WAIT seconds (default 90):
#   - every dialer AMI socket (TCP to :5038 from a process of the unit) is new
#     and as many as before the restart, and the AMIEventProcess logged a new
#     AMI login (CoreSettings line) in dialerd.log
#   - asterisk -rx 'manager show connected' lists at least that many sessions
#   - the unit is active and its NRestarts did not grow (no restart loop)
#   - ECCP port 20005 listens
#   - no PHP Warning/Notice/Deprecated/Fatal, TypeError or uncaught exception
#     line in dialerd.log or the unit journal since the restart
# The dialer's own "FATAL: cannot connect to Asterisk Manager" lines while
# Asterisk is down are expected and not counted.
#
# Environment (same as tests/lab/lab.sh; no secrets):
#   LAB_VM / LAB_VMID  test VM (default: tlania-vm206 / 206)
#   T15_UNIT           dialer unit (default: tlania-dialer)
#   T15_WAIT           reconnect wait in seconds (default: 90)
# No credential is read or printed. Exit 0 only when every check passes.
set -uo pipefail

export LAB_VM=${LAB_VM:-tlania-vm206}
export LAB_VMID=${LAB_VMID:-206}
[ -d "$HOME/.config/tlania/bin" ] && export PATH="$HOME/.config/tlania/bin:$PATH"
UNIT=${T15_UNIT:-tlania-dialer}
WAIT=${T15_WAIT:-90}
MODE=${1:-all}
REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
LAB="$REPO_ROOT/tests/lab/lab.sh"

case "$MODE" in
    all|inprocess|systemctl) ;;
    *) sed -n '12,43p' "$0"; exit 2 ;;
esac
case "$WAIT" in ''|*[!0-9]*) echo "T15_WAIT must be a number of seconds" >&2; exit 2 ;; esac
case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T15_UNIT" >&2; exit 2 ;; esac

echo "== T15 on $LAB_VM (VMID $LAB_VMID), dialer unit $UNIT, mode $MODE, wait ${WAIT}s"
out="$("$LAB" exec "bash -s -- '$UNIT' '$WAIT' '$MODE'" 2>&1 <<'EOF'
set -uo pipefail
UNIT=$1
WAIT=$2
MODE=$3
LOG=/opt/tlania/dialer/dialerd.log
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Notice:|Fatal error|TypeError|Uncaught|[Uu]nhandled exception|Stack trace'
rc=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; rc=1; }
info() { echo "     $*"; }

dialer_pids() {
    local cg
    cg="$(systemctl show -p ControlGroup --value "$UNIT" 2>/dev/null)"
    [ -n "$cg" ] && cat "/sys/fs/cgroup$cg/cgroup.procs" 2>/dev/null
}
# Local address:port of every established AMI socket owned by the unit.
dialer_ami() {
    local pids
    pids="$(dialer_pids | paste -sd'|')"
    [ -n "$pids" ] || return 0
    ss -Htnp state established '( dport = :5038 )' | grep -E "pid=($pids)," | awk '{ print $3 }' | sort
}
manager_count() {
    asterisk -rx 'manager show connected' 2>/dev/null | sed -n 's/^\([0-9][0-9]*\) users\{0,1\} connected.*/\1/p'
}
eccp_listens() { [ -n "$(ss -Hltn '( sport = :20005 )')" ]; }
log_lines() { wc -l < "$LOG" 2>/dev/null || echo 0; }

restart_case() {
    local label=$1 how=$2
    local start_line ts t0 pid0 nr0 before nb now new_n elapsed reconnected=0 login=0
    echo "-- $label: $how"
    state="$(systemctl is-active "$UNIT" 2>/dev/null)"
    if [ "$state" != active ]; then
        fail "$label precondition: systemctl is-active $UNIT = ${state:-unknown} (expected active)"
        return
    fi
    before="$(dialer_ami)"
    nb=$(grep -c . <<<"$before")
    if [ "$nb" -eq 0 ]; then
        fail "$label precondition: $UNIT holds no AMI session on :5038"
        return
    fi
    pid0="$(systemctl show -p MainPID --value "$UNIT")"
    nr0="$(systemctl show -p NRestarts --value "$UNIT")"
    info "before: $nb dialer AMI sockets, manager show connected = $(manager_count), MainPID $pid0, NRestarts $nr0"
    start_line=$(( $(log_lines) + 1 ))
    ts="$(date '+%Y-%m-%d %H:%M:%S')"
    t0=$(date +%s)
    case "$how" in
        core*) asterisk -rx 'core restart now' >/dev/null 2>&1 || { fail "$label: asterisk -rx 'core restart now' failed"; return; } ;;
        *) systemctl restart asterisk || { fail "$label: systemctl restart asterisk failed"; return; } ;;
    esac
    while :; do
        elapsed=$(( $(date +%s) - t0 ))
        now="$(dialer_ami)"
        new_n=$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$now") | grep -c .)
        grep -q '(AMIEventProcess) INFO: CoreSettings reporta Asterisk' < <(tail -n +"$start_line" "$LOG" 2>/dev/null) && login=1
        if [ "$new_n" -ge "$nb" ] && [ "$login" -eq 1 ]; then
            reconnected=1
            break
        fi
        [ "$elapsed" -ge "$WAIT" ] && break
        sleep 1
    done
    if [ "$reconnected" -eq 1 ]; then
        pass "$label: $new_n/$nb dialer AMI sessions re-established and AMI login logged after ${elapsed}s (limit ${WAIT}s)"
    else
        fail "$label: after ${elapsed}s only $new_n/$nb new dialer AMI sessions, AMI login logged: $login"
    fi
    # Let the dialer settle before the remaining checks.
    sleep 10
    mc="$(manager_count)"
    if [ -n "$mc" ] && [ "$mc" -ge "$nb" ]; then
        pass "$label: manager show connected lists $mc sessions (dialer needs $nb)"
    else
        fail "$label: manager show connected lists ${mc:-no} sessions (dialer needs $nb)"
    fi
    state="$(systemctl is-active "$UNIT" 2>/dev/null)"
    nr1="$(systemctl show -p NRestarts --value "$UNIT")"
    pid1="$(systemctl show -p MainPID --value "$UNIT")"
    if [ "$state" = active ] && [ "$nr1" = "$nr0" ]; then
        pass "$label: $UNIT active, NRestarts $nr0 -> $nr1 (no restart loop)"
    else
        fail "$label: $UNIT ${state:-unknown}, NRestarts $nr0 -> $nr1"
    fi
    case "$how" in
        core*)
            if [ "$pid1" = "$pid0" ]; then
                pass "$label: dialer not restarted (MainPID $pid0), reconnect done in-process"
            else
                fail "$label: dialer MainPID changed $pid0 -> $pid1 (restarted instead of reconnecting)"
            fi
            n="$(tail -n +"$start_line" "$LOG" | grep -c 'EN: Asterisk connection restored')"
            if [ "$n" -ge 1 ]; then
                pass "$label: dialerd.log has $n 'Asterisk connection restored' lines"
            else
                fail "$label: no 'Asterisk connection restored' line in dialerd.log"
            fi
            ;;
        *) info "dialer MainPID $pid0 -> $pid1 (restarted by systemd through Requires=asterisk.service)" ;;
    esac
    for _ in $(seq 1 20); do eccp_listens && break; sleep 1; done
    if eccp_listens; then
        pass "$label: ECCP port 20005 listens"
    else
        fail "$label: ECCP port 20005 does not listen"
    fi
    nlog=$(tail -n +"$start_line" "$LOG" | grep -cE "$PATTERN")
    njournal=$(journalctl -u "$UNIT" --since "$ts" --no-pager -o cat | grep -cE "$PATTERN")
    if [ "$nlog" -eq 0 ] && [ "$njournal" -eq 0 ]; then
        pass "$label: no new PHP error/exception lines (dialerd.log $(( $(log_lines) - start_line + 1 )) new lines, journal since $ts)"
    else
        fail "$label: $nlog PHP error lines in dialerd.log, $njournal in the journal since $ts:"
        { tail -n +"$start_line" "$LOG"; journalctl -u "$UNIT" --since "$ts" --no-pager -o cat; } \
            | grep -E "$PATTERN" | sed -E 's/^[0-9-]+ [0-9:]+ PID= *[0-9]+ : //' | sort | uniq -c | sort -rn | head -n 20
    fi
}

[ "$(id -u)" -eq 0 ] || { echo "FAIL run as root"; exit 1; }
case "$MODE" in
    all) restart_case inprocess "core restart now"; restart_case systemctl "systemctl restart asterisk" ;;
    inprocess) restart_case inprocess "core restart now" ;;
    systemctl) restart_case systemctl "systemctl restart asterisk" ;;
esac
echo "REMOTE_RC $rc"
EOF
)"
printf '%s\n' "$out" | grep -v '^REMOTE_RC '
if grep -qx 'REMOTE_RC 0' <<<"$out" && ! grep -q '^FAIL ' <<<"$out"; then
    echo "PASS T15"
    exit 0
fi
echo "FAIL T15"
exit 1
