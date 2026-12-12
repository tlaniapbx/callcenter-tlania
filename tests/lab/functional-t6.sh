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

# Phase 9 functional test T6: scheduled callback (llamada_agendada). A calls
# row of an outgoing campaign carries a time window and the agent that must
# handle it (calls.agent). At the start of the window the dialer reserves
# (pauses) that agent, originates the number through its default "by dial
# plan" trunk Local/$OUTNUM$@from-internal into the context llamada_agendada
# with the agent number as extension, and llamada_agendada dials the agent's
# own channel (AGENTCHANNEL). A second logged-in agent of the same campaign
# queue must not get the call. No real line is used: the number is a fake
# extension that only exists in a temporary dialplan context of this VM.
#
# Runs as root ON the Tlania VM (VM 206); from the operator machine:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/functional-t6.sh"
#
# Setup (temporary, removed before the run and on exit, so a re-run is
# idempotent; every seeded name starts with zz_t6_ or cc-t6-):
#   - PJSIP endpoints 9908 (the scheduled agent) and 9909 (the other agent)
#     whose static contacts point back to Asterisk itself
#     (sip:cc-t6-uas@127.0.0.1:5060, from_user cc-t6-uas) and endpoint
#     cc-t6-uas whose context answers, talks T6_TALK seconds and hangs up:
#     the agents answer like softphones with auto-answer;
#   - Asterisk queue 9894 (queues_custom.conf) with both agents as dynamic
#     members (astdb QPENALTY/9894/agents/P9908 and P9909), dialplan context
#     cc-t6-campaign (exten 9894 runs Queue(9894), the campaign context) and,
#     in from-internal-additional-custom, the fake number 4449601 that answers
#     and waits (the customer called back);
#   - asterisk.devices rows 9908/9909, call_center agents PJSIP/9908 and
#     PJSIP/9909, a temporary ECCP client (random password, never printed),
#     the outgoing campaign zz_t6_out (trunk NULL, context cc-t6-campaign,
#     queue 9894, retries 1) and ONE calls row: phone 4449601, scheduled 1,
#     agent PJSIP/9908, today, time window [due, due + 240 s] where due is
#     T6_LEAD seconds after the row is created. The campaign has no other
#     number, so nothing reaches the queue and only the scheduled path dials.
# Database credentials are read at runtime: root from /etc/tlania.conf
# (mysqlrootpwd, for the asterisk DB) and the dialer user from
# /etc/tlania/dialer/db.conf (for call_center); the AMI admin password
# (amiadminpwd in /etc/tlania.conf) is read by the AMI listener itself. They
# are kept only in mode-600 files of a private temporary directory, never
# printed.
#
# Flow: seed, restart tlania-dialer, start an AMI event listener
# (Events: call), ECCP loginagent PJSIP/9908 and PJSIP/9909, set the campaign
# active, wait for the due time and for the callback to end (or T6_TIMEOUT
# seconds after the due time), logout; then the AMI events, the calls row,
# the agents' ECCP status and the logs are checked, and the seeded data is
# removed and verified gone.
#
# Environment: T6_UNIT (default tlania-dialer), T6_TALK (seconds the agent
# talks before hanging up, default 15), T6_LEAD (seconds from the row
# creation to the due time, default 90; it covers the dialer restart and the
# logins and must exceed the 30 s reservation window), T6_TIMEOUT (seconds
# to wait after the due time, default 150).
# Prints one PASS/FAIL line per check and a summary; exit 0 only when every
# check passes.
set -uo pipefail

UNIT=${T6_UNIT:-tlania-dialer}
TALK=${T6_TALK:-15}
LEAD=${T6_LEAD:-90}
TIMEOUT=${T6_TIMEOUT:-150}
LOG=/opt/tlania/dialer/dialerd.log
ECCP_LIB=/var/www/html/modules/agent_console/libs/ECCP.class.php
PJSIP_CONF=/etc/asterisk/pjsip_custom.conf
QUEUES_CONF=/etc/asterisk/queues_custom.conf
EXT_CONF=/etc/asterisk/extensions_custom.conf
EPA=9908        # the agent the callback is scheduled for
EPB=9909        # the other logged-in agent, must not get the call
UAS=cc-t6-uas
QUEUE=9894
CTX=cc-t6-campaign
NUM=4449601
RETRIES=1
WINDOW=240
CAMP=zz_t6_out
MARK_BEGIN='; BEGIN tests/lab/functional-t6.sh (temporary, removed on exit)'
MARK_END='; END tests/lab/functional-t6.sh'
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Fatal error|TypeError|Uncaught'

for v in TALK LEAD TIMEOUT; do
    case "${!v}" in ''|*[!0-9]*) echo "T6_$v must be a number of seconds" >&2; exit 2 ;; esac
done
[ "$TALK" -ge 5 ] && [ "$TALK" -le 50 ] || { echo "T6_TALK must be between 5 and 50" >&2; exit 2; }
[ "$LEAD" -ge 60 ] && [ "$LEAD" -le 600 ] || { echo "T6_LEAD must be between 60 and 600" >&2; exit 2; }
case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T6_UNIT" >&2; exit 2 ;; esac
[ "$(id -u)" -eq 0 ] || { echo "FAIL run as root on the Tlania VM (tests/lab/lab.sh exec ...)"; exit 1; }

