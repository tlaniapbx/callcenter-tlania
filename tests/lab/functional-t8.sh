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

# Phase 9 functional test T8: attended transfer. A logged-in PJSIP agent
# answers an inbound queue call and starts an attended transfer with ECCP
# atxfercall to a second extension that answers (the consultation); ECCP
# hangup then completes the transfer. The customer must end up bridged to the
# transfer target with the agent leg gone, the agent must be back to a
# non-oncall state in ECCP and in the Asterisk queue, and the call must be
# accounted exactly once (one call_entry row, no current_call_entry row left,
# a Transfer row in call_progress_log).
#
# Runs as root ON the Tlania VM (VM 206); from the operator machine:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/functional-t8.sh"
#
# Setup (temporary, removed before the run and on exit, so a re-run is
# idempotent; every seeded name starts with zz_t8_ or cc-t8-):
#   - PJSIP endpoint 9920 (the agent phone) whose static contact points back
#     to Asterisk itself (sip:cc-t8-uas@127.0.0.1:5060) with from_user
#     cc-t8-uas, and endpoint cc-t8-uas whose context answers and waits: a
#     call to PJSIP/9920 is answered by Asterisk itself, standing in for a
#     softphone with auto-answer;
#   - PJSIP endpoint 9921 (the transfer target), built the same way with
#     endpoint cc-t8-tgt, and the astdb key DEVICE/9921/dial = PJSIP/9921 that
#     [cbxfer-consult] reads to dial the colleague's device directly;
#   - Asterisk queue 9896 (queues_custom.conf), the astdb dynamic member key
#     QPENALTY/9896/agents/P9920, dialplan context cc-t8-customer that sets
#     the caller ID 5550008 and runs Queue(9896), contexts cc-t8-uas and
#     cc-t8-tgt;
#   - asterisk.devices row 9920 (PJSIP/9920), call_center agent PJSIP/9920
#     (zz_t8_agent), queue_call_entry 9896 (script zz_t8_seed) and a temporary
#     ECCP client whose random password exists only during the run and is
#     never printed.
# Database credentials are read at runtime: root from /etc/tlania.conf
# (mysqlrootpwd, for the asterisk DB) and the dialer user from
# /etc/tlania/dialer/db.conf (for call_center). They are written only to
# mode-600 option files in a private temporary directory (/tmp/cc-t8-*),
# never printed.
#
# Flow: restart tlania-dialer, ECCP (TLS :20005) loginagent PJSIP/9920, an
# inbound call ("originate Local/9896@cc-t8-customer application Wait", the
# Local channel is the customer) answered by the agent, atxfercall 9921 (the
# dialer Redirects the agent leg into [cbxfer-consult] and the customer into
# [atxfer-hold]), the target answers, hangup completes the transfer (the
# target leg is Redirected into [atxfer-bridge], the agent leg into
# [cbxfer-done]), the customer talks to the target and hangs up,
# logoutagent; then call_entry, current_call_entry, call_progress_log and the
# logs are checked, and the seeded data is removed and verified gone.
#
# No PSTN line is used: every channel is PJSIP or Local on this VM.
# Environment: T8_UNIT (default tlania-dialer), T8_TALK (seconds the
# customer talks to the target after the transfer, default 4).
# Prints one PASS/FAIL line per check and a summary; exit 0 only when every
# check passes.
set -uo pipefail

UNIT=${T8_UNIT:-tlania-dialer}
TALK_SECS=${T8_TALK:-4}
LOG=/opt/tlania/dialer/dialerd.log
ECCP_LIB=/var/www/html/modules/agent_console/libs/ECCP.class.php
PJSIP_CONF=/etc/asterisk/pjsip_custom.conf
QUEUES_CONF=/etc/asterisk/queues_custom.conf
EXT_CONF=/etc/asterisk/extensions_custom.conf
EP=9920
TGT=9921
UAS=cc-t8-uas
TUAS=cc-t8-tgt
QUEUE=9896
CALLERID=5550008
MARK_BEGIN='; BEGIN tests/lab/functional-t8.sh (temporary, removed on exit)'
MARK_END='; END tests/lab/functional-t8.sh'
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Notice:|Fatal error|TypeError|Uncaught'

