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

# Dialer start/stop from the callcenter_config page on the Tlania VM, run as
# root after tests/lab/lab.sh install:
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/callcenter-config-dialer.sh"
#
# With an admin framework session (same passwordless session as
# web-smoke.sh):
#   1. GET ?menu=callcenter_config: HTTP 200, status Running, unit active.
#      Labels are the module translations for the framework language.
#   2. POST dialer_action=<_tr('Stop')>: unit inactive, page shows Stopped.
#   3. POST dialer_action=<_tr('Start')>: unit active, dialerd.pid names a live
#      process, page shows Running.
#   4. The privileged helper is installed root:root 0755 and a denied
#      start (through tlania-service, which does not manage tlania-dialer)
#      makes paloSantoConfiguration::setStatusDialer() return FALSE with the
#      exit code, run as asterisk in a PHP CLI harness.
#   5. Without /etc/tlania.conf (detection path overridden in a PHP CLI
#      harness, nothing run) the Issabel "service issabeldialer" lines are
#      built.
#   6. No new fatal/warning/notice/deprecated/error line, no "a password is
#      required" and no "issabeldialer" in the Apache, php-fpm and Tlania PHP
#      error logs.
# The dialer is left running. Exit code: 0 when every check passes, 1
# otherwise.
set -uo pipefail

BASE=https://127.0.0.1/index.php
URL="$BASE?menu=callcenter_config"
UNIT=tlania-dialer
PID_FILE=/opt/tlania/dialer/dialerd.pid
HELPER=/usr/share/tlania/privileged/callcenter_dialer
WEB_ROOT=/var/www/html
SESS_DIR=/var/lib/php/session-asterisk
LOGS=(/var/log/apache2/error.log /var/log/php8.4-fpm.log /var/log/tlania-php/error.log)
WORK="$(mktemp -d)"
chmod 0755 "$WORK"
JAR="$WORK/jar"
SID=
cleanup() { [ -n "$SID" ] && rm -f "$SESS_DIR/sess_$SID"; [ -n "${KEEP:-}" ] || rm -rf "$WORK"; }
trap cleanup EXIT

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }

rc=0
ok()   { echo "OK   $*"; }
fail() { echo "FAIL $*"; rc=1; }

# Framework session logged in as admin (see web-smoke.sh).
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
' "$SESS_DIR/sess_$SID" || { echo "cannot log the session in" >&2; exit 1; }

# Labels as the page shows them: the module translation for the framework
# language (settings.db), English when there is none.
LANG_CODE="$(sqlite3 /var/www/db/settings.db "SELECT value FROM settings WHERE key = 'language'" 2>/dev/null)"
# shellcheck disable=SC2016  # PHP code, expanded by PHP
tr_label() {
    php8.4 -r '
        $f = "/var/www/html/modules/callcenter_config/lang/".$argv[1].".lang";
        if (preg_match("/^\\w+$/", $argv[1]) && is_readable($f)) include $f;
        echo isset($arrLangModule[$argv[2]]) ? $arrLangModule[$argv[2]] : $argv[2];
    ' "${LANG_CODE:-en}" "$1"
}
L_RUNNING="$(tr_label Running)"; L_STOPPED="$(tr_label Stopped)"
L_START="$(tr_label Start)";     L_STOP="$(tr_label Stop)"
echo "INFO language '${LANG_CODE:-en}': Running='$L_RUNNING' Stopped='$L_STOPPED' Start='$L_START' Stop='$L_STOP'"

declare -A START
for f in "${LOGS[@]}"; do
    START[$f]=$( [ -f "$f" ] && stat -c %s "$f" || echo 0 )
done

# page Running|Stopped [curl args...]: fetch the page, check 200 and the
# shown status.
page() {
    local name="$1" want
    shift
    if [ "$name" = Running ]; then want="$L_RUNNING"; else want="$L_STOPPED"; fi
    local code
    code="$(curl -sk -b "$JAR" -o "$WORK/page.html" -w '%{http_code}' "$@" "$URL")"
    if [ "$code" != 200 ]; then
        fail "$name: HTTP $code"
    elif grep -q 'input_user' "$WORK/page.html"; then
        fail "$name: got the login form (session not accepted)"
    elif grep -qiE 'Fatal error|Parse error|Uncaught|Warning: |Deprecated: |Notice: ' "$WORK/page.html"; then
        fail "$name: PHP error text in the page"
    elif ! grep -q "<b>$want</b>" "$WORK/page.html"; then
        fail "page does not show dialer status $name ('$want')"
    else
        ok "HTTP 200, page shows dialer status $name ('$want')"
    fi
}

