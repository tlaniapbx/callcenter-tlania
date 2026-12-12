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

# Phase 9 functional test T14: dialer restart mid-call. A logged-in PJSIP
# agent answers an inbound queue call; while the call is up, tlania-dialer is
# restarted. The Asterisk call and its bridge must survive (the dialer unit
# restarts alone, Asterisk keeps its MainPID), the new dialer must log in to
# AMI again and serve ECCP, the agent state must recover and match the real
# call, and after the hangup the call must be accounted exactly once with an
# end time, a duration and a valid status.
#
# Run from the repo root on the operator machine with the module installed
# (steps in tests/functional/T14.md):
#   tests/lab/functional-t14.sh
# The script copies itself to the VM (tests/lab/lab.sh exec, no sync needed)
# and runs there as root; it can also be run as root directly on the VM.
#
# Setup (temporary, removed before the run and on exit, so a re-run is
# idempotent; every seeded name starts with zz_t14_ or cc-t14-):
#   - PJSIP endpoint 9950 (the agent phone) whose static contact points back
#     to Asterisk itself (sip:cc-t14-uas@127.0.0.1:5060) with from_user
#     cc-t14-uas, and endpoint cc-t14-uas whose context answers and waits: a
#     call to PJSIP/9950 is answered by Asterisk itself, standing in for a
#     softphone with auto-answer;
#   - Asterisk queue 9892 (queues_custom.conf), the astdb dynamic member key
#     QPENALTY/9892/agents/P9950, dialplan context cc-t14-customer that sets
#     the caller ID 5550014 and runs Queue(9892), context cc-t14-uas;
#   - asterisk.devices row 9950 (PJSIP/9950), call_center agent PJSIP/9950
#     (zz_t14_agent), queue_call_entry 9892 (script zz_t14_seed), the active
#     incoming campaign zz_t14_in on it and a temporary ECCP client whose
#     random password exists only during the run and is never printed.
# Database credentials are read at runtime (root from /etc/tlania.conf,
# the dialer user from /etc/tlania/dialer/db.conf) and only written to
# mode-600 option files in a private temporary directory (/tmp/cc-t14-*).
#
# No PSTN line is used: every channel is PJSIP or Local on VM 206.
# Environment (no secrets):
#   LAB_VM / LAB_VMID  test VM when run from the operator machine
#                      (default: tlania-vm206 / 206)
#   T14_UNIT           dialer unit (default: tlania-dialer)
#   T14_WAIT           seconds to wait for the restarted dialer (AMI login,
#                      ECCP port, agent state; default: 90)
#   T14_TALK           seconds the call stays up after the restart before the
#                      customer hangs up (default: 5)
# Prints one PASS/FAIL line per check and a summary; exit 0 only when every
# check passes.
set -uo pipefail

UNIT=${T14_UNIT:-tlania-dialer}
WAIT=${T14_WAIT:-90}
TALK_SECS=${T14_TALK:-5}
case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T14_UNIT" >&2; exit 2 ;; esac
case "$WAIT" in ''|*[!0-9]*) echo "T14_WAIT must be a number of seconds" >&2; exit 2 ;; esac
case "$TALK_SECS" in ''|*[!0-9]*) echo "T14_TALK must be a number of seconds" >&2; exit 2 ;; esac
[ "$WAIT" -ge 10 ] && [ "$WAIT" -le 600 ] || { echo "T14_WAIT must be between 10 and 600" >&2; exit 2; }
[ "$TALK_SECS" -ge 1 ] && [ "$TALK_SECS" -le 60 ] || { echo "T14_TALK must be between 1 and 60" >&2; exit 2; }

# ---- Operator machine: run this same file on the VM -------------------------
if [ "${T14_ON_VM:-0}" != 1 ] && ! command -v asterisk >/dev/null 2>&1; then
    export LAB_VM=${LAB_VM:-tlania-vm206}
    export LAB_VMID=${LAB_VMID:-206}
    [ -d "$HOME/.config/tlania/bin" ] && export PATH="$HOME/.config/tlania/bin:$PATH"
    LAB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lab.sh"
    echo "== T14 on $LAB_VM (VMID $LAB_VMID), dialer unit $UNIT, wait ${WAIT}s, talk ${TALK_SECS}s"
    # The script is copied to a private file first so that no command of the
    # test can read the rest of the script from stdin.
    "$LAB" exec "f=\$(mktemp /tmp/cc-t14-run-XXXXXX) && cat > \"\$f\" &&
        T14_ON_VM=1 T14_UNIT='$UNIT' T14_WAIT='$WAIT' T14_TALK='$TALK_SECS' bash \"\$f\"; rc=\$?; rm -f \"\$f\"; exit \$rc" \
        < "${BASH_SOURCE[0]}"
    exit $?
fi

