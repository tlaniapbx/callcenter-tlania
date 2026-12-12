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

# Seeded non-default web requests for the Phase 3 notice sweep, batch 6
# (campaign_out, campaign_monitoring, form_designer, form_list). Run as root
# on the Tlania VM:
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/web-requests-batch6.sh"
#
# Seeds test rows (prefix zz_b6_), sends GET/POST requests with an admin
# framework session (same password-less method as web-smoke.sh), then fails
# on any HTTP 500, PHP error text in a response, or new Notice/Warning/
# Deprecated/Fatal line in the Apache, php-fpm or Tlania PHP error logs.
# The seeded rows are always removed and the removal is verified.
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

cleanup() {
    sql "DELETE FROM call_attribute WHERE id_call IN (SELECT id FROM calls WHERE id_campaign IN (SELECT id FROM campaign WHERE name LIKE 'zz_b6_%'));
         DELETE FROM calls WHERE id_campaign IN (SELECT id FROM campaign WHERE name LIKE 'zz_b6_%');
         DELETE FROM campaign_form WHERE id_campaign IN (SELECT id FROM campaign WHERE name LIKE 'zz_b6_%')
             OR id_form IN (SELECT id FROM form WHERE nombre LIKE 'zz_b6_%');
         DELETE FROM campaign WHERE name LIKE 'zz_b6_%';
         DELETE FROM form_field WHERE id_form IN (SELECT id FROM form WHERE nombre LIKE 'zz_b6_%');
         DELETE FROM form WHERE nombre LIKE 'zz_b6_%';
         DELETE FROM agent WHERE name LIKE 'zz_b6_%';
         DELETE FROM queue_call_entry WHERE script = 'zz_b6_seed';"
    [ -n "$SID" ] && rm -f "$SESS_DIR/sess_$SID"
    rm -rf "$WORK"
}
trap cleanup EXIT

