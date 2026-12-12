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

# Phase 9 functional test T10: ECCP client over TLS. A PHP 8.4 ECCP client
# (modules/agent_console/libs/ECCP.class.php, the library every
# eccp-examples/ script uses, plus the examples agentstatus.php and
# hangup.php themselves) talks to the dialer on 127.0.0.1:20005:
#   1. TLS handshake to 127.0.0.1:20005 (self-signed certificate accepted);
#   2. ECCP login with a temporary ECCP client: success + app_cookie;
#   3. getagentstatus of the seeded agent: success reply, status offline
#      (library call and eccp-examples/agentstatus.php);
#   4. loginagent PJSIP/<ext>, getagentstatus reports online; hangup with no
#      active call returns the documented error 417 "Agent not in call"
#      (library call and eccp-examples/hangup.php), the dialer stays up;
#   5. logoutagent, getagentstatus reports offline, ECCP logout.
#
# Runs as root ON the Tlania VM; from the operator machine:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/functional-t10.sh"
#
# Setup (temporary, removed before the run and on exit, so a re-run is
# idempotent; every seeded name starts with zz_t10_ or cc-t10-):
#   - PJSIP endpoint 9940 (the agent phone) whose static contact points back
#     to Asterisk itself (sip:cc-t10-uas@127.0.0.1:5060), endpoint cc-t10-uas
#     whose context answers; Asterisk queue 9899 (queues_custom.conf) and the
#     astdb dynamic member key QPENALTY/9899/agents/P9940;
#   - asterisk.devices row 9940, call_center agent PJSIP/9940 (no ECCP agent
#     password) and a temporary ECCP client zz_t10_eccp whose random password
#     exists only during the run and is never printed.
# Database credentials are read at runtime: root from /etc/tlania.conf
# (mysqlrootpwd, for the asterisk DB) and the dialer user from
# /etc/tlania/dialer/db.conf (for call_center). They are written only to
# mode-600 option files in a private temporary directory, never printed.
# No call leaves the VM; no PSTN line is used.
#
# Around the ECCP session it checks: no new PHP Warning/Notice/Deprecated/
# Fatal/TypeError or worker-crash lines in dialerd.log or the unit journal,
# tlania-dialer active with NRestarts unchanged during the ECCP session.
#
# Environment: T10_UNIT (default tlania-dialer).
# Prints one PASS/FAIL line per check and a summary; exit 0 only when every
# check passes.
set -uo pipefail

UNIT=${T10_UNIT:-tlania-dialer}
LOG=/opt/tlania/dialer/dialerd.log
ECCP_LIB=/var/www/html/modules/agent_console/libs/ECCP.class.php
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
EXAMPLES="$SRC/setup/dialer_process/dialer/eccp-examples"
PJSIP_CONF=/etc/asterisk/pjsip_custom.conf
QUEUES_CONF=/etc/asterisk/queues_custom.conf
EXT_CONF=/etc/asterisk/extensions_custom.conf
EP=9940
UAS=cc-t10-uas
QUEUE=9899
ECCP_ADDR=127.0.0.1:20005
MARK_BEGIN='; BEGIN tests/lab/functional-t10.sh (temporary, removed on exit)'
MARK_END='; END tests/lab/functional-t10.sh'
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Notice:|Fatal error|TypeError|Uncaught'
CRASH='exited with code|terminated by signal|murió|died|worker.*(crash|restart)|Segmentation fault'

case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T10_UNIT" >&2; exit 2 ;; esac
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
        grep -E "^PJSIP/($EP|$UAS)-"); do
        ast "channel request hangup $ch" >/dev/null
    done
    for f in "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF"; do
        grep -qF "$MARK_BEGIN" "$f" 2>/dev/null && sed -i "\\|^${MARK_BEGIN}\$|,\\|^${MARK_END}\$|d" "$f"
    done
    ast 'module reload res_pjsip.so' >/dev/null
    ast 'module reload app_queue.so' >/dev/null
    ast 'dialplan reload' >/dev/null
    ast "database del QPENALTY/$QUEUE/agents P$EP" >/dev/null
    sqlroot asterisk -e "DELETE FROM devices WHERE id = '$EP' AND description = 'zz_t10_device'"
    sqlcc "DELETE FROM current_call_entry WHERE id_agent IN (SELECT id FROM agent WHERE name = 'zz_t10_agent');
        DELETE FROM call_progress_log WHERE id_agent IN (SELECT id FROM agent WHERE name = 'zz_t10_agent');
        DELETE FROM audit WHERE id_agent IN (SELECT id FROM agent WHERE name = 'zz_t10_agent');
        DELETE FROM agent WHERE name = 'zz_t10_agent';
        DELETE FROM eccp_authorized_clients WHERE username = 'zz_t10_eccp';"
}