# ---- On the VM ----------------------------------------------------------------
LOG=/opt/tlania/dialer/dialerd.log
ECCP_LIB=/var/www/html/modules/agent_console/libs/ECCP.class.php
PJSIP_CONF=/etc/asterisk/pjsip_custom.conf
QUEUES_CONF=/etc/asterisk/queues_custom.conf
EXT_CONF=/etc/asterisk/extensions_custom.conf
EP=9950
UAS=cc-t14-uas
QUEUE=9892
CALLERID=5550014
MARK_BEGIN='; BEGIN tests/lab/functional-t14.sh (temporary, removed on exit)'
MARK_END='; END tests/lab/functional-t14.sh'
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Notice:|Fatal error|TypeError|Uncaught|[Uu]nhandled exception|Stack trace'

[ "$(id -u)" -eq 0 ] || { echo "FAIL run as root on the Tlania VM (tests/lab/lab.sh exec ...)"; exit 1; }

npass=0
nfail=0
pass() { echo "PASS $*"; npass=$((npass + 1)); }
fail() { echo "FAIL $*"; nfail=$((nfail + 1)); }
info() { echo "     | $*"; }
ast() { asterisk -rx "$1"; }
nlines() { if [ -r "$1" ]; then wc -l < "$1"; else echo 0; fi; }

TMP="$(mktemp -d /tmp/cc-t14-XXXXXX)"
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

CHANRE="^(PJSIP/($EP|$UAS)-|Local/$QUEUE@cc-t14-customer-)"

# ---- Helpers ----------------------------------------------------------------
dialer_pids() {
    local cg
    cg="$(systemctl show -p ControlGroup --value "$UNIT" 2>/dev/null)"
    [ -n "$cg" ] && cat "/sys/fs/cgroup$cg/cgroup.procs" 2>/dev/null
}
# Local address:port of every established AMI socket owned by the unit.
dialer_ami() {
    local pids
    pids="$(dialer_pids | paste -sd'|')"
    [ -n "$pids" ] || return 0
    ss -Htnp state established '( dport = :5038 )' | grep -E "pid=($pids)," | awk '{ print $3 }' | sort
}
eccp_listens() { [ -n "$(ss -Hltn '( sport = :20005 )')" ]; }
# "Name State BridgeID" for every test channel (core show channels concise).
test_channels() {
    ast 'core show channels concise' 2>/dev/null | awk -F'!' -v re="$CHANRE" '$1 ~ re { print $1, $5, $13 }' | sort
}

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
    sqlroot asterisk -e "DELETE FROM devices WHERE id = '$EP' AND description = 'zz_t14_device'"
    sqlcc "SET @qce = (SELECT GROUP_CONCAT(id) FROM queue_call_entry WHERE script = 'zz_t14_seed');
        SET @agt = (SELECT GROUP_CONCAT(id) FROM agent WHERE name = 'zz_t14_agent');
        DELETE FROM current_call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce) OR FIND_IN_SET(id_agent, @agt);
        DELETE FROM call_progress_log WHERE id_call_incoming IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce))
            OR id_campaign_incoming IN (SELECT id FROM campaign_entry WHERE name = 'zz_t14_in')
            OR FIND_IN_SET(id_agent, @agt);
        DELETE FROM call_recording WHERE id_call_incoming IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce));
        DELETE FROM form_data_recolected_entry WHERE id_call_entry IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce));
        DELETE FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce);
        DELETE FROM campaign_entry WHERE name = 'zz_t14_in';
        DELETE FROM audit WHERE FIND_IN_SET(id_agent, @agt);
        DELETE FROM agent WHERE name = 'zz_t14_agent';
        DELETE FROM queue_call_entry WHERE script = 'zz_t14_seed';
        DELETE FROM eccp_authorized_clients WHERE username = 'zz_t14_eccp';"
}

wait_active() {
    for _ in $(seq 1 30); do [ "$(systemctl is-active "$UNIT")" = active ] && break; sleep 1; done
}

CLEANED=0
SEEDED=0
on_exit() {
    if [ "$CLEANED" -eq 0 ] && [ "$SEEDED" -eq 1 ]; then
        cleanup >/dev/null 2>&1
        systemctl restart "$UNIT"
    fi
    rm -rf "$TMP"
}
trap on_exit EXIT
trap 'exit 130' INT TERM

summary() {
    echo "== T14 summary: $npass passed, $nfail failed"
    if [ "$nfail" -eq 0 ]; then echo "PASS T14"; exit 0; fi
    echo "FAIL T14"; exit 1
}

