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

# Phase 9 functional test T7: breaks and hold (callcenter_hold parking). A
# logged-in PJSIP agent takes a break through ECCP pauseagent and comes back
# with unpauseagent; then, on a bridged inbound call, ECCP hold parks the
# customer in the callcenter_hold lot (70001-70100) and unhold bridges the
# customer to the agent again. The Asterisk queue member, the ECCP agent
# status, the audit rows, current_call_entry, call_progress_log and
# call_entry are checked at each step, and the agent_break and
# rep_agent_information reports must show the break and the hold time.
#
# Runs as root ON the Tlania VM (VM 206); from the operator machine:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/functional-t7.sh"
#
# Setup (temporary, removed before the run and on exit, so a re-run is
# idempotent; every seeded name starts with zz_t7_ or cc-t7-):
#   - PJSIP endpoint 9910 (the agent phone) whose static contact points back
#     to Asterisk itself (sip:cc-t7-uas@127.0.0.1:5060) with from_user
#     cc-t7-uas, and endpoint cc-t7-uas whose context answers and waits: a
#     call to PJSIP/9910 is answered by Asterisk itself, standing in for a
#     softphone with auto-answer (also the call unhold originates to the
#     agent to take the customer back from the parking lot);
#   - Asterisk queue 9895 (queues_custom.conf), the astdb dynamic member key
#     QPENALTY/9895/agents/P9910, dialplan context cc-t7-customer that sets
#     the caller ID 5550007 and runs Queue(9895), context cc-t7-uas;
#   - asterisk.devices row 9910 (PJSIP/9910), asterisk.queues_config row
#     9895 (zz_t7_queue, so rep_agent_information offers the queue),
#     call_center agent PJSIP/9910 (zz_t7_agent), queue_call_entry 9895,
#     break zz_t7_break (type B) and a temporary ECCP client whose random
#     password exists only during the run and is never printed. The Hold
#     break (type H) shipped by call_center.sql is used as it is.
#   - an admin web session for the report requests (same password-less
#     method as web-smoke.sh), deleted at the end.
# Database credentials are read at runtime: root from /etc/tlania.conf
# (mysqlrootpwd, for the asterisk DB) and the dialer user from
# /etc/tlania/dialer/db.conf (for call_center). They are written only to
# mode-600 option files in a private temporary directory (/tmp/cc-t7-*),
# never printed.
#
# Flow: restart tlania-dialer, ECCP (TLS :20005) loginagent PJSIP/9910,
# pauseagent zz_t7_break, unpauseagent, an inbound call
# ("originate Local/9895@cc-t7-customer application Wait", the Local
# channel is the customer) answered by the agent, hold, unhold, the customer
# hangs up, logoutagent; then call_entry, the two reports and the logs are
# checked, and the seeded data is removed and verified gone.
#
# Environment: T7_UNIT (default tlania-dialer), T7_BREAK (seconds of break,
# default 4), T7_HOLD (seconds on hold, default 6).
# Prints one PASS/FAIL line per check and a summary; exit 0 only when every
# check passes.
set -uo pipefail

UNIT=${T7_UNIT:-tlania-dialer}
BREAK_SECS=${T7_BREAK:-4}
HOLD_SECS=${T7_HOLD:-6}
LOG=/opt/tlania/dialer/dialerd.log
ECCP_LIB=/var/www/html/modules/agent_console/libs/ECCP.class.php
PJSIP_CONF=/etc/asterisk/pjsip_custom.conf
QUEUES_CONF=/etc/asterisk/queues_custom.conf
EXT_CONF=/etc/asterisk/extensions_custom.conf
WEB_LOGS=(/var/log/apache2/error.log /var/log/php8.4-fpm.log /var/log/tlania-php/error.log)
BASE=https://127.0.0.1/index.php
SESS_DIR=/var/lib/php/session-asterisk
EP=9910
UAS=cc-t7-uas
QUEUE=9895
CALLERID=5550007
MARK_BEGIN='; BEGIN tests/lab/functional-t7.sh (temporary, removed on exit)'
MARK_END='; END tests/lab/functional-t7.sh'
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Notice:|Fatal error|TypeError|Uncaught'

