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

# Phase 9 functional test T3: inbound campaign. An incoming call enters an
# Asterisk queue, a logged-in PJSIP agent answers it, the campaign form is
# offered over ECCP and the call_center.call_entry row is written correctly.
# Steps and pass criteria: tests/functional/T3.md.
#
# Runs as root ON the Tlania VM; from the operator machine:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/functional-t3.sh"
#
# Setup (temporary, removed before the run and on exit, so a re-run is
# idempotent; every seeded name starts with zz_t3_ or cc-t3-):
#   - PJSIP endpoint 9905 (the agent phone) whose static contact points back
#     to Asterisk itself (sip:cc-t3-uas@127.0.0.1:5060) with from_user
#     cc-t3-uas, and endpoint cc-t3-uas (identified by that From user) whose
#     context answers and waits: a call to PJSIP/9905 is answered by Asterisk
#     itself, standing in for a softphone with auto-answer;
#   - Asterisk queue 9891 (queues_custom.conf), the astdb dynamic member key
#     QPENALTY/9891/agents/P9905, dialplan context cc-t3-customer that sets
#     the caller ID 5550003 and runs Queue(9891), context cc-t3-uas;
#   - asterisk.devices row 9905 (PJSIP/9905), call_center agent PJSIP/9905,
#     queue_call_entry 9891, active incoming campaign zz_t3_in with form
#     zz_t3_form (one TEXT field), and a temporary ECCP client whose random
#     password exists only during the run and is never printed.
# Database credentials are read at runtime: root from /etc/tlania.conf
# (mysqlrootpwd, for the asterisk DB) and the dialer user from
# /etc/tlania/dialer/db.conf (for call_center). They are written only to
# mode-600 option files in a private temporary directory, never printed.
#
# Flow: restart tlania-dialer, ECCP (TLS :20005) getcampaigninfo (form),
# loginagent PJSIP/9905 on extension 9905, the customer leg is an
# "originate Local/9891@cc-t3-customer application Wait" (the Local channel
# is the customer), the queue rings PJSIP/9905, Asterisk answers it, the
# dialer reports the agent oncall, the customer hangs up, logoutagent; then
# the call_entry row, the queue counters and the logs are checked, and the
# seeded data is removed and verified gone.
#
# Environment: T3_UNIT (default tlania-dialer), T3_TALK (seconds the customer
# stays on the call, default 12).
# Prints one PASS/FAIL line per check and a summary; exit 0 only when every
# check passes.
set -uo pipefail

UNIT=${T3_UNIT:-tlania-dialer}
TALK=${T3_TALK:-12}
LOG=/opt/tlania/dialer/dialerd.log
ECCP_LIB=/var/www/html/modules/agent_console/libs/ECCP.class.php
PJSIP_CONF=/etc/asterisk/pjsip_custom.conf
QUEUES_CONF=/etc/asterisk/queues_custom.conf
EXT_CONF=/etc/asterisk/extensions_custom.conf
WEB_LOGS=(/var/log/apache2/error.log /var/log/php8.4-fpm.log /var/log/tlania-php/error.log)
EP=9905
UAS=cc-t3-uas
QUEUE=9891
CALLERID=5550003
MARK_BEGIN='; BEGIN tests/lab/functional-t3.sh (temporary, removed on exit)'
MARK_END='; END tests/lab/functional-t3.sh'
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Fatal error|TypeError|Uncaught'

case "$TALK" in ''|*[!0-9]*) echo "T3_TALK must be a number of seconds" >&2; exit 2 ;; esac
case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T3_UNIT" >&2; exit 2 ;; esac
[ "$(id -u)" -eq 0 ] || { echo "FAIL run as root on the Tlania VM (tests/lab/lab.sh exec ...)"; exit 1; }

npass=0
nfail=0
pass() { echo "PASS $*"; npass=$((npass + 1)); }
fail() { echo "FAIL $*"; nfail=$((nfail + 1)); }
ast() { asterisk -rx "$1"; }
nlines() { if [ -r "$1" ]; then wc -l < "$1"; else echo 0; fi; }

TMP="$(mktemp -d)"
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

