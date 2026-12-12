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

# Timed E_ALL run of the dialer for the Phase 3 runtime check. Run as root on
# the Tlania VM:
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/dialer-run.sh [seconds]"
#
# Seeds test rows (prefix zz_dr_, agent 9881, queue_call_entry and campaigns
# on an Asterisk queue), restarts tlania-dialer so the run starts with the
# data loaded, opens ECCP sessions over TLS on port 20005 (login with a
# temporary ECCP client zz_dr_eccp whose random password exists only in this
# run and is never printed, then status requests), checks every 10 s that the unit stays active, and at
# the end counts PHP error lines written during the window to dialerd.log and
# the tlania-dialer journal. Default window: 600 s. Exit 1 on any PHP error
# line, an inactive unit or a failed ECCP session. The seeded rows are always
# removed.
set -uo pipefail

DURATION=${1:-600}
UNIT=tlania-dialer
DIALER_DIR=/opt/tlania/dialer
LOG=$DIALER_DIR/dialerd.log
ECCP_LIB=/var/www/html/modules/agent_console/libs/ECCP.class.php
DB=call_center
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Notice:|Fatal error|TypeError'
WORK="$(mktemp -d)"
rc=0

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }

sql() { mysql -N -B "$DB" -e "$1"; }

cleanup() {
    sql "DELETE FROM call_attribute WHERE id_call IN (SELECT id FROM calls WHERE id_campaign IN (SELECT id FROM campaign WHERE name LIKE 'zz_dr_%'));
         DELETE FROM calls WHERE id_campaign IN (SELECT id FROM campaign WHERE name LIKE 'zz_dr_%');
         DELETE FROM campaign WHERE name LIKE 'zz_dr_%';
         DELETE FROM call_entry WHERE id_queue_call_entry IN (SELECT id FROM queue_call_entry WHERE script = 'zz_dr_seed');
         DELETE FROM campaign_entry WHERE name LIKE 'zz_dr_%';
         DELETE FROM audit WHERE id_agent IN (SELECT id FROM agent WHERE name LIKE 'zz_dr_%');
         DELETE FROM agent WHERE name LIKE 'zz_dr_%';
         DELETE FROM queue_call_entry WHERE script = 'zz_dr_seed';
         DELETE FROM eccp_authorized_clients WHERE username = 'zz_dr_eccp';"
    rm -rf "$WORK"
}
trap cleanup EXIT

# 1. How the dialer sets error_reporting/display_errors (evidence).
echo "== unit: $(systemctl show -p ExecStart --value "$UNIT" | sed -n 's/.*argv\[\]=\([^;]*\);.*/\1/p')"
echo "== dialerd ini settings:"
grep -nE "^ini_set\('(display_errors|error_reporting)'" "$DIALER_DIR/dialerd"