for v in BREAK_SECS HOLD_SECS; do
    case "${!v}" in ''|*[!0-9]*) echo "T7_${v%_SECS} must be a number of seconds" >&2; exit 2 ;; esac
    [ "${!v}" -ge 2 ] && [ "${!v}" -le 60 ] || { echo "T7_${v%_SECS} must be between 2 and 60" >&2; exit 2; }
done
case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T7_UNIT" >&2; exit 2 ;; esac
[ "$(id -u)" -eq 0 ] || { echo "FAIL run as root on the Tlania VM (tests/lab/lab.sh exec ...)"; exit 1; }

npass=0
nfail=0
pass() { echo "PASS $*"; npass=$((npass + 1)); }
fail() { echo "FAIL $*"; nfail=$((nfail + 1)); }
ast() { asterisk -rx "$1"; }
nlines() { if [ -r "$1" ]; then wc -l < "$1"; else echo 0; fi; }

TMP="$(mktemp -d /tmp/cc-t7-XXXXXX)"
chmod 700 "$TMP"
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

CHANRE="^(PJSIP/($EP|$UAS)-|Local/$QUEUE@cc-t7-customer-)"

# ---- Cleanup (idempotent) ---------------------------------------------------
cleanup() {
    local ch f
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
    sqlroot asterisk -e "DELETE FROM devices WHERE id = '$EP' AND description = 'zz_t7_device';
        DELETE FROM queues_config WHERE extension = '$QUEUE' AND descr = 'zz_t7_queue'"
    sqlcc "SET @qce = (SELECT GROUP_CONCAT(id) FROM queue_call_entry WHERE script = 'zz_t7_seed');
        SET @agt = (SELECT GROUP_CONCAT(id) FROM agent WHERE name = 'zz_t7_agent');
        DELETE FROM current_call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce) OR FIND_IN_SET(id_agent, @agt);
        DELETE FROM call_progress_log WHERE id_call_incoming IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce))
            OR FIND_IN_SET(id_agent, @agt);
        DELETE FROM call_recording WHERE id_call_incoming IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce));
        DELETE FROM form_data_recolected_entry WHERE id_call_entry IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce));
        DELETE FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce);
        DELETE FROM audit WHERE FIND_IN_SET(id_agent, @agt)
            OR id_break IN (SELECT id FROM break WHERE name = 'zz_t7_break');
        DELETE FROM agent WHERE name = 'zz_t7_agent';
        DELETE FROM break WHERE name = 'zz_t7_break';
        DELETE FROM queue_call_entry WHERE script = 'zz_t7_seed';
        DELETE FROM eccp_authorized_clients WHERE username = 'zz_t7_eccp';"
    [ -n "$SID" ] && rm -f "$SESS_DIR/sess_$SID"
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
    echo "== T7 summary: $npass passed, $nfail failed"
    if [ "$nfail" -eq 0 ]; then echo "PASS T7"; exit 0; fi
    echo "FAIL T7"; exit 1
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
HOLD_ID=$(sqlcc "SELECT id FROM break WHERE tipo = 'H' AND status = 'A' ORDER BY id LIMIT 1")
HOLD_NAME=$(sqlcc "SELECT name FROM break WHERE id = '${HOLD_ID:-0}'")
if [ -n "$HOLD_ID" ]; then
    pass "precondition: active Hold break (tipo H) id $HOLD_ID '$HOLD_NAME'"
else
    fail "precondition: no active break of type H (Hold) in call_center.break"
    summary
fi
if ast 'parking show callcenter_hold' | grep -qE '^Parking Spaces[[:space:]]*:[[:space:]]*70001-70100$'; then
    pass "precondition: parking lot callcenter_hold loaded with spaces 70001-70100"
else
    fail "precondition: parking lot callcenter_hold (70001-70100) not loaded"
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
    '[cc-t7-customer]' \
    "exten => $QUEUE,1,Answer()" \
    " same => n,Set(CALLERID(all)=\"zz_t7 customer\" <$CALLERID>)" \
    " same => n,Queue($QUEUE,,,,60)" \
    ' same => n,Hangup()' \
    "[$UAS]" \
    "exten => $UAS,1,Answer()" \
    ' same => n,Wait(150)' \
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
    ast "dialplan show $QUEUE@cc-t7-customer" | grep -q "Queue($QUEUE" || missing+=" dialplan"
    [ -z "$missing" ] && break
    # Right after a boot or a fresh install a reload can be dropped; retry it.
    [ $((i % 5)) -eq 0 ] && { ast 'module reload res_pjsip.so'; ast 'module reload app_queue.so'; ast 'dialplan reload'; } >/dev/null
    sleep 1
