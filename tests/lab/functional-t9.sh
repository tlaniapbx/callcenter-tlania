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

# Phase 9 functional test T9: call recording. An inbound queue call is
# recorded by Tlania's own queue recording dialplan (sub-record-check, branch
# q -> recq, MixMonitor), a logged-in PJSIP agent answers it, the dialer
# stores MIXMONITOR_FILENAME in call_center.call_recording for the call_entry
# row, the file is a valid WAV, and calls_detail lists the call with its
# Listen/Download links and serves the file.
#
# Runs as root ON the Tlania VM; from the operator machine:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/functional-t9.sh"
#
# Setup (temporary, removed before the run and on exit, so a re-run is
# idempotent; every seeded name starts with zz_t9_ or cc-t9-):
#   - PJSIP endpoint 9930 (the agent phone) whose static contact points back
#     to Asterisk itself (sip:cc-t9-uas@127.0.0.1:5060) with from_user
#     cc-t9-uas, and endpoint cc-t9-uas whose context answers and plays a
#     440 Hz tone: a call to PJSIP/9930 is answered by Asterisk itself,
#     standing in for a softphone with auto-answer, and puts audio into the
#     recording;
#   - Asterisk queue 9897 (queues_custom.conf), the astdb dynamic member key
#     QPENALTY/9897/agents/P9930, dialplan context cc-t9-customer that sets
#     the caller ID 5550009, runs Gosub(sub-record-check,s,1(q,9897,always))
#     (what Tlania's queue module generates for a queue with recording
#     "always") and then Queue(9897); context cc-t9-uas;
#   - asterisk.devices row 9930, call_center agent PJSIP/9930,
#     queue_call_entry 9897, active incoming campaign zz_t9_in, and a
#     temporary ECCP client whose random password exists only during the run
#     and is never printed.
# Database credentials are read at runtime: root from /etc/tlania.conf
# (mysqlrootpwd, for the asterisk and asteriskcdrdb DBs) and the dialer user
# from /etc/tlania/dialer/db.conf (for call_center). They are written only to
# mode-600 option files in a private temporary directory, never printed. The
# web requests use a passwordless admin framework session (as web-smoke.sh).
#
# Flow: restart tlania-dialer, ECCP loginagent PJSIP/9930, the customer leg is
# "originate Local/9897@cc-t9-customer application Wait" (only Local and
# PJSIP-to-self channels, nothing leaves the VM), the agent answers and stays
# bridged T9_TALK seconds, the customer hangs up, logoutagent. Then:
#   - call_recording row linked to the call_entry row, recordingfile relative
#     to the monitor directory (Asterisk spool directory + /monitor);
#   - the file exists, is non-empty, owned by asterisk, `file` and `soxi`
#     report a WAV with a duration of at least half the talk time;
#   - calls_detail (calltype=incoming, phone=5550009) lists the call with the
#     play and download links of that recording; action=play answers with the
#     download URL; action=download answers HTTP 200, Content-Type audio/*
#     and exactly the file bytes (Content-Length equal to the file size when
#     Apache passes it on; a Range request returns 206 with Content-Range
#     bytes 0-99/<file size>);
#   - no new PHP Notice/Warning/Deprecated/Fatal/TypeError lines in Apache,
#     php-fpm, /var/log/tlania-php/error.log, dialerd.log or the unit journal;
#     tlania-dialer stays active without a crash restart.
# The seeded rows, the CDR/CEL rows of the test call and the recording files
# are removed and verified gone.
#
# Environment: T9_UNIT (default tlania-dialer), T9_TALK (seconds the customer
# stays on the call, default 8).
# Prints one PASS/FAIL line per check and a summary; exit 0 only when every
# check passes.
set -uo pipefail

UNIT=${T9_UNIT:-tlania-dialer}
TALK=${T9_TALK:-8}
LOG=/opt/tlania/dialer/dialerd.log
ECCP_LIB=/var/www/html/modules/agent_console/libs/ECCP.class.php
PJSIP_CONF=/etc/asterisk/pjsip_custom.conf
QUEUES_CONF=/etc/asterisk/queues_custom.conf
EXT_CONF=/etc/asterisk/extensions_custom.conf
WEB_LOGS=(/var/log/apache2/error.log /var/log/php8.4-fpm.log /var/log/tlania-php/error.log)
BASE=https://127.0.0.1/index.php
SESS_DIR=/var/lib/php/session-asterisk
EP=9930
UAS=cc-t9-uas
QUEUE=9897
CALLERID=5550009
MARK_BEGIN='; BEGIN tests/lab/functional-t9.sh (temporary, removed on exit)'
MARK_END='; END tests/lab/functional-t9.sh'
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Notice:|Fatal error|TypeError|Uncaught'
PAGE_ERR='Fatal error|Parse error|Uncaught|Warning: |Deprecated: |Notice: |TypeError|SQLSTATE|SQL syntax|Error when connecting to database|Validation Error'

