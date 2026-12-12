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

# GROUP BY / sql_mode check for every GROUP BY query in modules/ and setup/.
# Run as root on the Tlania VM after tests/lab/lab.sh install:
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/group-by-sqlmode.sh"
# Optional argument: a second source tree in repository layout (for example
# the pre-change code extracted with git archive). Under the server default
# sql_mode the harness then also runs against that tree and every query's
# result digest is compared (SAME/DIFF) on the same seeded data.
#
# Seeds test rows (prefix zz_gb_, queues 9880/9881, agents 9882/9883), then
# for two sql_modes, the strict one with ONLY_FULL_GROUP_BY and the server
# default, sets the GLOBAL sql_mode (the application opens its connections
# without a sql_mode of its own, so they inherit it), restarts tlania-dialer,
# runs tests/lab/group-by-sqlmode.php (one PASS/FAIL line per GROUP BY query,
# calling the real module and dialer code), requests the report pages that
# hold those queries over HTTPS, and fails on HTTP 500 or any new SQL error
# in the Apache, php-fpm, Tlania PHP or dialerd logs. The original GLOBAL
# sql_mode is always restored, the dialer restarted, and the seeded rows
# removed and verified. No credentials are used or stored here: mysql runs as
# OS root over the unix socket and the harness reads the dialer db.conf.
set -uo pipefail

SRC=/usr/src/callcenter-tlania
BASELINE_SRC="${1:-}"
HARNESS="$SRC/tests/lab/group-by-sqlmode.php"
BASE=https://127.0.0.1/index.php
SESS_DIR=/var/lib/php/session-asterisk
LOGS=(/var/log/apache2/error.log /var/log/php8.4-fpm.log /var/log/tlania-php/error.log /opt/tlania/dialer/dialerd.log)
STRICT_MODE='ONLY_FULL_GROUP_BY,STRICT_TRANS_TABLES,ERROR_FOR_DIVISION_BY_ZERO,NO_ZERO_DATE,NO_ZERO_IN_DATE,NO_AUTO_CREATE_USER,NO_ENGINE_SUBSTITUTION'
WORK="$(mktemp -d)"
chmod 755 "$WORK"
JAR="$WORK/jar"
DB=call_center
SID=""

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }
[ -f "$HARNESS" ] || { echo "missing $HARNESS" >&2; exit 2; }

sql() { mysql -N -B "$DB" -e "$1"; }

ORIG_MODE="$(mysql -N -B -e 'SELECT @@global.sql_mode')" || { echo "cannot read sql_mode" >&2; exit 2; }
echo "server default sql_mode: $ORIG_MODE"

cleanup() {
    mysql -e "SET GLOBAL sql_mode = '$ORIG_MODE'"
    systemctl restart tlania-dialer
    sql "DELETE FROM call_entry WHERE id_queue_call_entry IN (SELECT id FROM queue_call_entry WHERE script = 'zz_gb_seed');
         DELETE FROM campaign_entry WHERE name LIKE 'zz_gb_%';
         DELETE FROM calls WHERE id_campaign IN (SELECT id FROM campaign WHERE name LIKE 'zz_gb_%');
         DELETE FROM campaign WHERE name LIKE 'zz_gb_%';
         DELETE FROM audit WHERE id_agent IN (SELECT id FROM agent WHERE name LIKE 'zz_gb_%');
         DELETE FROM agent WHERE name LIKE 'zz_gb_%';
         DELETE FROM break WHERE name LIKE 'zz_gb_%';
         DELETE FROM queue_call_entry WHERE script = 'zz_gb_seed';"
    mysql asterisk -e "DELETE FROM queues_config WHERE descr LIKE 'zz_gb_%'"
    [ -n "$SID" ] && rm -f "$SESS_DIR/sess_$SID"
    rm -rf "$WORK"
}
trap cleanup EXIT

