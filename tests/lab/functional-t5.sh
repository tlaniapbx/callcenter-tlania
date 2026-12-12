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

# Phase 9 functional test T5: outbound (predictive) campaign. The dialer
# originates the campaign numbers through its default "by dial plan" trunk
# Local/$OUTNUM$@from-internal, the answered call enters the campaign queue
# and is bridged to a logged-in PJSIP agent, the failed numbers are retried
# once, and the campaign ends with no pending number. No real line is used:
# the numbers are fake extensions that only exist in a temporary dialplan
# context of this VM (real-line coverage is T17 on VM 205).
#
# Runs as root ON the Tlania VM (VM 206); from the operator machine:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/functional-t5.sh"
#
# Setup (temporary, removed before the run and on exit, so a re-run is
# idempotent; every seeded name starts with zz_t5_ or cc-t5-):
#   - PJSIP endpoint 9907 (the agent phone) whose static contact points back
#     to Asterisk itself (sip:cc-t5-uas@127.0.0.1:5060, from_user cc-t5-uas)
#     and endpoint cc-t5-uas whose context answers, talks T5_TALK seconds and
#     hangs up: the agent answers like a softphone with auto-answer and is the
#     side that hangs up;
#   - Asterisk queue 9893 (queues_custom.conf), the astdb dynamic member key
#     QPENALTY/9893/agents/P9907, dialplan context cc-t5-campaign (exten 9893
#     runs Queue(9893), the campaign context) and, in
#     from-internal-additional-custom (included by from-internal, ahead of
#     the outbound routes), the fake numbers:
#       4449501 answers and waits (the customer that talks to the agent),
#       4449502 returns Busy, 4449503 returns Congestion;
#   - asterisk.devices row 9907, call_center agent PJSIP/9907, a temporary
#     ECCP client (random password, never printed) and the outgoing campaign
#     zz_t5_out (trunk NULL = Local/$OUTNUM$@from-internal, context
#     cc-t5-campaign, queue 9893, retries 2 = first attempt plus one retry,
#     max_canales 2) with the three numbers.
# Database credentials are read at runtime: root from /etc/tlania.conf
# (mysqlrootpwd, for the asterisk DB) and the dialer user from
# /etc/tlania/dialer/db.conf (for call_center); the AMI admin password
# (amiadminpwd in /etc/tlania.conf) is read by the AMI listener itself. They
# are kept only in mode-600 files of a private temporary directory, never
# printed.
#
# Flow: restart tlania-dialer, start an AMI event listener (Events: call),
# ECCP loginagent PJSIP/9907, set the campaign active, let the dialer run
# until the campaign is finished (estatus T) or T5_TIMEOUT expires, logout;
# then the AMI originate events, the calls rows, the campaign and the logs
# are checked, and the seeded data is removed and verified gone.
#
# Environment: T5_UNIT (default tlania-dialer), T5_TALK (seconds the agent
# talks before hanging up, default 15; it must exceed the dialer short-call
# threshold, 10 s by default), T5_TIMEOUT (seconds to wait for the campaign
# to finish, default 240).
# Prints one PASS/FAIL line per check and a summary; exit 0 only when every
# check passes.
set -uo pipefail

UNIT=${T5_UNIT:-tlania-dialer}
TALK=${T5_TALK:-15}
TIMEOUT=${T5_TIMEOUT:-240}
LOG=/opt/tlania/dialer/dialerd.log
ECCP_LIB=/var/www/html/modules/agent_console/libs/ECCP.class.php
PJSIP_CONF=/etc/asterisk/pjsip_custom.conf
QUEUES_CONF=/etc/asterisk/queues_custom.conf
EXT_CONF=/etc/asterisk/extensions_custom.conf
EP=9907
UAS=cc-t5-uas
QUEUE=9893
CTX=cc-t5-campaign
NUM_OK=4449501
NUM_BUSY=4449502
NUM_CONG=4449503
RETRIES=2
CAMP=zz_t5_out
MARK_BEGIN='; BEGIN tests/lab/functional-t5.sh (temporary, removed on exit)'
MARK_END='; END tests/lab/functional-t5.sh'
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Fatal error|TypeError|Uncaught'
# A chan_sip dial string (SIP/...) that is not PJSIP/...
SIPRE='(^|[^J])SIP/[0-9A-Za-z]'

