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

# Live exercise of the dialer's AMI actions and AstDB Command helpers on the
# Tlania VM (Asterisk 24), run as root:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/ami-actions.sh [outdir]"
#
# Drives tests/lab/ami-actions.php, which uses the dialer's own AMIClientConn
# (setup/dialer_process/dialer of this checkout; DIALER_DIR overrides it) and
# prints one PASS/FAIL/SKIP line per action: Originate, Redirect, Hangup,
# SetVar, GetVar, QueueAdd, QueueRemove, QueuePause, QueueStatus, Park,
# Atxfer, MixMonitorMute, ExtensionState, Command (with database
# put/show/showkey/get/del on the AstDB family cc_test).
#
# The AMI secret is read by the PHP script at runtime from /etc/tlania.conf
# and is never printed. Temporary objects only: an in-memory dialplan context
# cc-ami-actions (Local channels, the attended transfer target 9932 and the
# hint cchint on Custom:ccactions), a
# dynamic member Local/ccactions@cc-ami-actions/n on queue "default", the
# AstDB family cc_test and one MixMonitor file under /var/spool/asterisk/tmp.
# Nothing is written to any .conf file. Everything is removed on exit.
#
# Afterwards it checks that:
#   - queue show, pjsip show endpoints, dialplan show and the contents of
#     /etc/asterisk/*custom*.conf equal the pre-test snapshot;
#   - database show cc_test reports 0 results;
#   - the captured output contains no value from /etc/tlania.conf;
#   - no new ERR / PHP Warning|Deprecated|Fatal line appeared in dialerd.log
#     or the tlania-dialer journal, no new WARNING/ERROR in the Asterisk full
#     log mentions the test objects, and tlania-dialer is still active.
# Exit code: 0 when every action passes and every check holds, 1 otherwise.
set -uo pipefail

OUT=${1:-/var/tmp/ami-actions}
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
DIALER_DIR=${DIALER_DIR:-$SRC/setup/dialer_process/dialer}
CONF=/etc/tlania.conf
CTX=cc-ami-actions
QUEUE=${QUEUE:-default}
MEMBER="Local/ccactions@$CTX/n"
RECDIR=/var/spool/asterisk/tmp
UNIT=tlania-dialer
DIALER_LOG=/opt/tlania/dialer/dialerd.log
FULL_LOG=/var/log/asterisk/full
FAIL=0

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }
[ -r "$CONF" ] || { echo "$CONF not readable" >&2; exit 2; }
[ -f "$DIALER_DIR/AMIClientConn.class.php" ] || { echo "no AMIClientConn in $DIALER_DIR" >&2; exit 2; }

ast() { asterisk -rx "$1" 2>&1; }

# Asterisk state compared before/after (no call enters a queue, so the
# queue statistics do not move either).
snapshot() { # snapshot <dir>
    mkdir -p "$1"
    ast 'queue show' > "$1/queue-show.txt"
    ast 'pjsip show endpoints' > "$1/pjsip-endpoints.txt"
    ast 'dialplan show' > "$1/dialplan-show.txt"
    for f in /etc/asterisk/*custom*.conf; do
        printf '=== %s\n' "$f"
        cat "$f"
    done > "$1/custom-conf.txt"
}

test_channels() {
    ast 'core show channels concise' | awk -F'!' -v c="$CTX" 'index($1, "@" c "-") || $2 == c { print $1 }'
}

cleanup() {
    local ch
    for ch in $(test_channels); do ast "channel request hangup $ch" >/dev/null; done
    for _ in $(seq 1 15); do [ -z "$(test_channels)" ] && break; sleep 1; done
    ast "queue remove member $MEMBER from $QUEUE" >/dev/null
    ast "dialplan remove context $CTX" >/dev/null
    ast 'database deltree cc_test' >/dev/null
    [[ $(ast 'database show CustomDevstate') == *"/CustomDevstate/ccactions "* ]] &&
        ast 'database del CustomDevstate ccactions' >/dev/null
    rm -f "$RECDIR"/cc-ami-actions-*.wav
}

# Prints every value of /etc/tlania.conf (one per line) to stdout. Only used
# through process substitution as a grep pattern file.
conf_values() {
    sed -n 's/^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=[[:space:]]*//p' "$CONF" |
        tr -d '\r' | sed -e "s/^[\"']//" -e "s/[\"']\$//" | awk 'length($0) > 0'
}

# ---- Setup --------------------------------------------------------------------
cleanup
rm -rf "$OUT"
mkdir -p "$OUT"
snapshot "$OUT/before"