# ---- Cleanup (idempotent) ---------------------------------------------------
cleanup() {
    local ch f
    for ch in $(ast 'core show channels concise' 2>/dev/null | cut -d'!' -f1 |
        grep -E "^(PJSIP/($EP|$UAS)-|Local/$QUEUE@cc-t3-customer-)"); do
        ast "channel request hangup $ch" >/dev/null
    done
    for f in "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF"; do
        grep -qF "$MARK_BEGIN" "$f" 2>/dev/null && sed -i "\\|^${MARK_BEGIN}\$|,\\|^${MARK_END}\$|d" "$f"
    done
    ast 'module reload res_pjsip.so' >/dev/null
    ast 'module reload app_queue.so' >/dev/null
    ast 'dialplan reload' >/dev/null
    ast "database del QPENALTY/$QUEUE/agents P$EP" >/dev/null
    sqlroot asterisk -e "DELETE FROM devices WHERE id = '$EP' AND description = 'zz_t3_device'"
    sqlcc "SET @qce = (SELECT GROUP_CONCAT(id) FROM queue_call_entry WHERE script = 'zz_t3_seed');
        DELETE FROM current_call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce)
            OR id_agent IN (SELECT id FROM agent WHERE name = 'zz_t3_agent');
        DELETE FROM call_progress_log WHERE id_call_incoming IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce))
            OR id_campaign_incoming IN (SELECT id FROM campaign_entry WHERE name = 'zz_t3_in')
            OR id_agent IN (SELECT id FROM agent WHERE name = 'zz_t3_agent');
        DELETE FROM call_recording WHERE id_call_incoming IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce));
        DELETE FROM form_data_recolected_entry WHERE id_call_entry IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce));
        DELETE FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce);
        DELETE FROM campaign_form_entry WHERE id_campaign IN (SELECT id FROM campaign_entry WHERE name = 'zz_t3_in');
        DELETE FROM campaign_entry WHERE name = 'zz_t3_in';
        DELETE FROM form_field WHERE id_form IN (SELECT id FROM form WHERE nombre = 'zz_t3_form');
        DELETE FROM form WHERE nombre = 'zz_t3_form';
        DELETE FROM audit WHERE id_agent IN (SELECT id FROM agent WHERE name = 'zz_t3_agent');
        DELETE FROM agent WHERE name = 'zz_t3_agent';
        DELETE FROM queue_call_entry WHERE script = 'zz_t3_seed';
        DELETE FROM eccp_authorized_clients WHERE username = 'zz_t3_eccp';"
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
    echo "== T3 summary: $npass passed, $nfail failed"
    if [ "$nfail" -eq 0 ]; then echo "PASS T3"; exit 0; fi
    echo "FAIL T3"; exit 1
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
    '[cc-t3-customer]' \
    "exten => $QUEUE,1,Answer()" \
    " same => n,Set(CALLERID(all)=\"zz_t3 customer\" <$CALLERID>)" \
    " same => n,Queue($QUEUE,,,,60)" \
    ' same => n,Hangup()' \
    "[$UAS]" \
    "exten => $UAS,1,Answer()" \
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
    ast "dialplan show $QUEUE@cc-t3-customer" | grep -q "Queue($QUEUE" || missing+=" dialplan"
    [ -z "$missing" ] && break
    # Right after a boot or a fresh install a reload can be dropped; retry it.
    [ $((i % 5)) -eq 0 ] && { ast 'module reload res_pjsip.so'; ast 'module reload app_queue.so'; ast 'dialplan reload'; } >/dev/null
    sleep 1
done
if [ -z "$missing" ]; then
    pass "seed: PJSIP endpoints $EP/$UAS, queue $QUEUE, dialplan cc-t3-customer and $UAS loaded in Asterisk"
else
    fail "seed: not loaded in Asterisk after 20 s:$missing"
    summary
fi