leftovers() {  # prints what is still seeded; empty when clean
    local f
    for f in "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF"; do
        grep -qF "$MARK_BEGIN" "$f" 2>/dev/null && echo "marker in $f"
    done
    ast "database show QPENALTY/$QUEUE/agents" 2>/dev/null | grep -q "P$EP" && echo "astdb QPENALTY/$QUEUE/agents/P$EP"
    [ "$(sqlroot asterisk -e "SELECT COUNT(*) FROM devices WHERE id = '$EP' AND description = 'zz_t10_device'")" = 0 ] ||
        echo "asterisk.devices $EP"
    [ "$(sqlcc "SELECT COUNT(*) FROM agent WHERE name = 'zz_t10_agent'")" = 0 ] || echo "call_center.agent zz_t10_agent"
    [ "$(sqlcc "SELECT COUNT(*) FROM eccp_authorized_clients WHERE username = 'zz_t10_eccp'")" = 0 ] ||
        echo "call_center.eccp_authorized_clients zz_t10_eccp"
}

wait_active() {
    for _ in $(seq 1 30); do [ "$(systemctl is-active "$UNIT")" = active ] && break; sleep 1; done
}

restart_dialer() {
    local start
    start=$(( $(nlines "$LOG") + 1 ))
    systemctl restart "$UNIT"
    for _ in $(seq 1 30); do
        tail -n +"$start" "$LOG" 2>/dev/null | grep -q 'ECCPProcess.*process started normally' && break
        sleep 2
    done
    sleep 3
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
    echo "== T10 summary: $npass passed, $nfail failed"
    if [ "$nfail" -eq 0 ]; then echo "PASS T10"; exit 0; fi
    echo "FAIL T10"; exit 1
}

# ---- Preconditions ----------------------------------------------------------
state="$(systemctl is-active "$UNIT" 2>/dev/null)"
if [ "$state" = active ]; then
    pass "precondition: $UNIT active"
else
    fail "precondition: systemctl is-active $UNIT = ${state:-unknown} (expected active)"
    summary
fi
[ -r "$ECCP_LIB" ] && pass "precondition: ECCP client library $ECCP_LIB present" || { fail "precondition: $ECCP_LIB missing"; summary; }
if [ -r "$EXAMPLES/agentstatus.php" ] && [ -r "$EXAMPLES/hangup.php" ]; then
    pass "precondition: eccp-examples agentstatus.php and hangup.php present in $EXAMPLES"
else
    fail "precondition: eccp-examples not found in $EXAMPLES"
    summary
fi
if sqlcc "SELECT 1" >/dev/null 2>&1 && sqlroot asterisk -e "SELECT 1" >/dev/null 2>&1; then
    pass "precondition: call_center (db.conf user) and asterisk (tlania.conf root) DB logins work"
else
    fail "precondition: DB login with the credentials of /etc/tlania/dialer/db.conf or /etc/tlania.conf failed"
    summary
fi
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
    "[$UAS]" \
    "exten => $UAS,1,Answer()" \
    ' same => n,Wait(30)' \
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
    [ -z "$missing" ] && break
    # Right after a boot or a fresh install a reload can be dropped; retry it.
    [ $((i % 5)) -eq 0 ] && { ast 'module reload res_pjsip.so'; ast 'module reload app_queue.so'; ast 'dialplan reload'; } >/dev/null
    sleep 1
