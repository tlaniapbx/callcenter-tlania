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

# Recording path check on the Tlania VM (Asterisk 24), run as root after
# tests/lab/lab.sh install:
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/recording-path-test.sh"
#
# Follows one recording through the whole Call Center chain:
#   1. Monitor directory: Asterisk's spool directory (core show settings, from
#      astspooldir in asterisk.conf) + /monitor, writable by asterisk, equals
#      AsteriskCompat::monitorDir() (dialer) and
#      paloSantoCallsDetail::monitorDir() (calls_detail), both run as asterisk.
#   2. QUEUE_MONITOR_FORMAT: a temporary queues_details row (queue 99791,
#      monitor-format=wav) as the TlaniaPBX queue module stores it; the
#      dialer's CampaignProcess::_formatoGrabacionCola() must return "wav".
#   3. A real call through the installed llamada_agendada context, started
#      the way the dialer starts a scheduled-agent call: AGENTCHANNEL and
#      QUEUE_MONITOR_FORMAT set on the channel, so the context runs
#      MixMonitor(${MIXMON_DIR}${CALLFILENAME}.${MIXMON_FORMAT},,...). The
#      agent leg is an in-memory Local extension that answers and plays a
#      tone. MIXMONITOR_FILENAME is read from the live channel.
#   4. The file exists under the monitor directory, size > 44 bytes (more
#      than a WAV header), owned by and readable for asterisk.
#   5. SQLWorkerProcess::_agregarArchivoGrabacion() stores MIXMONITOR_FILENAME
#      for a seeded outgoing call (campaign zz_rec_out): one call_recording
#      row whose recordingfile is the name relative to the monitor directory.
#   6. paloSantoCallsDetail::getRecordingFilePath() (as asterisk) resolves it
#      back to the same, readable file.
#   7. GET index.php?menu=calls_detail&action=download&id=<id>&rawmode=yes
#      with an admin framework session (same passwordless session as
#      web-smoke.sh) returns 200, Content-Type audio/wav and the file bytes;
#      no new fatal/warning/notice/deprecated line in the Apache, php-fpm and
#      Tlania PHP error logs.
# Everything created is removed on exit: seeded rows, the queues_details row,
# the in-memory dialplan context, the recording file, the CDR/CEL rows of the
# test call and the web session file.
# Exit code: 0 when every check passes, 1 otherwise.
set -uo pipefail

SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
DIALER_DIR=${DIALER_DIR:-/opt/tlania/dialer}
WEB_ROOT=/var/www/html
PHPT="$SRC/tests/lab/recording-path-test.php"
CTX=cc-rec-test
QUEUE=99791
NUMBER=5550199
DB=call_center
BASE=https://127.0.0.1/index.php
SESS_DIR=/var/lib/php/session-asterisk
LOGS=(/var/log/apache2/error.log /var/log/php8.4-fpm.log /var/log/tlania-php/error.log)
WORK="$(mktemp -d)"
JAR="$WORK/jar"
SID=""
RECFILE=""
LINKEDID=""
FAIL=0

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }
[ -f "$DIALER_DIR/AsteriskCompat.class.php" ] || { echo "no dialer in $DIALER_DIR" >&2; exit 2; }

ast() { asterisk -rx "$1" 2>&1; }
sql() { mysql -N -B "$DB" -e "$1"; }
ok() { echo "OK   $*"; }
bad() { echo "FAIL $*"; FAIL=1; }
php_as_asterisk() { runuser -u asterisk -- php8.4 "$PHPT" "$@"; }
val() { sed -n "s/^$1=//p" "$2" | head -n 1; }

test_channels() {
    ast 'core show channels concise' | awk -F'!' -v c="$CTX" 'index($1, "@" c "-") || $2 == c || index($1, "@llamada_agendada-") { print $1 }'
}

# Seeded rows, the queues_details row and the dialplan context; also run
# before the test so a leftover of an aborted run does not count.
remove_test_objects() {
    local ch
    for ch in $(test_channels); do ast "channel request hangup $ch" >/dev/null; done
    for _ in $(seq 1 10); do [ -z "$(test_channels)" ] && break; sleep 1; done
    ast "dialplan remove context $CTX" >/dev/null
    sql "DELETE FROM call_recording WHERE id_call_outgoing IN (SELECT id FROM calls WHERE id_campaign IN (SELECT id FROM campaign WHERE name = 'zz_rec_out'));
         DELETE FROM calls WHERE id_campaign IN (SELECT id FROM campaign WHERE name = 'zz_rec_out');
         DELETE FROM campaign WHERE name = 'zz_rec_out';"
    mysql -N -B asterisk -e "DELETE FROM queues_details WHERE id = '$QUEUE'"
}

