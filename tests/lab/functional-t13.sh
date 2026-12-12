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

# Phase 9 functional test T13: Do Not Call list. The command line tool
# /usr/bin/issabel-callcenter-local-dnc adds, checks, lists and removes
# numbers in call_center.dont_call; the dont_call_list web module shows the
# seeded entry; and an outgoing campaign whose list holds one number on the
# Do Not Call list plus a normal one only dials the normal one: the DNC row
# is marked dnc = 1 and never originated. No real line is used: the numbers
# are fake extensions in a temporary dialplan context of this VM.
#
# Runs as root ON the Tlania VM (VM 206); from the operator machine:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/functional-t13.sh"
#
# Setup (temporary, removed before the run and on exit, so a re-run is
# idempotent; every seeded name starts with zz_t13_ or cc-t13-):
#   - PJSIP endpoint 9908 (the agent phone) whose static contact points back
#     to Asterisk itself (sip:cc-t13-uas@127.0.0.1:5060) and endpoint
#     cc-t13-uas whose context answers, talks T13_TALK seconds and hangs up;
#   - Asterisk queue 9894 (queues_custom.conf), the astdb dynamic member key
#     QPENALTY/9894/agents/P9908, dialplan context cc-t13-campaign (exten
#     9894 runs Queue(9894)) and, in from-internal-additional-custom, the
#     fake numbers 4449601 (normal, answers and waits) and 4449602 (on the
#     Do Not Call list; it would answer too, so a wrong dial would show);
#   - DNC rows 4449602 (kept for the campaign) and 4449699 (added and
#     removed again by the CLI checks), both added with the CLI;
#   - asterisk.devices row 9908, call_center agent PJSIP/9908, a temporary
#     ECCP client (random password, never printed) and the outgoing campaign
#     zz_t13_out (trunk NULL = Local/$OUTNUM$@from-internal, context
#     cc-t13-campaign, queue 9894, retries 1) with the two numbers.
# Database credentials are read at runtime: root from /etc/tlania.conf
# (mysqlrootpwd, for the asterisk DB) and the dialer user from
# /etc/tlania/dialer/db.conf (for call_center); the CLI reads db.conf
# itself. They are kept only in mode-600 files of a private temporary
# directory, never printed.
#
# Environment: T13_UNIT (default tlania-dialer), T13_TALK (seconds the agent
# talks before hanging up, default 12), T13_TIMEOUT (seconds to wait for the
# campaign to finish, default 180).
# Prints one PASS/FAIL line per check and a summary; exit 0 only when every
# check passes.
set -uo pipefail

UNIT=${T13_UNIT:-tlania-dialer}
TALK=${T13_TALK:-12}
TIMEOUT=${T13_TIMEOUT:-180}
LOG=/opt/tlania/dialer/dialerd.log
DNC=/usr/bin/issabel-callcenter-local-dnc
ECCP_LIB=/var/www/html/modules/agent_console/libs/ECCP.class.php
WEB_SMOKE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/web-smoke.sh"
PJSIP_CONF=/etc/asterisk/pjsip_custom.conf
QUEUES_CONF=/etc/asterisk/queues_custom.conf
EXT_CONF=/etc/asterisk/extensions_custom.conf
EP=9908
UAS=cc-t13-uas
QUEUE=9894
CTX=cc-t13-campaign
NUM_OK=4449601
NUM_DNC=4449602
NUM_TMP=4449699
RETRIES=1
CAMP=zz_t13_out
MARK_BEGIN='; BEGIN tests/lab/functional-t13.sh (temporary, removed on exit)'
MARK_END='; END tests/lab/functional-t13.sh'
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Notice:|Fatal error|TypeError|Uncaught'

case "$TALK" in ''|*[!0-9]*) echo "T13_TALK must be a number of seconds" >&2; exit 2 ;; esac
case "$TIMEOUT" in ''|*[!0-9]*) echo "T13_TIMEOUT must be a number of seconds" >&2; exit 2 ;; esac
[ "$TALK" -ge 5 ] && [ "$TALK" -le 50 ] || { echo "T13_TALK must be between 5 and 50" >&2; exit 2; }
case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T13_UNIT" >&2; exit 2 ;; esac
[ "$(id -u)" -eq 0 ] || { echo "FAIL run as root on the Tlania VM (tests/lab/lab.sh exec ...)"; exit 1; }

npass=0
nfail=0
pass() { echo "PASS $*"; npass=$((npass + 1)); }
fail() { echo "FAIL $*"; nfail=$((nfail + 1)); }
ast() { asterisk -rx "$1"; }
nlines() { if [ -r "$1" ]; then wc -l < "$1"; else echo 0; fi; }

TMP="$(mktemp -d)"
chmod 700 "$TMP"
AMI_PID=""
ECCP_PID=""

# ---- Credentials (never printed) ------------------------------------------
conf_value() { sed -n -E "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*//p" "$1" 2>/dev/null | head -n 1; }
write_cnf() {  # file user password host
    (umask 077; printf '[client]\nuser="%s"\npassword="%s"\nhost="%s"\n' "$2" "$3" "$4" > "$1")
}
ROOTPW="$(conf_value /etc/tlania.conf mysqlrootpwd)"
if [ -n "$ROOTPW" ]; then
    write_cnf "$TMP/root.cnf" root "$ROOTPW" localhost