done
if [ -z "$missing" ]; then
    pass "seed: PJSIP endpoints $EP/$UAS and queue $QUEUE loaded"
else
    fail "seed: not loaded in Asterisk after 20 s:$missing"
    summary
fi

# ---- Seed DB ----------------------------------------------------------------
ECCP_PASS="$(head -c 32 /dev/urandom | md5sum | cut -d' ' -f1)"
export ECCP_PASS
if sqlroot asterisk -e "INSERT INTO devices (id, tech, dial, devicetype, user, description)
        VALUES ('$EP', 'pjsip', 'PJSIP/$EP', 'fixed', '$EP', 'zz_t10_device')" &&
   sqlcc "INSERT INTO agent (type, number, name, password, estatus) VALUES ('PJSIP', '$EP', 'zz_t10_agent', 'x', 'A');
        INSERT INTO eccp_authorized_clients (username, md5_password) VALUES ('zz_t10_eccp', '$ECCP_PASS');"; then
    AGENT_ID=$(sqlcc "SELECT id FROM agent WHERE name = 'zz_t10_agent'")
    pass "seed: agent PJSIP/$EP (id $AGENT_ID), temporary ECCP client zz_t10_eccp"
else
    fail "seed: DB inserts failed"
    summary
fi

# Restart so the dialer loads the agent and its queue membership.
restart_dialer
wait_active

NR0="$(systemctl show -p NRestarts --value "$UNIT")"
PID0="$(systemctl show -p MainPID --value "$UNIT")"
TS0="$(date '+%Y-%m-%d %H:%M:%S')"
LOG0=$(( $(nlines "$LOG") + 1 ))

# ---- ECCP session over TLS -------------------------------------------------
cat > "$TMP/t10.php" <<'PHP'
<?php
require_once $argv[1];
list(, , $addr, $ep, $examples) = $argv;
$agent = "PJSIP/$ep";
$fail = 0;
function out($ok, $msg) { global $fail; echo ($ok ? "PASS " : "FAIL ").$msg."\n"; if (!$ok) $fail++; }
function flat($x) { return ($x instanceof SimpleXMLElement) ? trim(preg_replace('/\s+/', ' ', $x->asXML())) : var_export($x, TRUE); }
function example($examples, $script, $args) {
    // The ECCP password reaches the example through the environment only.
    $cmd = 'php8.4 -d error_reporting=E_ALL -d display_errors=1 '.escapeshellarg("$examples/$script");
    foreach ($args as $a) $cmd .= ' '.escapeshellarg($a);
    return (string)shell_exec("timeout 30 $cmd 2>&1");
}
function status_ok($r) {
    return ($r instanceof SimpleXMLElement) && !isset($r->failure) && isset($r->status);
}

// (1) Bare TLS handshake, self-signed certificate accepted.
$ctx = stream_context_create(array('ssl' => array(
    'verify_peer' => FALSE, 'verify_peer_name' => FALSE, 'allow_self_signed' => TRUE,
    'capture_peer_cert' => TRUE)));
$h = @stream_socket_client("tls://$addr", $errno, $errstr, 10, STREAM_CLIENT_CONNECT, $ctx);
if ($h) {
    $meta = stream_get_meta_data($h);
    $crypto = isset($meta['crypto']) ? $meta['crypto'] : array();
    $params = stream_context_get_params($h);
    $cert = isset($params['options']['ssl']['peer_certificate'])
        ? openssl_x509_parse($params['options']['ssl']['peer_certificate']) : FALSE;
    $proto = isset($crypto['protocol']) ? $crypto['protocol'] : '';
    out(preg_match('/^TLSv1\.[23]$/', $proto) === 1,
        "tls: handshake to $addr, protocol ".($proto === '' ? 'unknown' : $proto).
        ', cipher '.(isset($crypto['cipher_name']) ? $crypto['cipher_name'] : 'unknown').
        ', peer certificate CN '.(isset($cert['subject']['CN']) ? $cert['subject']['CN'] : 'unknown'));
    fclose($h);
} else {
    out(FALSE, "tls: handshake to $addr failed: ($errno) $errstr");
    exit(1);
}