npass=0
nfail=0
pass() { echo "PASS $*"; npass=$((npass + 1)); }
fail() { echo "FAIL $*"; nfail=$((nfail + 1)); }
ast() { asterisk -rx "$1"; }
nlines() { if [ -r "$1" ]; then wc -l < "$1"; else echo 0; fi; }
# The dialer compares calls.date_*/time_* with PHP date(); use the same clock.
phpdate() { php8.4 -r 'echo date($argv[1], time() + (int)$argv[2]);' "$1" "${2:-0}"; }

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

CHANRE="^(PJSIP/($EPA|$EPB|$UAS)-|Local/$NUM@from-internal-|Local/$QUEUE@$CTX-)"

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
    ast "database del QPENALTY/$QUEUE/agents P$EPA" >/dev/null
    ast "database del QPENALTY/$QUEUE/agents P$EPB" >/dev/null
    sqlroot asterisk -e "DELETE FROM devices WHERE id IN ('$EPA', '$EPB') AND description = 'zz_t6_device'"
    sqlcc "SET @camp = (SELECT GROUP_CONCAT(id) FROM campaign WHERE name = '$CAMP');
        SET @agt = (SELECT GROUP_CONCAT(id) FROM agent WHERE name LIKE 'zz\\_t6\\_agent%');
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
        DELETE FROM agent WHERE name LIKE 'zz\\_t6\\_agent%';
        DELETE FROM eccp_authorized_clients WHERE username = 'zz_t6_eccp';"
}

# dialer.debug makes the dialer log the "generating call" block of every
# originate (key, agent, destination, dial string); it is switched on for the
# run and put back as it was. A row left marked zz_t6 by an interrupted run
# counts as "no row".
DBG_SAVED=""
debug_on() {
    DBG_SAVED=$(sqlcc "SELECT IF(IFNULL(config_blob, '') = 'zz_t6', '-', config_value) FROM valor_config WHERE config_key = 'dialer.debug'")
    [ -n "$DBG_SAVED" ] || DBG_SAVED=-
    sqlcc "INSERT INTO valor_config (config_key, config_value, config_blob) VALUES ('dialer.debug', '1', 'zz_t6')
        ON DUPLICATE KEY UPDATE config_value = '1', config_blob = 'zz_t6'"
}
debug_restore() {
    [ -n "$DBG_SAVED" ] || return 0
    if [ "$DBG_SAVED" = - ]; then
        sqlcc "DELETE FROM valor_config WHERE config_key = 'dialer.debug' AND config_blob = 'zz_t6'"
    else
        sqlcc "UPDATE valor_config SET config_value = '$DBG_SAVED', config_blob = NULL WHERE config_key = 'dialer.debug'"
    fi
    DBG_SAVED=""
}

wait_active() {
    for _ in $(seq 1 30); do [ "$(systemctl is-active "$UNIT")" = active ] && break; sleep 1; done
}

stop_helpers() {
    touch "$TMP/stop"
    for p in $ECCP_PID $AMI_PID; do
        for _ in $(seq 1 60); do kill -0 "$p" 2>/dev/null || break; sleep 0.5; done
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
        debug_restore >/dev/null 2>&1
        systemctl restart "$UNIT"
    fi
    rm -rf "$TMP"
}
trap on_exit EXIT