else
    : > "$TMP/root.cnf"   # fall back to root's unix_socket login
fi
CCUSER="$(conf_value /etc/tlania/dialer/db.conf dbuser)"
CCPASS="$(conf_value /etc/tlania/dialer/db.conf dbpass)"
CCHOST="$(conf_value /etc/tlania/dialer/db.conf dbhost)"
unset ROOTPW
if [ -n "$CCUSER" ] && [ -n "$CCPASS" ]; then
    write_cnf "$TMP/cc.cnf" "$CCUSER" "$CCPASS" "${CCHOST:-localhost}"
    CC_CNF="$TMP/cc.cnf"
else
    CC_CNF="$TMP/root.cnf"
fi
unset CCPASS
sqlroot() { mysql --defaults-extra-file="$TMP/root.cnf" -N -B "$@"; }
sqlcc() { mysql --defaults-extra-file="$CC_CNF" -N -B call_center -e "$1"; }
# The CLI run through php8.4 with every error shown, so a PHP 8.4 notice or
# deprecation lands in its output.
dnc() { php8.4 -d error_reporting=E_ALL -d display_errors=stderr "$DNC" "$@"; }

CHANRE="^(PJSIP/($EP|$UAS)-|Local/($NUM_OK|$NUM_DNC)@from-internal-|Local/$QUEUE@$CTX-)"

# ---- Cleanup (idempotent) ---------------------------------------------------
cleanup() {
    local ch f
    sqlcc "UPDATE campaign SET estatus = 'I' WHERE name = '$CAMP'"
    for ch in $(ast 'core show channels concise' 2>/dev/null | cut -d'!' -f1 | grep -E "$CHANRE"); do
        ast "channel request hangup $ch" >/dev/null
    done
    for f in "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF"; do
        grep -qF "$MARK_BEGIN" "$f" 2>/dev/null && sed -i "\\|^${MARK_BEGIN}\$|,\\|^${MARK_END}\$|d" "$f"
    done
    ast 'module reload res_pjsip.so' >/dev/null
    ast 'module reload app_queue.so' >/dev/null
    ast 'dialplan reload' >/dev/null
    ast "database del QPENALTY/$QUEUE/agents P$EP" >/dev/null
    sqlroot asterisk -e "DELETE FROM devices WHERE id = '$EP' AND description = 'zz_t13_device'"
    sqlcc "SET @camp = (SELECT GROUP_CONCAT(id) FROM campaign WHERE name = '$CAMP');
        SET @agt = (SELECT GROUP_CONCAT(id) FROM agent WHERE name = 'zz_t13_agent');
        DELETE FROM current_calls WHERE id_call IN (SELECT id FROM calls WHERE FIND_IN_SET(id_campaign, @camp));
        DELETE FROM call_progress_log WHERE id_call_outgoing IN (SELECT id FROM calls WHERE FIND_IN_SET(id_campaign, @camp))
            OR FIND_IN_SET(id_campaign_outgoing, @camp) OR FIND_IN_SET(id_agent, @agt);
        DELETE FROM call_recording WHERE id_call_outgoing IN (SELECT id FROM calls WHERE FIND_IN_SET(id_campaign, @camp));
        DELETE FROM form_data_recolected WHERE id_calls IN (SELECT id FROM calls WHERE FIND_IN_SET(id_campaign, @camp));
        DELETE FROM call_attribute WHERE id_call IN (SELECT id FROM calls WHERE FIND_IN_SET(id_campaign, @camp));
        DELETE FROM calls WHERE FIND_IN_SET(id_campaign, @camp);
        DELETE FROM campaign_form WHERE FIND_IN_SET(id_campaign, @camp);
        DELETE FROM campaign WHERE name = '$CAMP';
        DELETE FROM current_call_entry WHERE FIND_IN_SET(id_agent, @agt);
        DELETE FROM audit WHERE FIND_IN_SET(id_agent, @agt);
        DELETE FROM agent WHERE name = 'zz_t13_agent';
        DELETE FROM eccp_authorized_clients WHERE username = 'zz_t13_eccp';
        DELETE FROM dont_call WHERE caller_id IN ('$NUM_DNC', '$NUM_TMP');"
}

wait_active() {
    for _ in $(seq 1 30); do [ "$(systemctl is-active "$UNIT")" = active ] && break; sleep 1; done
}

stop_helpers() {
    touch "$TMP/stop"
    for p in $ECCP_PID $AMI_PID; do
        for _ in $(seq 1 40); do kill -0 "$p" 2>/dev/null || break; sleep 0.5; done
        kill "$p" 2>/dev/null
    done
    ECCP_PID=""
    AMI_PID=""
}

CLEANED=0
on_exit() {
    stop_helpers
    if [ "$CLEANED" -eq 0 ]; then
        cleanup >/dev/null 2>&1
        systemctl restart "$UNIT"
    fi
    rm -rf "$TMP"
}
trap on_exit EXIT