case "$TALK" in ''|*[!0-9]*) echo "T5_TALK must be a number of seconds" >&2; exit 2 ;; esac
case "$TIMEOUT" in ''|*[!0-9]*) echo "T5_TIMEOUT must be a number of seconds" >&2; exit 2 ;; esac
[ "$TALK" -ge 11 ] && [ "$TALK" -le 50 ] || { echo "T5_TALK must be between 11 and 50" >&2; exit 2; }
case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T5_UNIT" >&2; exit 2 ;; esac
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

CHANRE="^(PJSIP/($EP|$UAS)-|Local/($NUM_OK|$NUM_BUSY|$NUM_CONG)@from-internal-|Local/$QUEUE@$CTX-)"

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
    sqlroot asterisk -e "DELETE FROM devices WHERE id = '$EP' AND description = 'zz_t5_device'"
    sqlcc "SET @camp = (SELECT GROUP_CONCAT(id) FROM campaign WHERE name = '$CAMP');
        SET @agt = (SELECT GROUP_CONCAT(id) FROM agent WHERE name = 'zz_t5_agent');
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
        DELETE FROM agent WHERE name = 'zz_t5_agent';
        DELETE FROM eccp_authorized_clients WHERE username = 'zz_t5_eccp';"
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
    echo "== T5 summary: $npass passed, $nfail failed"
    if [ "$nfail" -eq 0 ]; then echo "PASS T5"; exit 0; fi
    echo "FAIL T5"; exit 1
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
    "$MARK_END" >> "$PJSIP_CONF"
printf '%s\n' "$MARK_BEGIN" "[$QUEUE]" 'strategy=ringall' 'timeout=15' 'retry=2' 'ringinuse=no' \
    "$MARK_END" >> "$QUEUES_CONF"
# from-internal-additional-custom is declared (empty) in
# extensions_additional.conf; declaring it again here appends to it.
printf '%s\n' "$MARK_BEGIN" \
    '[from-internal-additional-custom]' \
    "exten => $NUM_OK,1,Answer()" \
    ' same => n,Wait(60)' \
    ' same => n,Hangup()' \
    "exten => $NUM_BUSY,1,Busy(5)" \
    "exten => $NUM_CONG,1,Congestion(5)" \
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
    for n in "$NUM_OK" "$NUM_BUSY" "$NUM_CONG"; do
        grep -q "Included context 'from-internal-additional-custom'" <<<"$(ast "dialplan show $n@from-internal" 2>&1)" ||
            missing+=" $n@from-internal"
    done
    [ -z "$missing" ] && break
    # Right after a boot or a fresh install a reload can be dropped; retry it.
    [ $((i % 5)) -eq 0 ] && { ast 'module reload res_pjsip.so'; ast 'module reload app_queue.so'; ast 'dialplan reload'; } >/dev/null
    sleep 1
done
if [ -z "$missing" ]; then
    pass "seed: PJSIP endpoints $EP/$UAS, queue $QUEUE, dialplan $CTX/$UAS and fake numbers $NUM_OK/$NUM_BUSY/$NUM_CONG@from-internal loaded in Asterisk"
else
    fail "seed: not loaded in Asterisk after 20 s:$missing"
    for n in "$NUM_OK" "$NUM_BUSY" "$NUM_CONG"; do
        echo "     | $n@from-internal matches: $(ast "dialplan show $n@from-internal" | grep -o "Included context '[^']*'" | tr '\n' ' ')"
    done
    summary
fi
# The numbers must stop in the temporary context (the first match), never in
# a feature code or an outbound route.
bad=""
for n in "$NUM_OK" "$NUM_BUSY" "$NUM_CONG"; do
    first="$(ast "dialplan show $n@from-internal" | sed -n "s/^\[ Included context '\([^']*\)'.*/\1/p" | head -n 1)"
    [ "$first" = from-internal-additional-custom ] || bad+=" $n->${first:-none}"
done
[ -z "$bad" ] &&
    pass "seed: $NUM_OK/$NUM_BUSY/$NUM_CONG@from-internal resolve first to from-internal-additional-custom (no feature code, no outbound route, no real line)" ||
    { fail "seed: fake numbers resolve first elsewhere:$bad"; summary; }