case "$TALK" in ''|*[!0-9]*) echo "T9_TALK must be a number of seconds" >&2; exit 2 ;; esac
case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T9_UNIT" >&2; exit 2 ;; esac
[ "$(id -u)" -eq 0 ] || { echo "FAIL run as root on the Tlania VM (tests/lab/lab.sh exec ...)"; exit 1; }

npass=0
nfail=0
pass() { echo "PASS $*"; npass=$((npass + 1)); }
fail() { echo "FAIL $*"; nfail=$((nfail + 1)); }
ast() { asterisk -rx "$1"; }
nlines() { if [ -r "$1" ]; then wc -l < "$1"; else echo 0; fi; }

TMP="$(mktemp -d)"
chmod 700 "$TMP"
JAR="$TMP/jar"
SID=""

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

# Monitor directory: Asterisk's spool directory (astspooldir) + /monitor.
SPOOL="$(ast 'core show settings' 2>/dev/null | sed -n 's/^ *Spool directory: *//p' | tr -d '[:space:]')"
MONDIR="${SPOOL:-/var/spool/asterisk}"
MONDIR="${MONDIR%/}/monitor"

# Recording files of this test: Tlania names queue recordings
# q-<queue>-<from>-<timestamp>-<uniqueid>.<format> under YYYY/MM/DD.
test_recordings() {
    [ -d "$MONDIR" ] && find "$MONDIR" -type f -name "q-$QUEUE-$CALLERID-*" 2>/dev/null
}

# ---- Cleanup (idempotent) ---------------------------------------------------
cleanup() {
    local ch f uids
    for ch in $(ast 'core show channels concise' 2>/dev/null | cut -d'!' -f1 |
        grep -E "^(PJSIP/($EP|$UAS)-|Local/$QUEUE@cc-t9-customer-)"); do
        ast "channel request hangup $ch" >/dev/null
    done
    for f in "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF"; do
        grep -qF "$MARK_BEGIN" "$f" 2>/dev/null && sed -i "\\|^${MARK_BEGIN}\$|,\\|^${MARK_END}\$|d" "$f"
    done
    ast 'module reload res_pjsip.so' >/dev/null
    ast 'module reload app_queue.so' >/dev/null
    ast 'dialplan reload' >/dev/null
    ast "database del QPENALTY/$QUEUE/agents P$EP" >/dev/null
    sqlroot asterisk -e "DELETE FROM devices WHERE id = '$EP' AND description = 'zz_t9_device'"
    # CDR/CEL rows of the test calls (linked by the call_entry uniqueids and
    # by the test channel names).
    uids="$(sqlcc "SELECT GROUP_CONCAT(CONCAT('''', ce.uniqueid, '''')) FROM call_entry ce
        JOIN queue_call_entry q ON q.id = ce.id_queue_call_entry
        WHERE q.script = 'zz_t9_seed' AND ce.uniqueid IS NOT NULL" 2>/dev/null)"
    [ -z "$uids" ] || [ "$uids" = NULL ] && uids="''"
    sqlroot asteriskcdrdb -e "
        DELETE FROM cdr WHERE linkedid IN ($uids) OR uniqueid IN ($uids)
            OR channel LIKE 'Local/$QUEUE@cc-t9-customer-%' OR dstchannel LIKE 'PJSIP/$EP-%'
            OR channel LIKE 'PJSIP/$UAS-%' OR channel LIKE 'PJSIP/$EP-%';
        DELETE FROM cel WHERE linkedid IN ($uids)
            OR channame LIKE 'Local/$QUEUE@cc-t9-customer-%' OR channame LIKE 'PJSIP/$EP-%'
            OR channame LIKE 'PJSIP/$UAS-%';" 2>/dev/null
    sqlcc "SET @qce = (SELECT GROUP_CONCAT(id) FROM queue_call_entry WHERE script = 'zz_t9_seed');
        DELETE FROM current_call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce)
            OR id_agent IN (SELECT id FROM agent WHERE name = 'zz_t9_agent');
        DELETE FROM call_progress_log WHERE id_call_incoming IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce))
            OR id_campaign_incoming IN (SELECT id FROM campaign_entry WHERE name = 'zz_t9_in')
            OR id_agent IN (SELECT id FROM agent WHERE name = 'zz_t9_agent');
        DELETE FROM call_recording WHERE id_call_incoming IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce));
        DELETE FROM form_data_recolected_entry WHERE id_call_entry IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce));
        DELETE FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce);
        DELETE FROM campaign_form_entry WHERE id_campaign IN (SELECT id FROM campaign_entry WHERE name = 'zz_t9_in');
        DELETE FROM campaign_entry WHERE name = 'zz_t9_in';
        DELETE FROM audit WHERE id_agent IN (SELECT id FROM agent WHERE name = 'zz_t9_agent');
        DELETE FROM agent WHERE name = 'zz_t9_agent';
        DELETE FROM queue_call_entry WHERE script = 'zz_t9_seed';
        DELETE FROM eccp_authorized_clients WHERE username = 'zz_t9_eccp';"
    test_recordings | while IFS= read -r f; do rm -f "$f"; done
    [ -n "$SID" ] && rm -f "$SESS_DIR/sess_$SID"
    SID=""
}