summary() {
    echo "== T6 summary: $npass passed, $nfail failed"
    if [ "$nfail" -eq 0 ]; then echo "PASS T6"; exit 0; fi
    echo "FAIL T6"; exit 1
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
# The window is a same-day time range: it must not cross midnight.
SECS_LEFT=$(( 86400 - 10#$(phpdate H) * 3600 - 10#$(phpdate i) * 60 - 10#$(phpdate s) ))
if [ "$SECS_LEFT" -gt $((LEAD + WINDOW + TIMEOUT + 120)) ]; then
    pass "precondition: the scheduled window fits in today ($SECS_LEFT s to midnight, PHP timezone $(php8.4 -r 'echo date_default_timezone_get();'))"
else
    fail "precondition: only $SECS_LEFT s to midnight, the scheduled window would cross the day; run it later"
    summary
fi
cleanup >/dev/null 2>&1   # leftovers of an interrupted run

NR0="$(systemctl show -p NRestarts --value "$UNIT")"
TS0="$(date '+%Y-%m-%d %H:%M:%S')"
LOG0=$(( $(nlines "$LOG") + 1 ))

# ---- Seed Asterisk ----------------------------------------------------------
printf '%s\n' "$MARK_BEGIN" \
    "[$EPA]" 'type=aor' "contact=sip:$UAS@127.0.0.1:5060" 'max_contacts=1' \
    "[$EPA]" 'type=endpoint' "aors=$EPA" 'context=from-internal' "from_user=$UAS" \
    'disallow=all' 'allow=ulaw' 'direct_media=no' \
    "[$EPB]" 'type=aor' "contact=sip:$UAS@127.0.0.1:5060" 'max_contacts=1' \
    "[$EPB]" 'type=endpoint' "aors=$EPB" 'context=from-internal' "from_user=$UAS" \
    'disallow=all' 'allow=ulaw' 'direct_media=no' \
    "[$UAS]" 'type=endpoint' "context=$UAS" 'disallow=all' 'allow=ulaw' 'direct_media=no' \
    "$MARK_END" >> "$PJSIP_CONF"
printf '%s\n' "$MARK_BEGIN" "[$QUEUE]" 'strategy=ringall' 'timeout=15' 'retry=2' 'ringinuse=no' \
    "$MARK_END" >> "$QUEUES_CONF"
# from-internal-additional-custom is declared (empty) in
# extensions_additional.conf; declaring it again here appends to it.
printf '%s\n' "$MARK_BEGIN" \
    '[from-internal-additional-custom]' \
    "exten => $NUM,1,Answer()" \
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
ast "database put QPENALTY/$QUEUE/agents P$EPA 0" >/dev/null
ast "database put QPENALTY/$QUEUE/agents P$EPB 0" >/dev/null
missing=""
for i in $(seq 1 20); do
    missing=""
    for ep in "$EPA" "$EPB"; do
        grep -q "$UAS@127.0.0.1" <<<"$(ast "pjsip show endpoint $ep" 2>&1)" || missing+=" endpoint-$ep"
    done
    grep -q "Endpoint: *$UAS" <<<"$(ast "pjsip show endpoint $UAS" 2>&1)" || missing+=" endpoint-$UAS"
    grep -q "^$QUEUE has" <<<"$(ast "queue show $QUEUE" 2>&1)" || missing+=" queue-$QUEUE"
    grep -q "Queue($QUEUE" <<<"$(ast "dialplan show $QUEUE@$CTX" 2>&1)" || missing+=" dialplan-$CTX"
    grep -q "Included context 'from-internal-additional-custom'" <<<"$(ast "dialplan show $NUM@from-internal" 2>&1)" ||
        missing+=" $NUM@from-internal"
    grep -q "Dial(\${AGENTCHANNEL}" <<<"$(ast "dialplan show $EPA@llamada_agendada" 2>&1)" ||
        missing+=" $EPA@llamada_agendada"
    [ -z "$missing" ] && break
    # Right after a boot or a fresh install a reload can be dropped; retry it.
    [ $((i % 5)) -eq 0 ] && { ast 'module reload res_pjsip.so'; ast 'module reload app_queue.so'; ast 'dialplan reload'; } >/dev/null
    sleep 1
done
if [ -z "$missing" ]; then
    pass "seed: PJSIP endpoints $EPA/$EPB/$UAS, queue $QUEUE, dialplan $CTX/$UAS, fake number $NUM@from-internal and the module context llamada_agendada loaded in Asterisk"
else
    fail "seed: not loaded in Asterisk after 20 s:$missing"
    summary
fi
first="$(ast "dialplan show $NUM@from-internal" | sed -n "s/^\[ Included context '\([^']*\)'.*/\1/p" | head -n 1)"
[ "$first" = from-internal-additional-custom ] &&
    pass "seed: $NUM@from-internal resolves first to from-internal-additional-custom (no feature code, no outbound route, no real line)" ||
    { fail "seed: fake number resolves first to '${first:-none}'"; summary; }

# ---- Seed DB ----------------------------------------------------------------
ECCP_PASS="$(head -c 32 /dev/urandom | md5sum | cut -d' ' -f1)"
export ECCP_PASS
TODAY="$(phpdate Y-m-d)"
DUE_EPOCH=$(( $(date +%s) + LEAD ))
DUE="$(php8.4 -r 'echo date("H:i:s", (int)$argv[1]);' "$DUE_EPOCH")"
DUE_END="$(php8.4 -r 'echo date("H:i:s", (int)$argv[1]);' "$((DUE_EPOCH + WINDOW))")"
if sqlroot asterisk -e "INSERT INTO devices (id, tech, dial, devicetype, user, description) VALUES
            ('$EPA', 'pjsip', 'PJSIP/$EPA', 'fixed', '$EPA', 'zz_t6_device'),
            ('$EPB', 'pjsip', 'PJSIP/$EPB', 'fixed', '$EPB', 'zz_t6_device')" &&
   sqlcc "INSERT INTO agent (type, number, name, password, estatus) VALUES
            ('PJSIP', '$EPA', 'zz_t6_agent_a', 'x', 'A'), ('PJSIP', '$EPB', 'zz_t6_agent_b', 'x', 'A');
        INSERT INTO campaign (name, datetime_init, datetime_end, daytime_init, daytime_end, retries, trunk,
                context, queue, max_canales, script, estatus)
            VALUES ('$CAMP', CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:59', $RETRIES, NULL,
                '$CTX', '$QUEUE', 2, 'T6 script', 'I');
        INSERT INTO calls (id_campaign, phone, retries, dnc, date_init, date_end, time_init, time_end, agent, scheduled)
            SELECT id, '$NUM', 0, 0, '$TODAY', '$TODAY', '$DUE', '$DUE_END', 'PJSIP/$EPA', 1
            FROM campaign WHERE name = '$CAMP';
        INSERT INTO eccp_authorized_clients (username, md5_password) VALUES ('zz_t6_eccp', '$ECCP_PASS');"; then
    AGENT_A=$(sqlcc "SELECT id FROM agent WHERE name = 'zz_t6_agent_a'")
    AGENT_B=$(sqlcc "SELECT id FROM agent WHERE name = 'zz_t6_agent_b'")
    CAMP_ID=$(sqlcc "SELECT id FROM campaign WHERE name = '$CAMP'")
    CALL_ID=$(sqlcc "SELECT id FROM calls WHERE id_campaign = '$CAMP_ID'")
    pass "seed: agents PJSIP/$EPA (id $AGENT_A) and PJSIP/$EPB (id $AGENT_B), outgoing campaign $CAMP (id $CAMP_ID, inactive, trunk NULL, retries $RETRIES), scheduled call id $CALL_ID for PJSIP/$EPA due $TODAY $DUE (window until $DUE_END), ECCP client"
else
    fail "seed: DB inserts failed"
    summary
fi

# Restart so the dialer loads the agents, their queue membership and the
# temporary dialer.debug = 1.
if debug_on; then
    pass "seed: dialer.debug set to 1 for the run (previous value '$DBG_SAVED' restored at the end; '-' = no row)"
else
    fail "seed: could not set dialer.debug"
fi
START_LINE=$(( $(nlines "$LOG") + 1 ))
systemctl restart "$UNIT"
for _ in $(seq 1 30); do
    tail -n +"$START_LINE" "$LOG" 2>/dev/null | grep -q 'ECCPProcess.*process started normally' && break
    sleep 2
done
sleep 5

# ---- AMI listener -------------------------------------------------------------
# Logs in as admin with the password of /etc/tlania.conf (read here, never
# printed) and writes the call events of the test channels to $TMP/ami.txt
# until $TMP/stop exists.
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
    } elseif (preg_match('/^Event: (OriginateResponse|Newchannel|Hangup|DialBegin|DialEnd|BridgeEnter|QueueCallerJoin|AgentConnect|AgentComplete)$/m', $block)
        && preg_match("#$re#", $block)) {
        fwrite($fh, $block."\n"); fflush($fh);
    }
    $block = '';
}
fclose($fh);
fclose($s);
PHP
php8.4 "$TMP/ami.php" "$TMP/ami.txt" "$TMP/stop" "$EPA|$EPB|$UAS|$NUM|$QUEUE@$CTX|llamada_agendada" > "$TMP/ami.err" 2>&1 &
AMI_PID=$!
for _ in $(seq 1 20); do grep -q '^LOGGED-IN' "$TMP/ami.txt" 2>/dev/null && break; sleep 0.5; done
grep -q '^LOGGED-IN' "$TMP/ami.txt" 2>/dev/null && pass "ami: event listener logged in (admin, Events: call)" ||
    fail "ami: event listener could not log in: $(head -c 200 "$TMP/ami.txt" 2>/dev/null)"