# ECCP client: login|status|logout. Prints PASS/FAIL and KEY lines.
cat > "$TMP/eccp.php" <<'PHP'
<?php
require_once $argv[1];
list(, , $mode, $ep, $queue, $wait, $campId) = $argv;
$agent = "PJSIP/$ep";
$fail = 0;
function out($ok, $msg) { global $fail; echo ($ok ? "PASS " : "FAIL ").$msg."\n"; if (!$ok) $fail++; }
function flat($x) { return is_object($x) ? trim(preg_replace('/\s+/', ' ', $x->asXML())) : var_export($x, TRUE); }
function ast($cmd) { return preg_replace("/\x1b\\[[0-9;]*m/", '', (string)shell_exec('asterisk -rx '.escapeshellarg($cmd).' 2>&1')); }
function member($queue, $ep) {
    return preg_match("#^\s+.*\bPJSIP/$ep\b.*$#m", ast("queue show $queue"), $m) ? trim($m[0]) : '';
}
function until($secs, $fn) {   // poll $fn every 0.5 s until it returns TRUE
    for ($i = 0; $i < 2 * $secs; $i++) { if ($fn()) return TRUE; usleep(500000); }
    return FALSE;
}
function status($x, $agent) { $s = $x->getagentstatus($agent); return array((string)$s->status, $s); }

$x = new ECCP();
$cr = NULL;
// Right after a dialer restart the ECCP port may accept before it can log in.
until((int)$wait, function () use ($x, &$cr) {
    try { $cr = $x->connect('localhost', 'zz_t14_eccp', getenv('ECCP_PASS')); }
    catch (Exception $e) { $cr = NULL; return FALSE; }
    return !isset($cr->failure);
});
if (is_null($cr) || isset($cr->failure)) {
    out(FALSE, "$mode: ECCP login failed: ".(is_null($cr) ? 'no connection' : $cr->failure->message));
    exit(1);
}
$x->setAgentNumber($agent);
$x->setAgentPass('');

if ($mode == 'login') {
    $r = $x->loginagent($ep);
    out(!isset($r->failure), "login: loginagent $agent extension $ep: ".flat($r));
    $st = '';
    until(20, function () use ($x, $agent, &$st) { list($st) = status($x, $agent); return $st === 'online'; });
    out($st === 'online', "login: getagentstatus $agent online (got '$st')");
    $m = '';
    until(20, function () use ($queue, $ep, &$m) { $m = member($queue, $ep); return $m !== '' && stripos($m, '(Not in use)') !== FALSE; });
    out($m !== '' && stripos($m, 'Unavailable') === FALSE && stripos($m, 'paused') === FALSE,
        "login: queue show $queue lists member PJSIP/$ep available, not paused: ".($m === '' ? 'none' : $m));

    // Inbound call: the Local channel is the customer, it waits up to 300 s.
    ast("channel originate Local/$queue@cc-t14-customer application Wait 300");
    $info = NULL;
    until(20, function () use ($x, $agent, &$info) { list($st, $s) = status($x, $agent); if ($st === 'oncall') { $info = $s; return TRUE; } return FALSE; });
    out(!is_null($info), "before restart: getagentstatus $agent oncall".(is_null($info) ? '' : ': '.flat($info)));
    if (!is_null($info)) {
        out((string)$info->extension === $ep && (string)$info->callinfo->calltype === 'incoming'
            && (string)$info->callinfo->campaign_id === $campId,
            "before restart: getagentstatus extension $ep, calltype incoming, campaign_id $campId");
    }
    $cust = (!is_null($info) && isset($info->remote_channel)) ? (string)$info->remote_channel : '';
    echo "KEY CUST $cust\n";
} elseif ($mode == 'status') {
    // After the restart: the agent state must match the call that is still up.
    $cust = getenv('T14_CUST');
    $st = ''; $s = NULL;
    until(min(30, (int)$wait), function () use ($x, $agent, $cust, &$st, &$s) {
        list($st, $s) = status($x, $agent);
        return $st === 'oncall' && isset($s->remote_channel) && (string)$s->remote_channel === $cust;
    });
    out($st === 'oncall' && isset($s->remote_channel) && (string)$s->remote_channel === $cust,
        "after restart: getagentstatus $agent oncall with the surviving customer $cust (got '$st': ".flat($s).")");
    out(!is_null($s) && (string)$s->extension === $ep && (string)$s->channel === $agent
        && isset($s->callinfo) && (string)$s->callinfo->calltype === 'incoming'
        && (string)$s->callinfo->campaign_id === $campId && (string)$s->callinfo->callid === getenv('T14_CALLID'),
        "after restart: getagentstatus channel $agent, extension $ep, same call (calltype incoming, campaign_id $campId, callid ".getenv('T14_CALLID').")");
    $m = member($queue, $ep);
    out($m !== '' && stripos($m, '(In use)') !== FALSE,
        "after restart: queue show $queue member PJSIP/$ep In use: ".($m === '' ? 'none' : $m));
    // The customer hangs up after T14_TALK seconds.
    sleep((int)getenv('T14_TALK'));
    ast("channel request hangup $cust");
    $st = '';
    until(20, function () use ($x, $agent, &$st) { list($st) = status($x, $agent); return $st === 'online'; });
    out($st === 'online', "hangup: getagentstatus $agent back to online, no ghost call (got '$st')");
    if ($st === 'offline') {
        // Evidence only (the check above already failed): can the agent log in again?
        $r = $x->loginagent($ep);
        until(20, function () use ($x, $agent, &$st) { list($st) = status($x, $agent); return $st === 'online'; });
        echo "     | re-login after the restart: loginagent ".(isset($r->failure) ? 'failed' : 'accepted').", getagentstatus '$st'\n";
    }
    $m = '';
    until(10, function () use ($queue, $ep, &$m) { $m = member($queue, $ep); return stripos($m, '(Not in use)') !== FALSE; });
    out(stripos($m, '(Not in use)') !== FALSE && stripos($m, 'paused') === FALSE,
        "hangup: queue show $queue member PJSIP/$ep Not in use, not paused: ".($m === '' ? 'none' : $m));
    $r = $x->logoutagent();
    until(20, function () use ($x, $agent, &$st) { list($st) = status($x, $agent); return $st === 'offline'; });
    out(!isset($r->failure) && $st === 'offline', "logout: logoutagent, getagentstatus $agent offline (got '$st')");
}
$x->disconnect();
exit($fail == 0 ? 0 : 1);
PHP