summary() {
    echo "== T13 summary: $npass passed, $nfail failed"
    if [ "$nfail" -eq 0 ]; then echo "PASS T13"; exit 0; fi
    echo "FAIL T13"; exit 1
}

# ---- Preconditions ----------------------------------------------------------
state="$(systemctl is-active "$UNIT" 2>/dev/null)"
if [ "$state" = active ]; then
    pass "precondition: $UNIT active"
else
    fail "precondition: systemctl is-active $UNIT = ${state:-unknown} (expected active)"
    summary
fi
if [ -f "$DNC" ] && [ -x "$DNC" ] && [ "$(stat -c '%U:%G %a' "$DNC")" = "root:root 755" ]; then
    pass "precondition: $DNC installed (root:root 0755)"
else
    fail "precondition: $DNC missing or not root:root 0755 ($(stat -c '%U:%G %a' "$DNC" 2>&1))"
    summary
fi
[ -r "$ECCP_LIB" ] && pass "precondition: ECCP client library present" || { fail "precondition: $ECCP_LIB missing"; summary; }
[ -r "$WEB_SMOKE" ] && pass "precondition: web smoke script present" || { fail "precondition: $WEB_SMOKE missing"; summary; }
if sqlcc "SELECT 1" >/dev/null 2>&1 && sqlroot asterisk -e "SELECT 1" >/dev/null 2>&1; then
    pass "precondition: call_center (db.conf user) and asterisk (tlania.conf root) DB logins work"
else
    fail "precondition: DB login with the credentials of /etc/tlania/dialer/db.conf or /etc/tlania.conf failed"
    summary
fi
cleanup >/dev/null 2>&1   # leftovers of an interrupted run

NR0="$(systemctl show -p NRestarts --value "$UNIT")"
TS0="$(date '+%Y-%m-%d %H:%M:%S')"
LOG0=$(( $(nlines "$LOG") + 1 ))

# ---- CLI: add, check, list, remove -------------------------------------------
dbrow() { sqlcc "SELECT CONCAT(COUNT(*), ':', IFNULL(MAX(status), '-')) FROM dont_call WHERE caller_id = '$1'"; }
clierr() {  # file of CLI output: PHP error lines?
    if grep -qE "$PATTERN" "$1"; then
        fail "cli: PHP error lines in the output of $2:"
        grep -E "$PATTERN" "$1" | head -n 5 | sed 's/^/     | /'
    fi
}

dnc --add "$NUM_DNC" "$NUM_TMP" > "$TMP/cli.out" 2>&1; rc=$?
clierr "$TMP/cli.out" "--add"
r1="$(dbrow "$NUM_DNC")"; r2="$(dbrow "$NUM_TMP")"
if [ "$rc" -eq 0 ] && [ "$r1" = "1:A" ] && [ "$r2" = "1:A" ] &&
   grep -qx "$NUM_DNC: added" "$TMP/cli.out" && grep -qx "$NUM_TMP: added" "$TMP/cli.out"; then
    pass "cli: --add $NUM_DNC $NUM_TMP exit 0, prints 'added', one active row each in dont_call"
else
    fail "cli: --add exit $rc, rows $NUM_DNC=$r1 $NUM_TMP=$r2 (expected 1:A), output: $(tr '\n' ' ' < "$TMP/cli.out")"
fi

dnc --add "$NUM_DNC" > "$TMP/cli.out" 2>&1; rc=$?
clierr "$TMP/cli.out" "--add (again)"
r1="$(dbrow "$NUM_DNC")"
[ "$rc" -eq 0 ] && [ "$r1" = "1:A" ] && grep -qx "$NUM_DNC: already on the list" "$TMP/cli.out" &&
    pass "cli: --add of a listed number exit 0, 'already on the list', still one row" ||
    fail "cli: second --add exit $rc, row $r1, output: $(tr '\n' ' ' < "$TMP/cli.out")"

dnc --check "$NUM_DNC" > "$TMP/cli.out" 2>&1; rc=$?
clierr "$TMP/cli.out" "--check"
[ "$rc" -eq 0 ] && grep -qx "$NUM_DNC: on the list" "$TMP/cli.out" &&
    pass "cli: --check $NUM_DNC exit 0 (on the list)" ||
    fail "cli: --check $NUM_DNC exit $rc, output: $(tr '\n' ' ' < "$TMP/cli.out")"

dnc --list > "$TMP/cli.out" 2>&1; rc=$?
clierr "$TMP/cli.out" "--list"
nlist=$(grep -cE "^($NUM_DNC|$NUM_TMP)	A	[0-9]{4}-" "$TMP/cli.out")
ndb=$(sqlcc "SELECT COUNT(*) FROM dont_call")
if [ "$rc" -eq 0 ] && [ "$nlist" -eq 2 ] && [ "$(wc -l < "$TMP/cli.out")" -eq "$ndb" ]; then
    pass "cli: --list exit 0, lists $NUM_DNC and $NUM_TMP as active, $ndb line(s) = rows in dont_call"