# ---- ECCP agent sessions --------------------------------------------------------
# Logs both agents in (one ECCP connection each), writes $TMP/online, records
# every call each agent gets while it waits for $TMP/stop, then logs out.
cat > "$TMP/t6.php" <<'PHP'
<?php
require_once $argv[1];
list(, , $epa, $epb, $queue, $campId, $callId, $num, $online, $stop) = $argv;
$fail = 0;
function out($ok, $msg) { global $fail; echo ($ok ? "PASS " : "FAIL ").$msg."\n"; if (!$ok) $fail++; }
function flat($x) { return trim(preg_replace('/\s+/', ' ', $x->asXML())); }
function ast($cmd) { return preg_replace("/\x1b\\[[0-9;]*m/", '', (string)shell_exec('asterisk -rx '.escapeshellarg($cmd).' 2>&1')); }
function member($queue, $ep) {
    return preg_match("#^\s+.*\bPJSIP/$ep\b.*$#m", ast("queue show $queue"), $m) ? trim($m[0]) : '';
}

$x = array();
foreach (array($epa, $epb) as $ep) {
    $agent = "PJSIP/$ep";
    $c = new ECCP();
    $cr = $c->connect('localhost', 'zz_t6_eccp', getenv('ECCP_PASS'));
    if (isset($cr->failure)) { out(FALSE, 'eccp: login failed: '.$cr->failure->message); exit(1); }
    $c->setAgentNumber($agent);
    $c->setAgentPass('');
    $r = $c->loginagent($ep);
    out(!isset($r->failure), "login: loginagent $agent extension $ep: ".flat($r));
    $status = '';
    for ($i = 0; $i < 20; $i++) { $status = (string)$c->getagentstatus($agent)->status; if ($status === 'online') break; sleep(1); }
    out($status === 'online', "login: getagentstatus $agent online (got '$status')");
    $m = '';
    for ($i = 0; $i < 20; $i++) { $m = member($queue, $ep); if ($m !== '') break; sleep(1); }
    out($m !== '' && stripos($m, 'Invalid') === FALSE && stripos($m, 'Unavailable') === FALSE,
        "login: queue show $queue lists member $agent available: ".($m === '' ? 'none' : $m));
    $x[$ep] = $c;
}
touch($online);