case "$TALK_SECS" in ''|*[!0-9]*) echo "T8_TALK must be a number of seconds" >&2; exit 2 ;; esac
[ "$TALK_SECS" -ge 2 ] && [ "$TALK_SECS" -le 60 ] || { echo "T8_TALK must be between 2 and 60" >&2; exit 2; }
case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T8_UNIT" >&2; exit 2 ;; esac
[ "$(id -u)" -eq 0 ] || { echo "FAIL run as root on the Tlania VM (tests/lab/lab.sh exec ...)"; exit 1; }

npass=0
nfail=0
pass() { echo "PASS $*"; npass=$((npass + 1)); }
fail() { echo "FAIL $*"; nfail=$((nfail + 1)); }
ast() { asterisk -rx "$1"; }
nlines() { if [ -r "$1" ]; then wc -l < "$1"; else echo 0; fi; }

TMP="$(mktemp -d /tmp/cc-t8-XXXXXX)"
chmod 700 "$TMP"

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

CHANRE="^(PJSIP/($EP|$TGT|$UAS|$TUAS)-|Local/$QUEUE@cc-t8-customer-)"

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
    ast "database get DEVICE/$TGT dial" 2>/dev/null | grep "Value: PJSIP/$TGT\$" >/dev/null &&
        ast "database del DEVICE/$TGT dial" >/dev/null
    sqlroot asterisk -e "DELETE FROM devices WHERE id = '$EP' AND description = 'zz_t8_device'"
    sqlcc "SET @qce = (SELECT GROUP_CONCAT(id) FROM queue_call_entry WHERE script = 'zz_t8_seed');
        SET @agt = (SELECT GROUP_CONCAT(id) FROM agent WHERE name = 'zz_t8_agent');
        DELETE FROM current_call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce) OR FIND_IN_SET(id_agent, @agt);
        DELETE FROM call_progress_log WHERE id_call_incoming IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce))
            OR FIND_IN_SET(id_agent, @agt);
        DELETE FROM call_recording WHERE id_call_incoming IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce));
        DELETE FROM form_data_recolected_entry WHERE id_call_entry IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce));
        DELETE FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce);
        DELETE FROM audit WHERE FIND_IN_SET(id_agent, @agt);
        DELETE FROM agent WHERE name = 'zz_t8_agent';
        DELETE FROM queue_call_entry WHERE script = 'zz_t8_seed';
        DELETE FROM eccp_authorized_clients WHERE username = 'zz_t8_eccp';"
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
trap 'exit 130' INT TERM