else
    fail "cli: --list exit $rc, $nlist of 2 seeded numbers listed, $(wc -l < "$TMP/cli.out") line(s) for $ndb row(s)"
fi

dnc --remove "$NUM_TMP" > "$TMP/cli.out" 2>&1; rc=$?
clierr "$TMP/cli.out" "--remove"
r2="$(dbrow "$NUM_TMP")"
[ "$rc" -eq 0 ] && [ "$r2" = "0:-" ] && grep -qx "$NUM_TMP: removed" "$TMP/cli.out" &&
    pass "cli: --remove $NUM_TMP exit 0, row deleted from dont_call" ||
    fail "cli: --remove $NUM_TMP exit $rc, row $r2 (expected none), output: $(tr '\n' ' ' < "$TMP/cli.out")"

dnc --check "$NUM_TMP" > "$TMP/cli.out" 2>&1; rc=$?
clierr "$TMP/cli.out" "--check (removed)"
[ "$rc" -eq 3 ] && pass "cli: --check of the removed number exit 3 (not on the list)" ||
    fail "cli: --check of the removed number exit $rc (expected 3)"

dnc --remove "$NUM_TMP" > "$TMP/cli.out" 2>&1; rc=$?
clierr "$TMP/cli.out" "--remove (absent)"
[ "$rc" -eq 1 ] && grep -q "not on the Do Not Call list" "$TMP/cli.out" &&
    pass "cli: --remove of a number not on the list exit 1 with an error" ||
    fail "cli: --remove of an absent number exit $rc (expected 1)"

dnc --add 12ab > "$TMP/cli.out" 2>&1; rc=$?
[ "$rc" -eq 2 ] && [ "$(dbrow 12ab)" = "0:-" ] && pass "cli: --add of a non-numeric value exit 2, nothing inserted" ||
    fail "cli: --add 12ab exit $rc (expected 2)"

printf '%s\n' "$NUM_TMP" 'not-a-number' '' > "$TMP/dnc.csv"
dnc "$TMP/dnc.csv" > "$TMP/cli.out" 2>&1; rc=$?
clierr "$TMP/cli.out" "CSV upload"
r2="$(dbrow "$NUM_TMP")"
if [ "$rc" -eq 0 ] && [ "$r2" = "1:A" ] && grep -q "Total: 2 Inserted: 1 Rejected: 1" "$TMP/cli.out"; then
    pass "cli: bulk CSV upload exit 0, 'Total: 2 Inserted: 1 Rejected: 1', $NUM_TMP active"
else
    fail "cli: CSV upload exit $rc, row $r2, output: $(tr '\r\n' '  ' < "$TMP/cli.out")"
fi
dnc --remove "$NUM_TMP" > /dev/null 2>&1

# ---- Web module -----------------------------------------------------------------
mkdir -p "$TMP/web"
if WEB_SMOKE_OUT="$TMP/web" bash "$WEB_SMOKE" dont_call_list > "$TMP/web.out" 2>&1; then
    pass "web: web-smoke.sh dont_call_list: HTTP 200, no PHP error text, no new Apache/php-fpm error lines"
else
    fail "web: web-smoke.sh dont_call_list failed:"
    sed 's/^/     | /' "$TMP/web.out" | head -n 20
fi
if grep -q ">$NUM_DNC<" "$TMP/web/dont_call_list.html" 2>/dev/null ||
   grep -qE "(^|[^0-9])$NUM_DNC([^0-9]|$)" "$TMP/web/dont_call_list.html" 2>/dev/null; then
    pass "web: the dont_call_list page lists the seeded number $NUM_DNC"
else
    fail "web: $NUM_DNC not found in the dont_call_list page"
fi

# ---- Seed Asterisk ----------------------------------------------------------
printf '%s\n' "$MARK_BEGIN" \
    "[$EP]" 'type=aor' "contact=sip:$UAS@127.0.0.1:5060" 'max_contacts=1' \
    "[$EP]" 'type=endpoint' "aors=$EP" 'context=from-internal' "from_user=$UAS" \
    'disallow=all' 'allow=ulaw' 'direct_media=no' \
    "[$UAS]" 'type=endpoint' "context=$UAS" 'disallow=all' 'allow=ulaw' 'direct_media=no' \
    "$MARK_END" >> "$PJSIP_CONF"
printf '%s\n' "$MARK_BEGIN" "[$QUEUE]" 'strategy=ringall' 'timeout=15' 'retry=2' 'ringinuse=no' \
    "$MARK_END" >> "$QUEUES_CONF"
printf '%s\n' "$MARK_BEGIN" \
    '[from-internal-additional-custom]' \
    "exten => $NUM_OK,1,Answer()" \
    ' same => n,Wait(60)' \
    ' same => n,Hangup()' \
    "exten => $NUM_DNC,1,Answer()" \
    ' same => n,Wait(60)' \
    ' same => n,Hangup()' \
    "[$CTX]" \
    "exten => $QUEUE,1,Queue($QUEUE,,,,60)" \
    ' same => n,Hangup()' \
    "[$UAS]" \
    "exten => $UAS,1,Answer()" \
    " same => n,Wait($TALK)" \
    ' same => n,Hangup()' \
    "$MARK_END" >> "$EXT_CONF"
