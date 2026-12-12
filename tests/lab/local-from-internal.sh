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

# Checks the dialer's default "by dial plan" trunk, Local/$OUTNUM$@from-internal
# (CampaignProcess::_construirPlantillaMarcado() with a NULL campaign trunk),
# against the TlaniaPBX outbound routes on Asterisk 24. Run as root on the
# Tlania VM:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/local-from-internal.sh [--seed-fake-trunk] [outdir]"
#
# NUMBER (env, default 95550100) is the campaign phone number. TlaniaPBX
# ships one outbound route, 9_outside (outrt-1, pattern _9.), so the number
# must carry the route's dial prefix exactly as with any FreePBX-style route:
# the dialer does not add or strip digits.
#
# Static part (always): the dialer source still builds the default template
# Local/$OUTNUM$@from-internal; "dialplan show from-internal" and its include
# chain (from-internal -> from-internal-xfer -> from-internal-additional ->
# outbound-allroutes -> outrt-N) are captured to <outdir>; NUMBER@from-internal
# resolves to an outrt-N context ahead of the bad-number catch-all.
#
# Live part: tests/lab/local-from-internal.php places one call with the
# dialer's AMIClientConn and the dialer's Originate arguments and follows it
# through the route (see that file). It never dials a real carrier:
#   - route without trunks (TlaniaPBX default): the call ends in
#     macro-outisbusy (Playback + Congestion) and is checked as such;
#   - --seed-fake-trunk (lab only, route without trunks): a custom trunk
#     "cc-lfi-fake" dialling Local/$OUTNUM$@cc-lfi-carrier (an in-memory
#     context that answers, waits 3 s and hangs up) is added to the route in
#     the asterisk DB, the dialplan is regenerated (retrieve_conf + dialplan
#     reload), and removed again the same way on exit; the copy of
#     extensions_additional.conf taken before must then match the file;
#   - route with any other trunk: the live part is SKIPPED (exit 0 with the
#     static checks only) so no real call is ever placed.
#
# Temporary objects: in-memory contexts cc-lfi (sink extension for the
# answered call, instead of the campaign queue) and cc-lfi-carrier. Nothing is
# written to any .conf file. The DB/AMI secrets are read at runtime from
# /etc/tlania.conf and never printed.
#
# Post checks: "dialplan show" equals the pre-test snapshot; no new WARNING or
# ERROR line in the Asterisk full log mentions from-internal, the route, the
# test contexts or the number; no new ERR / PHP Warning line in dialerd.log;
# tlania-dialer is still active.
# Exit code: 0 when every check passes (or the live part is skipped), 1
# otherwise, 2 on a usage/environment error.
set -uo pipefail

SEED=0
if [ "${1:-}" = "--seed-fake-trunk" ]; then SEED=1; shift; fi
OUT=${1:-/var/tmp/local-from-internal}
NUMBER=${NUMBER:-95550100}
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
DIALER_DIR=${DIALER_DIR:-$SRC/setup/dialer_process/dialer}
CONF=/etc/tlania.conf
SINK=cc-lfi
CARRIER=cc-lfi-carrier
FAKE_TRUNK=cc-lfi-fake
UNIT=tlania-dialer
DIALER_LOG=/opt/tlania/dialer/dialerd.log
FULL_LOG=/var/log/asterisk/full
EXT_ADD=/etc/asterisk/extensions_additional.conf
FAIL=0
SEEDED=0
TRUNK_ID=

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }
[ -r "$CONF" ] || { echo "$CONF not readable" >&2; exit 2; }
[[ $NUMBER =~ ^[0-9]+$ ]] || { echo "NUMBER must be digits" >&2; exit 2; }
[ -f "$DIALER_DIR/CampaignProcess.class.php" ] || { echo "no CampaignProcess in $DIALER_DIR" >&2; exit 2; }

ast() { asterisk -rx "$1" 2>&1; }
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; FAIL=1; }

# MariaDB client on the asterisk database; the root password is passed via
# the environment (MYSQL_PWD) so it never shows up in the process list.
sql() {
    MYSQL_PWD=$(sed -n 's/^[[:space:]]*mysqlrootpwd[[:space:]]*=[[:space:]]*//p' "$CONF" |
        tr -d "\r\"'") mysql -uroot -N -B asterisk -e "$1"
}

regen_dialplan() {
    /var/lib/asterisk/bin/retrieve_conf > "$OUT/retrieve_conf.$1.log" 2>&1
    ast 'dialplan reload' > /dev/null
}