# ---- Seed DB ----------------------------------------------------------------
ECCP_PASS="$(head -c 32 /dev/urandom | md5sum | cut -d' ' -f1)"
export ECCP_PASS
if sqlroot asterisk -e "INSERT INTO devices (id, tech, dial, devicetype, user, description)
        VALUES ('$EP', 'pjsip', 'PJSIP/$EP', 'fixed', '$EP', 'zz_t5_device')" &&
   sqlcc "INSERT INTO agent (type, number, name, password, estatus) VALUES ('PJSIP', '$EP', 'zz_t5_agent', 'x', 'A');
        INSERT INTO campaign (name, datetime_init, datetime_end, daytime_init, daytime_end, retries, trunk,
                context, queue, max_canales, script, estatus)
            VALUES ('$CAMP', CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:59', $RETRIES, NULL,
                '$CTX', '$QUEUE', 2, 'T5 script', 'I');
        INSERT INTO calls (id_campaign, phone, retries, dnc)
            SELECT c.id, n.phone, 0, 0 FROM campaign c,
                (SELECT '$NUM_OK' AS phone UNION ALL SELECT '$NUM_BUSY' UNION ALL SELECT '$NUM_CONG') n
            WHERE c.name = '$CAMP';
        INSERT INTO eccp_authorized_clients (username, md5_password) VALUES ('zz_t5_eccp', '$ECCP_PASS');"; then
    AGENT_ID=$(sqlcc "SELECT id FROM agent WHERE name = 'zz_t5_agent'")
    CAMP_ID=$(sqlcc "SELECT id FROM campaign WHERE name = '$CAMP'")
    NCALLS=$(sqlcc "SELECT COUNT(*) FROM calls WHERE id_campaign = '$CAMP_ID'")
    pass "seed: agent PJSIP/$EP (id $AGENT_ID), outgoing campaign $CAMP (id $CAMP_ID, inactive, trunk NULL, retries $RETRIES) with $NCALLS numbers, ECCP client"
else
    fail "seed: DB inserts failed"
    summary
fi

# Restart so the dialer loads the agent and its queue membership.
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
php8.4 "$TMP/ami.php" "$TMP/ami.txt" "$TMP/stop" "$EP|$UAS|$NUM_OK|$NUM_BUSY|$NUM_CONG|$QUEUE@$CTX" > "$TMP/ami.err" 2>&1 &
AMI_PID=$!
for _ in $(seq 1 20); do grep -q '^LOGGED-IN' "$TMP/ami.txt" 2>/dev/null && break; sleep 0.5; done
grep -q '^LOGGED-IN' "$TMP/ami.txt" 2>/dev/null && pass "ami: event listener logged in (admin, Events: call)" ||
    fail "ami: event listener could not log in: $(head -c 200 "$TMP/ami.txt" 2>/dev/null)"

# ---- ECCP agent session ---------------------------------------------------------
# Logs the agent in, writes $TMP/online, records every outgoing call the
# agent gets while it waits for $TMP/stop, then logs out.
cat > "$TMP/t5.php" <<'PHP'
<?php
require_once $argv[1];
list(, , $ep, $queue, $campId, $numOk, $online, $stop) = $argv;
$agent = "PJSIP/$ep";
$fail = 0;
function out($ok, $msg) { global $fail; echo ($ok ? "PASS " : "FAIL ").$msg."\n"; if (!$ok) $fail++; }
function flat($x) { return trim(preg_replace('/\s+/', ' ', $x->asXML())); }
function ast($cmd) { return preg_replace("/\x1b\\[[0-9;]*m/", '', (string)shell_exec('asterisk -rx '.escapeshellarg($cmd).' 2>&1')); }

$x = new ECCP();
$cr = $x->connect('localhost', 'zz_t5_eccp', getenv('ECCP_PASS'));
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
touch($online);

