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

# Checks for build/tlania/remove-tlania-callcenter.sh, run as root on the VM:
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/remove-test.sh <step>"
#
# Steps, in order (start from a clean rollback):
#   snapshot  before the install: copy the Asterisk files the module edits
#             and record the menu row count
#   dryrun    after the install: --dry-run exits 0 and changes nothing
#   remove    a real remove exits 0 and leaves no Call Center artifact; the
#             Asterisk files and the menu row count equal the snapshot;
#             database and user are kept
#   again     a second remove exits 0 and reports nothing to do
#   purge     remove --purge drops the database and user, deletes the dialer
#             configuration and the log directory; no root password leaks
set -euo pipefail

SRC=/usr/src/callcenter-tlania
REMOVE="$SRC/build/tlania/remove-tlania-callcenter.sh"
SNAP=/root/cc-remove-pre
LOG=/var/log/tlania-callcenter-remove.log
FILES=(/etc/asterisk/extensions_custom.conf /etc/asterisk/res_parking_custom_general.conf
       /etc/asterisk/modules_custom.conf /etc/asterisk/modules.conf)
FAIL=0

ok()   { echo "PASS: $*"; }
bad()  { echo "FAIL: $*"; FAIL=1; }
check() { local what="$1"; shift; if "$@"; then ok "$what"; else bad "$what"; fi; }

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }

sums() { md5sum "${FILES[@]}" /etc/systemd/system/tlania-dialer.service 2>/dev/null; }

# Lines with ERR/PHP in the remove log written by the last run ($1 = old size).
new_log_errors() { tail -c +"$(( $1 + 1 ))" "$LOG" 2>/dev/null | grep -E 'ERR|PHP ' || true; }

# Root password never in the output, the log or ps (sampled during the run).
check_no_secret() {
    local out="$1" pslog="$2" pwd
    pwd="$(awk -F= '/^[[:space:]]*mysqlrootpwd[[:space:]]*=/ { sub(/^[^=]*=[[:space:]]*/, ""); print; exit }' /etc/tlania.conf 2>/dev/null || true)"
    if [ -z "$pwd" ]; then ok "no mysqlrootpwd configured (nothing to leak)"; return; fi
    check "root password not in output" bash -c '! grep -Fq -- "$1" "$2"' _ "$pwd" "$out"
    check "root password not in remove log" bash -c '! grep -Fq -- "$1" "$2"' _ "$pwd" "$LOG"
    check "root password not in ps output" bash -c '! grep -Fq -- "$1" "$2"' _ "$pwd" "$pslog"
}

# Run the remove script with "$@", sampling ps while it runs.
run_remove() {
    local out="$1" pslog="$2"; shift 2
    : > "$pslog"
    ( while sleep 0.2; do ps -eo args >> "$pslog"; done ) &
    local sampler=$! rc=0
    bash "$REMOVE" "$@" > "$out" 2>&1 || rc=$?
    kill "$sampler" 2>/dev/null || true
    wait "$sampler" 2>/dev/null || true
    return "$rc"
}