done
if [ -z "$missing" ]; then
    pass "seed: PJSIP endpoints $EP/$UAS, queue $QUEUE, dialplan cc-t7-customer and $UAS loaded in Asterisk"
else
    fail "seed: not loaded in Asterisk after 20 s:$missing"
    summary
fi

# ---- Seed DB ----------------------------------------------------------------
ECCP_PASS="$(head -c 32 /dev/urandom | md5sum | cut -d' ' -f1)"
export ECCP_PASS
if sqlroot asterisk -e "INSERT INTO devices (id, tech, dial, devicetype, user, description)
            VALUES ('$EP', 'pjsip', 'PJSIP/$EP', 'fixed', '$EP', 'zz_t7_device');
        INSERT INTO queues_config (extension, descr) VALUES ('$QUEUE', 'zz_t7_queue')" &&
   sqlcc "INSERT INTO agent (type, number, name, password, estatus) VALUES ('PJSIP', '$EP', 'zz_t7_agent', 'x', 'A');
        INSERT INTO queue_call_entry (queue, estatus, script) VALUES ('$QUEUE', 'A', 'zz_t7_seed');
        INSERT INTO break (name, description, status, tipo) VALUES ('zz_t7_break', 'T7 break', 'A', 'B');
        INSERT INTO eccp_authorized_clients (username, md5_password) VALUES ('zz_t7_eccp', '$ECCP_PASS');"; then
    AGENT_ID=$(sqlcc "SELECT id FROM agent WHERE name = 'zz_t7_agent'")
    QCE_ID=$(sqlcc "SELECT id FROM queue_call_entry WHERE script = 'zz_t7_seed'")
    BREAK_ID=$(sqlcc "SELECT id FROM break WHERE name = 'zz_t7_break'")
    pass "seed: agent PJSIP/$EP (id $AGENT_ID), queue_call_entry $QUEUE (id $QCE_ID), break zz_t7_break (id $BREAK_ID), ECCP client"
else
    fail "seed: DB inserts failed"
    summary
fi

# Restart so the dialer loads the agent, its queue membership and the queue.
START_LINE=$(( $(nlines "$LOG") + 1 ))
systemctl restart "$UNIT"
for _ in $(seq 1 30); do
    tail -n +"$START_LINE" "$LOG" 2>/dev/null | grep -q 'ECCPProcess.*process started normally' && break
    sleep 2
done
sleep 5

# ---- ECCP session: break, inbound call, hold ----------------------------------
cat > "$TMP/t7.php" <<'PHP'
<?php
require_once $argv[1];
list(, , $ep, $queue, $agentId, $breakId, $holdId, $breakSecs, $holdSecs, $ccCnf) = $argv;
$agent = "PJSIP/$ep";
$fail = 0;
function out($ok, $msg) { global $fail; echo ($ok ? "PASS " : "FAIL ").$msg."\n"; if (!$ok) $fail++; }
function flat($x) { return is_object($x) ? trim(preg_replace('/\s+/', ' ', $x->asXML())) : var_export($x, TRUE); }
function ast($cmd) { return preg_replace("/\x1b\\[[0-9;]*m/", '', (string)shell_exec('asterisk -rx '.escapeshellarg($cmd).' 2>&1')); }
function sql($q) {
    global $ccCnf;
    return trim((string)shell_exec('mysql --defaults-extra-file='.escapeshellarg($ccCnf)
        .' -N -B call_center -e '.escapeshellarg($q).' 2>&1'));
}
function member($queue, $ep) {
    return preg_match("#^\s+.*\bPJSIP/$ep\b.*$#m", ast("queue show $queue"), $m) ? trim($m[0]) : '';
}
function until($secs, $fn) {   // poll $fn every 0.5 s until it returns TRUE
    for ($i = 0; $i < 2 * $secs; $i++) { if ($fn()) return TRUE; usleep(500000); }
    return FALSE;
}
// Channels as Name => BridgeID (core show channels concise, field 13).
function channels() {
    $r = array();
    foreach (explode("\n", ast('core show channels concise')) as $l) {
        $f = explode('!', $l);
        if (count($f) >= 13) $r[$f[0]] = array('state' => $f[4], 'bridge' => $f[12], 'app' => $f[5]);
    }
    return $r;
}