// While the campaign runs: note each outgoing call the agent is put on.
$seen = array();
while (!file_exists($stop)) {
    $s = $x->getagentstatus($agent);
    if ((string)$s->status === 'oncall') {
        $ci = isset($s->callinfo) ? $s->callinfo : $s;
        $k = (string)$ci->callid;
        if (!isset($seen[$k])) {
            $seen[$k] = $ci;
            echo "ONCALL ".flat($s)."\n";
            $chans = ast('core show channels concise');
            echo "AGENTUP ".(preg_match("#^PJSIP/$ep-[^!]*!.*!Up!#m", $chans) ? 1 : 0)."\n";
        }
    }
    usleep(500000);
}
$ok = NULL;
foreach ($seen as $ci)
    if ((string)$ci->calltype === 'outgoing' && (string)$ci->campaign_id === $campId && (string)$ci->callnumber === $numOk) $ok = $ci;
out(!is_null($ok), "call: getagentstatus $agent was oncall with calltype=outgoing campaign_id=$campId callnumber=$numOk ("
    .count($seen)." call(s) seen)");

for ($i = 0; $i < 30; $i++) { $status = (string)$x->getagentstatus($agent)->status; if ($status === 'online') break; sleep(1); }
out($status === 'online', "hangup: getagentstatus $agent online again after the agent hung up (got '$status')");
$r = $x->logoutagent();
for ($i = 0; $i < 20; $i++) { $status = (string)$x->getagentstatus($agent)->status; if ($status === 'offline') break; sleep(1); }
out(!isset($r->failure) && $status === 'offline', "logout: logoutagent, getagentstatus $agent offline (got '$status')");
$x->disconnect();
exit($fail == 0 ? 0 : 1);
PHP
php8.4 -d error_reporting=E_ALL -d display_errors=1 "$TMP/t5.php" \
    "$ECCP_LIB" "$EP" "$QUEUE" "$CAMP_ID" "$NUM_OK" "$TMP/online" "$TMP/stop" > "$TMP/eccp.out" 2>&1 &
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

# ---- Start the campaign and let the dialer run -------------------------------
sqlcc "UPDATE campaign SET estatus = 'A' WHERE id = '$CAMP_ID'"
T_START=$(date +%s)
pass "campaign: $CAMP (id $CAMP_ID) set active with the agent online"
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
grep -E '^ONCALL ' "$TMP/eccp.out" | sed 's/^/     | /'
if grep -q '^AGENTUP 1' "$TMP/eccp.out"; then
    pass "call: agent channel PJSIP/$EP-* Up while the agent was oncall (bridged to the customer)"
else
    fail "call: agent channel PJSIP/$EP-* never seen Up while oncall"
fi
if grep -vE '^(PASS|FAIL|ONCALL|AGENTUP) ' "$TMP/eccp.out" | grep -qE "$PATTERN"; then
    fail "eccp: PHP error lines in the ECCP client output:"
    grep -E "$PATTERN" "$TMP/eccp.out" | head -n 10 | sed 's/^/     | /'
fi

# ---- AMI originate events ---------------------------------------------------------
# One block per OriginateResponse: "Response Channel Reason".
awk 'BEGIN { RS = ""; FS = "\n" } /(^|\n)Event: OriginateResponse/ {
        r = ""; c = ""; why = "";
        for (i = 1; i <= NF; i++) {
            if ($i ~ /^Response: /) r = substr($i, 11);
            if ($i ~ /^Channel: /) c = substr($i, 10);
            if ($i ~ /^Reason: /) why = substr($i, 9);
        }
        print r, c, why }' "$TMP/ami.txt" > "$TMP/orig.txt"
echo "     | AMI OriginateResponse (Response Channel Reason):"
sed 's/^/     | /' "$TMP/orig.txt"
norig() { grep -cE "^$1 Local/$2@from-internal" "$TMP/orig.txt"; }
n=$(norig Success "$NUM_OK")
[ "$n" -eq 1 ] && pass "ami: one OriginateResponse Success for Local/$NUM_OK@from-internal (the dialer's default trunk)" ||
    fail "ami: $n OriginateResponse Success for Local/$NUM_OK@from-internal (expected 1)"
for num in "$NUM_BUSY" "$NUM_CONG"; do
    n=$(norig Failure "$num")
    [ "$n" -eq "$RETRIES" ] && pass "ami: $n OriginateResponse Failure for Local/$num@from-internal (first attempt + one retry)" ||
        fail "ami: $n OriginateResponse Failure for Local/$num@from-internal (expected $RETRIES)"