// Until the end of the callback: note each call an agent is put on, and
// whether the scheduled agent was paused (reserved) by the dialer.
$seen = array($epa => array(), $epb => array());
$paused = '';
while (!file_exists($stop)) {
    foreach ($x as $ep => $c) {
        $s = $c->getagentstatus("PJSIP/$ep");
        if ((string)$s->status === 'oncall') {
            $ci = isset($s->callinfo) ? $s->callinfo : $s;
            $k = (string)$ci->callid;
            if (!isset($seen[$ep][$k])) {
                $seen[$ep][$k] = $ci;
                echo "ONCALL PJSIP/$ep ".flat($s)."\n";
                echo "AGENTUP $ep ".(preg_match("#^PJSIP/$ep-[^!]*!.*!Up!#m", ast('core show channels concise')) ? 1 : 0)."\n";
            }
        }
    }
    if ($paused === '') {
        $m = member($queue, $epa);
        if (stripos($m, 'paused') !== FALSE) { $paused = $m; echo "RESERVED $m\n"; }
    }
    usleep(500000);
}
$ok = NULL;
foreach ($seen[$epa] as $ci)
    if ((string)$ci->calltype === 'outgoing' && (string)$ci->campaign_id === $campId && (string)$ci->callid === $callId
        && (string)$ci->callnumber === $num) $ok = $ci;
out(!is_null($ok), "callback: getagentstatus PJSIP/$epa was oncall with calltype=outgoing campaign_id=$campId callid=$callId callnumber=$num ("
    .count($seen[$epa])." call(s) seen)");
out(count($seen[$epb]) === 0, "callback: getagentstatus PJSIP/$epb (the other logged-in agent) never oncall ("
    .count($seen[$epb])." call(s) seen)");
out($paused !== '', "reserve: the dialer paused (reserved) PJSIP/$epa in queue $queue before the callback: ".($paused === '' ? 'never seen paused' : $paused));

$status = '';
for ($i = 0; $i < 30; $i++) { $status = (string)$x[$epa]->getagentstatus("PJSIP/$epa")->status; if ($status === 'online') break; sleep(1); }
out($status === 'online', "release: getagentstatus PJSIP/$epa online again after the callback (got '$status')");
$m = '';
for ($i = 0; $i < 30; $i++) { $m = member($queue, $epa); if ($m !== '' && stripos($m, 'paused') === FALSE) break; sleep(1); }
out($m !== '' && stripos($m, 'paused') === FALSE, "release: reservation removed, queue member PJSIP/$epa not paused: ".($m === '' ? 'none' : $m));
foreach ($x as $ep => $c) {
    $r = $c->logoutagent();
    for ($i = 0; $i < 20; $i++) { $status = (string)$c->getagentstatus("PJSIP/$ep")->status; if ($status === 'offline') break; sleep(1); }
    out(!isset($r->failure) && $status === 'offline', "logout: logoutagent, getagentstatus PJSIP/$ep offline (got '$status')");
    $c->disconnect();
}
exit($fail == 0 ? 0 : 1);
PHP
php8.4 -d error_reporting=E_ALL -d display_errors=1 "$TMP/t6.php" \
    "$ECCP_LIB" "$EPA" "$EPB" "$QUEUE" "$CAMP_ID" "$CALL_ID" "$NUM" "$TMP/online" "$TMP/stop" > "$TMP/eccp.out" 2>&1 &
ECCP_PID=$!
for _ in $(seq 1 60); do
    [ -e "$TMP/online" ] && break
    kill -0 "$ECCP_PID" 2>/dev/null || break
    sleep 1
done
if [ ! -e "$TMP/online" ]; then
    fail "login: the ECCP agent sessions did not get online"
    touch "$TMP/stop"; wait "$ECCP_PID" 2>/dev/null; ECCP_PID=""
    grep -E '^(PASS|FAIL) ' "$TMP/eccp.out"
    summary
fi

# ---- Activate the campaign and wait for the due time ----------------------------
sqlcc "UPDATE campaign SET estatus = 'A' WHERE id = '$CAMP_ID'"
LEFT=$(( DUE_EPOCH - $(date +%s) ))
if [ "$LEFT" -gt 30 ]; then
    pass "campaign: $CAMP (id $CAMP_ID) set active with both agents online, $LEFT s before the due time $DUE"
else
    fail "campaign: only $LEFT s left before the due time when the agents got online (raise T6_LEAD)"
fi
# Nothing may be dialed before the due time.
early=""
while [ "$(date +%s)" -lt $((DUE_EPOCH - 1)) ]; do
    s=$(sqlcc "SELECT IFNULL(status, 'NULL') FROM calls WHERE id = '$CALL_ID'")
    [ "$s" != NULL ] && [ -z "$early" ] && early="$s at $(date +%T)"
    sleep 1