cleanup() {
    local ch
    for ch in $(ast 'core show channels concise' | awk -F'!' -v a="@$SINK-" -v b="@$CARRIER-" -v n="Local/$NUMBER@from-internal-" \
            'index($1, a) || index($1, b) || index($1, n) { print $1 }'); do
        ast "channel request hangup $ch" > /dev/null
    done
    sleep 1
    ast "dialplan remove context $SINK" > /dev/null
    ast "dialplan remove context $CARRIER" > /dev/null
    if [ "$SEEDED" -eq 1 ]; then
        sql "DELETE FROM outbound_route_trunks WHERE trunk_id = $TRUNK_ID; DELETE FROM trunks WHERE trunkid = $TRUNK_ID AND name = '$FAKE_TRUNK';"
        regen_dialplan unseed
        SEEDED=0
        if diff -u "$OUT/extensions_additional.before" "$EXT_ADD" > "$OUT/extensions_additional.diff"; then
            pass "fake trunk removed, $EXT_ADD identical to the pre-test copy"
            rm -f "$OUT/extensions_additional.diff"
        else
            fail "fake trunk removed but $EXT_ADD differs from the pre-test copy (see $OUT/extensions_additional.diff)"
        fi
    fi
}
trap cleanup EXIT

rm -rf "$OUT"
mkdir -p "$OUT"
DLOG_START=$(( $(wc -l < "$DIALER_LOG" 2>/dev/null || echo 0) + 1 ))
FULL_START=$(( $(wc -l < "$FULL_LOG" 2>/dev/null || echo 0) + 1 ))
ast 'dialplan show' > "$OUT/dialplan-show.before"

# ---- Static checks -------------------------------------------------------------
echo "== Asterisk: $(ast 'core show version' | head -1)"
TEMPLATE='Local/$OUTNUM$@from-internal'
if grep -qF "return array('TRUNK' => '$TEMPLATE');" "$DIALER_DIR/CampaignProcess.class.php"; then
    pass "dialer default template is $TEMPLATE"
else
    fail "dialer default template $TEMPLATE not found in CampaignProcess.class.php"
fi

for c in from-internal from-internal-xfer from-internal-additional outbound-allroutes; do
    ast "dialplan show $c" > "$OUT/$c.txt"
done
grep -q "^\[ Context 'from-internal' " "$OUT/from-internal.txt" &&
    pass "context from-internal exists" || fail "context from-internal missing"
grep -q "Include => *'from-internal-xfer'" "$OUT/from-internal.txt" &&
    pass "from-internal includes from-internal-xfer" || fail "from-internal does not include from-internal-xfer"
grep -q "Include => *'from-internal-additional'" "$OUT/from-internal-xfer.txt" &&
    pass "from-internal-xfer includes from-internal-additional" || fail "from-internal-xfer does not include from-internal-additional"
grep -q "Include => *'outbound-allroutes'" "$OUT/from-internal-additional.txt" &&
    pass "from-internal-additional includes outbound-allroutes" || fail "from-internal-additional does not include outbound-allroutes"
ROUTES=$(grep -o "Include => *'outrt-[0-9]*'" "$OUT/outbound-allroutes.txt" | grep -o "outrt-[0-9]*" | tr '\n' ' ')
[ -n "$ROUTES" ] && pass "outbound-allroutes includes: $ROUTES" || fail "outbound-allroutes includes no outrt-N route"

# First context that matches NUMBER@from-internal (Asterisk prints them in
# search order).
match_route() {
    ast "dialplan show $NUMBER@from-internal" > "$OUT/number-match.txt"
    sed -n "s/^\[ Included context '\([^']*\)'.*/\1/p" "$OUT/number-match.txt" | head -1
}
ROUTE=$(match_route)
if [[ $ROUTE == outrt-* ]]; then
    pass "$NUMBER@from-internal matches outbound route $ROUTE ($(grep -m1 "^  '_" "$OUT/number-match.txt" | awk '{print $1}'))"
else
    fail "$NUMBER@from-internal does not match an outbound route (first match: ${ROUTE:-none})"
    exit 1
fi

trunks_of_route() { # trunk ids dialled by $ROUTE for NUMBER
    sed -n "/^\[ Included context '$ROUTE'/,/^\[ Included context /p" "$OUT/number-match.txt" |
        grep -o 'macro-dialout-trunk,s,1([0-9]*' | grep -o '[0-9]*$' | tr '\n' ' '
}
TRUNKS=$(trunks_of_route)