# 1. Seed, under the server default sql_mode. Every row is closed (no NULL
#    end times), so results do not depend on NOW() and digests are stable
#    within one run. Agents 9882 and 9883 both have incoming and outgoing
#    calls, login sessions, breaks and holds; two incoming calls belong to no
#    campaign (queue summary), one is abandoned and one is still active.
mysql asterisk -e "INSERT INTO queues_config (extension, descr) VALUES ('9880', 'zz_gb_in'), ('9881', 'zz_gb_out')" \
    || { echo "seed failed (queues)" >&2; exit 1; }
sql "INSERT INTO queue_call_entry (queue, estatus, script) VALUES ('9880', 'A', 'zz_gb_seed');
     INSERT INTO agent (type, number, name, password, estatus) VALUES ('Agent', '9882', 'zz_gb_agent1', 'x', 'A'), ('Agent', '9883', 'zz_gb_agent2', 'x', 'A');
     INSERT INTO break (name, description, status, tipo) VALUES ('zz_gb_break', '', 'A', 'B'), ('zz_gb_lunch', '', 'A', 'B'), ('zz_gb_hold', '', 'A', 'H');
     SET @t = GREATEST(CURDATE(), NOW() - INTERVAL 5 HOUR);
     INSERT INTO audit (id_agent, id_break, datetime_init, datetime_end, duration)
         SELECT id, NULL, @t, @t + INTERVAL 2 HOUR, '02:00:00' FROM agent WHERE name LIKE 'zz_gb_agent%'
         UNION ALL SELECT id, NULL, @t - INTERVAL 1 DAY, @t - INTERVAL 1 DAY + INTERVAL 1 HOUR, '01:00:00' FROM agent WHERE name = 'zz_gb_agent1'
         UNION ALL SELECT a.id, b.id, @t + INTERVAL 10 MINUTE, @t + INTERVAL 20 MINUTE, '00:10:00' FROM agent a, break b WHERE a.name LIKE 'zz_gb_agent%' AND b.name = 'zz_gb_break'
         UNION ALL SELECT a.id, b.id, @t + INTERVAL 30 MINUTE, @t + INTERVAL 35 MINUTE, '00:05:00' FROM agent a, break b WHERE a.name = 'zz_gb_agent1' AND b.name = 'zz_gb_break'
         UNION ALL SELECT a.id, b.id, @t + INTERVAL 40 MINUTE, @t + INTERVAL 70 MINUTE, '00:30:00' FROM agent a, break b WHERE a.name = 'zz_gb_agent1' AND b.name = 'zz_gb_lunch'
         UNION ALL SELECT a.id, b.id, @t + INTERVAL 80 MINUTE, @t + INTERVAL 82 MINUTE, '00:02:00' FROM agent a, break b WHERE a.name LIKE 'zz_gb_agent%' AND b.name = 'zz_gb_hold';
     INSERT INTO campaign_entry (name, id_queue_call_entry, datetime_init, datetime_end, daytime_init, daytime_end, estatus, script)
         SELECT 'zz_gb_in', id, CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:00', 'A', '' FROM queue_call_entry WHERE script = 'zz_gb_seed';
     INSERT INTO call_entry (id_agent, id_queue_call_entry, callerid, datetime_init, datetime_end, duration, status, datetime_entry_queue, duration_wait, id_campaign, trunk)
         SELECT a.id, q.id, '5558001', @t + INTERVAL 5 MINUTE, @t + INTERVAL 7 MINUTE, 120, 'terminada', @t + INTERVAL 4 MINUTE, 30, c.id, 'SIP/zz1'
             FROM agent a, queue_call_entry q, campaign_entry c WHERE a.name = 'zz_gb_agent1' AND q.script = 'zz_gb_seed' AND c.name = 'zz_gb_in'
         UNION ALL SELECT a.id, q.id, '5558002', @t + INTERVAL 21 MINUTE, @t + INTERVAL 24 MINUTE, 180, 'terminada', @t + INTERVAL 20 MINUTE, 7, c.id, 'SIP/zz1'
             FROM agent a, queue_call_entry q, campaign_entry c WHERE a.name = 'zz_gb_agent1' AND q.script = 'zz_gb_seed' AND c.name = 'zz_gb_in'
         UNION ALL SELECT a.id, q.id, '5558003', @t + INTERVAL 65 MINUTE, @t + INTERVAL 66 MINUTE, 60, 'terminada', @t + INTERVAL 64 MINUTE, 45, NULL, 'SIP/zz2'
             FROM agent a, queue_call_entry q WHERE a.name = 'zz_gb_agent2' AND q.script = 'zz_gb_seed'
         UNION ALL SELECT a.id, q.id, '5558004', @t + INTERVAL 90 MINUTE, @t + INTERVAL 95 MINUTE, 300, 'terminada', @t + INTERVAL 89 MINUTE, 12, c.id, 'SIP/zz2'
             FROM agent a, queue_call_entry q, campaign_entry c WHERE a.name = 'zz_gb_agent2' AND q.script = 'zz_gb_seed' AND c.name = 'zz_gb_in'
         UNION ALL SELECT NULL, q.id, '5558005', NULL, @t + INTERVAL 52 MINUTE, NULL, 'abandonada', @t + INTERVAL 50 MINUTE, 120, c.id, 'SIP/zz1'
             FROM queue_call_entry q, campaign_entry c WHERE q.script = 'zz_gb_seed' AND c.name = 'zz_gb_in'
         UNION ALL SELECT NULL, q.id, '5558006', NULL, @t + INTERVAL 101 MINUTE, NULL, 'abandonada', @t + INTERVAL 100 MINUTE, 61, NULL, 'SIP/zz2'
             FROM queue_call_entry q WHERE q.script = 'zz_gb_seed'
         UNION ALL SELECT a.id, q.id, '5558007', @t + INTERVAL 111 MINUTE, NULL, NULL, 'activa', @t + INTERVAL 110 MINUTE, 3, c.id, 'SIP/zz1'
             FROM agent a, queue_call_entry q, campaign_entry c WHERE a.name = 'zz_gb_agent2' AND q.script = 'zz_gb_seed' AND c.name = 'zz_gb_in';
     INSERT INTO campaign (name, datetime_init, datetime_end, daytime_init, daytime_end, retries, trunk, context, queue, max_canales, script, estatus)
         VALUES ('zz_gb_out', CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:00', 1, NULL, 'from-internal', '9881', 1, '', 'A');
     INSERT INTO calls (id_campaign, phone, status, retries, id_agent, fecha_llamada, datetime_originate, datetime_entry_queue, start_time, end_time, duration, duration_wait)
         SELECT c.id, '5558101', NULL, 0, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL FROM campaign c WHERE c.name = 'zz_gb_out'
         UNION ALL SELECT c.id, '5558102', 'Success', 1, a.id, @t + INTERVAL 10 MINUTE, @t + INTERVAL 10 MINUTE, @t + INTERVAL 10 MINUTE, @t + INTERVAL 11 MINUTE, @t + INTERVAL 12 MINUTE, 60, 4
             FROM campaign c, agent a WHERE c.name = 'zz_gb_out' AND a.name = 'zz_gb_agent1'
         UNION ALL SELECT c.id, '5558103', 'Success', 1, a.id, @t + INTERVAL 40 MINUTE, @t + INTERVAL 40 MINUTE, @t + INTERVAL 40 MINUTE, @t + INTERVAL 41 MINUTE, @t + INTERVAL 45 MINUTE, 240, 9
             FROM campaign c, agent a WHERE c.name = 'zz_gb_out' AND a.name = 'zz_gb_agent2'
         UNION ALL SELECT c.id, '5558104', 'Success', 1, a.id, @t + INTERVAL 70 MINUTE, @t + INTERVAL 70 MINUTE, @t + INTERVAL 70 MINUTE, @t + INTERVAL 71 MINUTE, @t + INTERVAL 73 MINUTE, 120, 40
             FROM campaign c, agent a WHERE c.name = 'zz_gb_out' AND a.name = 'zz_gb_agent2'
         UNION ALL SELECT c.id, '5558105', 'Failure', 1, NULL, @t + INTERVAL 75 MINUTE, @t + INTERVAL 75 MINUTE, NULL, NULL, NULL, NULL, NULL FROM campaign c WHERE c.name = 'zz_gb_out'
         UNION ALL SELECT c.id, '5558106', 'Abandoned', 1, NULL, @t + INTERVAL 76 MINUTE, @t + INTERVAL 76 MINUTE, @t + INTERVAL 76 MINUTE, @t + INTERVAL 77 MINUTE, @t + INTERVAL 78 MINUTE, NULL, 50 FROM campaign c WHERE c.name = 'zz_gb_out';" \
    || { echo "seed failed" >&2; exit 1; }
D1="$(date +%F)"
D0="$(date -d -7days +%F)"
echo "seeded queues 9880/9881, agents 9882/9883, campaigns zz_gb_in/zz_gb_out; window $D0 .. $D1"

# 2. Admin framework session (see web-smoke.sh).
curl -sk -o /dev/null -c "$JAR" "$BASE"
SID="$(awk '$6 == "tlaniaSession" { print $7 }' "$JAR" | tail -n 1)"
[ -n "$SID" ] && [ -f "$SESS_DIR/sess_$SID" ] || { echo "no framework session created" >&2; exit 1; }
# shellcheck disable=SC2016  # PHP code, expanded by PHP
runuser -u asterisk -- php8.4 -r '
    chdir("/var/www/html");
    require_once "libs/misc.lib.php";
    require_once "libs/paloSantoDB.class.php";
    require_once "libs/paloSantoACL.class.php";
    $db = new paloDB("sqlite3:////var/www/db/acl.db");
    $acl = new paloACL($db);
    $tok = $acl->sessionToken("admin");
    if (!is_string($tok)) { fwrite(STDERR, "no session token for admin\n"); exit(1); }
    exit(file_put_contents($argv[1], "tlania_user|".serialize("admin")."tlania_pass|".serialize($tok)) === FALSE ? 1 : 0);
' "$SESS_DIR/sess_$SID" || exit 1

rc=0
# req <label> <query string> [curl args...]
req() {
    local label="$1" qs="$2"; shift 2
    local code
    code="$(curl -sk -b "$JAR" -o "$WORK/out" -w '%{http_code}' --max-time 30 "$@" "$BASE?$qs")"
    if [ "$code" != 200 ]; then
        echo "FAIL http $label: HTTP $code"; rc=1
    elif grep -qE 'Fatal error|Uncaught|SQLSTATE|isn.t in GROUP BY|Mixing of GROUP' "$WORK/out"; then
        echo "FAIL http $label: error text in response"; rc=1
    else
        echo "PASS http $label: HTTP 200"
    fi
}

# run_mode <name> <sql_mode>
run_mode() {
    local name="$1" mode="$2" f
    echo "=== sql_mode run: $name ($mode)"
    mysql -e "SET GLOBAL sql_mode = '$mode'" || { echo "FAIL cannot set sql_mode" >&2; rc=1; return; }
    declare -A START
    for f in "${LOGS[@]}"; do START[$f]=$( [ -f "$f" ] && stat -c %s "$f" || echo 0 ); done
    systemctl restart tlania-dialer
    runuser -u asterisk -- php8.4 "$HARNESS" "$SRC" "$D0" "$D1" | tee "$WORK/digest-$name" || rc=1
    if [ "$name" = default ] && [ -n "$BASELINE_SRC" ]; then
        echo "--- baseline tree $BASELINE_SRC under the default sql_mode"
        runuser -u asterisk -- php8.4 "$HARNESS" "$BASELINE_SRC" "$D0" "$D1" > "$WORK/digest-baseline"
        # Compare digests per query position (file plus GROUP BY ordinal).
        paste -d'|' <(grep -E '^(PASS|FAIL) ' "$WORK/digest-default") <(grep -E '^(PASS|FAIL) ' "$WORK/digest-baseline") |
        while IFS='|' read -r new old; do
            d_new="${new##*digest=}"; d_old="${old##*digest=}"
            q="$(cut -d' ' -f2 <<<"$new")"
            if [ "${new%% *}" = PASS ] && [ "${old%% *}" = PASS ] && [ "$d_new" = "$d_old" ]; then
                echo "SAME $q digest=$d_new"
            else
                echo "DIFF $q new: $new | baseline: $old"
            fi
        done | tee "$WORK/compare"
        grep -q '^DIFF' "$WORK/compare" && rc=1
    fi
    local AGO TODAY
    TODAY="$(LC_ALL=C date '+%d %b %Y')"
    AGO="$(LC_ALL=C date -d -7days '+%d %b %Y')"
    req "rep_trunks_used_per_hour" "menu=rep_trunks_used_per_hour"
    req "hold_time"                "menu=hold_time"
    req "campaign_in"              "menu=campaign_in"
    req "graphic_calls"            "menu=graphic_calls"
    req "calls_per_hour"           "menu=calls_per_hour"
    req "calls_per_agent"          "menu=calls_per_agent"
    req "reports_break"            "menu=reports_break"
    req "rep_agent_information"    "menu=rep_agent_information" -d queue=9880 -d agent=9882 --data-urlencode "date_start=$AGO" --data-urlencode "date_end=$TODAY"
    req "ingoings_calls_success"   "menu=ingoings_calls_success"
    req "rep_agents_monitoring"    "menu=rep_agents_monitoring"
    req "agent_console"            "menu=agent_console"
    sleep 2
    for f in "${LOGS[@]}"; do
        [ -f "$f" ] || continue
        new="$(tail -c +"$(( START[$f] + 1 ))" "$f")"
        if grep -iE 'SQLSTATE|isn.t in GROUP BY|Mixing of GROUP|error 1055|error 1140|PDOException|DB error|fatal' <<<"$new"; then
            echo "FAIL log $f: new SQL/PHP errors above"; rc=1
        else
            echo "PASS log $f: no new SQL errors"
        fi
    done
    if systemctl is-active -q tlania-dialer; then echo "PASS tlania-dialer active"; else echo "FAIL tlania-dialer not active"; rc=1; fi
}

run_mode strict "$STRICT_MODE"
run_mode default "$ORIG_MODE"

trap - EXIT
cleanup
mode_now="$(mysql -N -B -e 'SELECT @@global.sql_mode')"
if [ "$mode_now" = "$ORIG_MODE" ]; then echo "PASS global sql_mode restored"; else echo "FAIL global sql_mode is $mode_now"; rc=1; fi
left="$(sql "SELECT (SELECT COUNT(*) FROM campaign WHERE name LIKE 'zz_gb_%')
              + (SELECT COUNT(*) FROM campaign_entry WHERE name LIKE 'zz_gb_%')
              + (SELECT COUNT(*) FROM agent WHERE name LIKE 'zz_gb_%')
              + (SELECT COUNT(*) FROM break WHERE name LIKE 'zz_gb_%')
              + (SELECT COUNT(*) FROM queue_call_entry WHERE script = 'zz_gb_seed')")"
left=$(( left + $(mysql -N -B asterisk -e "SELECT COUNT(*) FROM queues_config WHERE descr LIKE 'zz_gb_%'") ))
if [ "$left" = 0 ]; then echo "PASS seeded test data removed"; else echo "FAIL $left seeded rows left"; rc=1; fi
if systemctl is-active -q tlania-dialer; then echo "PASS tlania-dialer active after restore"; else echo "FAIL tlania-dialer not active"; rc=1; fi
[ "$rc" = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
exit $rc