cleanup() {
    remove_test_objects
    # CDR/CEL rows of the test call (every leg is a Local channel in $CTX).
    sleep 1
    mysql -N -B asteriskcdrdb -e "
        DELETE FROM cdr WHERE linkedid = '$LINKEDID' OR channel LIKE 'Local/%@$CTX-%' OR dstchannel LIKE 'Local/%@$CTX-%';
        DELETE FROM cel WHERE linkedid = '$LINKEDID' OR channame LIKE 'Local/%@$CTX-%';"
    [ -n "$RECFILE" ] && rm -f "$RECFILE"
    [ -n "$SID" ] && rm -f "$SESS_DIR/sess_$SID"
    rm -rf "$WORK"
}
trap cleanup EXIT
remove_test_objects

# 1. Monitor directory.
SPOOL="$(ast 'core show settings' | sed -n 's/^ *Spool directory: *//p' | tr -d '[:space:]')"
MONDIR="${SPOOL%/}/monitor"
echo "== asterisk.conf: $(grep -E '^\s*(\[directories\]|astspooldir)' /etc/asterisk/asterisk.conf | tr '\n' ' ')"
echo "== Asterisk spool directory: $SPOOL, monitor directory: $MONDIR"
[ -n "$SPOOL" ] && [ -d "$MONDIR" ] || { bad "monitor directory $MONDIR missing"; exit 1; }
runuser -u asterisk -- test -w "$MONDIR" && ok "$MONDIR writable by asterisk" || bad "$MONDIR not writable by asterisk"
if php_as_asterisk dirs "$DIALER_DIR" "$WEB_ROOT" > "$WORK/dirs"; then
    [ "$(val dialer "$WORK/dirs")" = "$MONDIR/" ] && ok "AsteriskCompat::monitorDir() = $MONDIR/" \
        || bad "AsteriskCompat::monitorDir() = $(val dialer "$WORK/dirs"), expected $MONDIR/"
    [ "$(val web "$WORK/dirs")" = "$MONDIR/" ] && ok "paloSantoCallsDetail::monitorDir() = $MONDIR/" \
        || bad "paloSantoCallsDetail::monitorDir() = $(val web "$WORK/dirs"), expected $MONDIR/"
else
    bad "monitorDir() run as asterisk failed"
fi

# 2. QUEUE_MONITOR_FORMAT from the queue module's queues_details.
mysql -N -B asterisk -e "DELETE FROM queues_details WHERE id = '$QUEUE';
    INSERT INTO queues_details (id, keyword, data, flags) VALUES ('$QUEUE', 'monitor-format', 'wav', 0)"
if php8.4 "$PHPT" format "$DIALER_DIR" "$QUEUE" > "$WORK/format"; then
    FMT="$(val format "$WORK/format")"
    [ "$FMT" = wav ] && ok "_formatoGrabacionCola($QUEUE) = wav (queues_details)" \
        || bad "_formatoGrabacionCola($QUEUE) = '$FMT', expected wav"
else
    bad "_formatoGrabacionCola run failed"; FMT=wav
fi
mysql -N -B asterisk -e "DELETE FROM queues_details WHERE id = '$QUEUE'"
php8.4 "$PHPT" format "$DIALER_DIR" "$QUEUE" > "$WORK/format2" &&
    [ -z "$(val format "$WORK/format2")" ] && ok "_formatoGrabacionCola($QUEUE) empty without a monitor-format row" \
    || bad "_formatoGrabacionCola($QUEUE) not empty without a monitor-format row"

# 3. A recorded call through llamada_agendada.
[[ "$(ast 'dialplan show llamada_agendada')" == *MixMonitor* ]] || { bad "llamada_agendada context with MixMonitor not loaded"; exit 1; }
ast "dialplan remove context $CTX" >/dev/null
addext() { ast "dialplan add extension $1,$2,$3${4:+($4)} into $CTX replace" >/dev/null; }
addext start 1 Set "QUEUE_MONITOR_FORMAT=$FMT"
addext start 2 Set "AGENTCHANNEL=Local/agent@$CTX/n"
addext start 3 Goto "llamada_agendada,$NUMBER,1"
addext agent 1 Answer
addext agent 2 Playtones 440
addext agent 3 Wait 4
addext agent 4 Hangup
ast "channel originate Local/start@$CTX/n application Wait 15" >/dev/null
CHAN=""
MIXFILE=""
for _ in $(seq 1 20); do
    CHAN="$(ast 'core show channels concise' | awk -F'!' -v c="Local/start@$CTX-" 'index($1, c) == 1 && $1 ~ /;2$/ { print $1; exit }')"
    if [ -n "$CHAN" ]; then
        MIXFILE="$(ast "core show channel $CHAN" | sed -n 's/^MIXMONITOR_FILENAME=//p' | head -n 1)"
        [ -n "$MIXFILE" ] && break
    fi
    sleep 0.5
done
ast "core show channel $CHAN" > "$WORK/chan"
UNIQUEID="$(sed -n 's/^ *UniqueID: *//p' "$WORK/chan" | head -n 1)"
LINKEDID="$(sed -n 's/^ *LinkedID: *//p' "$WORK/chan" | head -n 1)"
[ -n "$MIXFILE" ] && ok "MixMonitor on $CHAN: MIXMONITOR_FILENAME=$MIXFILE" || { bad "no MIXMONITOR_FILENAME on the llamada_agendada channel"; exit 1; }
RECFILE="$MIXFILE"
for _ in $(seq 1 20); do [ -z "$(test_channels)" ] && break; sleep 1; done
sleep 1