# 1. Initial state
[ "$(systemctl is-active $UNIT)" = active ] && ok "$UNIT active before the test" || fail "$UNIT not active before the test"
page Running

# 2. Stop
page Stopped --data-urlencode "dialer_action=$L_STOP"
s="$(systemctl is-active $UNIT)"
[ "$s" = inactive ] && ok "systemctl is-active $UNIT: $s" || fail "systemctl is-active $UNIT after Stop: $s"
page Stopped

# 3. Start
page Running --data-urlencode "dialer_action=$L_START"
s="$(systemctl is-active $UNIT)"
[ "$s" = active ] && ok "systemctl is-active $UNIT: $s" || fail "systemctl is-active $UNIT after Start: $s"
pid=
for _ in $(seq 1 20); do
    pid="$(sed -n '1s/^\([0-9]\+\).*/\1/p' "$PID_FILE" 2>/dev/null)"
    [ -n "$pid" ] && [ -d "/proc/$pid" ] && break
    sleep 0.5
done
if [ -n "$pid" ] && [ -d "/proc/$pid" ]; then
    ok "$PID_FILE names live process $pid ($(tr '\0' ' ' < "/proc/$pid/cmdline" | cut -c1-60))"
else
    fail "$PID_FILE does not name a live process (pid '$pid')"
fi
page Running

# 4. Helper installed; a denied start is reported
st="$(stat -c '%U:%G %a' "$HELPER" 2>/dev/null)"
[ "$st" = "root:root 755" ] && ok "$HELPER is $st" || fail "$HELPER is '$st' (want root:root 755)"
cat > "$WORK/fail.php" <<'PHP'
<?php
error_reporting(E_ALL);
ini_set('error_log', $argv[1]);
chdir('/var/www/html');
require_once 'modules/callcenter_config/libs/paloSantoConfiguration.class.php';
class StubDB { public $errMsg = ''; }
class DeniedConfiguration extends paloSantoConfiguration {
    // tlania-service refuses to start a unit it does not manage (exit 2)
    function dialerCommand($b) { return 'sudo -n -u root /usr/sbin/tlania-service tlania-dialer start 2>&1'; }
}
$o = new DeniedConfiguration(new StubDB());
$r = $o->setStatusDialer(TRUE);
echo ($r === FALSE ? 'FALSE' : 'TRUE'), "|", $o->errMsg, "\n";
PHP
touch "$WORK/fail.log"; chmod 0666 "$WORK/fail.log"
out="$(runuser -u asterisk -- php8.4 "$WORK/fail.php" "$WORK/fail.log" 2>&1)"
if [[ "$out" == FALSE\|*"exit code 2"* ]] && grep -q 'callcenter_config: Dialer start failed (exit code 2)' "$WORK/fail.log"; then
    ok "denied start detected and logged: ${out#FALSE|}"
else
    fail "denied start not reported: $out"
fi
[ "$(systemctl is-active $UNIT)" = active ] || fail "$UNIT not active after the denied-start check"

# 5. Issabel command lines without /etc/tlania.conf
cat > "$WORK/issabel.php" <<'PHP'
<?php
error_reporting(E_ALL);
chdir('/var/www/html');
require_once 'modules/callcenter_config/libs/paloSantoConfiguration.class.php';
class StubDB { public $errMsg = ''; }
class RecConfiguration extends paloSantoConfiguration {
    public $c = array();
    function runCommand($s, &$o) { $this->c[] = $s; $o = array(); return 0; }
}
$o = new RecConfiguration(new StubDB());
$o->sTlaniaConf = '/nonexistent/tlania.conf';
$o->setStatusDialer(TRUE);
$o->setStatusDialer(FALSE);
echo implode("\n", $o->c), "\n";
PHP
out="$(runuser -u asterisk -- php8.4 "$WORK/issabel.php" 2>&1)"
want=$'sudo -u root service issabeldialer start 1>/dev/null 2>/dev/null\nsudo -u root service issabeldialer stop'
[ "$out" = "$want" ] && ok "Issabel command lines: service issabeldialer start|stop" || fail "Issabel command lines: $out"

# 6. Logs
sleep 1
for f in "${LOGS[@]}"; do
    [ -f "$f" ] || continue
    new="$(tail -c +"$(( START[$f] + 1 ))" "$f")"
    if grep -iE 'fatal|warning|notice|deprecated|error|password is required|issabeldialer' <<<"$new" >/dev/null; then
        fail "new lines in $f:"; printf '%s\n' "$new"
    else
        ok "$f: no new PHP errors"
    fi
done

exit $rc