summary() {
    echo "== T8 summary: $npass passed, $nfail failed"
    if [ "$nfail" -eq 0 ]; then echo "PASS T8"; exit 0; fi
    echo "FAIL T8"; exit 1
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
missing=""
for ctx in cbxfer-consult cbxfer-consult-answered cbxfer-done atxfer-hold atxfer-bridge atxfer-rebridge; do
    ast "dialplan show $ctx" 2>&1 | grep "^\[ Context '$ctx'" >/dev/null || missing+=" $ctx"
done
if [ -z "$missing" ]; then
    pass "precondition: attended transfer contexts cbxfer-consult/-answered/-done, atxfer-hold/-bridge/-rebridge loaded"
else
    fail "precondition: attended transfer contexts missing in the dialplan:$missing"
    summary
fi
if ast "database get DEVICE/$TGT dial" 2>/dev/null | grep '^Value:' >/dev/null &&
   ! ast "database get DEVICE/$TGT dial" | grep "Value: PJSIP/$TGT\$" >/dev/null; then
    fail "precondition: astdb DEVICE/$TGT/dial already exists and is not a T8 leftover (pick another T8 target)"
    summary
fi
cleanup >/dev/null 2>&1   # leftovers of an interrupted run

NR0="$(systemctl show -p NRestarts --value "$UNIT")"
TS0="$(date '+%Y-%m-%d %H:%M:%S')"
LOG0=$(( $(nlines "$LOG") + 1 ))

# ---- Seed Asterisk ----------------------------------------------------------
printf '%s\n' "$MARK_BEGIN" \
    "[$EP]" 'type=aor' "contact=sip:$UAS@127.0.0.1:5060" 'max_contacts=1' \
    "[$EP]" 'type=endpoint' "aors=$EP" 'context=from-internal' "from_user=$UAS" \
    'disallow=all' 'allow=ulaw' 'direct_media=no' \
    "[$UAS]" 'type=endpoint' "context=$UAS" 'disallow=all' 'allow=ulaw' 'direct_media=no' \
    "[$TGT]" 'type=aor' "contact=sip:$TUAS@127.0.0.1:5060" 'max_contacts=1' \
    "[$TGT]" 'type=endpoint' "aors=$TGT" 'context=from-internal' "from_user=$TUAS" \
    'disallow=all' 'allow=ulaw' 'direct_media=no' \
    "[$TUAS]" 'type=endpoint' "context=$TUAS" 'disallow=all' 'allow=ulaw' 'direct_media=no' \
    "$MARK_END" >> "$PJSIP_CONF"
printf '%s\n' "$MARK_BEGIN" "[$QUEUE]" 'strategy=ringall' 'timeout=15' 'retry=2' 'ringinuse=no' \
    "$MARK_END" >> "$QUEUES_CONF"
printf '%s\n' "$MARK_BEGIN" \
    '[cc-t8-customer]' \
    "exten => $QUEUE,1,Answer()" \
    " same => n,Set(CALLERID(all)=\"zz_t8 customer\" <$CALLERID>)" \
    " same => n,Queue($QUEUE,,,,60)" \
    ' same => n,Hangup()' \
    "[$UAS]" \
    "exten => $UAS,1,Answer()" \
    ' same => n,Wait(150)' \
    ' same => n,Hangup()' \
    "[$TUAS]" \
    "exten => $TUAS,1,Answer()" \
    ' same => n,Wait(150)' \
    ' same => n,Hangup()' \
    "$MARK_END" >> "$EXT_CONF"
ast 'module reload res_pjsip.so' >/dev/null
ast 'module reload app_queue.so' >/dev/null
ast 'dialplan reload' >/dev/null
ast "database put QPENALTY/$QUEUE/agents P$EP 0" >/dev/null
ast "database put DEVICE/$TGT dial PJSIP/$TGT" >/dev/null
missing=""
for i in $(seq 1 20); do
    missing=""
    ast "pjsip show endpoint $EP" | grep "$UAS@127.0.0.1" >/dev/null || missing+=" endpoint-$EP"
    ast "pjsip show endpoint $TGT" | grep "$TUAS@127.0.0.1" >/dev/null || missing+=" endpoint-$TGT"
    ast "pjsip show endpoint $UAS" | grep "Endpoint: *$UAS" >/dev/null || missing+=" endpoint-$UAS"
    ast "pjsip show endpoint $TUAS" | grep "Endpoint: *$TUAS" >/dev/null || missing+=" endpoint-$TUAS"
    ast "queue show $QUEUE" | grep "^$QUEUE has" >/dev/null || missing+=" queue-$QUEUE"
    ast "dialplan show $QUEUE@cc-t8-customer" | grep "Queue($QUEUE" >/dev/null || missing+=" dialplan"
    ast "dialplan show $TUAS@$TUAS" | grep "Wait(150)" >/dev/null || missing+=" dialplan-$TUAS"
    [ -z "$missing" ] && break
    # Right after a boot or a fresh install a reload can be dropped; retry it.
    [ $((i % 5)) -eq 0 ] && { ast 'module reload res_pjsip.so'; ast 'module reload app_queue.so'; ast 'dialplan reload'; } >/dev/null
    sleep 1
done
if [ -z "$missing" ]; then
    pass "seed: PJSIP endpoints $EP/$UAS/$TGT/$TUAS, queue $QUEUE, dialplan cc-t8-customer/$UAS/$TUAS, astdb DEVICE/$TGT/dial loaded"
else
    fail "seed: not loaded in Asterisk after 20 s:$missing"
    summary
fi

# ---- Seed DB ----------------------------------------------------------------
ECCP_PASS="$(head -c 32 /dev/urandom | md5sum | cut -d' ' -f1)"
export ECCP_PASS
if sqlroot asterisk -e "INSERT INTO devices (id, tech, dial, devicetype, user, description)
            VALUES ('$EP', 'pjsip', 'PJSIP/$EP', 'fixed', '$EP', 'zz_t8_device')" &&
   sqlcc "INSERT INTO agent (type, number, name, password, estatus) VALUES ('PJSIP', '$EP', 'zz_t8_agent', 'x', 'A');
        INSERT INTO queue_call_entry (queue, estatus, script) VALUES ('$QUEUE', 'A', 'zz_t8_seed');
        INSERT INTO eccp_authorized_clients (username, md5_password) VALUES ('zz_t8_eccp', '$ECCP_PASS');"; then
    AGENT_ID=$(sqlcc "SELECT id FROM agent WHERE name = 'zz_t8_agent'")
    QCE_ID=$(sqlcc "SELECT id FROM queue_call_entry WHERE script = 'zz_t8_seed'")
    pass "seed: agent PJSIP/$EP (id $AGENT_ID), queue_call_entry $QUEUE (id $QCE_ID), ECCP client"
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

# ---- ECCP session: inbound call, attended transfer -----------------------------
cat > "$TMP/t8.php" <<'PHP'
<?php
require_once $argv[1];
list(, , $ep, $tgt, $queue, $agentId, $talkSecs, $ccCnf) = $argv;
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
// Channels as Name => state/app/BridgeID (core show channels concise, field 13).
function channels() {
    $r = array();
    foreach (explode("\n", ast('core show channels concise')) as $l) {
        $f = explode('!', $l);
        if (count($f) >= 13) $r[$f[0]] = array('state' => $f[4], 'bridge' => $f[12], 'app' => $f[5]);
    }
    return $r;
}
// Up channels named "$prefix-*" that share the bridge of $chan.
function bridgedWith($chan, $prefix) {
    $c = channels();
    $r = array();
    if (!isset($c[$chan]) || $c[$chan]['bridge'] === '') return $r;
    foreach ($c as $n => $v)
        if (strpos($n, "$prefix-") === 0 && $v['bridge'] === $c[$chan]['bridge'] && $v['state'] === 'Up') $r[] = $n;
    return $r;
}
function chansLike($prefix) {
    return array_values(array_filter(array_keys(channels()), function ($n) use ($prefix) { return strpos($n, "$prefix-") === 0; }));
}
function consultation($s) {
    if (isset($s->consultation)) return (string)$s->consultation;
    if (isset($s->agents->agent->consultation)) return (string)$s->agents->agent->consultation;
    return '';
}

$x = new ECCP();
$cr = $x->connect('localhost', 'zz_t8_eccp', getenv('ECCP_PASS'));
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

// ---- Inbound call
$tCall = microtime(TRUE);
ast("channel originate Local/$queue@cc-t8-customer application Wait 120");
$info = NULL;
until(20, function () use ($x, $agent, &$info) { $s = $x->getagentstatus($agent); if ((string)$s->status === 'oncall') { $info = $s; return TRUE; } return FALSE; });
out(!is_null($info), "call: getagentstatus $agent oncall after the inbound call".(is_null($info) ? '' : ': '.flat($info)));
if (is_null($info)) { $x->logoutagent(); $x->disconnect(); exit(1); }
$cust = isset($info->remote_channel) ? (string)$info->remote_channel : '';
$agentChans = array();
until(10, function () use ($cust, $ep, &$agentChans) { $agentChans = bridgedWith($cust, "PJSIP/$ep"); return count($agentChans) > 0; });
out(preg_match("#^Local/$queue@cc-t8-customer-#", $cust) && count($agentChans) > 0,
    "call: customer $cust bridged to agent channel ".(count($agentChans) ? implode(',', $agentChans) : 'none'));
sleep(2);

// ---- Attended transfer: consultation
$r = $x->atxfercall($tgt);
out(!isset($r->failure) && isset($r->success), "atxfer: atxfercall $tgt: ".flat($r));
$cs = '';
until(15, function () use ($x, $agent, &$cs) { $cs = consultation($x->getagentstatus($agent)); return $cs === 'answered'; });
out($cs === 'answered', "atxfer: getagentstatus $agent consultation answered by the target (got '$cs')");
$c = channels();
$tgtChans = chansLike("PJSIP/$tgt");
$withAgent = bridgedWith($cust, "PJSIP/$ep");
out(isset($c[$cust]) && $c[$cust]['app'] === 'MusicOnHold' && count($withAgent) === 0 && count($tgtChans) === 1,
    "atxfer: customer $cust on MusicOnHold (app ".(isset($c[$cust]) ? $c[$cust]['app'] : 'gone')
    ."), not bridged to the agent, target channel ".(count($tgtChans) ? implode(',', $tgtChans) : 'none'));
$tx = sql("SELECT IFNULL(transfer, 'NULL') FROM call_entry WHERE id_queue_call_entry = (SELECT id FROM queue_call_entry WHERE script = 'zz_t8_seed')");
out($tx === $tgt, "atxfer: call_entry.transfer = $tgt (got '$tx')");
sleep(2);

// ---- Complete the transfer (hangup while the consultation is answered)
$r = $x->hangup();
out(!isset($r->failure) && isset($r->success), "complete: hangup during the answered consultation: ".flat($r));
$withTgt = array(); $agentLeft = array();
until(15, function () use ($cust, $tgt, $ep, &$withTgt, &$agentLeft) {
    $withTgt = bridgedWith($cust, "PJSIP/$tgt");
    $agentLeft = chansLike("PJSIP/$ep");
    return count($withTgt) === 1 && count($agentLeft) === 0;
});
out(count($withTgt) === 1, "complete: core show channels: customer $cust bridged to transfer target ".(count($withTgt) ? implode(',', $withTgt) : 'none'));
out(count($agentLeft) === 0, "complete: agent leg gone, no PJSIP/$ep channel left (got: ".(count($agentLeft) ? implode(',', $agentLeft) : 'none').")");
if (count($withTgt)) {
    $c = channels();
    $bi = ast('bridge show '.$c[$cust]['bridge']);
    out(strpos($bi, $cust) !== FALSE && strpos($bi, $withTgt[0]) !== FALSE && strpos($bi, "PJSIP/$ep-") === FALSE,
        "complete: bridge show {$c[$cust]['bridge']} has the customer and the target only");
}
$s = NULL;
until(15, function () use ($x, $agent, &$s) { $s = $x->getagentstatus($agent); return (string)$s->status === 'online' && consultation($s) === 'none'; });
out((string)$s->status === 'online' && consultation($s) === 'none',
    "complete: getagentstatus $agent online, consultation none (got status '".$s->status."', consultation '".consultation($s)."')");
$m = '';
until(10, function () use ($queue, $ep, &$m) { $m = member($queue, $ep); return stripos($m, '(Not in use)') !== FALSE; });
out(stripos($m, '(Not in use)') !== FALSE && stripos($m, 'paused') === FALSE,
    "complete: queue show $queue member PJSIP/$ep Not in use, not paused: ".($m === '' ? 'none' : $m));
$n = sql("SELECT COUNT(*) FROM current_call_entry WHERE id_agent = $agentId");
out($n === '0', "complete: no current_call_entry row left for the agent (got '$n')");

// ---- The customer talks to the target, then hangs up.
sleep((int)$talkSecs);
ast("channel request hangup $cust");
$tLeft = array();
until(10, function () use ($tgt, $cust, &$tLeft) { $tLeft = array_merge(chansLike("PJSIP/$tgt"), array_keys(array_intersect_key(channels(), array($cust => 1)))); return count($tLeft) === 0; });
out(count($tLeft) === 0, "hangup: customer and target channels gone (got: ".(count($tLeft) ? implode(',', $tLeft) : 'none').")");
$elapsed = (int)ceil(microtime(TRUE) - $tCall);
$status = '';
until(10, function () use ($x, $agent, &$status) { $status = (string)$x->getagentstatus($agent)->status; return $status === 'online'; });
out($status === 'online', "hangup: getagentstatus $agent still online (got '$status')");

$r = $x->logoutagent();
until(20, function () use ($x, $agent, &$status) { $status = (string)$x->getagentstatus($agent)->status; return $status === 'offline'; });
out(!isset($r->failure) && $status === 'offline', "logout: logoutagent, getagentstatus $agent offline (got '$status')");
$x->disconnect();
echo "ELAPSED $elapsed\n";
exit($fail == 0 ? 0 : 1);
PHP
php8.4 -d error_reporting=E_ALL -d display_errors=1 "$TMP/t8.php" \
    "$ECCP_LIB" "$EP" "$TGT" "$QUEUE" "$AGENT_ID" "$TALK_SECS" "$CC_CNF" \
    > "$TMP/eccp.out" 2>&1
grep -E '^(PASS|FAIL) ' "$TMP/eccp.out"
npass=$(( npass + $(grep -c '^PASS ' "$TMP/eccp.out") ))
nfail=$(( nfail + $(grep -c '^FAIL ' "$TMP/eccp.out") ))
if grep -vE '^(PASS|FAIL|ELAPSED) ' "$TMP/eccp.out" | grep -qE "$PATTERN"; then
    fail "eccp: PHP error lines in the ECCP client output:"
    grep -vE '^(PASS|FAIL|ELAPSED) ' "$TMP/eccp.out" | grep -E "$PATTERN" | head -n 10 | sed 's/^/     | /'
fi
read -r _ ELAPSED <<<"$(grep '^ELAPSED ' "$TMP/eccp.out")"
ELAPSED=${ELAPSED:-0}

# ---- Accounting: the call is accounted once -------------------------------------
sleep 3
ROW=$(sqlcc "SELECT ce.id, IFNULL(ce.id_agent, 'NULL'), ce.callerid, IFNULL(ce.duration, 'NULL'), IFNULL(ce.status, 'NULL'),
        IFNULL(ce.transfer, 'NULL')
    FROM call_entry ce WHERE ce.id_queue_call_entry = '$QCE_ID' ORDER BY ce.id")
echo "     | call_entry (id, id_agent, callerid, duration, status, transfer):"
printf '%s\n' "${ROW:-none}" | sed 's/^/     | /'
NROWS=$(printf '%s' "$ROW" | grep -c .)
IFS=$'\t' read -r CE_ID CE_AGENT CE_CID CE_DUR CE_STATUS CE_XFER <<<"$(printf '%s\n' "$ROW" | head -n 1)"
if [ "$NROWS" -eq 1 ] && [ "${CE_AGENT:-}" = "$AGENT_ID" ] && [ "${CE_CID:-}" = "$CALLERID" ] &&
    [ "${CE_STATUS:-}" = terminada ] && [[ "${CE_DUR:-}" =~ ^[0-9]+$ ]] && [ "$CE_DUR" -gt 0 ] &&
    [ "$CE_DUR" -le $(( ELAPSED + 5 )) ]; then
    pass "call_entry: exactly one row (id $CE_ID) for the transferred call: agent $AGENT_ID, callerid $CALLERID, status terminada, duration $CE_DUR s (> 0, <= call lifetime $ELAPSED s + 5)"
else
    fail "call_entry: $NROWS row(s) for queue_call_entry $QCE_ID (expected one: agent $AGENT_ID, terminada, 0 < duration <= $ELAPSED + 5 s)"
fi
[ "${CE_XFER:-}" = "$TGT" ] && pass "call_entry: transfer = $TGT recorded on the call" ||
    fail "call_entry: transfer = '${CE_XFER:-none}' (expected $TGT)"
n=$(sqlcc "SELECT COUNT(*) FROM current_call_entry WHERE id_queue_call_entry = '$QCE_ID' OR id_agent = '$AGENT_ID'")
[ "$n" = 0 ] && pass "current_call_entry: no row left for the finished call or the agent" ||
    fail "current_call_entry: $n row(s) left after the call ended"
PLOG=$(sqlcc "SELECT new_status, IFNULL(id_agent, 'NULL') FROM call_progress_log WHERE id_call_incoming = '${CE_ID:-0}' ORDER BY id")
echo "     | call_progress_log (new_status, id_agent): $(printf '%s' "${PLOG:-none}" | tr '\t\n' ' ;')"
n=$(printf '%s\n' "$PLOG" | grep -c "^Transfer	")
[ "$n" -eq 1 ] && pass "call_progress_log: exactly one Transfer row for call_entry ${CE_ID:-none}" ||
    fail "call_progress_log: $n Transfer row(s) for call_entry ${CE_ID:-none} (expected 1)"
n=$(sqlcc "SELECT COUNT(*) FROM audit WHERE id_agent = '$AGENT_ID' AND datetime_end IS NULL")
[ "$n" = 0 ] && pass "audit: no open audit row left after logout" ||
    fail "audit: $n open audit row(s) left for agent $AGENT_ID after logout"

# ---- Cleanup and leftovers ------------------------------------------------------
cleanup >/dev/null 2>&1
systemctl restart "$UNIT"
CLEANED=1
wait_active
left=$(sqlcc "SELECT
    (SELECT COUNT(*) FROM agent WHERE name = 'zz_t8_agent') +
    (SELECT COUNT(*) FROM queue_call_entry WHERE script = 'zz_t8_seed') +
    (SELECT COUNT(*) FROM eccp_authorized_clients WHERE username = 'zz_t8_eccp')")
left=$(( left + $(sqlroot asterisk -e "SELECT COUNT(*) FROM devices WHERE description = 'zz_t8_device'") ))
[ "$left" -eq 0 ] && pass "cleanup: no zz_t8 row left in call_center or asterisk.devices" ||
    fail "cleanup: $left seeded row(s) left in the DB"
aleft=""
grep -qF "$MARK_BEGIN" "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF" && aleft+=" config-markers"
ast "queue show $QUEUE" | grep "^$QUEUE has" >/dev/null && aleft+=" queue-$QUEUE"
for e in "$EP" "$TGT" "$UAS" "$TUAS"; do
    ast "pjsip show endpoint $e" 2>&1 | grep "Endpoint: *$e" >/dev/null && aleft+=" endpoint-$e"
done
ast "database show QPENALTY/$QUEUE" | grep "P$EP" >/dev/null && aleft+=" astdb-qpenalty"
ast "database show DEVICE/$TGT" | grep "PJSIP/$TGT" >/dev/null && aleft+=" astdb-device"
ast 'dialplan show cc-t8-customer' 2>&1 | grep "Queue($QUEUE" >/dev/null && aleft+=" dialplan"
ast "dialplan show $TUAS" 2>&1 | grep "Wait(150)" >/dev/null && aleft+=" dialplan-$TUAS"
ast 'core show channels concise' | grep -E "$CHANRE" >/dev/null && aleft+=" channels"
[ -z "$aleft" ] && pass "cleanup: no queue, endpoint, astdb key, dialplan or channel left" ||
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
summary