# ---- Seed DB ----------------------------------------------------------------
ECCP_PASS="$(head -c 32 /dev/urandom | md5sum | cut -d' ' -f1)"
export ECCP_PASS
if sqlroot asterisk -e "INSERT INTO devices (id, tech, dial, devicetype, user, description)
        VALUES ('$EP', 'pjsip', 'PJSIP/$EP', 'fixed', '$EP', 'zz_t3_device')" &&
   sqlcc "INSERT INTO agent (type, number, name, password, estatus) VALUES ('PJSIP', '$EP', 'zz_t3_agent', 'x', 'A');
        INSERT INTO queue_call_entry (queue, estatus, script) VALUES ('$QUEUE', 'A', 'zz_t3_seed');
        INSERT INTO form (nombre, descripcion, estatus) VALUES ('zz_t3_form', 'T3 inbound form', 'A');
        INSERT INTO form_field (id_form, etiqueta, value, tipo, orden)
            SELECT id, 'zz_t3 customer name', '', 'TEXT', 1 FROM form WHERE nombre = 'zz_t3_form';
        INSERT INTO campaign_entry (name, id_queue_call_entry, id_form, datetime_init, datetime_end,
                daytime_init, daytime_end, estatus, script)
            SELECT 'zz_t3_in', q.id, f.id, CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:59', 'A', 'T3 script'
            FROM queue_call_entry q, form f WHERE q.script = 'zz_t3_seed' AND f.nombre = 'zz_t3_form';
        INSERT INTO campaign_form_entry (id_campaign, id_form)
            SELECT c.id, c.id_form FROM campaign_entry c WHERE c.name = 'zz_t3_in';
        INSERT INTO eccp_authorized_clients (username, md5_password) VALUES ('zz_t3_eccp', '$ECCP_PASS');"; then
    AGENT_ID=$(sqlcc "SELECT id FROM agent WHERE name = 'zz_t3_agent'")
    QCE_ID=$(sqlcc "SELECT id FROM queue_call_entry WHERE script = 'zz_t3_seed'")
    CAMP_ID=$(sqlcc "SELECT id FROM campaign_entry WHERE name = 'zz_t3_in'")
    pass "seed: agent PJSIP/$EP (id $AGENT_ID), queue_call_entry $QUEUE (id $QCE_ID), incoming campaign zz_t3_in (id $CAMP_ID) with form, ECCP client"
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

# ---- ECCP session + inbound call ----------------------------------------------
cat > "$TMP/t3.php" <<'PHP'
<?php
require_once $argv[1];
list(, , $ep, $queue, $campId, $callerid, $talk) = $argv;
$agent = "PJSIP/$ep";
$fail = 0;
function out($ok, $msg) { global $fail; echo ($ok ? "PASS " : "FAIL ").$msg."\n"; if (!$ok) $fail++; }
function flat($x) { return trim(preg_replace('/\s+/', ' ', $x->asXML())); }
function ast($cmd) { return preg_replace("/\x1b\\[[0-9;]*m/", '', (string)shell_exec('asterisk -rx '.escapeshellarg($cmd).' 2>&1')); }

$x = new ECCP();
$cr = $x->connect('localhost', 'zz_t3_eccp', getenv('ECCP_PASS'));
if (isset($cr->failure)) { out(FALSE, 'eccp: login failed: '.$cr->failure->message); exit(1); }

// The form the agent console shows for the campaign.
$ci = $x->getcampaigninfo('incoming', $campId);
$labels = array();
if (isset($ci->forms->form)) foreach ($ci->forms->form as $f) foreach ($f->field as $fld) $labels[] = (string)$fld->label;
out(!isset($ci->failure) && (string)$ci->status === 'active' && (string)$ci->queue === $queue
    && in_array('zz_t3 customer name', $labels),
    "form: getcampaigninfo incoming $campId active on queue $queue with form field 'zz_t3 customer name'"
    .(isset($ci->failure) ? ': '.flat($ci) : ' (status '.$ci->status.', queue '.$ci->queue.', fields: '.implode(', ', $labels).')'));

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

// Customer leg: the Local channel enters queue 9891 with caller ID 5550003.
ast("channel originate Local/$queue@cc-t3-customer application Wait $talk");
$info = NULL; $status = '';
for ($i = 0; $i < 20; $i++) {
    $s = $x->getagentstatus($agent);
    $status = (string)$s->status;
    if ($status === 'oncall') { $info = $s; break; }
    usleep(500000);
}
out($status === 'oncall', "call: getagentstatus $agent oncall after the inbound call (got '$status')");
if (!is_null($info)) {
    $ci = isset($info->callinfo) ? $info->callinfo : $info;
    out((string)$ci->calltype === 'incoming' && (string)$ci->campaign_id === $campId
        && (string)$ci->queuenumber === $queue && (string)$ci->callnumber === $callerid,
        "call: callinfo calltype=incoming campaign_id=$campId queuenumber=$queue callnumber=$callerid: ".flat($info));
}
$chans = ast('core show channels concise');
out(preg_match("#^PJSIP/$ep-[^!]*!.*!Up!#m", $chans) === 1,
    "call: agent channel PJSIP/$ep-* is Up (bridged to the customer)");
echo "CALLID ".(is_null($info) ? '' : (string)(isset($info->callinfo) ? $info->callinfo->callid : $info->callid))."\n";

// The customer hangs up after $talk s; the agent goes back to online.
for ($i = 0; $i < (int)$talk + 20; $i++) { $status = (string)$x->getagentstatus($agent)->status; if ($status === 'online') break; sleep(1); }
out($status === 'online', "hangup: getagentstatus $agent online again after the customer hung up (got '$status')");