done
if grep -E '^(Channel|DestChannel|Interface|MemberName): ' "$TMP/ami.txt" | grep -qE "$SIPRE"; then
    fail "ami: a chan_sip SIP/ channel appears in the events:"
    grep -E '^(Channel|DestChannel|Interface|MemberName): ' "$TMP/ami.txt" | grep -E "$SIPRE" | sort -u | head -n 5 | sed 's/^/     | /'
else
    pass "ami: every channel of the run is Local/ or PJSIP/, none SIP/ ($(grep -c '^Event: ' "$TMP/ami.txt") events captured)"
fi
if awk 'BEGIN { RS = "" } /Event: (AgentConnect|BridgeEnter)/ && /PJSIP\/'"$EP"'-/' "$TMP/ami.txt" | grep -q .; then
    pass "ami: AgentConnect/BridgeEnter with the agent channel PJSIP/$EP-*"
else
    fail "ami: no AgentConnect/BridgeEnter event for PJSIP/$EP-*"
fi

# ---- calls rows -------------------------------------------------------------------
ROWS=$(sqlcc "SELECT phone, IFNULL(status, 'NULL'), retries, IFNULL(id_agent, 'NULL'), IFNULL(duration, 'NULL'),
        IFNULL(start_time, 'NULL'), IFNULL(end_time, 'NULL'), IFNULL(failure_cause, 'NULL'),
        IFNULL(failure_cause_txt, 'NULL'), IFNULL(uniqueid, 'NULL')
    FROM calls WHERE id_campaign = '$CAMP_ID' ORDER BY phone")
echo "     | calls (phone, status, retries, id_agent, duration, start_time, end_time, failure_cause, failure_cause_txt, uniqueid):"
printf '%s\n' "${ROWS:-none}" | sed 's/^/     | /'
row() { printf '%s\n' "$ROWS" | awk -F'\t' -v p="$1" '$1 == p'; }
IFS=$'\t' read -r _ S R A D ST ET _ _ U <<<"$(row "$NUM_OK")"
[ "${S:-}" = Success ] && pass "calls: $NUM_OK status Success" || fail "calls: $NUM_OK status '${S:-}' (expected Success)"
[ "${A:-}" = "$AGENT_ID" ] && pass "calls: $NUM_OK id_agent $AGENT_ID (PJSIP/$EP)" ||
    fail "calls: $NUM_OK id_agent '${A:-}' (expected $AGENT_ID)"
if [[ "${D:-}" =~ ^[0-9]+$ ]] && [ "$D" -ge $((TALK - 5)) ] && [ "$D" -le $((TALK + 10)) ]; then
    pass "calls: $NUM_OK duration $D s (agent talked about $TALK s)"
else
    fail "calls: $NUM_OK duration '${D:-}' (expected a number near $TALK)"
fi
[ "${R:-}" = 1 ] && pass "calls: $NUM_OK retries 1 (answered at the first attempt)" ||
    fail "calls: $NUM_OK retries '${R:-}' (expected 1)"
[ "${ST:-NULL}" != NULL ] && [ "${ET:-NULL}" != NULL ] && [ "${U:-NULL}" != NULL ] &&
    pass "calls: $NUM_OK start_time $ST, end_time $ET, uniqueid $U" ||
    fail "calls: $NUM_OK start_time '${ST:-}', end_time '${ET:-}', uniqueid '${U:-}' (expected all set)"
for num in "$NUM_BUSY" "$NUM_CONG"; do
    IFS=$'\t' read -r _ S R A _ _ _ FC FT _ <<<"$(row "$num")"
    case "${S:-}" in
        Failure|NoAnswer) pass "calls: $num status $S (failure_cause $FC $FT)" ;;
        *) fail "calls: $num status '${S:-}' (expected Failure or NoAnswer)" ;;
    esac
    [ "${R:-}" = "$RETRIES" ] && pass "calls: $num retries $R = campaign retries $RETRIES (retried once, not more)" ||
        fail "calls: $num retries '${R:-}' (expected $RETRIES)"
    [ "${A:-}" = NULL ] && pass "calls: $num id_agent NULL (never reached the agent)" ||
        fail "calls: $num id_agent '${A:-}' (expected NULL)"