$x = new ECCP();
$cr = $x->connect('localhost', 'zz_t7_eccp', getenv('ECCP_PASS'));
if (isset($cr->failure)) { out(FALSE, 'eccp: login failed: '.$cr->failure->message); exit(1); }
$x->setAgentNumber($agent);
$x->setAgentPass('');

// ---- Login
$r = $x->loginagent($ep);
out(!isset($r->failure), "login: loginagent $agent extension $ep: ".flat($r));
$status = '';
until(20, function () use ($x, $agent, &$status) { $status = (string)$x->getagentstatus($agent)->status; return $status === 'online'; });
out($status === 'online', "login: getagentstatus $agent online (got '$status')");
$m = '';
until(20, function () use ($queue, $ep, &$m) { $m = member($queue, $ep); return $m !== ''; });
out($m !== '' && stripos($m, 'Unavailable') === FALSE && stripos($m, 'paused') === FALSE,
    "login: queue show $queue lists member PJSIP/$ep available, not paused: ".($m === '' ? 'none' : $m));

// ---- Break
$p = $x->getpauses();
$names = array();
if (isset($p->pause)) foreach ($p->pause as $pp) $names[(string)$pp['id']] = (string)$pp->name;
out(isset($names[$breakId]) && $names[$breakId] === 'zz_t7_break',
    "break: getpauses lists break $breakId zz_t7_break: ".flat($p));
$r = $x->pauseagent($breakId);
out(!isset($r->failure) && isset($r->success), "break: pauseagent $breakId: ".flat($r));
until(10, function () use ($queue, $ep, &$m) { $m = member($queue, $ep); return stripos($m, '(paused') !== FALSE; });
out(stripos($m, '(paused') !== FALSE, "break: queue show $queue member PJSIP/$ep paused: ".($m === '' ? 'none' : $m));
$s = $x->getagentstatus($agent);
$pid = isset($s->pauseinfo->pauseid) ? (string)$s->pauseinfo->pauseid : (isset($s->pauseid) ? (string)$s->pauseid : '');
out((string)$s->status === 'paused' && $pid === $breakId,
    "break: getagentstatus $agent paused with pauseid $breakId: ".flat($s));
$a = sql("SELECT id, IFNULL(datetime_end, 'NULL') FROM audit WHERE id_agent = $agentId AND id_break = $breakId");
$rows = $a === '' ? array() : explode("\n", $a);
$auditBreak = count($rows) ? explode("\t", $rows[0]) : array('', '');
out(count($rows) === 1 && $auditBreak[1] === 'NULL',
    "break: one audit row with id_break $breakId and datetime_end NULL (got: ".($a === '' ? 'none' : str_replace(array("\t", "\n"), array(' ', '; '), $a)).")");
sleep((int)$breakSecs);
$r = $x->unpauseagent();
out(!isset($r->failure) && isset($r->success), "unbreak: unpauseagent: ".flat($r));
until(10, function () use ($queue, $ep, &$m) { $m = member($queue, $ep); return $m !== '' && stripos($m, 'paused') === FALSE; });
out($m !== '' && stripos($m, 'paused') === FALSE, "unbreak: queue show $queue member PJSIP/$ep not paused: ".($m === '' ? 'none' : $m));
$status = '';
until(10, function () use ($x, $agent, &$status) { $status = (string)$x->getagentstatus($agent)->status; return $status === 'online'; });
out($status === 'online', "unbreak: getagentstatus $agent online (got '$status')");
$a = sql("SELECT IFNULL(datetime_end, 'NULL'), IFNULL(TIME_TO_SEC(duration), 'NULL') FROM audit WHERE id = ".(int)$auditBreak[0]);
list($end, $dur) = array_pad(explode("\t", $a), 2, '');
out($end !== 'NULL' && $end !== '' && ctype_digit($dur) && (int)$dur > 0,
    "unbreak: audit row {$auditBreak[0]} closed: datetime_end $end, duration $dur s (> 0)");

