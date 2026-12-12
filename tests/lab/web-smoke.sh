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

# Web smoke test for the Call Center modules, run as root on the Tlania VM:
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/web-smoke.sh [module...]"
#
# Opens each module through https://127.0.0.1/index.php?menu=<module> with an
# authenticated framework session for the web user admin, then fails when a
# request does not return 200 with a page, or when the Apache, php-fpm or
# Tlania PHP error logs gained a fatal/warning/notice/deprecation line.
#
# No password is used: the session holds the same token the login form
# stores (paloACL::sessionToken(), computed on the VM as asterisk) and is
# written into the php-fpm session file of a fresh session. The token is
# never printed.
#
# WEB_SMOKE_OUT=<dir>: also copy each fetched page there as <module>.html
# (used by functional tests that check the page content).
set -euo pipefail

MODULES=("$@")
[ ${#MODULES[@]} -gt 0 ] || MODULES=(agent_console campaign_monitoring calls_detail)

BASE=https://127.0.0.1/index.php
SESS_DIR=/var/lib/php/session-asterisk
LOGS=(/var/log/apache2/error.log /var/log/php8.4-fpm.log /var/log/tlania-php/error.log)
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
JAR="$WORK/jar"

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }

# 1. A fresh framework session.
curl -sk -o /dev/null -c "$JAR" "$BASE"
SID="$(awk '$6 == "tlaniaSession" { print $7 }' "$JAR" | tail -n 1)"
[ -n "$SID" ] && [ -f "$SESS_DIR/sess_$SID" ] || { echo "no framework session created" >&2; exit 1; }

# 2. Log it in as admin (session data in the default php serializer format).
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
' "$SESS_DIR/sess_$SID"

# 3. Remember where each log ends.
declare -A START
for f in "${LOGS[@]}"; do
    START[$f]=$( [ -f "$f" ] && stat -c %s "$f" || echo 0 )
done

# 4. Open every module.
rc=0
for m in "${MODULES[@]}"; do
    code="$(curl -sk -b "$JAR" -o "$WORK/$m.html" -w '%{http_code}' "$BASE?menu=$m")"
    size="$(stat -c %s "$WORK/$m.html")"
    if [ "$code" != 200 ] || [ "$size" -lt 200 ]; then
        echo "FAIL $m: HTTP $code, $size bytes"; rc=1
    elif grep -qiE 'Fatal error|Parse error|Uncaught|Warning: |Deprecated: |Notice: ' "$WORK/$m.html"; then
        echo "FAIL $m: PHP error text in the page"; rc=1
    elif grep -qi 'worker crash' "$WORK/$m.html"; then
        echo "FAIL $m: ECCP worker crash reported in the page"; rc=1
    elif grep -q 'input_user' "$WORK/$m.html"; then
        echo "FAIL $m: got the login form (session not accepted)"; rc=1
    else
        echo "OK   $m: HTTP $code, $size bytes"
    fi
    if [ -n "${WEB_SMOKE_OUT:-}" ]; then cp "$WORK/$m.html" "$WEB_SMOKE_OUT/$m.html"; fi
done
sleep 1

# 5. New log lines.
for f in "${LOGS[@]}"; do
    [ -f "$f" ] || continue
    new="$(tail -c +"$(( START[$f] + 1 ))" "$f")"
    if grep -iE 'fatal|warning|notice|deprecated|error' <<<"$new" >/dev/null; then
        echo "FAIL new lines in $f:"; printf '%s\n' "$new"; rc=1
    else
        echo "OK   $f: no new PHP errors"
    fi
done

# Log the session out again.
rm -f "$SESS_DIR/sess_$SID"
exit $rc