# 4. The file.
case "$MIXFILE" in "$MONDIR"/*) ok "file is under $MONDIR" ;; *) bad "file $MIXFILE is not under $MONDIR" ;; esac
if [ -f "$MIXFILE" ]; then
    size=$(stat -c %s "$MIXFILE")
    owner=$(stat -c %U "$MIXFILE")
    [ "$size" -gt 44 ] && ok "file size $size bytes" || bad "file size $size bytes"
    [ "$owner" = asterisk ] && ok "file owned by asterisk" || bad "file owned by $owner"
    runuser -u asterisk -- test -r "$MIXFILE" && ok "file readable by asterisk" || bad "file not readable by asterisk"
else
    bad "file $MIXFILE does not exist"
fi

# 5. Stored by the dialer's SQLWorkerProcess.
sql "INSERT INTO campaign (name, datetime_init, datetime_end, daytime_init, daytime_end, retries, trunk, context, queue, max_canales, script, estatus)
         VALUES ('zz_rec_out', CURDATE(), CURDATE() + INTERVAL 1 DAY, '00:00:00', '23:59:00', 1, NULL, 'from-internal', '$QUEUE', 1, '', 'I');
     INSERT INTO calls (id_campaign, phone, status, retries, uniqueid)
         SELECT id, '$NUMBER', 'Success', 1, '$UNIQUEID' FROM campaign WHERE name = 'zz_rec_out';" \
    || { bad "seed failed"; exit 1; }
CALLID="$(sql "SELECT c.id FROM calls c JOIN campaign p ON p.id = c.id_campaign WHERE p.name = 'zz_rec_out'")"
if php8.4 "$PHPT" store "$DIALER_DIR" "$CALLID" "$UNIQUEID" "$CHAN" "$MIXFILE" > "$WORK/store"; then
    RECID="$(val id "$WORK/store")"
    STORED="$(val recordingfile "$WORK/store")"
    ok "call_recording id $RECID for call $CALLID, one row after two inserts"
    [ "$STORED" = "${MIXFILE#"$MONDIR"/}" ] && ok "recordingfile = $STORED (relative to $MONDIR)" \
        || bad "recordingfile = $STORED, expected ${MIXFILE#"$MONDIR"/}"
else
    bad "_agregarArchivoGrabacion failed: $(cat "$WORK/store")"; exit 1
fi

# 6. Resolved by calls_detail.
if php_as_asterisk web "$WEB_ROOT" "$RECID" > "$WORK/web"; then
    [ "$(val path "$WORK/web")" = "$MIXFILE" ] && ok "getRecordingFilePath($RECID) = $MIXFILE" \
        || bad "getRecordingFilePath($RECID) = $(val path "$WORK/web"), expected $MIXFILE"
    [ "$(val readable "$WORK/web")" = 1 ] && ok "readable from the web user" || bad "not readable from the web user"
else
    bad "getRecordingFilePath run as asterisk failed"
fi

# 7. Download over HTTP.
declare -A START
for f in "${LOGS[@]}"; do START[$f]=$( [ -f "$f" ] && stat -c %s "$f" || echo 0 ); done
curl -sk -o /dev/null -c "$JAR" "$BASE"
SID="$(awk '$6 == "tlaniaSession" { print $7 }' "$JAR" | tail -n 1)"
[ -n "$SID" ] && [ -f "$SESS_DIR/sess_$SID" ] || { bad "no framework session created"; exit 1; }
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
    $data = "tlania_user|".serialize("admin")."tlania_pass|".serialize($tok);
    exit(file_put_contents($argv[1], $data) === FALSE ? 1 : 0);
' "$SESS_DIR/sess_$SID" || { bad "could not log the session in"; exit 1; }
read -r code ctype < <(curl -sk -b "$JAR" -o "$WORK/download" -w '%{http_code} %{content_type}\n' \
    "$BASE?menu=calls_detail&action=download&id=$RECID&rawmode=yes")
[ "$code" = 200 ] && ok "download: HTTP 200" || bad "download: HTTP $code"
[[ "$ctype" == audio/* ]] && ok "download: Content-Type $ctype" || bad "download: Content-Type $ctype"
cmp -s "$WORK/download" "$MIXFILE" && ok "download: body equals the recording ($(stat -c %s "$WORK/download") bytes)" \
    || bad "download: body differs from the recording"
sleep 1
for f in "${LOGS[@]}"; do
    [ -f "$f" ] || continue
    new="$(tail -c +"$(( START[$f] + 1 ))" "$f")"
    if grep -iE 'fatal|warning|notice|deprecated' <<<"$new" >/dev/null; then
        bad "new lines in $f:"; printf '%s\n' "$new"
    else
        ok "$f: no new PHP errors"
    fi
done

[ "$FAIL" -eq 0 ] && echo "PASS" || echo "FAIL"
exit "$FAIL"
