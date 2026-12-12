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

# Seeded non-default web requests for the Phase 3 notice sweep, batch 7
# (rep_agent_information, rep_incoming_campaigns_panel,
# rep_outgoing_campaigns_panel, callcenter_config). Run as root on the
# Tlania VM:
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/web-requests-batch7.sh"
#
# Seeds test rows (prefix zz_b7_, queues 9870/9871, agents 9872/9873), sends
# GET/POST requests with an admin framework session (same password-less
# method as web-smoke.sh), then fails on any HTTP 500, PHP error text in a
# response, or new Notice/Warning/Deprecated/Fatal line in the Apache,
# php-fpm or Tlania PHP error logs. The callcenter_config saves change
# valor_config, so the table is saved first and restored afterwards. The
# seeded rows are always removed and the removal is verified. The dialer
# start/stop button is not exercised.
set -uo pipefail

BASE=https://127.0.0.1/index.php
SESS_DIR=/var/lib/php/session-asterisk
LOGS=(/var/log/apache2/error.log /var/log/php8.4-fpm.log /var/log/tlania-php/error.log)
WORK="$(mktemp -d)"
JAR="$WORK/jar"
DB=call_center
SID=""

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }

sql() { mysql -N -B "$DB" -e "$1"; }

# Keep the dialer settings to restore them after the config saves.
sql "DROP TABLE IF EXISTS zz_b7_valor_config; CREATE TABLE zz_b7_valor_config AS SELECT * FROM valor_config" \
    || { echo "could not save valor_config" >&2; exit 1; }

cleanup() {
    sql "DELETE FROM valor_config;
         INSERT INTO valor_config SELECT * FROM zz_b7_valor_config;
         DROP TABLE zz_b7_valor_config;"
    sql "DELETE FROM call_entry WHERE id_queue_call_entry IN (SELECT id FROM queue_call_entry WHERE script = 'zz_b7_seed');
         DELETE FROM campaign_entry WHERE name LIKE 'zz_b7_%';
         DELETE FROM calls WHERE id_campaign IN (SELECT id FROM campaign WHERE name LIKE 'zz_b7_%');
         DELETE FROM campaign WHERE name LIKE 'zz_b7_%';
         DELETE FROM audit WHERE id_agent IN (SELECT id FROM agent WHERE name LIKE 'zz_b7_%');
         DELETE FROM agent WHERE name LIKE 'zz_b7_%';
         DELETE FROM break WHERE name LIKE 'zz_b7_%';
         DELETE FROM queue_call_entry WHERE script = 'zz_b7_seed';"
    mysql asterisk -e "DELETE FROM queues_config WHERE descr LIKE 'zz_b7_%'"
    [ -n "$SID" ] && rm -f "$SESS_DIR/sess_$SID"
    rm -rf "$WORK"
}
trap cleanup EXIT

# 1. Seed: incoming queue 9870 and outgoing queue 9871 in the PBX, an
#    incoming and an outgoing campaign, agent 9872 with login sessions (one
#    still open), calls and closed/open breaks, agent 9873 with only an
#    open break (no break seconds at all).
mysql asterisk -e "INSERT INTO queues_config (extension, descr) VALUES ('9870', 'zz_b7_in'), ('9871', 'zz_b7_out')" \
    || { echo "seed failed (queues)" >&2; exit 1; }