absent_checks() {
    check "tlania-dialer.service not found" bash -c '! systemctl cat tlania-dialer.service >/dev/null 2>&1'
    check "tlania-dialer not enabled" bash -c '! systemctl is-enabled tlania-dialer.service >/dev/null 2>&1'
    check "nothing listens on 20005" bash -c '! ss -ltn | grep -q ":20005 "'
    check "SSE conf absent (a2query)" bash -c '! a2query -c tlania-callcenter-sse >/dev/null 2>&1'
    for p in /etc/systemd/system/tlania-dialer.service /etc/apache2/conf-available/tlania-callcenter-sse.conf \
             /etc/logrotate.d/tlania-dialer /etc/logrotate.d/tlania-callcenter-modules /opt/tlania/dialer \
             /usr/share/tlania/privileged/callcenter_dialer /usr/bin/issabel-callcenter-local-dnc /usr/share/tlania/callcenter /etc/asterisk/modules_callcenter.conf; do
        check "$p removed" test ! -e "$p"
    done
    local d
    for d in "$SRC"/modules/*/; do
        check "module dir $(basename "$d") removed" test ! -e "/var/www/html/modules/$(basename "$d")"
    done
    check "no Call Center blocks in extensions_custom.conf" bash -c '! grep -Eq "CALL-CENTER|callcenter" /etc/asterisk/extensions_custom.conf'
    check "no Call Center blocks in res_parking_custom_general.conf" bash -c '! grep -Eq "CALL-CENTER|callcenter" /etc/asterisk/res_parking_custom_general.conf'
    check "agent-login context gone" bash -c '! asterisk -rx "dialplan show agent-login" | grep -q "Context .agent-login. created"'
    check "callcenter_hold lot gone" bash -c '! asterisk -rx "parking show" | grep -q callcenter_hold'
    check "apache2ctl configtest Syntax OK" bash -c 'apache2ctl configtest 2>&1 | grep -q "Syntax OK"'
    check "asterisk answers" bash -c 'asterisk -rx "core show version" | grep -q ^Asterisk'
    check "mariadb answers" bash -c 'mariadb -uroot -N -B -e "SELECT 1" >/dev/null'
    check "web login page HTTP 200" bash -c '[ "$(curl -sk -o /dev/null -w "%{http_code}" https://127.0.0.1/index.php)" = 200 ]'
    check "menu call_center gone" bash -c '[ "$(sqlite3 -readonly /var/www/db/menu.db "SELECT COUNT(*) FROM menu WHERE id=\"call_center\"")" = 0 ]'
}

menu_rows() { sqlite3 -readonly /var/www/db/menu.db 'SELECT COUNT(*) FROM menu'; }

db_count() { mariadb -uroot -N -B -e "$1"; }

case "${1:-}" in
    snapshot)
        rm -rf "$SNAP"; mkdir -p "$SNAP"
        for f in "${FILES[@]}"; do [ -f "$f" ] && cp -a "$f" "$SNAP/"; done
        [ -f /etc/asterisk/agents.conf ] && cp -a /etc/asterisk/agents.conf "$SNAP/"
        menu_rows > "$SNAP/menu_rows"
        ok "snapshot of ${#FILES[@]} Asterisk files in $SNAP"
        ;;
    dryrun)
        before="$(sums)"
        logsize="$(stat -c %s "$LOG" 2>/dev/null || echo none)"
        check "dry-run exits 0" bash "$REMOVE" --dry-run
        check "dry-run prints a plan" bash -c 'bash "$1" --dry-run | grep -q "DRY-RUN: would"' _ "$REMOVE"
        check "md5 unchanged after dry-run" test "$before" = "$(sums)"
        check "dialer still active" systemctl is-active --quiet tlania-dialer.service
        check "remove log not written by dry-run" test "$logsize" = "$(stat -c %s "$LOG" 2>/dev/null || echo none)"
        ;;
    remove|again)
        logsize="$(stat -c %s "$LOG" 2>/dev/null || echo 0)"
        out="$(mktemp)"; pslog="$(mktemp)"
        check "remove exits 0" run_remove "$out" "$pslog"
        sed 's/^/  | /' "$out"
        if [ "$1" = again ]; then
            check "second run reports not installed/unchanged" grep -Eq 'not installed|unchanged' "$out"
            check "second run changes nothing" bash -c '! grep -Eq "Removed|updated|Dropped|Disabled" "$1"' _ "$out"
        fi
        check "no ERR/PHP lines in the remove log" test -z "$(new_log_errors "$logsize")"
        absent_checks
        for f in "${FILES[@]}"; do
            check "$(basename "$f") equals the pre-install copy" cmp -s "$f" "$SNAP/$(basename "$f")"
        done
        if [ -f "$SNAP/menu_rows" ]; then
            check "menu row count back to pre-install ($(cat "$SNAP/menu_rows"))" test "$(menu_rows)" = "$(cat "$SNAP/menu_rows")"
        fi
        check "agents.conf back to pre-install state" bash -c 'if [ -f "$1/agents.conf" ]; then cmp -s /etc/asterisk/agents.conf "$1/agents.conf"; else [ ! -e /etc/asterisk/agents.conf ]; fi' _ "$SNAP"
        check "database call_center kept" test "$(db_count "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='call_center'")" = 1
        check "user callcenter kept" test "$(db_count "SELECT COUNT(*) FROM mysql.user WHERE user='callcenter' AND host='localhost'")" = 1
        check "/etc/tlania/dialer kept" test -f /etc/tlania/dialer/db.conf
        check_no_secret "$out" "$pslog"
        rm -f "$out" "$pslog"
        ;;
    purge)
        logsize="$(stat -c %s "$LOG" 2>/dev/null || echo 0)"
        out="$(mktemp)"; pslog="$(mktemp)"
        check "remove --purge exits 0" run_remove "$out" "$pslog" --purge
        sed 's/^/  | /' "$out"
        check "no ERR/PHP lines in the remove log" test -z "$(new_log_errors "$logsize")"
        absent_checks
        check "database call_center dropped" test "$(db_count "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='call_center'")" = 0
        check "user callcenter dropped" test "$(db_count "SELECT COUNT(*) FROM mysql.user WHERE user='callcenter' AND host='localhost'")" = 0
        check "/etc/tlania/dialer removed" test ! -e /etc/tlania/dialer
        check "/var/log/callcenter-module removed" test ! -e /var/log/callcenter-module
        check_no_secret "$out" "$pslog"
        rm -f "$out" "$pslog"
        ;;
    *)
        echo "usage: $0 snapshot|dryrun|remove|again|purge" >&2
        exit 2
        ;;
esac

[ "$FAIL" = 0 ] && echo "ALL PASS (${1})" || { echo "SOME CHECKS FAILED (${1})"; exit 1; }