// ---- Inbound call
ast("channel originate Local/$queue@cc-t7-customer application Wait 120");
$info = NULL;
until(20, function () use ($x, $agent, &$info) { $s = $x->getagentstatus($agent); if ((string)$s->status === 'oncall') { $info = $s; return TRUE; } return FALSE; });
out(!is_null($info), "call: getagentstatus $agent oncall after the inbound call".(is_null($info) ? '' : ': '.flat($info)));
if (is_null($info)) { $x->logoutagent(); $x->disconnect(); exit(1); }
$cust = isset($info->remote_channel) ? (string)$info->remote_channel : '';
$bridged = function () use ($ep, $cust) {
    $c = channels();
    if (!isset($c[$cust]) || $c[$cust]['bridge'] === '') return FALSE;
    foreach ($c as $n => $v) if (strpos($n, "PJSIP/$ep-") === 0 && $v['bridge'] === $c[$cust]['bridge'] && $v['state'] === 'Up') return $n;
    return FALSE;
};
$agentChan = $bridged();
out(preg_match("#^Local/$queue@cc-t7-customer-#", $cust) && $agentChan !== FALSE,
    "call: customer $cust bridged to agent channel ".($agentChan === FALSE ? 'none' : $agentChan));
sleep(2);

// ---- Hold
$r = $x->hold();
out(!isset($r->failure) && isset($r->success), "hold: hold: ".flat($r));
$space = ''; $pk = '';
until(10, function () use ($cust, &$space, &$pk) {
    $pk = ast('parking show callcenter_hold');
    // Each parked call: "Space : 70001" followed by "Channel : <name>".
    if (preg_match_all('#Space\s*:\s*(\d+)\s*\n\s*Channel\s*:\s*(\S+)#', $pk, $mm, PREG_SET_ORDER))
        foreach ($mm as $p) if ($p[2] === $cust) { $space = $p[1]; return TRUE; }
    return FALSE;
});
out($space !== '' && (int)$space >= 70001 && (int)$space <= 70100,
    "hold: parking show callcenter_hold lists $cust in space ".($space === '' ? 'none' : $space)." (70001-70100)");
// The customer stays up while parked and no agent channel shares its bridge.
$c = channels();
$withAgent = array();
if (isset($c[$cust])) foreach ($c as $n => $v)
    if (strpos($n, "PJSIP/$ep-") === 0 && $v['bridge'] !== '' && $v['bridge'] === $c[$cust]['bridge']) $withAgent[] = $n;
out(isset($c[$cust]) && $c[$cust]['state'] === 'Up' && count($withAgent) === 0,
    "hold: core show channels: customer $cust ".(isset($c[$cust]) ? $c[$cust]['state'] : 'gone')
    .', bridged with agent channel: '.(count($withAgent) ? implode(',', $withAgent) : 'none'));
$s = NULL;
until(5, function () use ($x, $agent, &$s) { $s = $x->getagentstatus($agent); return isset($s->onhold) && (string)$s->onhold === '1'; });
out(isset($s->onhold) && (string)$s->onhold === '1', "hold: getagentstatus $agent onhold 1: ".flat($s));
$h = '';
until(5, function () use ($agentId, &$h) { $h = sql("SELECT hold FROM current_call_entry WHERE id_agent = $agentId"); return $h === 'S'; });
out($h === 'S', "hold: current_call_entry.hold = S for the agent's call (got '".str_replace("\n", ',', $h)."')");
$a = sql("SELECT id, IFNULL(datetime_end, 'NULL') FROM audit WHERE id_agent = $agentId AND id_break = $holdId");
$rows = $a === '' ? array() : explode("\n", $a);
$auditHold = count($rows) ? explode("\t", $rows[0]) : array('', '');
out(count($rows) === 1 && $auditHold[1] === 'NULL',
    "hold: one open Hold audit row (id_break $holdId, datetime_end NULL) (got: ".($a === '' ? 'none' : str_replace(array("\t", "\n"), array(' ', '; '), $a)).")");
$n = sql("SELECT COUNT(*) FROM call_progress_log l JOIN current_call_entry c ON c.id_call_entry = l.id_call_incoming WHERE c.id_agent = $agentId AND l.new_status = 'OnHold'");
out($n === '1', "hold: call_progress_log has one OnHold row for the call (got '$n')");
sleep((int)$holdSecs);