sql "INSERT INTO queue_call_entry (queue, estatus, script) VALUES ('9870', 'A', 'zz_b7_seed');
     INSERT INTO agent (type, number, name, password, estatus) VALUES ('Agent', '9872', 'zz_b7_agent', 'x', 'A'), ('Agent', '9873', 'zz_b7_agent2', 'x', 'A');
     INSERT INTO break (name, description, status, tipo) VALUES ('zz_b7_break', NULL, 'A', 'B'), ('zz_b7_open', '', 'A', 'B');
     INSERT INTO audit (id_agent, id_break, datetime_init, datetime_end, duration)
         SELECT id, NULL, NOW() - INTERVAL 3 HOUR, NOW() - INTERVAL 2 HOUR, '01:00:00' FROM agent WHERE name = 'zz_b7_agent'
         UNION ALL SELECT id, NULL, NOW() - INTERVAL 1 HOUR, NULL, NULL FROM agent WHERE name = 'zz_b7_agent'
         UNION ALL SELECT a.id, b.id, NOW() - INTERVAL 150 MINUTE, NOW() - INTERVAL 140 MINUTE, '00:10:00' FROM agent a, break b WHERE a.name = 'zz_b7_agent' AND b.name = 'zz_b7_break'
         UNION ALL SELECT a.id, b.id, NOW() - INTERVAL 5 MINUTE, NULL, NULL FROM agent a, break b WHERE a.name = 'zz_b7_agent' AND b.name = 'zz_b7_open'
         UNION ALL SELECT id, NULL, NOW() - INTERVAL 1 HOUR, NULL, NULL FROM agent WHERE name = 'zz_b7_agent2'
         UNION ALL SELECT a.id, b.id, NOW() - INTERVAL 5 MINUTE, NULL, NULL FROM agent a, break b WHERE a.name = 'zz_b7_agent2' AND b.name = 'zz_b7_open';
     INSERT INTO campaign_entry (name, id_queue_call_entry, datetime_init, datetime_end, daytime_init, daytime_end, estatus, script)
         SELECT 'zz_b7_in', id, CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:00', 'A', '' FROM queue_call_entry WHERE script = 'zz_b7_seed';
     INSERT INTO call_entry (id_agent, id_queue_call_entry, callerid, datetime_init, datetime_end, duration, status, datetime_entry_queue, duration_wait, id_campaign, trunk)
         SELECT a.id, q.id, '5557001', NOW() - INTERVAL 150 MINUTE, NOW() - INTERVAL 148 MINUTE, 120, 'terminada', NOW() - INTERVAL 151 MINUTE, 30, c.id, 'SIP/zz'
             FROM agent a, queue_call_entry q, campaign_entry c WHERE a.name = 'zz_b7_agent' AND q.script = 'zz_b7_seed' AND c.name = 'zz_b7_in'
         UNION ALL SELECT NULL, q.id, '5557002', NULL, NULL, NULL, 'abandonada', NOW() - INTERVAL 100 MINUTE, 12, NULL, ''
             FROM queue_call_entry q WHERE q.script = 'zz_b7_seed'
         UNION ALL SELECT a.id, q.id, '', NOW() - INTERVAL 90 MINUTE, NULL, NULL, 'activa', NOW() - INTERVAL 91 MINUTE, NULL, NULL, ''
             FROM agent a, queue_call_entry q WHERE a.name = 'zz_b7_agent' AND q.script = 'zz_b7_seed';
     INSERT INTO campaign (name, datetime_init, datetime_end, daytime_init, daytime_end, retries, trunk, context, queue, max_canales, script, estatus)
         VALUES ('zz_b7_out', CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:00', 1, NULL, 'from-internal', '9871', 1, '', 'A');
     INSERT INTO calls (id_campaign, phone, status, retries, start_time, end_time, duration)
         SELECT id, '5557101', NULL, 0, NULL, NULL, NULL FROM campaign WHERE name = 'zz_b7_out'
         UNION ALL SELECT id, '5557102', 'Success', 1, NOW() - INTERVAL 30 MINUTE, NOW() - INTERVAL 29 MINUTE, 60 FROM campaign WHERE name = 'zz_b7_out'
         UNION ALL SELECT id, '5557103', 'Failure', 1, NULL, NULL, NULL FROM campaign WHERE name = 'zz_b7_out';" \
    || { echo "seed failed" >&2; exit 1; }
echo "seeded queues 9870/9871, agents 9872/9873, campaigns zz_b7_in/zz_b7_out"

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

declare -A START
for f in "${LOGS[@]}"; do START[$f]=$( [ -f "$f" ] && stat -c %s "$f" || echo 0 ); done

rc=0; n=0
# req <label> <query string> [curl args...]
req() {
    local label="$1" qs="$2"; shift 2
    n=$((n + 1))
    local code
    code="$(curl -sk -b "$JAR" -o "$WORK/out" -w '%{http_code}' --max-time 30 "$@" "$BASE?$qs")"
    if [ "$code" = 500 ] || [ "$code" = 000 ]; then
        echo "FAIL #$n $label: HTTP $code"; rc=1
    elif grep -qE 'Fatal error|Parse error|Uncaught|Warning: |Deprecated: |Notice: ' "$WORK/out"; then
        echo "FAIL #$n $label: PHP error text (HTTP $code)"; rc=1
    else
        echo "OK   #$n $label: HTTP $code"
    fi
}
TODAY="$(LC_ALL=C date '+%d %b %Y')"
AGO="$(LC_ALL=C date -d -7days '+%d %b %Y')"

AI=menu=rep_agent_information
req "ai default"               "$AI"
req "ai agent with data GET"   "$AI&queue=9870&agent=9872" -G --data-urlencode "date_start=$AGO" --data-urlencode "date_end=$TODAY"
req "ai agent with data POST"  "$AI" -d queue=9870 -d agent=9872 --data-urlencode "date_start=$AGO" --data-urlencode "date_end=$TODAY"
req "ai only open break"       "$AI" -d queue=9870 -d agent=9873 --data-urlencode "date_start=$AGO" --data-urlencode "date_end=$TODAY"
req "ai export csv"            "$AI&exportcsv=yes&rawmode=yes" -d queue=9870 -d agent=9872 --data-urlencode "date_start=$AGO" --data-urlencode "date_end=$TODAY"
req "ai unknown agent"         "$AI&agent=1234&queue=9870"
req "ai invalid agent"         "$AI&agent=abc"
req "ai invalid date"          "$AI&date_start=zz&agent=9872"
req "ai unknown queue"         "$AI&queue=9999&agent=9872"
req "ai array agent"           "$AI&agent[]=9872"
req "ai array queue"           "$AI&queue[]=9870&agent=9872"
req "ai array date"            "$AI&date_start[]=x&agent=9872"
req "ai empty POST"            "$AI" -d x=1

# Panel requests: incoming then outgoing.
panel() {
    local mod="$1" act="$2" P="menu=$1"
    req "$mod page"                "$P"
    req "$mod data default"        "$P&action=$act&rawmode=yes"
    req "$mod data overnight"      "$P&action=$act&shift_from=22&shift_to=6&rawmode=yes"
    req "$mod data bad shift"      "$P&action=$act&shift_from=abc&shift_to=99&rawmode=yes"
    req "$mod data array shift"    "$P&action=$act&shift_from[]=1&shift_to[]=2&rawmode=yes"
    req "$mod array action"        "$P&action[]=$act"
    req "$mod data POST empty"     "$P&rawmode=yes" -d action="$act"
    local hash
    hash="$(curl -sk -b "$JAR" "$BASE?$P&action=$act&rawmode=yes" | sed -n 's/.*"estadoClienteHash":"\([0-9a-f]*\)".*/\1/p')"
    req "$mod checkStatus hash"    "$P&action=checkStatus&clientstatehash=$hash&rawmode=yes"
    req "$mod checkStatus mismatch" "$P&action=checkStatus&clientstatehash=abc&rawmode=yes"
    req "$mod checkStatus array"   "$P&action=checkStatus&clientstatehash[]=abc&shift_from[]=3&rawmode=yes"
}
panel rep_incoming_campaigns_panel getIncomingPanelData
panel rep_outgoing_campaigns_panel getOutgoingPanelData

CC=menu=callcenter_config
CFG=(-d asterisk_asthost=127.0.0.1 -d asterisk_duracion_sesion=0 -d dialer_llamada_corta=10
     -d dialer_tiempo_contestar=8 -d dialer_qos=97 -d dialer_timeout_originate=0
     -d dialer_timeout_inactivity=15 -d dialer_forzar_sobrecolocar=0 -d dialer_predictivo=on)
req "cc page"                  "$CC"
req "cc action show"           "$CC&action=show"
req "cc empty POST"            "$CC" -d x=1
req "cc save empty"            "$CC" -d save=1
req "cc save array user"       "$CC" -d save=1 -d 'asterisk_astuser[]=x' "${CFG[@]}"
req "cc save array host"       "$CC" -d save=1 -d 'asterisk_asthost[]=x' -d 'dialer_debug[]=on'
req "cc save qos out of range" "$CC" -d save=1 "${CFG[@]}" -d dialer_qos=150
req "cc save bad numbers"      "$CC" -d save=1 "${CFG[@]}" -d dialer_llamada_corta=abc -d dialer_qos=x
req "cc save pass mismatch"    "$CC" -d save=1 "${CFG[@]}" -d asterisk_astuser=zzb7 -d asterisk_astpass_1=a -d asterisk_astpass_2=b
req "cc save no passwords"     "$CC" -d save=1 "${CFG[@]}" -d asterisk_astuser=zzb7
req "cc save valid no user"    "$CC" -d save=1 "${CFG[@]}" -d dialer_debug=on
sleep 1

for f in "${LOGS[@]}"; do
    [ -f "$f" ] || continue
    new="$(tail -c +"$(( START[$f] + 1 ))" "$f")"
    if grep -iE 'fatal|warning|notice|deprecated' <<<"$new" | grep -v 'agents.conf' >/dev/null; then
        echo "FAIL new lines in $f:"; printf '%s\n' "$new"; rc=1
    else
        echo "OK   $f: no new PHP errors"
    fi
done
echo "requests sent: $n"

trap - EXIT
cleanup
left="$(sql "SELECT (SELECT COUNT(*) FROM campaign WHERE name LIKE 'zz_b7_%')
              + (SELECT COUNT(*) FROM campaign_entry WHERE name LIKE 'zz_b7_%')
              + (SELECT COUNT(*) FROM agent WHERE name LIKE 'zz_b7_%')
              + (SELECT COUNT(*) FROM break WHERE name LIKE 'zz_b7_%')
              + (SELECT COUNT(*) FROM queue_call_entry WHERE script = 'zz_b7_seed')")"
left=$(( left + $(mysql -N -B asterisk -e "SELECT COUNT(*) FROM queues_config WHERE descr LIKE 'zz_b7_%'") ))
if [ "$left" = 0 ]; then echo "OK   seeded test data removed"; else echo "FAIL $left seeded rows left"; rc=1; fi
exit $rc