done
n=$(sqlcc "SELECT COUNT(*) FROM calls WHERE id_campaign = '$CAMP_ID' AND dnc = 0
    AND (status IS NULL OR status NOT IN ('Success', 'Placing', 'Ringing', 'OnQueue', 'OnHold')) AND retries < $RETRIES")
[ "$n" = 0 ] && pass "campaign: no pending (dialable) number left in $CAMP" || fail "campaign: $n pending number(s) left in $CAMP"
n=$(sqlcc "SELECT COUNT(*) FROM current_calls WHERE id_call IN (SELECT id FROM calls WHERE id_campaign = '$CAMP_ID')")
[ "$n" = 0 ] && pass "current_calls: no row left for the campaign" || fail "current_calls: $n row(s) left after the run"
n=$(sqlcc "SELECT COUNT(*) FROM call_progress_log WHERE id_campaign_outgoing = '$CAMP_ID'")
[ "$n" -gt 0 ] && pass "call_progress_log: $n entries for the campaign" || fail "call_progress_log: no entry for the campaign"

# ---- Dialer log of the run ----------------------------------------------------------
tail -n +"$LOG0" "$LOG" 2>/dev/null > "$TMP/dialerd.log"
if grep -E "$NUM_OK|$NUM_BUSY|$NUM_CONG|Local/" "$TMP/dialerd.log" | grep -qE "$SIPRE"; then
    fail "dialerd: a chan_sip SIP/ dial string appears in the log lines of the campaign:"
    grep -E "$NUM_OK|$NUM_BUSY|$NUM_CONG|Local/" "$TMP/dialerd.log" | grep -E "$SIPRE" | head -n 5 | sed 's/^/     | /'
else
    pass "dialerd: no chan_sip SIP/ dial string in the log lines of the campaign"
fi
grep -q "marking as finished: $CAMP_ID" "$TMP/dialerd.log" &&
    pass "dialerd: logs 'campaign data exhausted, marking as finished: $CAMP_ID'" ||
    fail "dialerd: no 'marking as finished: $CAMP_ID' line"

# ---- Cleanup and leftovers ------------------------------------------------------------
cleanup >/dev/null 2>&1
systemctl restart "$UNIT"
CLEANED=1
wait_active
left=$(sqlcc "SELECT
    (SELECT COUNT(*) FROM agent WHERE name = 'zz_t5_agent') +
    (SELECT COUNT(*) FROM campaign WHERE name = '$CAMP') +
    (SELECT COUNT(*) FROM calls WHERE id_campaign = '${CAMP_ID:-0}') +
    (SELECT COUNT(*) FROM eccp_authorized_clients WHERE username = 'zz_t5_eccp')")
left=$(( left + $(sqlroot asterisk -e "SELECT COUNT(*) FROM devices WHERE description = 'zz_t5_device'") ))
[ "$left" -eq 0 ] && pass "cleanup: no zz_t5 row (agent, campaign, calls, ECCP client, device) left in the DB" ||
    fail "cleanup: $left seeded row(s) left in the DB"
aleft=""
grep -qF "$MARK_BEGIN" "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF" && aleft+=" config-markers"
grep -q "^$QUEUE has" <<<"$(ast "queue show $QUEUE" 2>&1)" && aleft+=" queue-$QUEUE"
grep -q "Endpoint: *$UAS" <<<"$(ast "pjsip show endpoint $UAS" 2>&1)" && aleft+=" endpoint-$UAS"
grep -q "Endpoint: *$EP" <<<"$(ast "pjsip show endpoint $EP" 2>&1)" && aleft+=" endpoint-$EP"
grep -q "P$EP" <<<"$(ast "database show QPENALTY/$QUEUE" 2>&1)" && aleft+=" astdb-key"
grep -q "Queue($QUEUE" <<<"$(ast "dialplan show $CTX" 2>&1)" && aleft+=" dialplan-$CTX"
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
        pass "logs: no PHP Warning/Deprecated/Fatal/TypeError lines in $src since $TS0 ($(wc -l < "$f") lines)"
    else
        fail "logs: $n PHP error lines in $src since $TS0:"
        grep -E "$PATTERN" "$f" | sed -E 's/^[0-9-]+ [0-9:]+ PID= *[0-9]+ : //' | sort | uniq -c | sort -rn | head -n 10 | sed 's/^/     | /'
    fi
done
summary