# 2. Seed: one active agent, an incoming queue with an incoming campaign and
#    an outgoing campaign with pending calls, both on a queue Asterisk knows.
QUEUE="$(asterisk -rx 'queue show' | awk '$2 == "has" { print $1; exit }')"
[ -n "$QUEUE" ] || QUEUE=9880
sql "INSERT INTO agent (type, number, name, password, estatus) VALUES ('Agent', '9881', 'zz_dr_agent', 'x', 'A');
     INSERT INTO queue_call_entry (queue, estatus, script) VALUES ('$QUEUE', 'A', 'zz_dr_seed');
     INSERT INTO campaign_entry (name, id_queue_call_entry, datetime_init, datetime_end, daytime_init, daytime_end, estatus, script)
         SELECT 'zz_dr_in', id, CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:00', 'A', '' FROM queue_call_entry WHERE script = 'zz_dr_seed';
     INSERT INTO campaign (name, datetime_init, datetime_end, daytime_init, daytime_end, retries, trunk, context, queue, max_canales, script, estatus)
         VALUES ('zz_dr_out', CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:00', 1, NULL, 'from-internal', '$QUEUE', 1, '', 'A');
     INSERT INTO calls (id_campaign, phone, status, retries)
         SELECT id, '5558801', NULL, 0 FROM campaign WHERE name = 'zz_dr_out'
         UNION ALL SELECT id, '5558802', NULL, 0 FROM campaign WHERE name = 'zz_dr_out';" \
    || { echo "seed failed" >&2; exit 1; }
echo "== seeded agent Agent/9881, incoming queue and campaigns zz_dr_in/zz_dr_out on queue $QUEUE"

# 3. Restart so the dialer loads the data; the window starts here.
START_LINE=$(( $(wc -l < "$LOG" 2>/dev/null || echo 0) + 1 ))
START_TS="$(date '+%Y-%m-%d %H:%M:%S')"
systemctl restart "$UNIT" || { echo "restart of $UNIT failed" >&2; exit 1; }
for _ in $(seq 1 30); do
    tail -n +"$START_LINE" "$LOG" 2>/dev/null | grep -q 'ECCPProcess.*process started normally' && break
    sleep 2
done
echo "== window start $START_TS (dialerd.log line $START_LINE), $DURATION s"
tail -n +"$START_LINE" "$LOG" | grep -E 'error_reporting = ' || { echo "FAIL no error_reporting line in dialerd.log"; rc=1; }

# The Tlania installer creates no ECCP client, so use a temporary one.
ECCP_PASS="$(head -c 32 /dev/urandom | md5sum | cut -d' ' -f1)"
export ECCP_PASS
sql "INSERT INTO eccp_authorized_clients (username, md5_password) VALUES ('zz_dr_eccp', '$ECCP_PASS')" \
    || { echo "could not create the temporary ECCP client" >&2; exit 1; }
eccp_session() {
    # shellcheck disable=SC2016  # PHP code, expanded by PHP
    php8.4 -d error_reporting=E_ALL -d display_errors=1 -r '
        require_once $argv[1];
        $x = new ECCP();
        $cr = $x->connect("localhost", "zz_dr_eccp", getenv("ECCP_PASS"));
        if (isset($cr->failure)) { fwrite(STDERR, "login failed: ".$cr->failure->message."\n"); exit(1); }
        $x->setAgentNumber("Agent/9881");
        $x->getagentstatus();
        $x->getmultipleagentstatus(array("Agent/9881"));
        $x->getcampaignlist();
        $x->getincomingqueuelist();
        $x->getcampaignstatus("outgoing", (int)$argv[2]);
        $x->getqueuescript($argv[3]);
        $x->getpauses();
        $x->dumpstatus();
        $x->disconnect();
    ' "$ECCP_LIB" "$(sql "SELECT id FROM campaign WHERE name = 'zz_dr_out'")" "$QUEUE" > "$WORK/eccp.out" 2>&1
}

# 4. Observe: ECCP sessions at the start, middle and end, unit state every 10 s.
elapsed=0
sessions=0
inactive=0
while [ "$elapsed" -le "$DURATION" ]; do
    if [ "$elapsed" -eq 0 ] || [ "$elapsed" -eq $(( DURATION / 20 * 10 )) ] || [ $(( elapsed + 10 )) -gt "$DURATION" ]; then
        if eccp_session; then
            sessions=$(( sessions + 1 ))
            echo "OK   ECCP session over TLS :20005 at +${elapsed}s"
        else
            echo "FAIL ECCP session at +${elapsed}s: $(grep -cE "$PATTERN" "$WORK/eccp.out") PHP error lines, $(head -c 300 "$WORK/eccp.out")"
            rc=1
        fi
    fi
    systemctl is-active -q "$UNIT" || { inactive=$(( inactive + 1 )); echo "FAIL $UNIT not active at +${elapsed}s"; }
    sleep 10
    elapsed=$(( elapsed + 10 ))
done
[ "$inactive" -eq 0 ] && echo "OK   $UNIT active at every 10 s check ($(systemctl show -p NRestarts --value "$UNIT") restarts)" || rc=1
[ "$sessions" -ge 1 ] || rc=1

# 5. Count PHP error lines written during the window.
tail -n +"$START_LINE" "$LOG" > "$WORK/dialerd.log"
journalctl -u "$UNIT" --since "$START_TS" --no-pager -o cat > "$WORK/journal.log"
nlog=$(grep -cE "$PATTERN" "$WORK/dialerd.log")
njournal=$(grep -cE "$PATTERN" "$WORK/journal.log")
echo "== dialerd.log: $(wc -l < "$WORK/dialerd.log") lines, $nlog PHP error lines"
echo "== journal:     $(wc -l < "$WORK/journal.log") lines, $njournal PHP error lines"
if [ "$nlog" -gt 0 ] || [ "$njournal" -gt 0 ]; then
    cat "$WORK/dialerd.log" "$WORK/journal.log" | grep -E "$PATTERN" | sed -E 's/^[0-9-]+ [0-9:]+ PID= *[0-9]+ : //' | sort | uniq -c | sort -rn | head -n 40
    rc=1
fi
[ "$rc" -eq 0 ] && echo "PASS" || echo "FAIL"
exit "$rc"