wait_active() {
    for _ in $(seq 1 30); do [ "$(systemctl is-active "$UNIT")" = active ] && break; sleep 1; done
}

CLEANED=0
on_exit() {
    if [ "$CLEANED" -eq 0 ]; then
        cleanup >/dev/null 2>&1
        systemctl restart "$UNIT"
    fi
    rm -rf "$TMP"
}
trap on_exit EXIT

summary() {
    echo "== T9 summary: $npass passed, $nfail failed"
    if [ "$nfail" -eq 0 ]; then echo "PASS T9"; exit 0; fi
    echo "FAIL T9"; exit 1
}

# ---- Preconditions ----------------------------------------------------------
state="$(systemctl is-active "$UNIT" 2>/dev/null)"
if [ "$state" = active ]; then
    pass "precondition: $UNIT active"
else
    fail "precondition: systemctl is-active $UNIT = ${state:-unknown} (expected active)"
    summary
fi
[ -r "$ECCP_LIB" ] && pass "precondition: ECCP client library present" || { fail "precondition: $ECCP_LIB missing"; summary; }
if sqlcc "SELECT 1" >/dev/null 2>&1 && sqlroot asterisk -e "SELECT 1" >/dev/null 2>&1; then
    pass "precondition: call_center (db.conf user) and asterisk (tlania.conf root) DB logins work"
else
    fail "precondition: DB login with the credentials of /etc/tlania/dialer/db.conf or /etc/tlania.conf failed"
    summary
fi
if [ -n "$SPOOL" ] && [ -d "$MONDIR" ] && runuser -u asterisk -- test -w "$MONDIR"; then
    pass "precondition: monitor directory $MONDIR (Asterisk spool $SPOOL) exists and is writable by asterisk"
else
    fail "precondition: monitor directory '$MONDIR' (spool '${SPOOL:-unknown}') missing or not writable by asterisk"
    summary
fi
if ast 'dialplan show q@sub-record-check' 2>/dev/null | grep -q 'recq' &&
   ast 'dialplan show recq@sub-record-check' 2>/dev/null | grep -q 'MixMonitor'; then
    pass "precondition: Tlania sub-record-check q/recq (queue MixMonitor) loaded"
else
    fail "precondition: sub-record-check q/recq with MixMonitor not loaded in Asterisk"
    summary
fi
cleanup >/dev/null 2>&1   # leftovers of an interrupted run

NR0="$(systemctl show -p NRestarts --value "$UNIT")"
TS0="$(date '+%Y-%m-%d %H:%M:%S')"
LOG0=$(( $(nlines "$LOG") + 1 ))
declare -A WEB0
for f in "${WEB_LOGS[@]}"; do WEB0[$f]=$(( $(nlines "$f") + 1 )); done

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
    '[cc-t9-customer]' \
    "exten => $QUEUE,1,Answer()" \
    " same => n,Set(CALLERID(all)=\"zz_t9 customer\" <$CALLERID>)" \
    " same => n,Gosub(sub-record-check,s,1(q,$QUEUE,always))" \
    " same => n,Queue($QUEUE,,,,60)" \
    ' same => n,Hangup()' \
    "[$UAS]" \
    "exten => $UAS,1,Answer()" \
    ' same => n,Playtones(440)' \
    ' same => n,Wait(120)' \
    ' same => n,Hangup()' \
    "$MARK_END" >> "$EXT_CONF"
ast 'module reload res_pjsip.so' >/dev/null
ast 'module reload app_queue.so' >/dev/null
ast 'dialplan reload' >/dev/null
ast "database put QPENALTY/$QUEUE/agents P$EP 0" >/dev/null
missing=""
for i in $(seq 1 20); do
    missing=""
    ast "pjsip show endpoint $EP" | grep -q "$UAS@127.0.0.1" || missing+=" endpoint-$EP"
    ast "pjsip show endpoint $UAS" | grep -q "Endpoint: *$UAS" || missing+=" endpoint-$UAS"
    ast "queue show $QUEUE" | grep -q "^$QUEUE has" || missing+=" queue-$QUEUE"
    ast "dialplan show $QUEUE@cc-t9-customer" | grep -q "Queue($QUEUE" || missing+=" dialplan"
    [ -z "$missing" ] && break
    # Right after a boot or a fresh install a reload can be dropped; retry it.
    [ $((i % 5)) -eq 0 ] && { ast 'module reload res_pjsip.so'; ast 'module reload app_queue.so'; ast 'dialplan reload'; } >/dev/null
    sleep 1