done
[ -z "$early" ] && pass "schedule: call $CALL_ID still untouched (status NULL) up to the due time $DUE" ||
    fail "schedule: call $CALL_ID left status NULL before the due time ($early)"

ACTIVE='"Placing", "Ringing", "OnQueue", "OnHold"'
st=""
for _ in $(seq 1 "$TIMEOUT"); do
    st=$(sqlcc "SELECT IFNULL(status, 'NULL'), IF(end_time IS NULL, 0, 1) FROM calls WHERE id = '$CALL_ID'")
    case "$st" in
        "Success	1"|Failure*|NoAnswer*|Abandoned*|ShortCall*)
            grep -qE "$CHANRE" <<<"$(ast 'core show channels concise' 2>&1)" || break ;;
    esac
    sleep 1
done
ELAPSED=$(( $(date +%s) - DUE_EPOCH ))
echo "     | call $CALL_ID (status, ended) $ELAPSED s after the due time: $(tr '\t' ' ' <<<"${st:-none}")"
sleep 3
touch "$TMP/stop"
wait "$ECCP_PID" 2>/dev/null
ECCP_PID=""
wait "$AMI_PID" 2>/dev/null
AMI_PID=""

grep -E '^(PASS|FAIL) ' "$TMP/eccp.out"
npass=$(( npass + $(grep -c '^PASS ' "$TMP/eccp.out") ))
nfail=$(( nfail + $(grep -c '^FAIL ' "$TMP/eccp.out") ))
grep -E '^(ONCALL|RESERVED) ' "$TMP/eccp.out" | sed 's/^/     | /'
grep -q "^AGENTUP $EPA 1" "$TMP/eccp.out" &&
    pass "callback: agent channel PJSIP/$EPA-* Up while the agent was oncall (bridged to the customer)" ||
    fail "callback: agent channel PJSIP/$EPA-* never seen Up while oncall"
if grep -vE '^(PASS|FAIL|ONCALL|AGENTUP|RESERVED) ' "$TMP/eccp.out" | grep -qE "$PATTERN"; then
    fail "eccp: PHP error lines in the ECCP client output:"
    grep -E "$PATTERN" "$TMP/eccp.out" | head -n 10 | sed 's/^/     | /'
fi

# ---- AMI events ---------------------------------------------------------------------
# One block per OriginateResponse: "Response Channel Context Exten Reason".
awk 'BEGIN { RS = ""; FS = "\n" } /(^|\n)Event: OriginateResponse/ {
        r = ""; c = ""; x = ""; e = ""; why = "";
        for (i = 1; i <= NF; i++) {
            if ($i ~ /^Response: /) r = substr($i, 11);
            if ($i ~ /^Channel: /) c = substr($i, 10);
            if ($i ~ /^Context: /) x = substr($i, 10);
            if ($i ~ /^Exten: /) e = substr($i, 8);
            if ($i ~ /^Reason: /) why = substr($i, 9);
        }
        print r, c, x, e, why }' "$TMP/ami.txt" > "$TMP/orig.txt"
echo "     | AMI OriginateResponse (Response Channel Context Exten Reason):"
sed 's/^/     | /' "$TMP/orig.txt"
n=$(grep -cE "^Success Local/$NUM@from-internal-[^ ]* llamada_agendada $EPA " "$TMP/orig.txt")
[ "$n" -eq 1 ] && pass "ami: one OriginateResponse Success for Local/$NUM@from-internal into llamada_agendada exten $EPA (the scheduled agent)" ||
    fail "ami: $n OriginateResponse Success for Local/$NUM@from-internal into llamada_agendada,$EPA (expected 1)"
n=$(wc -l < "$TMP/orig.txt")
[ "$n" -eq 1 ] && pass "ami: exactly one originate in the whole run (no retry, no queue call)" ||
    fail "ami: $n OriginateResponse events (expected 1)"
if awk 'BEGIN { RS = "" } /Event: DialBegin/ && /DestChannel: PJSIP\/'"$EPA"'-/' "$TMP/ami.txt" | grep -q .; then
    pass "ami: DialBegin to the scheduled agent channel PJSIP/$EPA-* (Dial(\${AGENTCHANNEL}) of llamada_agendada)"
else
    fail "ami: no DialBegin to PJSIP/$EPA-*"
fi
if awk 'BEGIN { RS = "" } /Event: BridgeEnter/ && /Channel: PJSIP\/'"$EPA"'-/' "$TMP/ami.txt" | grep -q .; then
    pass "ami: BridgeEnter of the agent channel PJSIP/$EPA-*"
else
    fail "ami: no BridgeEnter event for PJSIP/$EPA-*"
fi
if grep -qE "^(Channel|DestChannel): PJSIP/$EPB-" "$TMP/ami.txt"; then
    fail "ami: a channel of the other agent PJSIP/$EPB was created:"
    grep -E "^(Channel|DestChannel): PJSIP/$EPB-" "$TMP/ami.txt" | sort -u | head -n 5 | sed 's/^/     | /'