ast 'module reload res_pjsip.so' >/dev/null
ast 'module reload app_queue.so' >/dev/null
ast 'dialplan reload' >/dev/null
ast "database put QPENALTY/$QUEUE/agents P$EP 0" >/dev/null
missing=""
for i in $(seq 1 20); do
    missing=""
    grep -q "$UAS@127.0.0.1" <<<"$(ast "pjsip show endpoint $EP" 2>&1)" || missing+=" endpoint-$EP"
    grep -q "Endpoint: *$UAS" <<<"$(ast "pjsip show endpoint $UAS" 2>&1)" || missing+=" endpoint-$UAS"
    grep -q "^$QUEUE has" <<<"$(ast "queue show $QUEUE" 2>&1)" || missing+=" queue-$QUEUE"
    grep -q "Queue($QUEUE" <<<"$(ast "dialplan show $QUEUE@$CTX" 2>&1)" || missing+=" dialplan-$CTX"
    for n in "$NUM_OK" "$NUM_DNC"; do
        first="$(ast "dialplan show $n@from-internal" | sed -n "s/^\[ Included context '\([^']*\)'.*/\1/p" | head -n 1)"
        [ "$first" = from-internal-additional-custom ] || missing+=" $n@from-internal(${first:-none})"
    done
    [ -z "$missing" ] && break
    [ $((i % 5)) -eq 0 ] && { ast 'module reload res_pjsip.so'; ast 'module reload app_queue.so'; ast 'dialplan reload'; } >/dev/null
    sleep 1
done
if [ -z "$missing" ]; then
    pass "seed: endpoints $EP/$UAS, queue $QUEUE, dialplan $CTX, fake numbers $NUM_OK/$NUM_DNC resolve first to from-internal-additional-custom (no real line)"
else
    fail "seed: not loaded in Asterisk after 20 s:$missing"
    summary
fi

# ---- Seed DB ----------------------------------------------------------------
ECCP_PASS="$(head -c 32 /dev/urandom | md5sum | cut -d' ' -f1)"
export ECCP_PASS
if sqlroot asterisk -e "INSERT INTO devices (id, tech, dial, devicetype, user, description)
        VALUES ('$EP', 'pjsip', 'PJSIP/$EP', 'fixed', '$EP', 'zz_t13_device')" &&
   sqlcc "INSERT INTO agent (type, number, name, password, estatus) VALUES ('PJSIP', '$EP', 'zz_t13_agent', 'x', 'A');
        INSERT INTO campaign (name, datetime_init, datetime_end, daytime_init, daytime_end, retries, trunk,
                context, queue, max_canales, script, estatus)
            VALUES ('$CAMP', CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:59', $RETRIES, NULL,
                '$CTX', '$QUEUE', 2, 'T13 script', 'I');
        INSERT INTO calls (id_campaign, phone, retries, dnc)
            SELECT c.id, n.phone, 0, 0 FROM campaign c,
                (SELECT '$NUM_DNC' AS phone UNION ALL SELECT '$NUM_OK') n
            WHERE c.name = '$CAMP';
        INSERT INTO eccp_authorized_clients (username, md5_password) VALUES ('zz_t13_eccp', '$ECCP_PASS');"; then
    CAMP_ID=$(sqlcc "SELECT id FROM campaign WHERE name = '$CAMP'")
    pass "seed: agent PJSIP/$EP, outgoing campaign $CAMP (id $CAMP_ID, inactive, trunk NULL) with $NUM_DNC (on the DNC list, calls.dnc 0) and $NUM_OK, ECCP client"
else
    fail "seed: DB inserts failed"
    summary
fi

START_LINE=$(( $(nlines "$LOG") + 1 ))
systemctl restart "$UNIT"
for _ in $(seq 1 30); do
    tail -n +"$START_LINE" "$LOG" 2>/dev/null | grep -q 'ECCPProcess.*process started normally' && break
    sleep 2
done
sleep 5

# ---- AMI listener -------------------------------------------------------------
cat > "$TMP/ami.php" <<'PHP'
<?php
list(, $out, $stop, $re) = $argv;
$pw = '';
foreach (file('/etc/tlania.conf', FILE_IGNORE_NEW_LINES) as $l)
    if (preg_match('/^\s*amiadminpwd\s*=\s*(.*)$/', $l, $m)) $pw = trim($m[1], " \t\r\"'");