done
if [ -z "$missing" ]; then
    pass "seed: PJSIP endpoints $EP/$UAS, queue $QUEUE, dialplan cc-t9-customer (sub-record-check q) and $UAS loaded"
else
    fail "seed: not loaded in Asterisk after 20 s:$missing"
    summary
fi

# ---- Seed DB ----------------------------------------------------------------
ECCP_PASS="$(head -c 32 /dev/urandom | md5sum | cut -d' ' -f1)"
export ECCP_PASS
if sqlroot asterisk -e "INSERT INTO devices (id, tech, dial, devicetype, user, description)
        VALUES ('$EP', 'pjsip', 'PJSIP/$EP', 'fixed', '$EP', 'zz_t9_device')" &&
   sqlcc "INSERT INTO agent (type, number, name, password, estatus) VALUES ('PJSIP', '$EP', 'zz_t9_agent', 'x', 'A');
        INSERT INTO queue_call_entry (queue, estatus, script) VALUES ('$QUEUE', 'A', 'zz_t9_seed');
        INSERT INTO campaign_entry (name, id_queue_call_entry, id_form, datetime_init, datetime_end,
                daytime_init, daytime_end, estatus, script)
            SELECT 'zz_t9_in', q.id, NULL, CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:59', 'A', 'T9 script'
            FROM queue_call_entry q WHERE q.script = 'zz_t9_seed';
        INSERT INTO eccp_authorized_clients (username, md5_password) VALUES ('zz_t9_eccp', '$ECCP_PASS');"; then
    AGENT_ID=$(sqlcc "SELECT id FROM agent WHERE name = 'zz_t9_agent'")
    QCE_ID=$(sqlcc "SELECT id FROM queue_call_entry WHERE script = 'zz_t9_seed'")
    CAMP_ID=$(sqlcc "SELECT id FROM campaign_entry WHERE name = 'zz_t9_in'")
    pass "seed: agent PJSIP/$EP (id $AGENT_ID), queue_call_entry $QUEUE (id $QCE_ID), incoming campaign zz_t9_in (id $CAMP_ID), ECCP client"
else
    fail "seed: DB inserts failed"
    summary
fi

# Restart so the dialer loads the agent, its queue membership and the campaign.
START_LINE=$(( $(nlines "$LOG") + 1 ))
systemctl restart "$UNIT"
for _ in $(seq 1 30); do
    tail -n +"$START_LINE" "$LOG" 2>/dev/null | grep -q 'ECCPProcess.*process started normally' && break
    sleep 2
done
sleep 5

# ---- ECCP session + recorded inbound call ---------------------------------------
cat > "$TMP/t9.php" <<'PHP'
<?php
require_once $argv[1];
list(, , $ep, $queue, $talk) = $argv;
$agent = "PJSIP/$ep";
$fail = 0;
function out($ok, $msg) { global $fail; echo ($ok ? "PASS " : "FAIL ").$msg."\n"; if (!$ok) $fail++; }
function flat($x) { return trim(preg_replace('/\s+/', ' ', $x->asXML())); }
function ast($cmd) { return preg_replace("/\x1b\\[[0-9;]*m/", '', (string)shell_exec('asterisk -rx '.escapeshellarg($cmd).' 2>&1')); }

$x = new ECCP();
$cr = $x->connect('localhost', 'zz_t9_eccp', getenv('ECCP_PASS'));
if (isset($cr->failure)) { out(FALSE, 'eccp: login failed: '.$cr->failure->message); exit(1); }

$x->setAgentNumber($agent);
$x->setAgentPass('');
$r = $x->loginagent($ep);
out(!isset($r->failure), "login: loginagent $agent extension $ep: ".flat($r));
$status = '';
for ($i = 0; $i < 20; $i++) { $status = (string)$x->getagentstatus($agent)->status; if ($status === 'online') break; sleep(1); }
out($status === 'online', "login: getagentstatus $agent online (got '$status')");
$member = '';
for ($i = 0; $i < 20; $i++) {
    if (preg_match("#^\s+.*\bPJSIP/$ep\b.*$#m", ast("queue show $queue"), $m)) { $member = trim($m[0]); break; }
    sleep(1);
}
out($member !== '' && stripos($member, 'Invalid') === FALSE && stripos($member, 'Unavailable') === FALSE,
    "login: queue show $queue lists member PJSIP/$ep available: ".($member === '' ? 'none' : $member));