DLOG_START=$(( $(wc -l < "$DIALER_LOG" 2>/dev/null || echo 0) + 1 ))
FULL_START=$(( $(wc -l < "$FULL_LOG" 2>/dev/null || echo 0) + 1 ))
JOURNAL_SINCE=$(date '+%Y-%m-%d %H:%M:%S')
sleep 1

add_ext() { # add_ext <exten> <priority> <app> [data]
    ast "dialplan add extension $1,$2,$3${4:+($4)} into $CTX replace" >/dev/null
}
add_ext hold 1 Answer
add_ext hold 2 Wait 60
add_ext hold 3 Hangup
add_ext idle 1 Wait 60
add_ext idle 2 Hangup
add_ext redir 1 Wait 60
add_ext redir 2 Hangup
add_ext redir2 1 Wait 60
add_ext redir2 2 Hangup
add_ext caller 1 Answer
add_ext caller 2 Dial "Local/callee@$CTX/n,30,tT"
add_ext caller 3 Hangup
add_ext callee 1 Answer
add_ext callee 2 Wait 60
add_ext callee 3 Hangup
add_ext 9932 1 Answer
add_ext 9932 2 Wait 60
add_ext 9932 3 Hangup
add_ext ccactions 1 Wait 60
add_ext ccactions 2 Hangup
ast "dialplan add extension cchint,hint,Custom:ccactions into $CTX replace" >/dev/null
[[ $(ast "dialplan show $CTX") == *"'cchint'"* ]] || { echo "could not create dialplan context $CTX" >&2; cleanup; exit 1; }
ast "queue show $QUEUE" | grep -q "^$QUEUE " || { echo "queue $QUEUE not found" >&2; cleanup; exit 1; }

# ---- Run --------------------------------------------------------------------
php "$SRC/tests/lab/ami-actions.php" "$DIALER_DIR" "$CTX" "$QUEUE" "$RECDIR" 2>&1 | tee "$OUT/output.txt"
[ "${PIPESTATUS[0]}" -eq 0 ] || FAIL=1

cleanup
sleep 1

# ---- Post checks --------------------------------------------------------------
echo "== post checks"
snapshot "$OUT/after"
for f in queue-show pjsip-endpoints dialplan-show custom-conf; do
    if diff -u "$OUT/before/$f.txt" "$OUT/after/$f.txt" > "$OUT/$f.diff"; then
        echo "PASS state $f unchanged"
        rm -f "$OUT/$f.diff"
    else
        echo "FAIL state $f changed (see $OUT/$f.diff)"
        FAIL=1
    fi
done

DB=$(ast 'database show cc_test')
if [[ $DB == *"0 results found."* ]]; then
    echo "PASS astdb cc_test: 0 results"
else
    echo "FAIL astdb cc_test not empty"
    FAIL=1
fi

if grep -qF -f <(conf_values) "$OUT/output.txt"; then
    echo "FAIL a value from $CONF appears in the output, removing it"
    rm -f "$OUT/output.txt"
    FAIL=1
else
    echo "PASS no value from $CONF in the output"
fi

PATTERN='^.{0,40}ERR:|PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Fatal error|TypeError'
tail -n +"$DLOG_START" "$DIALER_LOG" 2>/dev/null | grep -E "$PATTERN" > "$OUT/dialerd-errors.txt"
journalctl -u "$UNIT" --since "$JOURNAL_SINCE" --no-pager -q 2>/dev/null |
    grep -E 'PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Fatal error|TypeError| ERR:' > "$OUT/journal-errors.txt"
tail -n +"$FULL_START" "$FULL_LOG" 2>/dev/null | grep -E '(WARNING|ERROR)\[' > "$OUT/asterisk-all-warnings.txt"
grep -E "$CTX|ccactions|cc_test|callcenter_hold|manager" "$OUT/asterisk-all-warnings.txt" > "$OUT/asterisk-errors.txt"
echo "INFO Asterisk full log: $(wc -l < "$OUT/asterisk-all-warnings.txt") new WARNING/ERROR line(s) in the window"
for f in dialerd-errors journal-errors asterisk-errors; do
    if [ -s "$OUT/$f.txt" ]; then
        echo "FAIL $f: $(wc -l < "$OUT/$f.txt") new line(s)"
        sed 's/^/     /' "$OUT/$f.txt" | head -20
        FAIL=1
    else
        echo "PASS $f: none"
    fi
done

if systemctl is-active -q "$UNIT"; then
    echo "PASS $UNIT active"
else
    echo "FAIL $UNIT not active"
    FAIL=1
fi

[ "$FAIL" -eq 0 ] && echo "OK: all AMI actions passed" || echo "FAILED: see messages above"
exit "$FAIL"