// ---- Unhold
$r = $x->unhold();
out(!isset($r->failure) && isset($r->success), "unhold: unhold: ".flat($r));
$agentChan = FALSE;
until(20, function () use ($bridged, &$agentChan) { $agentChan = $bridged(); return $agentChan !== FALSE; });
out($agentChan !== FALSE, "unhold: customer $cust bridged to agent channel ".($agentChan === FALSE ? 'none' : $agentChan)." again");
$pk = ast('parking show callcenter_hold');
out(strpos($pk, $cust) === FALSE, "unhold: $cust no longer in parking lot callcenter_hold");
$a = '';
until(10, function () use ($auditHold, &$a) {
    $a = sql("SELECT IFNULL(datetime_end, 'NULL'), IFNULL(TIME_TO_SEC(duration), 'NULL') FROM audit WHERE id = ".(int)$auditHold[0]);
    return strpos($a, 'NULL') !== 0;
});
list($end, $dur) = array_pad(explode("\t", $a), 2, '');
out($end !== 'NULL' && $end !== '' && ctype_digit($dur) && (int)$dur > 0,
    "unhold: Hold audit row {$auditHold[0]} closed: datetime_end $end, duration $dur s (> 0)");
$h = sql("SELECT hold FROM current_call_entry WHERE id_agent = $agentId");
$s = $x->getagentstatus($agent);
out((string)$s->status === 'oncall' && (!isset($s->onhold) || (string)$s->onhold === '0') && $h === 'N',
    "unhold: agent oncall, onhold 0, current_call_entry.hold = N (got status '".$s->status."', onhold '".(isset($s->onhold) ? $s->onhold : '')."', hold '$h')");
sleep(2);

// ---- The customer hangs up; the agent goes back to online.
ast("channel request hangup $cust");
$status = '';
until(20, function () use ($x, $agent, &$status) { $status = (string)$x->getagentstatus($agent)->status; return $status === 'online'; });
out($status === 'online', "hangup: getagentstatus $agent online again after the customer hung up (got '$status')");

$r = $x->logoutagent();
until(20, function () use ($x, $agent, &$status) { $status = (string)$x->getagentstatus($agent)->status; return $status === 'offline'; });
out(!isset($r->failure) && $status === 'offline', "logout: logoutagent, getagentstatus $agent offline (got '$status')");
$x->disconnect();
echo "AUDIT {$auditBreak[0]} {$auditHold[0]}\n";
exit($fail == 0 ? 0 : 1);
PHP
php8.4 -d error_reporting=E_ALL -d display_errors=1 "$TMP/t7.php" \
    "$ECCP_LIB" "$EP" "$QUEUE" "$AGENT_ID" "$BREAK_ID" "$HOLD_ID" "$BREAK_SECS" "$HOLD_SECS" "$CC_CNF" \
    > "$TMP/eccp.out" 2>&1
grep -E '^(PASS|FAIL) ' "$TMP/eccp.out"
npass=$(( npass + $(grep -c '^PASS ' "$TMP/eccp.out") ))
nfail=$(( nfail + $(grep -c '^FAIL ' "$TMP/eccp.out") ))
if grep -vE '^(PASS|FAIL|AUDIT) ' "$TMP/eccp.out" | grep -qE "$PATTERN"; then
    fail "eccp: PHP error lines in the ECCP client output:"
    grep -vE '^(PASS|FAIL|AUDIT) ' "$TMP/eccp.out" | grep -E "$PATTERN" | head -n 10 | sed 's/^/     | /'
fi