// Customer leg: the Local channel is recorded by sub-record-check, then
// enters the queue.
ast("channel originate Local/$queue@cc-t9-customer application Wait $talk");
$status = '';
$mixfile = '';
for ($i = 0; $i < 20; $i++) {
    $status = (string)$x->getagentstatus($agent)->status;
    if ($status === 'oncall') break;
    usleep(500000);
}
out($status === 'oncall', "call: getagentstatus $agent oncall after the inbound call (got '$status')");
$chans = ast('core show channels concise');
out(preg_match("#^PJSIP/$ep-[^!]*!.*!Up!#m", $chans) === 1,
    "call: agent channel PJSIP/$ep-* is Up (bridged to the customer)");
if (preg_match("#^(Local/$queue@cc-t9-customer-[^!;]*;2)!#m", $chans, $m)) {
    if (preg_match('#^\s*MIXMONITOR_FILENAME=(.*)$#m', ast("core show channel {$m[1]}"), $v)) $mixfile = trim($v[1]);
}
out($mixfile !== '', "call: MixMonitor running on the customer channel, MIXMONITOR_FILENAME=".($mixfile === '' ? 'none' : $mixfile));
echo "MIXFILE $mixfile\n";

// The customer hangs up after $talk s; the agent goes back to online.
for ($i = 0; $i < (int)$talk + 20; $i++) { $status = (string)$x->getagentstatus($agent)->status; if ($status === 'online') break; sleep(1); }
out($status === 'online', "hangup: getagentstatus $agent online again after the customer hung up (got '$status')");

$r = $x->logoutagent();
for ($i = 0; $i < 20; $i++) { $status = (string)$x->getagentstatus($agent)->status; if ($status === 'offline') break; sleep(1); }
out(!isset($r->failure) && $status === 'offline', "logout: logoutagent, getagentstatus $agent offline (got '$status')");
$x->disconnect();
exit($fail == 0 ? 0 : 1);
PHP
php8.4 -d error_reporting=E_ALL -d display_errors=1 "$TMP/t9.php" \
    "$ECCP_LIB" "$EP" "$QUEUE" "$TALK" > "$TMP/eccp.out" 2>&1
grep -E '^(PASS|FAIL) ' "$TMP/eccp.out" | while IFS= read -r line; do echo "$line"; done
npass=$(( npass + $(grep -c '^PASS ' "$TMP/eccp.out") ))
nfail=$(( nfail + $(grep -c '^FAIL ' "$TMP/eccp.out") ))
if grep -vE '^(PASS|FAIL|MIXFILE) ' "$TMP/eccp.out" | grep -qE "$PATTERN"; then
    fail "eccp: PHP error lines in the ECCP client output:"
    grep -E "$PATTERN" "$TMP/eccp.out" | head -n 10 | sed 's/^/     | /'
fi
MIXFILE="$(sed -n 's/^MIXFILE //p' "$TMP/eccp.out" | head -n 1)"

# ---- call_entry + call_recording rows -------------------------------------------
sleep 3
CE_ROW=$(sqlcc "SELECT ce.id, IFNULL(ce.id_agent, 'NULL'), IFNULL(ce.status, 'NULL'), IFNULL(ce.uniqueid, 'NULL')
    FROM call_entry ce JOIN queue_call_entry q ON q.id = ce.id_queue_call_entry
    WHERE q.script = 'zz_t9_seed' ORDER BY ce.id DESC")
NROWS=$(printf '%s' "$CE_ROW" | grep -c .)
IFS=$'\t' read -r CE_ID CE_AGENT CE_STATUS CE_UID <<<"$(printf '%s\n' "$CE_ROW" | head -n 1)"
if [ "$NROWS" -eq 1 ] && [ "${CE_AGENT:-}" = "$AGENT_ID" ] && [ "${CE_STATUS:-}" = terminada ]; then
    pass "call_entry: one row (id $CE_ID) answered by agent $AGENT_ID, status terminada, uniqueid ${CE_UID:-}"
else
    fail "call_entry: $NROWS row(s), first: id '${CE_ID:-}' id_agent '${CE_AGENT:-}' status '${CE_STATUS:-}' (expected 1 row, agent $AGENT_ID, terminada)"
fi
REC_ROWS=$(sqlcc "SELECT id, recordingfile, IFNULL(uniqueid, ''), IFNULL(channel, '') FROM call_recording
    WHERE id_call_incoming = '${CE_ID:-0}' ORDER BY id")
echo "     | call_recording (id, recordingfile, uniqueid, channel):"
printf '%s\n' "${REC_ROWS:-none}" | sed 's/^/     | /'
NREC=$(printf '%s' "$REC_ROWS" | grep -c .)
IFS=$'\t' read -r REC_ID REC_FILE REC_UID REC_CHAN <<<"$(printf '%s\n' "$REC_ROWS" | head -n 1)"
[ "$NREC" -eq 1 ] && pass "call_recording: exactly one row (id ${REC_ID:-}) linked to call_entry ${CE_ID:-}" ||
    fail "call_recording: $NREC rows for call_entry ${CE_ID:-none} (expected 1)"
EXPECT_REL="${MIXFILE#"$MONDIR"/}"
case "${REC_FILE:-}" in
    /*|'') fail "call_recording: recordingfile '${REC_FILE:-}' is empty or absolute (expected relative to $MONDIR)" ;;
    *) if [ -n "$MIXFILE" ] && [ "$REC_FILE" = "$EXPECT_REL" ]; then
           pass "call_recording: recordingfile $REC_FILE = MIXMONITOR_FILENAME relative to $MONDIR"
       else
           fail "call_recording: recordingfile '$REC_FILE' differs from MIXMONITOR_FILENAME '${MIXFILE:-none}' relative to $MONDIR"
       fi ;;
esac
[[ "${REC_FILE:-}" == */q-$QUEUE-$CALLERID-*."${REC_FILE##*.}" ]] && [[ "${REC_FILE:-}" =~ ^[0-9]{4}/[0-9]{2}/[0-9]{2}/ ]] &&
    pass "call_recording: Tlania queue recording name YYYY/MM/DD/q-$QUEUE-$CALLERID-..." ||
    fail "call_recording: unexpected recording name '${REC_FILE:-}'"