# 1. Seed: a form with fields, an agent, an incoming queue, campaigns with
#    NULL trunk/urls/statistics, one with calls, one inactive.
sql "INSERT INTO form (nombre, descripcion, estatus) VALUES ('zz_b6_form', '', 'A'), ('zz_b6_form_off', 'inactive', 'I');
     INSERT INTO form_field (id_form, etiqueta, value, tipo, orden)
         SELECT id, 'Name', '', 'TEXT', 1 FROM form WHERE nombre = 'zz_b6_form'
         UNION ALL SELECT id, 'Color', 'red,green', 'LIST', 2 FROM form WHERE nombre = 'zz_b6_form'
         UNION ALL SELECT id, 'Day', '', 'DATE', 3 FROM form WHERE nombre = 'zz_b6_form';
     INSERT INTO agent (type, number, name, password, estatus) VALUES ('Agent', '9861', 'zz_b6_agent', 'x', 'A');
     INSERT INTO queue_call_entry (queue, estatus, script) VALUES ('9860', 'A', 'zz_b6_seed');
     INSERT INTO campaign (name, datetime_init, datetime_end, daytime_init, daytime_end, retries, trunk, context, queue, max_canales, script, estatus)
         VALUES ('zz_b6_null', CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:00', 1, NULL, 'from-internal', '9860', 1, '', 'A'),
                ('zz_b6_calls', CURDATE(), CURDATE() + INTERVAL 30 DAY, '08:00:00', '18:00:00', 2, NULL, 'from-internal', '9860', 2, 'hi', 'I');
     INSERT INTO campaign_form (id_campaign, id_form)
         SELECT c.id, f.id FROM campaign c, form f WHERE c.name = 'zz_b6_calls' AND f.nombre = 'zz_b6_form';
     INSERT INTO calls (id_campaign, phone, status, retries)
         SELECT id, '5550001', NULL, 0 FROM campaign WHERE name = 'zz_b6_calls'
         UNION ALL SELECT id, '5550002', 'Success', 1 FROM campaign WHERE name = 'zz_b6_calls';" \
    || { echo "seed failed" >&2; exit 1; }
CNULL="$(sql "SELECT id FROM campaign WHERE name = 'zz_b6_null'")"
CCALLS="$(sql "SELECT id FROM campaign WHERE name = 'zz_b6_calls'")"
FORM="$(sql "SELECT id FROM form WHERE nombre = 'zz_b6_form'")"
FOFF="$(sql "SELECT id FROM form WHERE nombre = 'zz_b6_form_off'")"
echo "seeded campaigns $CNULL $CCALLS, forms $FORM $FOFF"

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

printf 'phone,name\n5551001,Alice\n\n#comment\n5551002,"Bob, Jr"\n' > "$WORK/ok.csv"
printf 'not a phone\n,,\n' > "$WORK/bad.csv"
: > "$WORK/empty.csv"

declare -A START
for f in "${LOGS[@]}"; do START[$f]=$( [ -f "$f" ] && stat -c %s "$f" || echo 0 ); done

rc=0; n=0
# req <label> <query string> [curl args...]
req() {
    local label="$1" qs="$2"; shift 2
    n=$((n + 1))
    local code
    code="$(curl -sk -b "$JAR" -o "$WORK/out" -w '%{http_code}' "$@" "$BASE?$qs")"
    if [ "$code" = 500 ] || [ "$code" = 000 ]; then
        echo "FAIL #$n $label: HTTP $code"; rc=1
    elif grep -qE 'Fatal error|Parse error|Uncaught|Warning: |Deprecated: |Notice: ' "$WORK/out"; then
        echo "FAIL #$n $label: PHP error text (HTTP $code)"; rc=1
    else
        echo "OK   #$n $label: HTTP $code"
    fi
}

CO=menu=campaign_out
# campaign_out: list filters and status operations
req "co list all"              "$CO&cbo_estado=all"
req "co list inactive"         "$CO&cbo_estado=I"
req "co list finished"         "$CO&cbo_estado=T"
req "co list invalid status"   "$CO&cbo_estado=zz"
req "co list array status"     "$CO&cbo_estado[]=A"
req "co change status no id"   "$CO" -d change_status=1 -d status_campaing_sel=activate
req "co change status no sel"  "$CO" -d change_status=1 -d id_campaign=$CNULL
req "co change status array"   "$CO" -d change_status=1 -d 'id_campaign[]=1' -d status_campaing_sel=deactivate
req "co activate"              "$CO" -d change_status=1 -d id_campaign=$CCALLS -d status_campaing_sel=activate
req "co delete invalid id"     "$CO" -d delete=1 -d id_campaign=abc
req "co purge pending invalid" "$CO" -d purge_pending=1 -d id_campaign=999999
# campaign_out: new/edit
req "co new form"              "$CO&action=new_campaign"
req "co new empty save"        "$CO&action=new_campaign" -d save=1
req "co new partial save"      "$CO&action=new_campaign" -d save=1 -d nombre=zz_b6_new -d max_canales=1 -d reintentos=1
req "co new full save"         "$CO&action=new_campaign" -d save=1 -d nombre=zz_b6_new -d max_canales=1 -d reintentos=1 \
    -d context=from-internal -d queue=9860 -d fecha_ini="$(date +%d\ %b\ %Y)" -d fecha_fin="$(date -d +30days +%d\ %b\ %Y)" \
    -d hora_ini_HH=08 -d hora_ini_MM=00 -d hora_fin_HH=18 -d hora_fin_MM=00 -d rte_script=hello -d values_form=$FORM
req "co new duplicate save"    "$CO&action=new_campaign" -d save=1 -d nombre=zz_b6_null -d max_canales=1 -d reintentos=1 \
    -d context=from-internal -d queue=9860 -d fecha_ini="$(date +%d\ %b\ %Y)" -d fecha_fin="$(date -d +30days +%d\ %b\ %Y)" \
    -d hora_ini_HH=08 -d hora_ini_MM=00 -d hora_fin_HH=18 -d hora_fin_MM=00 -d rte_script=hello -d values_form=$FORM
req "co edit null campaign"    "$CO&action=edit_campaign&id_campaign=$CNULL"
req "co edit calls campaign"   "$CO&action=edit_campaign&id_campaign=$CCALLS"
req "co edit unknown id"       "$CO&action=edit_campaign&id_campaign=999999"
req "co edit non-numeric id"   "$CO&action=edit_campaign&id_campaign=abc"
req "co edit array id"         "$CO&action=edit_campaign&id_campaign[]=1"
req "co edit save no trunk"    "$CO&action=edit_campaign&id_campaign=$CNULL" -d save=1 -d nombre=zz_b6_null -d max_canales=1 -d reintentos=1 \
    -d context=from-internal -d queue=9860 -d fecha_ini="$(date +%d\ %b\ %Y)" -d fecha_fin="$(date -d +30days +%d\ %b\ %Y)" \
    -d hora_ini_HH=08 -d hora_ini_MM=00 -d hora_fin_HH=18 -d hora_fin_MM=00 -d rte_script=hello -d values_form=$FORM
# campaign_out: contact upload
req "co load contacts page"    "$CO&action=load_contacts&id_campaign=$CNULL"
req "co upload no file"        "$CO&action=load_contacts&id_campaign=$CNULL" -F save=1 -F encoding=UTF-8
req "co upload no encoding"    "$CO&action=load_contacts&id_campaign=$CNULL" -F save=1 -F "phonefile=@$WORK/ok.csv"
req "co upload valid csv"      "$CO&action=load_contacts&id_campaign=$CNULL" -F save=1 -F encoding=UTF-8 -F "phonefile=@$WORK/ok.csv"
req "co upload invalid csv"    "$CO&action=load_contacts&id_campaign=$CNULL" -F save=1 -F encoding=UTF-8 -F "phonefile=@$WORK/bad.csv"
req "co upload empty csv"      "$CO&action=load_contacts&id_campaign=$CNULL" -F save=1 -F encoding=ISO-8859-1 -F "phonefile=@$WORK/empty.csv"
req "co upload array action"   "$CO&action=load_contacts&id_campaign=$CNULL&uploader_action[]=x"
req "co load contacts bad id"  "$CO&action=load_contacts&id_campaign=abc"
# campaign_out: CSV export
req "co csv with calls"        "$CO&action=csv_data&id_campaign=$CCALLS&rawmode=yes"
req "co csv without calls"     "$CO&action=csv_data&id_campaign=$CNULL&rawmode=yes"
req "co csv unknown id"        "$CO&action=csv_data&id_campaign=999999&rawmode=yes"
req "co csv array id"          "$CO&action=csv_data&id_campaign[]=1&rawmode=yes"

CM=menu=campaign_monitoring
req "cm page"                  "$CM"
req "cm getCampaigns"          "$CM&action=getCampaigns&rawmode=yes"
req "cm detail valid"          "$CM&action=getCampaignDetail&campaigntype=outgoing&campaignid=$CCALLS&rawmode=yes"
req "cm detail bad type"       "$CM&action=getCampaignDetail&campaigntype=zz&campaignid=1&rawmode=yes"
req "cm detail array id"       "$CM&action=getCampaignDetail&campaigntype=outgoing&campaignid[]=1&rawmode=yes"
req "cm log entries valid"     "$CM&action=loadPreviousLogEntries&campaigntype=outgoing&campaignid=$CCALLS&beforeid=999&rawmode=yes"
req "cm log entries bad"       "$CM&action=loadPreviousLogEntries&campaigntype=outgoing&campaignid=abc&beforeid[]=1&rawmode=yes"
req "cm agent last calls"      "$CM&action=getAgentLastCalls&campaigntype=outgoing&campaignid=$CCALLS&agent=Agent/9861&rawmode=yes"
req "cm checkStatus fresh"     "$CM&action=checkStatus&clientstatehash=abc&rawmode=yes" --max-time 5

FD=menu=form_designer
req "fd list all"              "$FD&cbo_estado=all"
req "fd list inactive"         "$FD&cbo_estado=I"
req "fd list invalid"          "$FD&cbo_estado=zz"
req "fd list array"            "$FD&cbo_estado[]=A"
req "fd add form"              "$FD&action=add"
req "fd edit valid"            "$FD&action=edit&id=$FORM"
req "fd edit unknown"          "$FD&action=edit&id=999999"
req "fd edit array id"         "$FD&action=edit&id[]=1"
req "fd save empty"            "$FD&action=save&rawmode=yes" -d x=1
req "fd save array name"       "$FD&action=save&rawmode=yes" -d 'nombre[]=x' -d descripcion=d
req "fd save bad fields"       "$FD&action=save&rawmode=yes" -d nombre=zz_b6_bad -d 'formfields[0][etiqueta]=a'
req "fd save list no values"   "$FD&action=save&rawmode=yes" -d nombre=zz_b6_bad -d 'formfields[0][etiqueta]=a' -d 'formfields[0][tipo]=LIST'
req "fd save valid"            "$FD&action=save&rawmode=yes" -d nombre=zz_b6_saved -d descripcion=d \
    -d 'formfields[0][etiqueta]=Name' -d 'formfields[0][tipo]=TEXT' -d 'formfields[0][orden]=1'
req "fd save duplicate"        "$FD&action=save&rawmode=yes" -d nombre=zz_b6_saved -d descripcion=d \
    -d 'formfields[0][etiqueta]=Name' -d 'formfields[0][tipo]=TEXT' -d 'formfields[0][orden]=1'
req "fd deactivate"            "$FD" -d id=$FORM -d deactivate=1
req "fd activate"              "$FD" -d id=$FOFF -d activate=1
req "fd remove unknown"        "$FD" -d id=999999 -d remove=1

FL=menu=form_list
req "fl list all"              "$FL&cbo_estado=all"
req "fl list inactive"         "$FL&cbo_estado=I"
req "fl list array"            "$FL&cbo_estado[]=A"
req "fl preview valid"         "$FL&action=preview&id=$FORM"
req "fl preview unknown"       "$FL&action=preview&id=999999"
req "fl preview array id"      "$FL&action=preview&id[]=1"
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
left="$(sql "SELECT (SELECT COUNT(*) FROM campaign WHERE name LIKE 'zz_b6_%')
              + (SELECT COUNT(*) FROM form WHERE nombre LIKE 'zz_b6_%')
              + (SELECT COUNT(*) FROM agent WHERE name LIKE 'zz_b6_%')
              + (SELECT COUNT(*) FROM queue_call_entry WHERE script = 'zz_b6_seed')")"
if [ "$left" = 0 ]; then echo "OK   seeded test data removed"; else echo "FAIL $left seeded rows left"; rc=1; fi
exit $rc