$r = $x->logoutagent();
for ($i = 0; $i < 20; $i++) { $status = (string)$x->getagentstatus($agent)->status; if ($status === 'offline') break; sleep(1); }
out(!isset($r->failure) && $status === 'offline', "logout: logoutagent, getagentstatus $agent offline (got '$status')");
$x->disconnect();
exit($fail == 0 ? 0 : 1);
PHP
php8.4 -d error_reporting=E_ALL -d display_errors=1 "$TMP/t3.php" \
    "$ECCP_LIB" "$EP" "$QUEUE" "$CAMP_ID" "$CALLERID" "$TALK" > "$TMP/eccp.out" 2>&1
grep -E '^(PASS|FAIL) ' "$TMP/eccp.out" | while IFS= read -r line; do echo "$line"; done
npass=$(( npass + $(grep -c '^PASS ' "$TMP/eccp.out") ))
nfail=$(( nfail + $(grep -c '^FAIL ' "$TMP/eccp.out") ))
if grep -vE '^(PASS|FAIL|CALLID) ' "$TMP/eccp.out" | grep -qE "$PATTERN"; then
    fail "eccp: PHP error lines in the ECCP client output:"
    grep -E "$PATTERN" "$TMP/eccp.out" | head -n 10 | sed 's/^/     | /'
fi

# ---- Asterisk queue counters --------------------------------------------------
qline="$(ast "queue show $QUEUE" | grep "^$QUEUE has")"
if [[ "$qline" =~ C:([0-9]+) ]] && [ "${BASH_REMATCH[1]}" -ge 1 ] && [[ "$qline" =~ A:0 ]]; then
    pass "queue: queue show $QUEUE counts the call as completed, none abandoned: $qline"
else
    fail "queue: queue show $QUEUE does not count a completed call: ${qline:-none}"
fi