// (2) ECCP login.
$x = new ECCP();
try {
    $cr = $x->connect($addr, 'zz_t10_eccp', getenv('ECCP_PASS'));
} catch (Exception $e) {
    out(FALSE, 'login: ECCP connect/login threw '.get_class($e).': '.$e->getMessage());
    exit(1);
}
$cookie = isset($cr->app_cookie) ? (string)$cr->app_cookie : '';
out(isset($cr->success) && !isset($cr->failure) && $cookie !== '',
    'login: ECCP login zz_t10_eccp over TLS: '.(isset($cr->failure)
        ? 'failure '.$cr->failure->code.' '.$cr->failure->message
        : (isset($cr->success) ? 'success' : 'no success element').', app_cookie '.($cookie === '' ? 'missing' : 'present')));
if (!isset($cr->success)) exit(1);

$x->setAgentNumber($agent);
$x->setAgentPass('');

// (3) getagentstatus before the agent login.
$r = $x->getagentstatus($agent);
out(status_ok($r) && (string)$r->status === 'offline',
    "getagentstatus: $agent before login: ".flat($r));
$o = example($examples, 'agentstatus.php', array($agent));
out(preg_match('/\[status\]\s*=>\s*offline\b/', $o) === 1 && stripos($o, 'failure') === FALSE,
    "example: eccp-examples/agentstatus.php $agent reports status offline");
if (preg_match('/^(PHP )?(Warning|Notice|Deprecated|Fatal error)|TypeError|Uncaught/m', $o)) echo "EXAMPLEERR agentstatus.php\n$o\n";

// (4) loginagent, getagentstatus online, hangup without a call.
$r = $x->loginagent($ep);
out(($r instanceof SimpleXMLElement) && !isset($r->failure), "loginagent: $agent extension $ep: ".flat($r));
$status = '';
for ($i = 0; $i < 20; $i++) {
    $r = $x->getagentstatus($agent);
    $status = (string)$r->status;
    if ($status === 'online') break;
    sleep(1);
}
out(status_ok($r) && $status === 'online', "getagentstatus: $agent after login: ".flat($r));
$o = example($examples, 'agentstatus.php', array($agent));
out(preg_match('/\[status\]\s*=>\s*online\b/', $o) === 1,
    "example: eccp-examples/agentstatus.php $agent reports status online");

$r = $x->hangup();
out(($r instanceof SimpleXMLElement) && isset($r->failure) && (string)$r->failure->code === '417'
    && (string)$r->failure->message === 'Agent not in call',
    "hangup: $agent with no active call returns the documented error: ".flat($r));
$o = example($examples, 'hangup.php', array($agent, ''));
out(preg_match('/\[code\]\s*=>\s*417\b/', $o) === 1 && strpos($o, 'Agent not in call') !== FALSE,
    "example: eccp-examples/hangup.php $agent returns failure 417 Agent not in call");
if (preg_match('/^(PHP )?(Warning|Notice|Deprecated|Fatal error)|TypeError|Uncaught/m', $o)) echo "EXAMPLEERR hangup.php\n$o\n";

// The session still answers after the error (the worker did not die).
$r = $x->getagentstatus($agent);
out(status_ok($r) && (string)$r->status === 'online', "getagentstatus: $agent still online after the hangup error: ".flat($r));

// (5) logoutagent, getagentstatus offline, ECCP logout.
$r = $x->logoutagent();
$status = '';
for ($i = 0; $i < 20; $i++) {
    $s = $x->getagentstatus($agent);
    $status = (string)$s->status;
    if ($status === 'offline') break;
    sleep(1);
}
out(($r instanceof SimpleXMLElement) && !isset($r->failure) && status_ok($s) && $status === 'offline',
    "logoutagent: ".flat($r)."; getagentstatus $agent: ".flat($s));
try {
    $x->disconnect();
    out(TRUE, 'logout: ECCP logout and disconnect');
} catch (Exception $e) {
    out(FALSE, 'logout: ECCP disconnect threw '.get_class($e).': '.$e->getMessage());
}
exit($fail == 0 ? 0 : 1);
PHP
ECCP_SERVER="$ECCP_ADDR" ECCP_USER=zz_t10_eccp \
    php8.4 -d error_reporting=E_ALL -d display_errors=1 "$TMP/t10.php" \
    "$ECCP_LIB" "$ECCP_ADDR" "$EP" "$EXAMPLES" > "$TMP/eccp.out" 2>&1