# ---- Recording file --------------------------------------------------------------
RECPATH="$MONDIR/${REC_FILE:-none}"
SIZE=0
if [ -n "${REC_FILE:-}" ] && [ -f "$RECPATH" ]; then
    SIZE=$(stat -c %s "$RECPATH")
    owner=$(stat -c %U "$RECPATH")
    [ "$SIZE" -gt 44 ] && pass "file: $RECPATH exists, $SIZE bytes (more than a WAV header)" ||
        fail "file: $RECPATH is only $SIZE bytes"
    [ "$owner" = asterisk ] && runuser -u asterisk -- test -r "$RECPATH" &&
        pass "file: owned by and readable for asterisk (the web user)" || fail "file: owner $owner, or not readable for asterisk"
    ftype="$(file -b "$RECPATH")"
    [[ "$ftype" == *RIFF*WAVE* ]] && pass "file: valid audio header: $ftype" || fail "file: not a RIFF WAVE file: $ftype"
    if command -v soxi >/dev/null 2>&1; then
        dur="$(soxi -D "$RECPATH" 2>/dev/null)"
        if [ -n "$dur" ] && awk -v d="$dur" -v t="$TALK" 'BEGIN { exit !(d + 0 >= t / 2) }'; then
            pass "file: soxi duration ${dur}s (talk time ${TALK}s), $(soxi -r "$RECPATH" 2>/dev/null) Hz, $(soxi -c "$RECPATH" 2>/dev/null) channel(s)"
        else
            fail "file: soxi duration '${dur:-unreadable}' s (expected >= $((TALK / 2)) s)"
        fi
    fi
else
    fail "file: recording '$RECPATH' does not exist"
fi

# ---- calls_detail -----------------------------------------------------------------
# Admin framework session (see web-smoke.sh), no password involved.
curl -sk -o /dev/null -c "$JAR" "$BASE"
SID="$(awk '$6 == "tlaniaSession" { print $7 }' "$JAR" | tail -n 1)"
# shellcheck disable=SC2016  # PHP code, expanded by PHP
if [ -n "$SID" ] && [ -f "$SESS_DIR/sess_$SID" ] && runuser -u asterisk -- php8.4 -r '
    chdir("/var/www/html");
    require_once "libs/misc.lib.php";
    require_once "libs/paloSantoDB.class.php";
    require_once "libs/paloSantoACL.class.php";
    $db = new paloDB("sqlite3:////var/www/db/acl.db");
    $acl = new paloACL($db);
    $tok = $acl->sessionToken("admin");
    if (!is_string($tok)) { fwrite(STDERR, "no session token for admin\n"); exit(1); }
    exit(file_put_contents($argv[1], "tlania_user|".serialize("admin")."tlania_pass|".serialize($tok)) === FALSE ? 1 : 0);
' "$SESS_DIR/sess_$SID"; then
    pass "web: admin framework session for the calls_detail requests"
else
    fail "web: could not create an admin framework session"
fi
TODAY="$(LC_ALL=C date '+%d %b %Y')"
code="$(curl -sk -b "$JAR" -o "$TMP/list.html" -w '%{http_code}' --max-time 60 -G "$BASE" \
    --data-urlencode 'menu=calls_detail' --data-urlencode "date_start=$TODAY" --data-urlencode "date_end=$TODAY" \
    --data-urlencode 'calltype=incoming' --data-urlencode "phone=$CALLERID")"
if [ "$code" != 200 ] || grep -q 'input_user' "$TMP/list.html"; then
    fail "calls_detail: list HTTP $code$(grep -q 'input_user' "$TMP/list.html" && echo ', login form')"
