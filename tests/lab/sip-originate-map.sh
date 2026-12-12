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

# Live check that the dialer dials a SIP/<ext> device as PJSIP/<ext> on
# Asterisk 21+ (decision D5: chan_sip is absent). Run as root on the Tlania VM:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/sip-originate-map.sh"
#
# Setup (temporary, removed on exit and before the run):
#   - asterisk.devices row 9911 whose dial string is the legacy SIP/9911;
#   - call_center agent Agent/9911 and a temporary ECCP client (random
#     password generated here, never printed).
# Check: ECCP loginagent Agent/9911 on extension 9911 makes the dialer send an
# agent-login Originate. Asterisk must be asked for a PJSIP channel (the
# chan_pjsip "Endpoint '9911' not found" style failure, since 9911 is not a
# PJSIP endpoint) and never for a SIP channel ("No channel type registered
# for 'SIP'"). The dialer must stay active with no PHP
# Warning/Notice/Deprecated/Fatal lines in dialerd.log or the journal.
# Exit code: 0 when every check passes, 1 otherwise.
set -uo pipefail

UNIT=tlania-dialer
LOG=/opt/tlania/dialer/dialerd.log
FULL=/var/log/asterisk/full
ECCP_LIB=/var/www/html/modules/agent_console/libs/ECCP.class.php
EXT=9911
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Notice:|Fatal error|TypeError'
rc=0

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }

sql() { mysql -N -B "$@"; }
ok()   { echo "OK   $*"; }
fail() { echo "FAIL $*"; rc=1; }

cleanup() {
    sql asterisk -e "DELETE FROM devices WHERE id = '$EXT' AND description = 'zz_om_device'"
    sql call_center -e "DELETE FROM agent WHERE type = 'Agent' AND number = '$EXT' AND name = 'zz_om_agent';
        DELETE FROM eccp_authorized_clients WHERE username = 'zz_om_eccp'"
}
cleanup
trap cleanup EXIT

sql asterisk -e "INSERT INTO devices (id, tech, dial, devicetype, user, description)
    VALUES ('$EXT', 'sip', 'SIP/$EXT', 'fixed', '$EXT', 'zz_om_device')" || { echo "devices seed failed" >&2; exit 1; }
sql call_center -e "INSERT INTO agent (type, number, name, password, estatus) VALUES ('Agent', '$EXT', 'zz_om_agent', 'x', 'A')" \
    || { echo "agent seed failed" >&2; exit 1; }
ECCP_PASS="$(head -c 32 /dev/urandom | md5sum | cut -d' ' -f1)"
export ECCP_PASS
sql call_center -e "INSERT INTO eccp_authorized_clients (username, md5_password) VALUES ('zz_om_eccp', '$ECCP_PASS')" \
    || { echo "ECCP client seed failed" >&2; exit 1; }

START_LINE=$(( $(wc -l < "$LOG" 2>/dev/null || echo 0) + 1 ))
FULL_LINE=$(( $(wc -l < "$FULL" 2>/dev/null || echo 0) + 1 ))
START_TS="$(date '+%Y-%m-%d %H:%M:%S')"
NR0=$(systemctl show -p NRestarts --value "$UNIT")
systemctl restart "$UNIT" || { echo "restart of $UNIT failed" >&2; exit 1; }
for _ in $(seq 1 30); do
    tail -n +"$START_LINE" "$LOG" 2>/dev/null | grep -q 'ECCPProcess.*process started normally' && break
    sleep 2
done
sleep 3

# shellcheck disable=SC2016  # PHP code, expanded by PHP
php8.4 -d error_reporting=E_ALL -d display_errors=1 -r '
    require_once $argv[1];
    $ext = $argv[2];
    $x = new ECCP();
    $cr = $x->connect("localhost", "zz_om_eccp", getenv("ECCP_PASS"));
    if (isset($cr->failure)) { echo "FAIL ECCP login: ".$cr->failure->message."\n"; exit(1); }
    $x->setAgentNumber("Agent/$ext");
    $x->setAgentPass("");
    $r = $x->loginagent($ext);
    echo "INFO loginagent Agent/$ext extension $ext: ".trim(preg_replace("/\s+/", " ", $r->asXML()))."\n";
    $x->disconnect();
' "$ECCP_LIB" "$EXT" || rc=1
sleep 3

NEW_FULL="$(tail -n +"$FULL_LINE" "$FULL" 2>/dev/null)"
echo "== asterisk full log lines about $EXT:"
grep -E "$EXT|'SIP'" <<<"$NEW_FULL" || true
if grep -qE "No channel type registered for 'SIP'|type 'SIP'" <<<"$NEW_FULL"; then
    fail "Asterisk was asked for a SIP/ channel"
else
    ok "no SIP/ channel request in the asterisk full log"
fi
if grep -qE "PJSIP.*$EXT|$EXT.*PJSIP|Endpoint '$EXT'" <<<"$NEW_FULL"; then
    ok "Asterisk was asked for PJSIP/$EXT"
else
    fail "no PJSIP/$EXT channel request in the asterisk full log"
fi

if systemctl is-active -q "$UNIT"; then ok "$UNIT active"; else fail "$UNIT not active"; fi
NR1=$(systemctl show -p NRestarts --value "$UNIT")
[ "$NR0" = "$NR1" ] && ok "NRestarts $NR0 -> $NR1" || fail "NRestarts $NR0 -> $NR1"
if tail -n +"$START_LINE" "$LOG" | grep -qE "$PATTERN" ||
   journalctl -u "$UNIT" --since "$START_TS" --no-pager | grep -qE "$PATTERN"; then
    fail "PHP Warning/Notice/Deprecated/Fatal lines in dialerd.log or the journal"
else
    ok "no PHP Warning/Notice/Deprecated/Fatal lines in dialerd.log or the journal"
fi

[ "$rc" -eq 0 ] && echo PASS || echo FAIL
exit "$rc"