$s = @fsockopen('127.0.0.1', 5038, $errno, $errstr, 5);
if (!$s) { file_put_contents($out, "ERROR connect $errstr\n"); exit(1); }
fwrite($s, "Action: Login\r\nUsername: admin\r\nSecret: $pw\r\nEvents: call\r\n\r\n");
unset($pw);
stream_set_timeout($s, 1);
$fh = fopen($out, 'w');
$block = '';
$logged = FALSE;
while (!file_exists($stop)) {
    $line = fgets($s);
    if ($line === FALSE) { if (feof($s)) break; continue; }
    $line = rtrim($line, "\r\n");
    if ($line !== '') { $block .= $line."\n"; continue; }
    if (!$logged && strpos($block, 'Response: Success') !== FALSE) {
        $logged = TRUE; fwrite($fh, "LOGGED-IN\n\n"); fflush($fh);
    } elseif (strpos($block, 'Response: Error') !== FALSE && !$logged) {
        fwrite($fh, "ERROR login refused\n"); break;
    } elseif (preg_match('/^Event: (OriginateResponse|Newchannel|Hangup|DialBegin|BridgeEnter|AgentConnect)$/m', $block)
        && preg_match("#$re#", $block)) {
        fwrite($fh, $block."\n"); fflush($fh);
    }
    $block = '';
}
fclose($fh);
fclose($s);
PHP
php8.4 "$TMP/ami.php" "$TMP/ami.txt" "$TMP/stop" "$EP|$UAS|$NUM_OK|$NUM_DNC|$QUEUE@$CTX" > "$TMP/ami.err" 2>&1 &
AMI_PID=$!
for _ in $(seq 1 20); do grep -q '^LOGGED-IN' "$TMP/ami.txt" 2>/dev/null && break; sleep 0.5; done
grep -q '^LOGGED-IN' "$TMP/ami.txt" 2>/dev/null && pass "ami: event listener logged in (admin, Events: call)" ||
    fail "ami: event listener could not log in: $(head -c 200 "$TMP/ami.txt" 2>/dev/null)"

# ---- ECCP agent session ---------------------------------------------------------
cat > "$TMP/t13.php" <<'PHP'
<?php
require_once $argv[1];
list(, , $ep, $online, $stop) = $argv;
$agent = "PJSIP/$ep";
$fail = 0;
function out($ok, $msg) { global $fail; echo ($ok ? "PASS " : "FAIL ").$msg."\n"; if (!$ok) $fail++; }
function flat($x) { return trim(preg_replace('/\s+/', ' ', $x->asXML())); }

$x = new ECCP();
$cr = $x->connect('localhost', 'zz_t13_eccp', getenv('ECCP_PASS'));
if (isset($cr->failure)) { out(FALSE, 'eccp: login failed: '.$cr->failure->message); exit(1); }
$x->setAgentNumber($agent);
$x->setAgentPass('');
$r = $x->loginagent($ep);
$status = '';
for ($i = 0; $i < 20; $i++) { $status = (string)$x->getagentstatus($agent)->status; if ($status === 'online') break; sleep(1); }
out(!isset($r->failure) && $status === 'online', "login: loginagent $agent, getagentstatus online (got '$status')");
touch($online);
$seen = array();
while (!file_exists($stop)) {
    $s = $x->getagentstatus($agent);
    if ((string)$s->status === 'oncall') {
        $ci = isset($s->callinfo) ? $s->callinfo : $s;
        $k = (string)$ci->callid;
        if (!isset($seen[$k])) { $seen[$k] = 1; echo "ONCALL ".(string)$ci->callnumber."\n"; }
    }
    usleep(500000);
}
$r = $x->logoutagent();
for ($i = 0; $i < 20; $i++) { $status = (string)$x->getagentstatus($agent)->status; if ($status === 'offline') break; sleep(1); }
out(!isset($r->failure) && $status === 'offline', "logout: logoutagent, getagentstatus $agent offline (got '$status')");
$x->disconnect();
exit($fail == 0 ? 0 : 1);
PHP
php8.4 -d error_reporting=E_ALL -d display_errors=1 "$TMP/t13.php" \
    "$ECCP_LIB" "$EP" "$TMP/online" "$TMP/stop" > "$TMP/eccp.out" 2>&1 &
ECCP_PID=$!
for _ in $(seq 1 60); do
    [ -e "$TMP/online" ] && break
    kill -0 "$ECCP_PID" 2>/dev/null || break
    sleep 1
done
if [ ! -e "$TMP/online" ]; then
    fail "login: the ECCP agent session did not get online"
    touch "$TMP/stop"; wait "$ECCP_PID" 2>/dev/null; ECCP_PID=""
    grep -E '^(PASS|FAIL) ' "$TMP/eccp.out"
    summary
fi

# ---- Run the campaign ---------------------------------------------------------
sqlcc "UPDATE campaign SET estatus = 'A' WHERE id = '$CAMP_ID'"
T_START=$(date +%s)
ACTIVE='"Placing", "Ringing", "OnQueue", "OnHold"'
st=""
for _ in $(seq 1 "$TIMEOUT"); do
    st=$(sqlcc "SELECT c.estatus, (SELECT COUNT(*) FROM calls WHERE id_campaign = c.id
            AND (status IN ($ACTIVE) OR (status = 'Success' AND end_time IS NULL)))
        FROM campaign c WHERE c.id = '$CAMP_ID'")
    if [ "$st" = "T	0" ] && ! grep -qE "$CHANRE" <<<"$(ast 'core show channels concise' 2>&1)"; then break; fi
    sleep 1
