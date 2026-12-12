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

# Session lock check for the SSE / long-poll endpoints, run as root on the
# Tlania VM:
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/session-lock.sh"
#
# Opens a long-lived checkStatus stream (Server-sent Events, then long-poll)
# with an authenticated admin framework session (same password-less method as
# web-smoke.sh). While that stream is still open, it requests other pages with
# the same session cookie and fails when one of them takes 2 seconds or more
# (the stream kept the PHP session lock), does not return HTTP 200, or when the
# Apache, php-fpm or Tlania PHP error logs gained a fatal/warning/notice/
# deprecation/session line. The stream endpoint is rep_agents_monitoring,
# which uses the same initSSE()/session_commit() path as agent_console; the
# agent_console checkStatus stream itself needs a live agent login.
set -uo pipefail

BASE=https://127.0.0.1/index.php
SESS_DIR=/var/lib/php/session-asterisk
LOGS=(/var/log/apache2/error.log /var/log/php8.4-fpm.log /var/log/tlania-php/error.log)
STREAM="$BASE?menu=rep_agents_monitoring&action=checkStatus&rawmode=yes&clientstate[zz_sl][status]=offline"
PAGES=(agent_console rep_agents_monitoring campaign_monitoring)
LIMIT=2
WORK="$(mktemp -d)"
JAR="$WORK/jar"
SID=""

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }

cleanup() {
    jobs -p | xargs -r kill 2>/dev/null
    [ -n "$SID" ] && rm -f "$SESS_DIR/sess_$SID"
    rm -rf "$WORK"
}
trap cleanup EXIT

# 1. A fresh framework session, logged in as admin.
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
    $data = "tlania_user|".serialize("admin")."tlania_pass|".serialize($tok);
    exit(file_put_contents($argv[1], $data) === FALSE ? 1 : 0);
' "$SESS_DIR/sess_$SID" || exit 1

# 2. Remember where each log ends.
declare -A START
for f in "${LOGS[@]}"; do
    START[$f]=$( [ -f "$f" ] && stat -c %s "$f" || echo 0 )
done

# 3. Open the stream, then request each page while it is still open.
rc=0
for mode in sse longpoll; do
    url="$STREAM"
    [ "$mode" = sse ] && url="$url&serverevents=1"
    curl -gsk -N -b "$JAR" --max-time 15 -o "$WORK/stream-$mode.out" "$url" &
    pid=$!
    sleep 3
    if ! kill -0 "$pid" 2>/dev/null; then
        echo "FAIL $mode: stream ended before the check ($(head -c 200 "$WORK/stream-$mode.out"))"; rc=1
        continue
    fi
    for m in "${PAGES[@]}"; do
        out="$(curl -sk -b "$JAR" --max-time 30 -o "$WORK/$mode-$m.html" -w '%{http_code} %{time_total}' "$BASE?menu=$m")"
        code="${out% *}"; t="${out#* }"
        open=no; kill -0 "$pid" 2>/dev/null && open=yes
        if [ "$code" != 200 ] || ! awk -v t="$t" -v l="$LIMIT" 'BEGIN { exit !(t < l) }'; then
            echo "FAIL $mode: $m HTTP $code in ${t}s (stream open: $open)"; rc=1
        elif grep -q 'input_user' "$WORK/$mode-$m.html"; then
            echo "FAIL $mode: $m got the login form (session not accepted)"; rc=1
        elif [ "$open" != yes ]; then
            echo "FAIL $mode: stream closed before $m finished, no proof"; rc=1
        else
            echo "OK   $mode: $m HTTP $code in ${t}s while the stream was open"
        fi
    done
    kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
    if grep -sqiE 'Fatal error|Warning: |Deprecated: |Notice: |session_start' "$WORK/stream-$mode.out"; then
        echo "FAIL $mode: PHP error text in the stream"; rc=1
    fi
done
sleep 1

# 4. New log lines.
for f in "${LOGS[@]}"; do
    [ -f "$f" ] || continue
    new="$(tail -c +"$(( START[$f] + 1 ))" "$f")"
    if grep -iE 'fatal|warning|notice|deprecated|error|session_start|headers already sent' <<<"$new" >/dev/null; then
        echo "FAIL new lines in $f:"; printf '%s\n' "$new"; rc=1
    else
        echo "OK   $f: no new PHP errors"
    fi
done
exit $rc