elif grep -qE "$PAGE_ERR" "$TMP/list.html"; then
    fail "calls_detail: list has PHP/SQL error text:"
    grep -oE ".{0,80}($PAGE_ERR).{0,120}" "$TMP/list.html" | head -n 3 | sed 's/^/     | /'
elif grep -qF "$CALLERID" "$TMP/list.html" &&
     grep -qF "action=play&amp;id=${REC_ID:-x}&amp;rawmode=yes" "$TMP/list.html" &&
     grep -qF "action=download&amp;id=${REC_ID:-x}&amp;rawmode=yes" "$TMP/list.html"; then
    pass "calls_detail: list (incoming, phone $CALLERID, $TODAY) shows the call with Listen/Download links for recording ${REC_ID:-}"
else
    fail "calls_detail: list does not show the call $CALLERID with the links of recording ${REC_ID:-none}"
fi
code="$(curl -sk -b "$JAR" -o "$TMP/play.txt" -w '%{http_code}' --max-time 30 \
    "$BASE?menu=calls_detail&action=play&id=${REC_ID:-0}&rawmode=yes")"
if [ "$code" = 200 ] && grep -qE "action=download&(amp;)?id=${REC_ID:-x}&" "$TMP/play.txt" &&
   grep -qF "$(basename "${REC_FILE:-none}")" "$TMP/play.txt"; then
    pass "calls_detail: action=play HTTP 200 returns the download URL of $(basename "${REC_FILE:-}")"
else
    fail "calls_detail: action=play HTTP $code: $(head -c 300 "$TMP/play.txt")"
fi
curl -sk -b "$JAR" -D "$TMP/dl.hdr" -o "$TMP/dl.bin" --max-time 60 \
    "$BASE?menu=calls_detail&action=download&id=${REC_ID:-0}&rawmode=yes"