done
ELAPSED=$(( $(date +%s) - T_START ))
[ "$st" = "T	0" ] && pass "campaign: the dialer marked $CAMP finished (estatus T) after $ELAPSED s, no call in progress" ||
    fail "campaign: not finished after $ELAPSED s (estatus, calls in progress: $(tr '\t' ' ' <<<"${st:-none}"))"
sleep 3
touch "$TMP/stop"
wait "$ECCP_PID" 2>/dev/null
ECCP_PID=""
wait "$AMI_PID" 2>/dev/null
AMI_PID=""

grep -E '^(PASS|FAIL) ' "$TMP/eccp.out"
npass=$(( npass + $(grep -c '^PASS ' "$TMP/eccp.out") ))
nfail=$(( nfail + $(grep -c '^FAIL ' "$TMP/eccp.out") ))
if grep -vE '^(PASS|FAIL|ONCALL) ' "$TMP/eccp.out" | grep -qE "$PATTERN"; then
    fail "eccp: PHP error lines in the ECCP client output"
fi
grep -qx "ONCALL $NUM_OK" "$TMP/eccp.out" && pass "call: the agent got the campaign call to $NUM_OK" ||
    fail "call: the agent never got a call to $NUM_OK"
grep -qx "ONCALL $NUM_DNC" "$TMP/eccp.out" && fail "call: the agent got a call to the DNC number $NUM_DNC" ||
    pass "call: the agent never got a call to the DNC number $NUM_DNC"

# ---- AMI: what was originated -------------------------------------------------
awk 'BEGIN { RS = ""; FS = "\n" } /(^|\n)Event: OriginateResponse/ {
        r = ""; c = "";
        for (i = 1; i <= NF; i++) {
            if ($i ~ /^Response: /) r = substr($i, 11);
            if ($i ~ /^Channel: /) c = substr($i, 10);
        }
        print r, c }' "$TMP/ami.txt" > "$TMP/orig.txt"
echo "     | AMI OriginateResponse (Response Channel):"
sed 's/^/     | /' "$TMP/orig.txt"
n=$(grep -cE "^Success Local/$NUM_OK@from-internal" "$TMP/orig.txt")
[ "$n" -eq 1 ] && pass "ami: one OriginateResponse Success for Local/$NUM_OK@from-internal (the normal number was dialed)" ||
    fail "ami: $n OriginateResponse Success for Local/$NUM_OK@from-internal (expected 1)"
n=$(grep -c "$NUM_DNC" "$TMP/ami.txt")
[ "$n" -eq 0 ] && pass "ami: no event at all (OriginateResponse, Newchannel, DialBegin) mentions the DNC number $NUM_DNC" ||
    fail "ami: $n event line(s) mention the DNC number $NUM_DNC"