grep -E '^(PASS|FAIL) ' "$TMP/eccp.out"
npass=$(( npass + $(grep -c '^PASS ' "$TMP/eccp.out") ))
nfail=$(( nfail + $(grep -c '^FAIL ' "$TMP/eccp.out") ))
if grep -q '^EXAMPLEERR ' "$TMP/eccp.out" || grep -vE '^(PASS|FAIL) ' "$TMP/eccp.out" | grep -qE "$PATTERN"; then
    fail "eccp: PHP error lines in the ECCP client or example output:"
    grep -E "$PATTERN" "$TMP/eccp.out" | head -n 10 | sed 's/^/     | /'
fi
if [ "$(grep -c '^\(PASS\|FAIL\) ' "$TMP/eccp.out")" -lt 12 ]; then
    fail "eccp: the ECCP client stopped early; output:"
    grep -vE '^(PASS|FAIL) ' "$TMP/eccp.out" | head -n 20 | sed 's/^/     | /'
fi
if grep -qF "$ECCP_PASS" "$TMP/eccp.out"; then
    fail "eccp: the ECCP password appears in the client output"
fi
unset ECCP_PASS

# ---- Dialer health during the session ------------------------------------
sleep 3
state="$(systemctl is-active "$UNIT" 2>/dev/null)"
NR1="$(systemctl show -p NRestarts --value "$UNIT")"
PID1="$(systemctl show -p MainPID --value "$UNIT")"
if [ "$state" = active ] && [ "$NR1" = "$NR0" ] && [ "$PID1" = "$PID0" ]; then
    pass "dialer: $UNIT active, NRestarts $NR0 -> $NR1, MainPID unchanged (no crash restart)"
else
    fail "dialer: $UNIT ${state:-unknown}, NRestarts $NR0 -> $NR1, MainPID $PID0 -> $PID1"
fi
tail -n +"$LOG0" "$LOG" > "$TMP/dialerd.new" 2>/dev/null
nd=$(grep -cE "$PATTERN|$CRASH" "$TMP/dialerd.new")
if [ "$nd" -eq 0 ]; then
    pass "dialerd.log: no new PHP Warning/Notice/Deprecated/Fatal/TypeError or worker-crash lines ($(wc -l < "$TMP/dialerd.new") new lines)"
else
    fail "dialerd.log: $nd new error lines:"
    grep -E "$PATTERN|$CRASH" "$TMP/dialerd.new" | sort | uniq -c | sort -rn | head -n 20 | sed 's/^/     | /'
fi
journalctl -u "$UNIT" --since "$TS0" --no-pager -o cat > "$TMP/journal.new" 2>/dev/null
nj=$(grep -cE "$PATTERN|$CRASH" "$TMP/journal.new")
if [ "$nj" -eq 0 ]; then
    pass "journal: no PHP Warning/Notice/Deprecated/Fatal/TypeError or crash lines in journalctl -u $UNIT since $TS0"
else
    fail "journal: $nj error lines since $TS0:"
    grep -E "$PATTERN|$CRASH" "$TMP/journal.new" | sort | uniq -c | sort -rn | head -n 20 | sed 's/^/     | /'
fi

# ---- Cleanup and verification -------------------------------------------------
cleanup >/dev/null 2>&1
restart_dialer
wait_active
CLEANED=1
left="$(leftovers)"
if [ -z "$left" ]; then
    pass "cleanup: seeded endpoints, queue, astdb key, devices/agent/ECCP client rows removed"
else
    fail "cleanup: still present: $(echo "$left" | paste -sd, -)"
fi
state="$(systemctl is-active "$UNIT" 2>/dev/null)"
[ "$state" = active ] && pass "dialer: $UNIT active after cleanup" || fail "dialer: $UNIT ${state:-unknown} after cleanup"
summary