dl_code="$(awk 'toupper($1) ~ /^HTTP\// { c = $2 } END { print c }' "$TMP/dl.hdr")"
dl_type="$(tr -d '\r' < "$TMP/dl.hdr" | sed -n 's/^[Cc]ontent-[Tt]ype: *//p' | tail -n 1)"
dl_len="$(tr -d '\r' < "$TMP/dl.hdr" | sed -n 's/^[Cc]ontent-[Ll]ength: *//p' | tail -n 1)"
dl_size="$(stat -c %s "$TMP/dl.bin" 2>/dev/null || echo 0)"
[ "$dl_code" = 200 ] && pass "calls_detail: action=download HTTP 200" || fail "calls_detail: action=download HTTP ${dl_code:-none}"
[[ "$dl_type" == audio/* ]] && pass "calls_detail: download Content-Type $dl_type" ||
    fail "calls_detail: download Content-Type '${dl_type:-none}' (expected audio/*)"
if [ "$SIZE" -gt 0 ] && [ "$dl_size" = "$SIZE" ] && cmp -s "$TMP/dl.bin" "$RECPATH"; then
    pass "calls_detail: download body $dl_size bytes = file size, identical to the recording"
else
    fail "calls_detail: download body $dl_size bytes, file $SIZE bytes (or bodies differ)"
fi
# The module sends Content-Length, but Tlania's Apache/php-fpm front end
# answers every PHP script chunked without it (seen with a 5-byte test
# script; not caused by flushpackets=auto in conf-available/tlania.conf). So the header is checked when
# present, and the size the endpoint announces is checked through a Range
# request (Content-Range: bytes 0-99/<size>), which reaches the client.
if [ -n "$dl_len" ]; then
    [ "$dl_len" = "$SIZE" ] && pass "calls_detail: download Content-Length $dl_len = file size" ||
        fail "calls_detail: download Content-Length $dl_len, file $SIZE bytes"
elif tr -d '\r' < "$TMP/dl.hdr" | grep -qi '^Transfer-Encoding: *chunked'; then
    pass "calls_detail: download sent chunked (Tlania Apache drops Content-Length of PHP responses), body length checked above"
else
    fail "calls_detail: download has neither Content-Length nor chunked transfer encoding; headers:"
    tr -d '\r' < "$TMP/dl.hdr" | sed 's/^/     | /'
fi
curl -sk -b "$JAR" -D "$TMP/rg.hdr" -o "$TMP/rg.bin" --max-time 60 -H 'Range: bytes=0-99' \
    "$BASE?menu=calls_detail&action=download&id=${REC_ID:-0}&rawmode=yes"
rg_code="$(awk 'toupper($1) ~ /^HTTP\// { c = $2 } END { print c }' "$TMP/rg.hdr")"
rg_range="$(tr -d '\r' < "$TMP/rg.hdr" | sed -n 's/^[Cc]ontent-[Rr]ange: *//p' | tail -n 1)"
if [ "$rg_code" = 206 ] && [ "$rg_range" = "bytes 0-99/$SIZE" ] && [ "$(stat -c %s "$TMP/rg.bin")" = 100 ] &&
   cmp -s "$TMP/rg.bin" <(head -c 100 "$RECPATH"); then
    pass "calls_detail: Range request HTTP 206, Content-Range '$rg_range' announces the file size, first 100 bytes match"
else
    fail "calls_detail: Range request HTTP ${rg_code:-none}, Content-Range '${rg_range:-none}' (expected 206, bytes 0-99/$SIZE)"
fi

# ---- Cleanup and leftovers ------------------------------------------------------
cleanup >/dev/null 2>&1
systemctl restart "$UNIT"
CLEANED=1
wait_active
left=$(sqlcc "SELECT
    (SELECT COUNT(*) FROM agent WHERE name = 'zz_t9_agent') +
    (SELECT COUNT(*) FROM queue_call_entry WHERE script = 'zz_t9_seed') +
    (SELECT COUNT(*) FROM campaign_entry WHERE name = 'zz_t9_in') +
    (SELECT COUNT(*) FROM call_recording WHERE id = '${REC_ID:-0}' OR id_call_incoming = '${CE_ID:-0}') +
    (SELECT COUNT(*) FROM call_entry WHERE id = '${CE_ID:-0}') +
    (SELECT COUNT(*) FROM eccp_authorized_clients WHERE username = 'zz_t9_eccp')")
left=$(( left + $(sqlroot asterisk -e "SELECT COUNT(*) FROM devices WHERE description = 'zz_t9_device'") ))
[ "$left" -eq 0 ] && pass "cleanup: no zz_t9 row, call_entry or call_recording left in call_center or asterisk.devices" ||
    fail "cleanup: $left seeded row(s) left in the DB"
n=$(sqlroot asteriskcdrdb -e "SELECT COUNT(*) FROM cdr WHERE channel LIKE 'Local/$QUEUE@cc-t9-customer-%' OR dstchannel LIKE 'PJSIP/$EP-%'" 2>/dev/null || echo 0)
[ "${n:-0}" -eq 0 ] && pass "cleanup: no CDR row of the test call left" || fail "cleanup: $n CDR row(s) of the test call left"
nfiles=$(test_recordings | grep -c .)
[ "$nfiles" -eq 0 ] && [ ! -e "$RECPATH" ] && pass "cleanup: recording file(s) q-$QUEUE-$CALLERID-* removed from $MONDIR" ||
    fail "cleanup: $nfiles recording file(s) left in $MONDIR"
aleft=""
grep -qF "$MARK_BEGIN" "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF" && aleft+=" config-markers"
ast "queue show $QUEUE" | grep -q "^$QUEUE has" && aleft+=" queue-$QUEUE"
ast "pjsip show endpoint $UAS" 2>&1 | grep -q "Endpoint: *$UAS" && aleft+=" endpoint-$UAS"
ast "pjsip show endpoint $EP" 2>&1 | grep -q "Endpoint: *$EP" && aleft+=" endpoint-$EP"
ast "database show QPENALTY/$QUEUE" | grep -q "P$EP" && aleft+=" astdb-key"
ast 'dialplan show cc-t9-customer' 2>&1 | grep -q "Queue($QUEUE" && aleft+=" dialplan"
ast 'core show channels concise' | grep -qE "^(PJSIP/($EP|$UAS)-|Local/$QUEUE@cc-t9-customer-)" && aleft+=" channels"
[ -z "$aleft" ] && pass "cleanup: no queue, endpoint, astdb key, dialplan or channel left in Asterisk" ||
    fail "cleanup: left in Asterisk:$aleft"

# ---- Dialer and logs ------------------------------------------------------------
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
        pass "logs: no PHP Notice/Warning/Deprecated/Fatal/TypeError lines in $src since $TS0 ($(wc -l < "$f") lines)"
    else
        fail "logs: $n PHP error lines in $src since $TS0:"
        grep -E "$PATTERN" "$f" | sed -E 's/^[0-9-]+ [0-9:]+ PID= *[0-9]+ : //' | sort | uniq -c | sort -rn | head -n 10 | sed 's/^/     | /'
    fi
done
for f in "${WEB_LOGS[@]}"; do
    [ -e "$f" ] || continue
    n=$(tail -n +"${WEB0[$f]}" "$f" | grep -cE "$PATTERN")
    if [ "$n" -eq 0 ]; then
        pass "logs: no new PHP Notice/Warning/Deprecated/Fatal/TypeError lines in $f"
    else
        fail "logs: $n new PHP error lines in $f:"
        tail -n +"${WEB0[$f]}" "$f" | grep -E "$PATTERN" | head -n 10 | sed 's/^/     | /'
    fi
done
summary