run_eccp() {  # mode -> PASS/FAIL lines counted; KEY lines kept in $TMP/eccp-<mode>.out
    php8.4 -d error_reporting=E_ALL -d display_errors=1 "$TMP/eccp.php" \
        "$ECCP_LIB" "$1" "$EP" "$QUEUE" "$WAIT" "$CAMP_ID" > "$TMP/eccp-$1.out" 2>&1
    grep -E '^(PASS|FAIL|     \|) ' "$TMP/eccp-$1.out"
    npass=$(( npass + $(grep -c '^PASS ' "$TMP/eccp-$1.out") ))
    nfail=$(( nfail + $(grep -c '^FAIL ' "$TMP/eccp-$1.out") ))
    if grep -vE '^(PASS|FAIL|KEY|     \|) ' "$TMP/eccp-$1.out" | grep -qE "$PATTERN"; then
        fail "eccp $1: PHP error lines in the ECCP client output:"
        grep -vE '^(PASS|FAIL|KEY|     \|) ' "$TMP/eccp-$1.out" | grep -E "$PATTERN" | head -n 10 | sed 's/^/     | /'
    fi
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
SEEDED=1
cleanup >/dev/null 2>&1   # leftovers of an interrupted run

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
    '[cc-t14-customer]' \
    "exten => $QUEUE,1,Answer()" \
    " same => n,Set(CALLERID(all)=\"zz_t14 customer\" <$CALLERID>)" \
    " same => n,Queue($QUEUE,,,,60)" \
    ' same => n,Hangup()' \
    "[$UAS]" \
    "exten => $UAS,1,Answer()" \
    ' same => n,Wait(300)' \
    ' same => n,Hangup()' \
    "$MARK_END" >> "$EXT_CONF"
ast 'module reload res_pjsip.so' >/dev/null
ast 'module reload app_queue.so' >/dev/null
ast 'dialplan reload' >/dev/null
ast "database put QPENALTY/$QUEUE/agents P$EP 0" >/dev/null
missing=""
for i in $(seq 1 20); do
    missing=""
    ast "pjsip show endpoint $EP" | grep "$UAS@127.0.0.1" >/dev/null || missing+=" endpoint-$EP"
    ast "pjsip show endpoint $UAS" | grep "Endpoint: *$UAS" >/dev/null || missing+=" endpoint-$UAS"
    ast "queue show $QUEUE" | grep "^$QUEUE has" >/dev/null || missing+=" queue-$QUEUE"
    ast "dialplan show $QUEUE@cc-t14-customer" | grep "Queue($QUEUE" >/dev/null || missing+=" dialplan"
    ast "dialplan show $UAS@$UAS" | grep "Wait(300)" >/dev/null || missing+=" dialplan-$UAS"
    [ -z "$missing" ] && break
    # Right after a boot or a fresh install a reload can be dropped; retry it.
    [ $((i % 5)) -eq 0 ] && { ast 'module reload res_pjsip.so'; ast 'module reload app_queue.so'; ast 'dialplan reload'; } >/dev/null
    sleep 1
done
if [ -z "$missing" ]; then
    pass "seed: PJSIP endpoints $EP/$UAS, queue $QUEUE, dialplan cc-t14-customer/$UAS loaded"
else
    fail "seed: not loaded in Asterisk after 20 s:$missing"
    summary
fi

# ---- Seed DB ----------------------------------------------------------------
ECCP_PASS="$(head -c 32 /dev/urandom | md5sum | cut -d' ' -f1)"
export ECCP_PASS
if sqlroot asterisk -e "INSERT INTO devices (id, tech, dial, devicetype, user, description)
            VALUES ('$EP', 'pjsip', 'PJSIP/$EP', 'fixed', '$EP', 'zz_t14_device')" &&
   sqlcc "INSERT INTO agent (type, number, name, password, estatus) VALUES ('PJSIP', '$EP', 'zz_t14_agent', 'x', 'A');
        INSERT INTO queue_call_entry (queue, estatus, script) VALUES ('$QUEUE', 'A', 'zz_t14_seed');
        INSERT INTO campaign_entry (name, id_queue_call_entry, id_form, datetime_init, datetime_end,
                daytime_init, daytime_end, estatus, script)
            SELECT 'zz_t14_in', q.id, NULL, CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:59', 'A', 'T14 script'
            FROM queue_call_entry q WHERE q.script = 'zz_t14_seed';
        INSERT INTO eccp_authorized_clients (username, md5_password) VALUES ('zz_t14_eccp', '$ECCP_PASS');"; then
    AGENT_ID=$(sqlcc "SELECT id FROM agent WHERE name = 'zz_t14_agent'")
    QCE_ID=$(sqlcc "SELECT id FROM queue_call_entry WHERE script = 'zz_t14_seed'")
    CAMP_ID=$(sqlcc "SELECT id FROM campaign_entry WHERE name = 'zz_t14_in'")
    pass "seed: agent PJSIP/$EP (id $AGENT_ID), queue_call_entry $QUEUE (id $QCE_ID), incoming campaign zz_t14_in (id $CAMP_ID), ECCP client"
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

# ---- Login and inbound call answered by the agent ---------------------------------
T_CALL=$(date +%s)
run_eccp login
CUST="$(sed -n 's/^KEY CUST //p' "$TMP/eccp-login.out")"
if [ -z "$CUST" ]; then
    fail "before restart: no customer channel reported by ECCP, cannot continue"
    summary
fi
sleep 2
BEFORE="$(test_channels)"
info "before restart, core show channels (name state bridge):"
printf '%s\n' "$BEFORE" | sed 's/^/     |   /'
CUST_BRIDGE="$(awk -v c="$CUST" '$1 == c { print $3 }' <<<"$BEFORE")"
AGENT_CHAN="$(awk -v b="$CUST_BRIDGE" -v re="^PJSIP/$EP-" '$1 ~ re && $2 == "Up" && $3 == b && b != "" { print $1 }' <<<"$BEFORE" | head -n 1)"
if [ -n "$CUST_BRIDGE" ] && [ -n "$AGENT_CHAN" ] && [ "$(awk -v c="$CUST" '$1 == c { print $2 }' <<<"$BEFORE")" = Up ]; then
    pass "before restart: core show channels has the answered call: customer $CUST and agent $AGENT_CHAN Up in bridge $CUST_BRIDGE"
else
    fail "before restart: answered call not found in core show channels (customer $CUST, bridge '${CUST_BRIDGE:-none}', agent '${AGENT_CHAN:-none}')"
    summary
fi
ROW0=$(sqlcc "SELECT id, status, IFNULL(id_campaign, 'NULL'), IFNULL(datetime_init, 'NULL'), IFNULL(uniqueid, 'NULL')
    FROM call_entry WHERE id_queue_call_entry = '$QCE_ID'")
CE_ID0="$(cut -f1 <<<"$ROW0" | head -n 1)"
CE_INIT0="$(cut -f4 <<<"$ROW0" | head -n 1)"
info "call_entry before restart (id, status, id_campaign, datetime_init, uniqueid): ${ROW0:-none}"
[ "$(cut -f2 <<<"$ROW0")" = activa ] && [ "$(cut -f3 <<<"$ROW0")" = "$CAMP_ID" ] && [ "$(grep -c . <<<"$ROW0")" -eq 1 ] &&
    pass "before restart: one call_entry row (id $CE_ID0) with status activa and id_campaign $CAMP_ID" ||
    fail "before restart: call_entry rows for queue_call_entry $QCE_ID: ${ROW0:-none} (expected one activa row of campaign $CAMP_ID)"

# ---- Restart the dialer mid-call -----------------------------------------------
AMI0="$(dialer_ami)"
NAMI0=$(grep -c . <<<"$AMI0")
DPID0="$(systemctl show -p MainPID --value "$UNIT")"
APID0="$(systemctl show -p MainPID --value asterisk)"
ASTART0="$(systemctl show -p ActiveEnterTimestampMonotonic --value asterisk)"
info "before restart: $UNIT MainPID $DPID0, asterisk MainPID $APID0, $NAMI0 dialer AMI sockets"
LOG0=$(( $(nlines "$LOG") + 1 ))
TS0="$(date '+%Y-%m-%d %H:%M:%S')"
sleep 1
if systemctl restart "$UNIT"; then
    pass "restart: systemctl restart $UNIT returned 0"
else
    fail "restart: systemctl restart $UNIT failed"
fi
wait_active
DPID1="$(systemctl show -p MainPID --value "$UNIT")"
APID1="$(systemctl show -p MainPID --value asterisk)"
ASTART1="$(systemctl show -p ActiveEnterTimestampMonotonic --value asterisk)"
state="$(systemctl is-active "$UNIT" 2>/dev/null)"
if [ "$state" = active ] && [ -n "$DPID1" ] && [ "$DPID1" != 0 ] && [ "$DPID1" != "$DPID0" ]; then
    pass "restart: $UNIT active with a new MainPID ($DPID0 -> $DPID1)"
else
    fail "restart: $UNIT ${state:-unknown}, MainPID $DPID0 -> ${DPID1:-none}"
fi
if [ "$APID1" = "$APID0" ] && [ "$ASTART1" = "$ASTART0" ] && [ "$(systemctl is-active asterisk)" = active ]; then
    pass "restart: asterisk not restarted (MainPID $APID0, same ActiveEnterTimestamp)"
else
    fail "restart: asterisk MainPID $APID0 -> $APID1, ActiveEnterTimestamp $ASTART0 -> $ASTART1"
fi

# The new dialer logs in to AMI again and ECCP listens.
t0=$(date +%s); login=0; new_n=0
while :; do
    elapsed=$(( $(date +%s) - t0 ))
    now="$(dialer_ami)"
    new_n=$(comm -13 <(printf '%s\n' "$AMI0") <(printf '%s\n' "$now") | grep -c .)
    tail -n +"$LOG0" "$LOG" 2>/dev/null | grep -q '(AMIEventProcess) INFO: CoreSettings reporta Asterisk' && login=1
    [ "$new_n" -ge "$NAMI0" ] && [ "$login" -eq 1 ] && eccp_listens && break
    [ "$elapsed" -ge "$WAIT" ] && break
    sleep 1
done
if [ "$new_n" -ge "$NAMI0" ] && [ "$NAMI0" -gt 0 ] && [ "$login" -eq 1 ]; then
    pass "restart: $new_n/$NAMI0 new dialer AMI sockets on :5038 and AMI login logged after ${elapsed}s (limit ${WAIT}s)"
else
    fail "restart: after ${elapsed}s $new_n/$NAMI0 new dialer AMI sockets, AMI login logged: $login"
fi
eccp_listens && pass "restart: ECCP port 20005 listens" || fail "restart: ECCP port 20005 does not listen"

# The call and its bridge survived the restart.
AFTER="$(test_channels)"
info "after restart, core show channels (name state bridge):"
printf '%s\n' "$AFTER" | sed 's/^/     |   /'
if [ "$(awk -v c="$CUST" -v b="$CUST_BRIDGE" '$1 == c && $2 == "Up" && $3 == b' <<<"$AFTER" | grep -c .)" -eq 1 ] &&
   [ "$(awk -v c="$AGENT_CHAN" -v b="$CUST_BRIDGE" '$1 == c && $2 == "Up" && $3 == b' <<<"$AFTER" | grep -c .)" -eq 1 ]; then
    pass "after restart: customer $CUST and agent $AGENT_CHAN still Up in bridge $CUST_BRIDGE"
else
    fail "after restart: the call did not survive (customer $CUST / agent $AGENT_CHAN not Up in bridge $CUST_BRIDGE)"
fi
BI="$(ast "bridge show $CUST_BRIDGE" 2>&1)"
if grep -qF "$CUST" <<<"$BI" && grep -qF "$AGENT_CHAN" <<<"$BI"; then
    pass "after restart: bridge show $CUST_BRIDGE still has both channels"
else
    fail "after restart: bridge show $CUST_BRIDGE: $(tr '\n' ' ' <<<"$BI" | cut -c1-200)"
fi

# ---- Agent state after the restart, then the customer hangs up -------------------------
# The recovered call row is open again, not duplicated, not closed early.
# The takeover runs right after the dialer's first queue enumeration: poll.
for _ in $(seq 1 20); do
    ROW1=$(sqlcc "SELECT id, status, IFNULL(datetime_init, 'NULL'), IFNULL(datetime_end, 'NULL')
        FROM call_entry WHERE id_queue_call_entry = '$QCE_ID'")
    NCC=$(sqlcc "SELECT COUNT(*) FROM current_call_entry WHERE id_call_entry = '${CE_ID0:-0}'")
    [ "$ROW1" = "$CE_ID0	activa	$CE_INIT0	NULL" ] && [ "$NCC" = 1 ] && break
    sleep 1
done
info "call_entry after restart (id, status, datetime_init, datetime_end): ${ROW1:-none}; current_call_entry rows: $NCC"
if [ "$(grep -c . <<<"$ROW1")" -eq 1 ] && [ "$ROW1" = "$CE_ID0	activa	$CE_INIT0	NULL" ] && [ "$NCC" = 1 ]; then
    pass "after restart: the same call_entry row $CE_ID0 is activa again (datetime_init $CE_INIT0 kept, no datetime_end) with one current_call_entry row"
else
    fail "after restart: call_entry '${ROW1:-none}', current_call_entry rows $NCC (expected '$CE_ID0 activa $CE_INIT0 NULL' and 1)"
fi

# The session of the old dialer is closed and exactly one login session
# (the one taken over) is open.
AUD=$(sqlcc "SELECT COUNT(*), SUM(datetime_end IS NULL) FROM audit WHERE id_agent = '$AGENT_ID' AND id_break IS NULL")
info "audit login sessions of agent $AGENT_ID after restart (total, open): $(tr '\t' ' ' <<<"$AUD")"
[ "$(cut -f2 <<<"$AUD")" = 1 ] && [ "$(cut -f1 <<<"$AUD")" -ge 2 ] &&
    pass "after restart: old audit login session closed, one open session for the taken-over agent" ||
    fail "after restart: audit login sessions (total, open) $(tr '\t' ' ' <<<"$AUD") (expected >= 2 and exactly 1 open)"

export T14_CUST="$CUST" T14_TALK="$TALK_SECS" T14_CALLID="$CE_ID0"
run_eccp status
T_END=$(date +%s)
ELAPSED=$(( T_END - T_CALL ))
for _ in $(seq 1 10); do [ -z "$(test_channels)" ] && break; sleep 1; done
left="$(test_channels)"
[ -z "$left" ] && pass "hangup: no test channel left in Asterisk" || fail "hangup: channels left: $(tr '\n' ';' <<<"$left")"

# ---- Accounting: the call is finalized and counted once ------------------------------
sleep 3
ROW=$(sqlcc "SELECT id, IFNULL(id_agent, 'NULL'), callerid, IFNULL(datetime_init, 'NULL'), IFNULL(datetime_end, 'NULL'),
        IFNULL(duration, 'NULL'), IFNULL(status, 'NULL'), IFNULL(id_campaign, 'NULL')
    FROM call_entry WHERE id_queue_call_entry = '$QCE_ID' ORDER BY id")
info "call_entry (id, id_agent, callerid, datetime_init, datetime_end, duration, status, id_campaign):"
printf '%s\n' "${ROW:-none}" | sed 's/^/     |   /'
NROWS=$(printf '%s' "$ROW" | grep -c .)
IFS=$'\t' read -r CE_ID CE_AGENT CE_CID CE_INIT CE_END CE_DUR CE_STATUS CE_CAMP <<<"$(printf '%s\n' "$ROW" | head -n 1)"
[ "$NROWS" -eq 1 ] && [ "${CE_ID:-}" = "$CE_ID0" ] &&
    pass "call_entry: exactly one row (id $CE_ID) for the call, the same row as before the restart" ||
    fail "call_entry: $NROWS row(s) for queue_call_entry $QCE_ID (expected only id $CE_ID0)"
if [ "${CE_AGENT:-}" = "$AGENT_ID" ] && [ "${CE_CID:-}" = "$CALLERID" ] && [ "${CE_STATUS:-}" = terminada ] &&
   [ "${CE_CAMP:-}" = "$CAMP_ID" ] && [ "${CE_INIT:-}" = "$CE_INIT0" ] &&
   [ "${CE_END:-NULL}" != NULL ] && [[ "${CE_DUR:-}" =~ ^[0-9]+$ ]] && [ "$CE_DUR" -gt "$TALK_SECS" ] &&
   [ "$CE_DUR" -le $(( ELAPSED + 5 )) ]; then
    pass "call_entry: finalized: agent $AGENT_ID, campaign $CAMP_ID, callerid $CALLERID, status terminada, datetime_init $CE_INIT unchanged, datetime_end $CE_END, duration $CE_DUR s (> $TALK_SECS, <= call lifetime $ELAPSED s + 5)"
else
    fail "call_entry: not finalized as expected (agent ${CE_AGENT:-}, status ${CE_STATUS:-}, datetime_end ${CE_END:-}, duration ${CE_DUR:-}; expected agent $AGENT_ID, terminada, an end time and $TALK_SECS < duration <= $ELAPSED + 5)"
fi
n=$(sqlcc "SELECT COUNT(*) FROM current_call_entry WHERE id_queue_call_entry = '$QCE_ID' OR id_agent = '$AGENT_ID'")
[ "$n" = 0 ] && pass "current_call_entry: no row left for the finished call or the agent" ||
    fail "current_call_entry: $n row(s) left after the call ended"
n=$(sqlcc "SELECT COUNT(*) FROM call_entry WHERE id_queue_call_entry = '$QCE_ID' AND (datetime_end IS NULL OR status <> 'terminada')")
[ "$n" = 0 ] && pass "call_entry: no orphan or unfinished row for the queue" || fail "call_entry: $n orphan or unfinished row(s) (no end time or status not terminada)"
PLOG=$(sqlcc "SELECT new_status FROM call_progress_log WHERE id_call_incoming = '${CE_ID:-0}' ORDER BY id")
info "call_progress_log: $(printf '%s' "${PLOG:-none}" | tr '\n' ' ')"
n=$(grep -c '^Hangup$' <<<"$PLOG")
[ "$n" -eq 1 ] && pass "call_progress_log: exactly one Hangup row for call_entry ${CE_ID:-none}" ||
    fail "call_progress_log: $n Hangup row(s) for call_entry ${CE_ID:-none} (expected 1)"
n=$(sqlcc "SELECT COUNT(*) FROM audit WHERE id_agent = '$AGENT_ID' AND datetime_end IS NULL")
[ "$n" = 0 ] && pass "audit: no open audit row left after logout" ||
    fail "audit: $n open audit row(s) left for agent $AGENT_ID after logout"

# ---- Logs since the restart -------------------------------------------------------
state="$(systemctl is-active "$UNIT" 2>/dev/null)"
DPID2="$(systemctl show -p MainPID --value "$UNIT")"
[ "$state" = active ] && [ "$DPID2" = "$DPID1" ] &&
    pass "dialer: $UNIT still active with MainPID $DPID1 (no crash after the restart)" ||
    fail "dialer: $UNIT ${state:-unknown}, MainPID $DPID1 -> $DPID2"
tail -n +"$LOG0" "$LOG" 2>/dev/null > "$TMP/dialerd.log"
journalctl -u "$UNIT" --since "$TS0" --no-pager -o cat > "$TMP/journal.log" 2>/dev/null
for src in dialerd journal; do
    f="$TMP/$src.log"
    n=$(grep -cE "$PATTERN" "$f")
    if [ "$n" -eq 0 ]; then
        pass "logs: no PHP Notice/Warning/Deprecated/Fatal/TypeError/exception lines in $src since the restart at $TS0 ($(wc -l < "$f") lines)"
    else
        fail "logs: $n PHP error lines in $src since the restart at $TS0:"
        grep -E "$PATTERN" "$f" | sed -E 's/^[0-9-]+ [0-9:]+ PID= *[0-9]+ : //' | sort | uniq -c | sort -rn | head -n 10 | sed 's/^/     | /'
    fi
done

# ---- Cleanup and leftovers ------------------------------------------------------
cleanup >/dev/null 2>&1
systemctl restart "$UNIT"
CLEANED=1
wait_active
left=$(sqlcc "SELECT
    (SELECT COUNT(*) FROM agent WHERE name = 'zz_t14_agent') +
    (SELECT COUNT(*) FROM queue_call_entry WHERE script = 'zz_t14_seed') +
    (SELECT COUNT(*) FROM campaign_entry WHERE name = 'zz_t14_in') +
    (SELECT COUNT(*) FROM eccp_authorized_clients WHERE username = 'zz_t14_eccp')")
left=$(( left + $(sqlroot asterisk -e "SELECT COUNT(*) FROM devices WHERE description = 'zz_t14_device'") ))
[ "$left" -eq 0 ] && pass "cleanup: no zz_t14 row left in call_center or asterisk.devices" ||
    fail "cleanup: $left seeded row(s) left in the DB"
aleft=""
grep -qF "$MARK_BEGIN" "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF" && aleft+=" config-markers"
ast "queue show $QUEUE" | grep "^$QUEUE has" >/dev/null && aleft+=" queue-$QUEUE"
for e in "$EP" "$UAS"; do
    ast "pjsip show endpoint $e" 2>&1 | grep "Endpoint: *$e" >/dev/null && aleft+=" endpoint-$e"
done
ast "database show QPENALTY/$QUEUE" | grep "P$EP" >/dev/null && aleft+=" astdb-qpenalty"
ast 'dialplan show cc-t14-customer' 2>&1 | grep "Queue($QUEUE" >/dev/null && aleft+=" dialplan"
ast 'core show channels concise' | grep -E "$CHANRE" >/dev/null && aleft+=" channels"
[ -z "$aleft" ] && pass "cleanup: no queue, endpoint, astdb key, dialplan or channel left" ||
    fail "cleanup: left behind:$aleft"
[ "$(systemctl is-active "$UNIT")" = active ] && pass "cleanup: $UNIT active at the end" ||
    fail "cleanup: $UNIT not active at the end"
summary