# ---- calls rows -------------------------------------------------------------------
ROWS=$(sqlcc "SELECT phone, dnc, IFNULL(status, 'NULL'), retries, IFNULL(uniqueid, 'NULL'), IFNULL(start_time, 'NULL')
    FROM calls WHERE id_campaign = '$CAMP_ID' ORDER BY phone")
echo "     | calls (phone, dnc, status, retries, uniqueid, start_time):"
printf '%s\n' "${ROWS:-none}" | sed 's/^/     | /'
row() { printf '%s\n' "$ROWS" | awk -F'\t' -v p="$1" '$1 == p'; }
IFS=$'\t' read -r _ D S R U ST <<<"$(row "$NUM_DNC")"
if [ "${D:-}" = 1 ] && [ "${S:-}" = NULL ] && [ "${R:-}" = 0 ] && [ "${U:-}" = NULL ] && [ "${ST:-}" = NULL ]; then
    pass "calls: $NUM_DNC dnc 1, status NULL, retries 0, no uniqueid or start_time (marked by the dialer, never placed)"
else
    fail "calls: $NUM_DNC dnc '${D:-}', status '${S:-}', retries '${R:-}', uniqueid '${U:-}', start_time '${ST:-}' (expected 1, NULL, 0, NULL, NULL)"
fi
IFS=$'\t' read -r _ D S R U _ <<<"$(row "$NUM_OK")"
[ "${D:-}" = 0 ] && [ "${S:-}" = Success ] && [ "${R:-}" = 1 ] && [ "${U:-NULL}" != NULL ] &&
    pass "calls: $NUM_OK dnc 0, status Success, retries 1, uniqueid $U (dialed and answered)" ||
    fail "calls: $NUM_OK dnc '${D:-}', status '${S:-}', retries '${R:-}', uniqueid '${U:-}' (expected 0, Success, 1, set)"
n=$(sqlcc "SELECT COUNT(*) FROM call_progress_log WHERE id_call_outgoing = (SELECT id FROM calls WHERE id_campaign = '$CAMP_ID' AND phone = '$NUM_DNC')")
[ "$n" = 0 ] && pass "call_progress_log: no entry for $NUM_DNC" || fail "call_progress_log: $n entries for the DNC number $NUM_DNC"

# ---- Dialer log ---------------------------------------------------------------------
tail -n +"$LOG0" "$LOG" 2>/dev/null > "$TMP/dialerd.log"
if grep -qE "Local/$NUM_DNC@|Originate.*$NUM_DNC|[^0-9]$NUM_DNC@from-internal" "$TMP/dialerd.log"; then
    fail "dialerd: the log shows a dial string / Originate for the DNC number $NUM_DNC:"
    grep -E "Local/$NUM_DNC@|Originate.*$NUM_DNC|[^0-9]$NUM_DNC@from-internal" "$TMP/dialerd.log" | head -n 5 | sed 's/^/     | /'
else
    pass "dialerd: no Originate or dial string for the DNC number $NUM_DNC in the log of the run"
fi
# Control: the same scan sees the channel of the number that was dialed.
grep -qE "Local/$NUM_OK@" "$TMP/dialerd.log" &&
    pass "dialerd: control: the log of the run shows the channel Local/$NUM_OK@from-internal of the dialed number" ||
    fail "dialerd: control: no Local/$NUM_OK@ line in the log of the run (the DNC scan proves nothing)"

# ---- Cleanup and leftovers ------------------------------------------------------------
dnc --remove "$NUM_DNC" > "$TMP/cli.out" 2>&1; rc=$?
clierr "$TMP/cli.out" "--remove (cleanup)"
[ "$rc" -eq 0 ] && [ "$(dbrow "$NUM_DNC")" = "0:-" ] &&
    pass "cli: --remove $NUM_DNC exit 0, DNC row deleted" ||
    fail "cli: --remove $NUM_DNC exit $rc, row $(dbrow "$NUM_DNC")"
cleanup >/dev/null 2>&1
systemctl restart "$UNIT"
CLEANED=1
wait_active
left=$(sqlcc "SELECT
    (SELECT COUNT(*) FROM agent WHERE name = 'zz_t13_agent') +
    (SELECT COUNT(*) FROM campaign WHERE name = '$CAMP') +
    (SELECT COUNT(*) FROM calls WHERE id_campaign = '${CAMP_ID:-0}') +
    (SELECT COUNT(*) FROM eccp_authorized_clients WHERE username = 'zz_t13_eccp') +
    (SELECT COUNT(*) FROM dont_call WHERE caller_id IN ('$NUM_DNC', '$NUM_TMP'))")
left=$(( left + $(sqlroot asterisk -e "SELECT COUNT(*) FROM devices WHERE description = 'zz_t13_device'") ))
[ "$left" -eq 0 ] && pass "cleanup: no zz_t13 row (agent, campaign, calls, ECCP client, DNC numbers, device) left in the DB" ||
    fail "cleanup: $left seeded row(s) left in the DB"
aleft=""
grep -qF "$MARK_BEGIN" "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF" && aleft+=" config-markers"
grep -q "^$QUEUE has" <<<"$(ast "queue show $QUEUE" 2>&1)" && aleft+=" queue-$QUEUE"
grep -q "Endpoint: *$UAS" <<<"$(ast "pjsip show endpoint $UAS" 2>&1)" && aleft+=" endpoint-$UAS"
grep -q "Endpoint: *$EP" <<<"$(ast "pjsip show endpoint $EP" 2>&1)" && aleft+=" endpoint-$EP"
grep -q "P$EP" <<<"$(ast "database show QPENALTY/$QUEUE" 2>&1)" && aleft+=" astdb-key"
grep -q "from-internal-additional-custom" <<<"$(ast "dialplan show $NUM_OK@from-internal" 2>&1)" && aleft+=" fake-numbers"
grep -qE "$CHANRE" <<<"$(ast 'core show channels concise' 2>&1)" && aleft+=" channels"
[ -z "$aleft" ] && pass "cleanup: no queue, endpoint, astdb key, dialplan or channel left in Asterisk" ||
    fail "cleanup: left in Asterisk:$aleft"

# ---- Dialer and logs ----------------------------------------------------------------
state="$(systemctl is-active "$UNIT" 2>/dev/null)"
NR1="$(systemctl show -p NRestarts --value "$UNIT")"
if [ "$state" = active ] && [ "$NR1" = "$NR0" ]; then
    pass "dialer: $UNIT active at the end, NRestarts $NR0 -> $NR1 (no crash restart)"
else
    fail "dialer: $UNIT ${state:-unknown}, NRestarts $NR0 -> $NR1"
fi
sleep 3
tail -n +"$LOG0" "$LOG" 2>/dev/null > "$TMP/dialerd.log"
journalctl -u "$UNIT" --since "$TS0" --no-pager -o cat > "$TMP/journal.log" 2>/dev/null
for src in dialerd journal; do
    f="$TMP/$src.log"
    n=$(grep -cE "$PATTERN" "$f")
    if [ "$n" -eq 0 ]; then
        pass "logs: no PHP Notice/Warning/Deprecated/Fatal lines in $src since $TS0 ($(wc -l < "$f") lines)"
    else
        fail "logs: $n PHP error lines in $src since $TS0:"
        grep -E "$PATTERN" "$f" | sed -E 's/^[0-9-]+ [0-9:]+ PID= *[0-9]+ : //' | sort | uniq -c | sort -rn | head -n 10 | sed 's/^/     | /'
    fi
done
summary