else
    pass "ami: no channel of the other agent PJSIP/$EPB in the run ($(grep -c '^Event: ' "$TMP/ami.txt") events captured)"
fi

# ---- calls row ----------------------------------------------------------------------
ROW=$(sqlcc "SELECT IFNULL(status, 'NULL'), retries, IFNULL(id_agent, 'NULL'), IFNULL(agent, 'NULL'),
        IFNULL(duration, 'NULL'), IFNULL(UNIX_TIMESTAMP(datetime_originate), 'NULL'), IFNULL(start_time, 'NULL'),
        IFNULL(end_time, 'NULL'), IFNULL(uniqueid, 'NULL'), scheduled
    FROM calls WHERE id = '$CALL_ID'")
echo "     | calls $CALL_ID (status, retries, id_agent, agent, duration, originate epoch, start_time, end_time, uniqueid, scheduled):"
echo "     | ${ROW:-none}" | tr '\t' ' '
IFS=$'\t' read -r S R A AG D OE ST ET U SC <<<"$ROW"
[ "${S:-}" = Success ] && pass "calls: $CALL_ID status Success" || fail "calls: $CALL_ID status '${S:-}' (expected Success)"
[ "${A:-}" = "$AGENT_A" ] && pass "calls: $CALL_ID id_agent $AGENT_A (PJSIP/$EPA, not $AGENT_B)" ||
    fail "calls: $CALL_ID id_agent '${A:-}' (expected $AGENT_A)"
[ "${AG:-}" = "PJSIP/$EPA" ] && [ "${SC:-}" = 1 ] && pass "calls: $CALL_ID agent PJSIP/$EPA, scheduled 1 kept" ||
    fail "calls: $CALL_ID agent '${AG:-}' scheduled '${SC:-}' (expected PJSIP/$EPA, 1)"
[ "${R:-}" = 1 ] && pass "calls: $CALL_ID retries 1 (one attempt, campaign retries $RETRIES)" ||
    fail "calls: $CALL_ID retries '${R:-}' (expected 1)"
if [[ "${OE:-}" =~ ^[0-9]+$ ]] && [ "$OE" -ge $((DUE_EPOCH - 1)) ] && [ "$OE" -le $((DUE_EPOCH + 30)) ]; then
    pass "calls: $CALL_ID datetime_originate $((OE - DUE_EPOCH)) s after the due time $DUE (not early, within 30 s)"
else
    fail "calls: $CALL_ID datetime_originate epoch '${OE:-}' (expected between due-1 $((DUE_EPOCH - 1)) and due+30)"
fi
if [[ "${D:-}" =~ ^[0-9]+$ ]] && [ "$D" -ge $((TALK - 5)) ] && [ "$D" -le $((TALK + 10)) ]; then
    pass "calls: $CALL_ID duration $D s (agent talked about $TALK s)"
else
    fail "calls: $CALL_ID duration '${D:-}' (expected a number near $TALK)"
fi
[ "${ST:-NULL}" != NULL ] && [ "${ET:-NULL}" != NULL ] && [ "${U:-NULL}" != NULL ] &&
    pass "calls: $CALL_ID start_time $ST, end_time $ET, uniqueid $U" ||
    fail "calls: $CALL_ID start_time '${ST:-}', end_time '${ET:-}', uniqueid '${U:-}' (expected all set)"
n=$(sqlcc "SELECT COUNT(*) FROM current_calls WHERE id_call = '$CALL_ID'")
[ "$n" = 0 ] && pass "current_calls: no row left for the call" || fail "current_calls: $n row(s) left after the run"
PLS=$(sqlcc "SELECT IFNULL(GROUP_CONCAT(new_status ORDER BY id SEPARATOR ','), '')
    FROM call_progress_log WHERE id_call_outgoing = '$CALL_ID' AND id_agent IS NOT NULL")
PLAG=$(sqlcc "SELECT GROUP_CONCAT(DISTINCT id_agent) FROM call_progress_log WHERE id_call_outgoing = '$CALL_ID' AND id_agent IS NOT NULL")
[ -n "${PLS:-}" ] && [ "${PLS:-NULL}" != NULL ] && [ "$PLAG" = "$AGENT_A" ] &&
    pass "call_progress_log: entries with an agent ($PLS) all carry id_agent $AGENT_A" ||
    fail "call_progress_log: agent entries '${PLS:-none}' with id_agent '${PLAG:-none}' (expected only $AGENT_A)"

# ---- Dialer log of the run ----------------------------------------------------------
tail -n +"$LOG0" "$LOG" 2>/dev/null > "$TMP/dialerd.log"
# The "generating call" block of CampaignProcess::_ejecutarLlamadas (debug).
grep -A11 'generating call' "$TMP/dialerd.log" | awk -v k="-$CAMP_ID-$CALL_ID" '
    /generating call/ { blk = $0 "\n"; n = 0; next }
    { blk = blk $0 "\n"; n++ }
    n == 11 && index(blk, "Key/Clave") && index(blk, k "\n") { printf "%s", blk; exit }' > "$TMP/orig-log.txt"
if grep -qE "Key/Clave\.+ [0-9]+-$CAMP_ID-$CALL_ID\$" "$TMP/orig-log.txt" &&
   grep -qE "Agent/Agente\.+ PJSIP/$EPA\$" "$TMP/orig-log.txt" &&
   grep -qE "Destination/Destino\.+ $NUM\$" "$TMP/orig-log.txt" &&
   grep -qE "Dial string/Cadena de marcado\.+ Local/$NUM@from-internal\$" "$TMP/orig-log.txt"; then
    pass "dialerd: originate of the scheduled call logged (key <pid>-$CAMP_ID-$CALL_ID, agent PJSIP/$EPA, destination $NUM, dial string Local/$NUM@from-internal)"
    grep -E 'Key/Clave|Agent/Agente|Destination/Destino|Context Var|Dial string' "$TMP/orig-log.txt" | sed 's/^[[:space:]]*/     | /'
else
    fail "dialerd: no 'generating call' block for key <pid>-$CAMP_ID-$CALL_ID with agent PJSIP/$EPA and dial string Local/$NUM@from-internal"
    grep -A12 'generating call' "$TMP/dialerd.log" | head -n 26 | sed 's/^/     | /'
fi
n=$(grep -c "generating call" "$TMP/dialerd.log")
[ "$n" -eq 1 ] && pass "dialerd: exactly one 'generating call' in the run" ||
    fail "dialerd: $n 'generating call' blocks in the run (expected 1)"
grep -q "reservation released: no schedulable call left for agent PJSIP/$EPA\|has no more scheduled calls: PJSIP/$EPA" "$TMP/dialerd.log" &&
    pass "dialerd: logs the release of the PJSIP/$EPA reservation after the callback" ||
    echo "     | (no explicit reservation-release line for PJSIP/$EPA in dialerd.log; release checked through ECCP/queue above)"
if grep -E "PJSIP/$EPB\b" "$TMP/dialerd.log" | grep -qiE "agendad|scheduled|reserv"; then
    fail "dialerd: the other agent PJSIP/$EPB appears in scheduled/reservation lines:"
    grep -E "PJSIP/$EPB\b" "$TMP/dialerd.log" | grep -iE "agendad|scheduled|reserv" | head -n 5 | cut -c1-240 | sed 's/^/     | /'
else
    pass "dialerd: the other agent PJSIP/$EPB never appears in a scheduled-call or reservation line"
fi

# ---- Cleanup and leftovers ------------------------------------------------------------
cleanup >/dev/null 2>&1
debug_restore >/dev/null 2>&1
systemctl restart "$UNIT"
CLEANED=1
wait_active
left=$(sqlcc "SELECT
    (SELECT COUNT(*) FROM agent WHERE name LIKE 'zz\\_t6\\_agent%') +
    (SELECT COUNT(*) FROM campaign WHERE name = '$CAMP') +
    (SELECT COUNT(*) FROM calls WHERE id_campaign = '${CAMP_ID:-0}') +
    (SELECT COUNT(*) FROM call_progress_log WHERE id_campaign_outgoing = '${CAMP_ID:-0}') +
    (SELECT COUNT(*) FROM eccp_authorized_clients WHERE username = 'zz_t6_eccp')")
left=$(( left + $(sqlroot asterisk -e "SELECT COUNT(*) FROM devices WHERE description = 'zz_t6_device'") ))
left=$(( left + $(sqlcc "SELECT COUNT(*) FROM valor_config WHERE config_blob = 'zz_t6'") ))
[ "$left" -eq 0 ] && pass "cleanup: no zz_t6 row (agents, campaign, calls, progress log, ECCP client, devices, dialer.debug override) left in the DB" ||
    fail "cleanup: $left seeded row(s) left in the DB"
aleft=""
grep -qF "$MARK_BEGIN" "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF" && aleft+=" config-markers"
grep -q "^$QUEUE has" <<<"$(ast "queue show $QUEUE" 2>&1)" && aleft+=" queue-$QUEUE"
for ep in "$EPA" "$EPB" "$UAS"; do
    grep -q "Endpoint: *$ep" <<<"$(ast "pjsip show endpoint $ep" 2>&1)" && aleft+=" endpoint-$ep"
done
grep -qE "P($EPA|$EPB)" <<<"$(ast "database show QPENALTY/$QUEUE" 2>&1)" && aleft+=" astdb-keys"
grep -q "Queue($QUEUE" <<<"$(ast "dialplan show $CTX" 2>&1)" && aleft+=" dialplan-$CTX"
grep -q "from-internal-additional-custom" <<<"$(ast "dialplan show $NUM@from-internal" 2>&1)" && aleft+=" fake-number"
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
        pass "logs: no PHP Warning/Deprecated/Fatal/TypeError lines in $src since $TS0 ($(wc -l < "$f") lines)"
    else
        fail "logs: $n PHP error lines in $src since $TS0:"
        grep -E "$PATTERN" "$f" | sed -E 's/^[0-9-]+ [0-9:]+ PID= *[0-9]+ : //' | sort | uniq -c | sort -rn | head -n 10 | sed 's/^/     | /'
    fi
done
summary