# ---- call_entry: the call is accounted once -----------------------------------
sleep 3
ROW=$(sqlcc "SELECT ce.id, IFNULL(ce.id_agent, 'NULL'), ce.callerid, IFNULL(ce.duration, 'NULL'), IFNULL(ce.status, 'NULL')
    FROM call_entry ce WHERE ce.id_queue_call_entry = '$QCE_ID' ORDER BY ce.id")
echo "     | call_entry (id, id_agent, callerid, duration, status):"
printf '%s\n' "${ROW:-none}" | sed 's/^/     | /'
NROWS=$(printf '%s' "$ROW" | grep -c .)
IFS=$'\t' read -r CE_ID CE_AGENT CE_CID CE_DUR CE_STATUS <<<"$(printf '%s\n' "$ROW" | head -n 1)"
if [ "$NROWS" -eq 1 ] && [ "${CE_AGENT:-}" = "$AGENT_ID" ] && [ "${CE_CID:-}" = "$CALLERID" ] &&
    [ "${CE_STATUS:-}" = terminada ] && [[ "${CE_DUR:-}" =~ ^[0-9]+$ ]] && [ "$CE_DUR" -gt "$HOLD_SECS" ]; then
    pass "call_entry: exactly one row (id $CE_ID) for the held call: agent $AGENT_ID, callerid $CALLERID, status terminada, duration $CE_DUR s"
else
    fail "call_entry: $NROWS row(s) for queue_call_entry $QCE_ID (expected one, agent $AGENT_ID, terminada, duration > $HOLD_SECS s)"
fi
n=$(sqlcc "SELECT COUNT(*) FROM current_call_entry WHERE id_queue_call_entry = '$QCE_ID'")
[ "$n" = 0 ] && pass "current_call_entry: no row left for the finished call" || fail "current_call_entry: $n row(s) left after the call ended"
n=$(sqlcc "SELECT COUNT(*) FROM audit WHERE id_agent = '$AGENT_ID' AND datetime_end IS NULL")
[ "$n" = 0 ] && pass "audit: no open audit row (login, break or hold) left after logout" ||
    fail "audit: $n open audit row(s) left for agent $AGENT_ID after logout"

# ---- Reports ------------------------------------------------------------------
read -r _ AUDIT_BREAK AUDIT_HOLD <<<"$(grep '^AUDIT ' "$TMP/eccp.out")"
BREAK_DUR=$(sqlcc "SELECT TIME_FORMAT(duration, '%H:%i:%s') FROM audit WHERE id = '${AUDIT_BREAK:-0}'")
HOLD_DUR=$(sqlcc "SELECT TIME_FORMAT(duration, '%H:%i:%s') FROM audit WHERE id = '${AUDIT_HOLD:-0}'")

# Admin framework session (see web-smoke.sh); the token is never printed.
JAR="$TMP/jar"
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
    pass "reports: admin web session created"
else
    fail "reports: could not create an admin web session"
fi

# Table rows of an HTML page as tab-separated cell texts, one row per line.
cat > "$TMP/rows.php" <<'PHP'
<?php
libxml_use_internal_errors(TRUE);
$d = new DOMDocument();
$d->loadHTML(file_get_contents($argv[1]));
foreach ($d->getElementsByTagName('tr') as $tr) {
    $cells = array();
    foreach ($tr->childNodes as $td)
        if ($td instanceof DOMElement && in_array(strtolower($td->nodeName), array('td', 'th')))
            $cells[] = trim(preg_replace('/\s+/u', ' ', $td->textContent));
    if (count($cells)) echo implode("\t", $cells), "\n";
}
PHP
TODAY="$(LC_ALL=C date '+%d %b %Y')"
fetch() {  # name query-string [curl args...]
    local name="$1" qs="$2"; shift 2
    curl -sk -b "$JAR" -o "$TMP/$name.html" -w '%{http_code}' --max-time 60 "$@" "$BASE?$qs"
}
code=$(fetch agent_break "menu=agent_break" -G --data-urlencode "date_start=$TODAY" --data-urlencode "date_end=$TODAY" \
    -d detailtype=D -d holdincluded=yes)
php8.4 "$TMP/rows.php" "$TMP/agent_break.html" > "$TMP/agent_break.rows" 2>/dev/null
ROWB=$(awk -F'\t' -v ep="$EP" '$1 == ep && $2 == "zz_t7_agent" && $3 == "zz_t7_break" { print $6 }' "$TMP/agent_break.rows")
ROWH=$(awk -F'\t' -v ep="$EP" -v h="$HOLD_NAME" '$1 == ep && $2 == "zz_t7_agent" && $3 == h { print $6 }' "$TMP/agent_break.rows")
if [ "$code" = 200 ] && [ -n "$BREAK_DUR" ] && [ "$ROWB" = "$BREAK_DUR" ] && [ -n "$HOLD_DUR" ] && [ "$ROWH" = "$HOLD_DUR" ]; then
    pass "reports: agent_break (today, detailed, hold included) HTTP 200, zz_t7_agent rows: zz_t7_break $ROWB, $HOLD_NAME $ROWH"
else
    fail "reports: agent_break HTTP $code, zz_t7_agent break '${ROWB:-none}' (audit $BREAK_DUR), hold '${ROWH:-none}' (audit $HOLD_DUR)"
    grep -F "zz_t7" "$TMP/agent_break.rows" | head -n 5 | sed 's/^/     | /'
fi
code=$(fetch rep_agent_information "menu=rep_agent_information" -d queue="$QUEUE" -d agent="$EP" \
    --data-urlencode "date_start=$TODAY" --data-urlencode "date_end=$TODAY")
php8.4 "$TMP/rows.php" "$TMP/rep_agent_information.html" > "$TMP/rep_agent_information.rows" 2>/dev/null
NAMEOK=$(awk -F'\t' '$2 == "zz_t7_agent"' "$TMP/rep_agent_information.rows" | grep -c .)
ROWB=$(awk -F'\t' '$1 == "zz_t7_break" && $2 == "1" { print $3 }' "$TMP/rep_agent_information.rows")
ROWH=$(awk -F'\t' -v h="$HOLD_NAME" '$1 == h && $2 == "1" { print $3 }' "$TMP/rep_agent_information.rows")
if [ "$code" = 200 ] && [ "$NAMEOK" -ge 1 ] && [ -n "$BREAK_DUR" ] && [ "$ROWB" = "$BREAK_DUR" ] && [ -n "$HOLD_DUR" ] && [ "$ROWH" = "$HOLD_DUR" ]; then
    pass "reports: rep_agent_information (queue $QUEUE, agent $EP, today) HTTP 200, zz_t7_agent breaks: zz_t7_break 1 x $ROWB, $HOLD_NAME 1 x $ROWH"
else
    fail "reports: rep_agent_information HTTP $code, agent name rows $NAMEOK, break '${ROWB:-none}' (audit $BREAK_DUR), hold '${ROWH:-none}' (audit $HOLD_DUR)"
    tail -n 8 "$TMP/rep_agent_information.rows" | sed 's/^/     | /'
fi
for name in agent_break rep_agent_information; do
    if grep -qE 'Fatal error|Parse error|Uncaught|Warning: |Deprecated: |Notice: ' "$TMP/$name.html"; then
        fail "reports: PHP error text in the $name page"
    else
        pass "reports: no PHP error text in the $name page"
    fi
done

# ---- Cleanup and leftovers ------------------------------------------------------
cleanup >/dev/null 2>&1
systemctl restart "$UNIT"
CLEANED=1
wait_active
left=$(sqlcc "SELECT
    (SELECT COUNT(*) FROM agent WHERE name = 'zz_t7_agent') +
    (SELECT COUNT(*) FROM queue_call_entry WHERE script = 'zz_t7_seed') +
    (SELECT COUNT(*) FROM break WHERE name = 'zz_t7_break') +
    (SELECT COUNT(*) FROM eccp_authorized_clients WHERE username = 'zz_t7_eccp')")
left=$(( left + $(sqlroot asterisk -e "SELECT (SELECT COUNT(*) FROM devices WHERE description = 'zz_t7_device')
    + (SELECT COUNT(*) FROM queues_config WHERE descr = 'zz_t7_queue')") ))
[ "$left" -eq 0 ] && pass "cleanup: no zz_t7 row left in call_center, asterisk.devices or asterisk.queues_config" ||
    fail "cleanup: $left seeded row(s) left in the DB"
aleft=""
grep -qF "$MARK_BEGIN" "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF" && aleft+=" config-markers"
ast "queue show $QUEUE" | grep -q "^$QUEUE has" && aleft+=" queue-$QUEUE"
ast "pjsip show endpoint $UAS" 2>&1 | grep -q "Endpoint: *$UAS" && aleft+=" endpoint-$UAS"
ast "pjsip show endpoint $EP" 2>&1 | grep -q "Endpoint: *$EP" && aleft+=" endpoint-$EP"
ast "database show QPENALTY/$QUEUE" | grep -q "P$EP" && aleft+=" astdb-key"
ast 'dialplan show cc-t7-customer' 2>&1 | grep -q "Queue($QUEUE" && aleft+=" dialplan"
ast 'core show channels concise' | grep -qE "$CHANRE" && aleft+=" channels"
ast 'parking show callcenter_hold' | grep -q "cc-t7-customer" && aleft+=" parked-call"
[ -n "$SID" ] && [ -e "$SESS_DIR/sess_$SID" ] && aleft+=" web-session"
[ -z "$aleft" ] && pass "cleanup: no queue, endpoint, astdb key, dialplan, channel, parked call or web session left" ||
    fail "cleanup: left behind:$aleft"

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