# ---- call_entry row -----------------------------------------------------------
sleep 3
ROW=$(sqlcc "SELECT ce.id, IFNULL(ce.id_agent, 'NULL'), q.queue, IFNULL(ce.id_campaign, 'NULL'), ce.callerid,
        IFNULL(ce.datetime_entry_queue, 'NULL'), IFNULL(ce.datetime_init, 'NULL'), IFNULL(ce.datetime_end, 'NULL'),
        IFNULL(ce.duration, 'NULL'), IFNULL(ce.status, 'NULL'), IFNULL(ce.uniqueid, 'NULL')
    FROM call_entry ce JOIN queue_call_entry q ON q.id = ce.id_queue_call_entry
    WHERE q.script = 'zz_t3_seed' ORDER BY ce.id DESC")
echo "     | call_entry (id, id_agent, queue, id_campaign, callerid, entry_queue, init, end, duration, status, uniqueid):"
printf '%s\n' "${ROW:-none}" | sed 's/^/     | /'
NROWS=$(printf '%s' "$ROW" | grep -c .)
IFS=$'\t' read -r CE_ID CE_AGENT CE_QUEUE CE_CAMP CE_CID CE_ENTRY CE_INIT CE_END CE_DUR CE_STATUS CE_UID <<<"$(printf '%s\n' "$ROW" | head -n 1)"
DT='^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$'
[ "$NROWS" -eq 1 ] && pass "call_entry: exactly one row for queue_call_entry $QCE_ID (id ${CE_ID:-none})" ||
    fail "call_entry: $NROWS rows for queue_call_entry $QCE_ID (expected 1)"
[ "${CE_QUEUE:-}" = "$QUEUE" ] && pass "call_entry: queue $QUEUE" || fail "call_entry: queue '${CE_QUEUE:-}' (expected $QUEUE)"
[ "${CE_CAMP:-}" = "$CAMP_ID" ] && pass "call_entry: id_campaign $CAMP_ID" || fail "call_entry: id_campaign '${CE_CAMP:-}' (expected $CAMP_ID)"
[ "${CE_AGENT:-}" = "$AGENT_ID" ] && pass "call_entry: id_agent $AGENT_ID (PJSIP/$EP)" || fail "call_entry: id_agent '${CE_AGENT:-}' (expected $AGENT_ID)"
[ "${CE_CID:-}" = "$CALLERID" ] && pass "call_entry: callerid $CALLERID" || fail "call_entry: callerid '${CE_CID:-}' (expected $CALLERID)"
if [[ "${CE_ENTRY:-}" =~ $DT ]] && [[ "${CE_INIT:-}" =~ $DT ]] && [[ "${CE_END:-}" =~ $DT ]] &&
    [[ ! "$CE_ENTRY" < "$TS0" ]] && [[ ! "$CE_INIT" < "$CE_ENTRY" ]] && [[ ! "$CE_END" < "$CE_INIT" ]]; then
    pass "call_entry: datetime_entry_queue $CE_ENTRY <= datetime_init $CE_INIT <= datetime_end $CE_END (in the run window)"
else
    fail "call_entry: datetimes entry_queue='${CE_ENTRY:-}' init='${CE_INIT:-}' end='${CE_END:-}' not set or out of order"
fi
[[ "${CE_DUR:-}" =~ ^[0-9]+$ ]] && [ "$CE_DUR" -gt 0 ] && pass "call_entry: duration $CE_DUR s" ||
    fail "call_entry: duration '${CE_DUR:-}' (expected > 0)"
[ "${CE_STATUS:-}" = terminada ] && pass "call_entry: status terminada" || fail "call_entry: status '${CE_STATUS:-}' (expected terminada)"
[ -n "${CE_UID:-}" ] && [ "$CE_UID" != NULL ] && pass "call_entry: uniqueid $CE_UID" || fail "call_entry: uniqueid not set"
n=$(sqlcc "SELECT COUNT(*) FROM current_call_entry WHERE id_queue_call_entry = '$QCE_ID'")
[ "$n" = 0 ] && pass "current_call_entry: no row left for the finished call" || fail "current_call_entry: $n row(s) left after the call ended"

# ---- Cleanup and leftovers ------------------------------------------------------
cleanup >/dev/null 2>&1
systemctl restart "$UNIT"
CLEANED=1
wait_active
left=$(sqlcc "SELECT
    (SELECT COUNT(*) FROM agent WHERE name = 'zz_t3_agent') +
    (SELECT COUNT(*) FROM queue_call_entry WHERE script = 'zz_t3_seed') +
    (SELECT COUNT(*) FROM campaign_entry WHERE name = 'zz_t3_in') +
    (SELECT COUNT(*) FROM form WHERE nombre = 'zz_t3_form') +
    (SELECT COUNT(*) FROM eccp_authorized_clients WHERE username = 'zz_t3_eccp')")
left=$(( left + $(sqlroot asterisk -e "SELECT COUNT(*) FROM devices WHERE description = 'zz_t3_device'") ))
[ "$left" -eq 0 ] && pass "cleanup: no zz_t3 row left in call_center or asterisk.devices" ||
    fail "cleanup: $left seeded row(s) left in the DB"
aleft=""
grep -qF "$MARK_BEGIN" "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF" && aleft+=" config-markers"
ast "queue show $QUEUE" | grep -q "^$QUEUE has" && aleft+=" queue-$QUEUE"
ast "pjsip show endpoint $UAS" 2>&1 | grep -q "Endpoint: *$UAS" && aleft+=" endpoint-$UAS"
ast "pjsip show endpoint $EP" 2>&1 | grep -q "Endpoint: *$EP" && aleft+=" endpoint-$EP"
ast "database show QPENALTY/$QUEUE" | grep -q "P$EP" && aleft+=" astdb-key"
ast 'dialplan show cc-t3-customer' 2>&1 | grep -q "Queue($QUEUE" && aleft+=" dialplan"
ast 'core show channels concise' | grep -qE "^(PJSIP/($EP|$UAS)-|Local/$QUEUE@cc-t3-customer-)" && aleft+=" channels"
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
        pass "logs: no PHP Warning/Deprecated/Fatal/TypeError lines in $src since $TS0 ($(wc -l < "$f") lines)"
    else
        fail "logs: $n PHP error lines in $src since $TS0:"
        grep -E "$PATTERN" "$f" | sed -E 's/^[0-9-]+ [0-9:]+ PID= *[0-9]+ : //' | sort | uniq -c | sort -rn | head -n 10 | sed 's/^/     | /'
    fi
done
for f in "${WEB_LOGS[@]}"; do
    [ -e "$f" ] || continue
    n=$(tail -n +"${WEB0[$f]}" "$f" | grep -cE "$PATTERN")
    if [ "$n" -eq 0 ]; then
        pass "logs: no new PHP Warning/Deprecated/Fatal/TypeError lines in $f"
    else
        fail "logs: $n new PHP error lines in $f:"
        tail -n +"${WEB0[$f]}" "$f" | grep -E "$PATTERN" | head -n 10 | sed 's/^/     | /'
    fi
done
summary