# ---- Optional fake trunk (lab only) -------------------------------------------
if [ "$SEED" -eq 1 ]; then
    if [ -n "$TRUNKS" ]; then
        fail "--seed-fake-trunk needs a route without trunks; $ROUTE already dials trunk(s) $TRUNKS"
        exit 1
    fi
    ROUTE_ID=${ROUTE#outrt-}
    cp -p "$EXT_ADD" "$OUT/extensions_additional.before"
    TRUNK_ID=$(sql "SELECT COALESCE(MAX(trunkid), 0) + 1 FROM trunks")
    sql "INSERT INTO trunks (trunkid, name, tech, channelid, disabled) VALUES ($TRUNK_ID, '$FAKE_TRUNK', 'custom', 'Local/\$OUTNUM\$@$CARRIER', 'off');
         INSERT INTO outbound_route_trunks (route_id, trunk_id, seq) VALUES ($ROUTE_ID, $TRUNK_ID, 0);" || { fail "cannot seed the fake trunk"; exit 1; }
    SEEDED=1
    regen_dialplan seed
    ast "dialplan show $ROUTE" > "$OUT/$ROUTE.seeded.txt"
    ROUTE=$(match_route)
    TRUNKS=$(trunks_of_route)
    [ "$TRUNKS" = "$TRUNK_ID " ] && pass "fake trunk $TRUNK_ID ($FAKE_TRUNK) seeded on $ROUTE" ||
        { fail "fake trunk not on $ROUTE after retrieve_conf (trunks: ${TRUNKS:-none})"; exit 1; }
fi

# Live call only when it cannot reach a real carrier.
ast 'dialplan show globals' > "$OUT/globals.txt"
SAFE=1
for t in $TRUNKS; do
    DIALSTR=$(sed -n "s/^ *OUT_$t=//p" "$OUT/globals.txt" | head -1)
    echo "INFO $ROUTE trunk $t: OUT_$t=$DIALSTR"
    [[ $DIALSTR == *"@$CARRIER" ]] || SAFE=0
done
if [ "$SAFE" -eq 0 ]; then
    echo "SKIP live originate: $ROUTE dials real trunk(s) $TRUNKS; static checks only"
    [ "$FAIL" -eq 0 ] && echo "OK: static checks passed (live part skipped)" || echo "FAILED: see messages above"
    exit "$FAIL"
fi

# ---- Live originate ---------------------------------------------------------------
add_ext() { ast "dialplan add extension $1,$2,$3${4:+($4)} into $5 replace" > /dev/null; }
add_ext sink 1 Answer "" "$SINK"
add_ext sink 2 Wait 5 "$SINK"
add_ext sink 3 Hangup "" "$SINK"
add_ext _X. 1 Answer "" "$CARRIER"
add_ext _X. 2 Wait 3 "$CARRIER"
add_ext _X. 3 Hangup "" "$CARRIER"
[[ $(ast "dialplan show $SINK") == *"'sink'"* ]] || { fail "could not create context $SINK"; exit 1; }

CARRIER_ARG=-
[ -n "$TRUNKS" ] && CARRIER_ARG=$CARRIER
php "$SRC/tests/lab/local-from-internal.php" "$DIALER_DIR" "$TEMPLATE" "$NUMBER" "$SINK" "$ROUTE" "$CARRIER_ARG" 2>&1 |
    tee "$OUT/output.txt"
[ "${PIPESTATUS[0]}" -eq 0 ] || FAIL=1
sleep 6

# ---- Post checks ------------------------------------------------------------------
echo "== post checks"
cleanup
ast 'dialplan show' > "$OUT/dialplan-show.after"
if diff -u "$OUT/dialplan-show.before" "$OUT/dialplan-show.after" > "$OUT/dialplan-show.diff"; then
    pass "dialplan show unchanged"
    rm -f "$OUT/dialplan-show.diff"
else
    fail "dialplan show changed (see $OUT/dialplan-show.diff)"
fi

tail -n +"$FULL_START" "$FULL_LOG" 2>/dev/null | grep -E '(WARNING|ERROR)\[' > "$OUT/asterisk-all-warnings.txt"
grep -E "from-internal|outrt-|outbound-allroutes|macro-dialout-trunk|$SINK|$NUMBER" \
    "$OUT/asterisk-all-warnings.txt" > "$OUT/asterisk-errors.txt"
echo "INFO Asterisk full log: $(wc -l < "$OUT/asterisk-all-warnings.txt") new WARNING/ERROR line(s) in the window"
PATTERN='^.{0,40}ERR:|PHP (Warning|Notice|Deprecated|Fatal)|Fatal error|TypeError'
tail -n +"$DLOG_START" "$DIALER_LOG" 2>/dev/null | grep -E "$PATTERN" > "$OUT/dialerd-errors.txt"
for f in asterisk-errors dialerd-errors; do
    if [ -s "$OUT/$f.txt" ]; then
        fail "$f: $(wc -l < "$OUT/$f.txt") new line(s)"
        sed 's/^/     /' "$OUT/$f.txt" | head -20
    else
        pass "$f: none"
    fi
done
systemctl is-active -q "$UNIT" && pass "$UNIT active" || fail "$UNIT not active"

[ "$FAIL" -eq 0 ] && echo "OK: Local/\$OUTNUM\$@from-internal reaches $ROUTE" || echo "FAILED: see messages above"
exit "$FAIL"
