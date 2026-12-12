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

# Phase 9 functional test T11: agent console Server-Sent Events. The console
# checkStatus request with serverevents=true
# (index.php?menu=agent_console&rawmode=yes&action=checkStatus&serverevents=true,
# served by initSSE() in modules/agent_console/libs/issabel2.lib.php through
# the Apache snippet setup/tlania-sse.conf) streams real-time updates:
#   1. seed a PJSIP agent, log it in through ECCP and open an authenticated
#      framework session whose console state is logged in as that agent;
#   2. open the SSE stream with curl -N (25 s max) through https://127.0.0.1;
#   3. the response is text/event-stream and the ':' 4 KB padding plus
#      'retry: 5000' arrive at once (no php-fpm/proxy/output buffering);
#   4. ECCP pauseagent with a temporary break: a 'data:' breakenter event for
#      that break arrives on the open stream within 10 s;
#   5. while the stream is open, the console page and a plain (long-poll)
#      checkStatus with the same session answer HTTP 200 promptly (the stream
#      does not keep the PHP session lock);
#   6. ECCP unpauseagent: a 'data:' breakexit event arrives within 10 s;
#   7. ECCP logoutagent: a 'data:' logged-out event arrives within 10 s and the
#      server ends the stream itself; a checkStatus right after it answers
#      HTTP 200 promptly with the logged-out event;
#   8. no new PHP Warning/Notice/Deprecated/Fatal/TypeError lines in the
#      Apache, php-fpm and Tlania PHP error logs, dialerd.log or the dialer
#      journal; tlania-dialer active with NRestarts unchanged.
# Cause found and fixed by this test: with the console logged in, the console
# page logged "PHP Warning: manejarSesionActiva_HTML(): Argument #2 ($smarty)
# must be passed by reference, value given" (call_user_func() passes by value;
# the handlers no longer declare &$smarty). The SSE path itself (headers,
# padding, flushing through the php-sse proxy worker, session release) needed
# no change on PHP 8.4/Apache.
# The shipped javascript.js keeps its EventSource branch commented out, so the
# test drives the endpoint directly the way a browser EventSource would.
#
# Runs as root ON the Tlania VM; from the operator machine:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/functional-t11.sh"
#
# Setup (temporary, removed before the run and on exit, so a re-run is
# idempotent; every seeded name starts with zz_t11_ or cc-t11-):
#   - PJSIP endpoint 9941 (the agent phone) whose static contact points back
#     to Asterisk itself (sip:cc-t11-uas@127.0.0.1:5060), endpoint cc-t11-uas
#     whose context answers; Asterisk queue 9898 (queues_custom.conf) and the
#     astdb dynamic member key QPENALTY/9898/agents/P9941;
#   - asterisk.devices row 9941, call_center agent PJSIP/9941 with a random
#     ECCP agent password, break zz_t11_break and a temporary ECCP client
#     zz_t11_eccp; both random passwords exist only during the run;
#   - a php-fpm session file for the web user admin (same password-less token
#     technique as tests/lab/web-smoke.sh) holding the console state.
# Database credentials are read at runtime: root from /etc/tlania.conf
# (mysqlrootpwd, for the asterisk DB) and the dialer user from
# /etc/tlania/dialer/db.conf (for call_center). They are written only to
# mode-600 option files in a private temporary directory, never printed; the
# session token and the ECCP passwords are never printed either.
# No call leaves the VM; no PSTN line is used.
#
# Environment: T11_UNIT (default tlania-dialer).
# Prints one PASS/FAIL line per check and a summary; exit 0 only when every
# check passes.
set -uo pipefail

UNIT=${T11_UNIT:-tlania-dialer}
LOG=/opt/tlania/dialer/dialerd.log
ECCP_LIB=/var/www/html/modules/agent_console/libs/ECCP.class.php
BASE=https://127.0.0.1/index.php
SESS_DIR=/var/lib/php/session-asterisk
WEBLOGS=(/var/log/apache2/error.log /var/log/php8.4-fpm.log /var/log/tlania-php/error.log)
PJSIP_CONF=/etc/asterisk/pjsip_custom.conf
QUEUES_CONF=/etc/asterisk/queues_custom.conf
EXT_CONF=/etc/asterisk/extensions_custom.conf
EP=9941
UAS=cc-t11-uas
QUEUE=9898
ECCP_ADDR=127.0.0.1:20005
STREAM_MAX=25     # curl --max-time of the SSE stream, seconds
PROMPT=3          # a "prompt" answer, seconds
EVENT_MAX=10      # an event must reach the stream within this, seconds
MARK_BEGIN='; BEGIN tests/lab/functional-t11.sh (temporary, removed on exit)'
MARK_END='; END tests/lab/functional-t11.sh'
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Notice:|Fatal error|TypeError|Uncaught'
CRASH='exited with code|terminated by signal|murió|died|worker.*(crash|restart)|Segmentation fault'
WEBPATTERN='fatal|warning|notice|deprecated|error|session_start|headers already sent|timeout'
CLIENTSTATE='clientstate[onhold]=false&clientstate[break_id]=&clientstate[calltype]=&clientstate[campaign_id]=&clientstate[callid]=&clientstate[waitingcall]=false&clientstate[consultation]=none'
CHECK_URL="$BASE?menu=agent_console&rawmode=yes&action=checkStatus&$CLIENTSTATE"

case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T11_UNIT" >&2; exit 2 ;; esac
[ "$(id -u)" -eq 0 ] || { echo "FAIL run as root on the Tlania VM (tests/lab/lab.sh exec ...)"; exit 1; }

npass=0
nfail=0
pass() { echo "PASS $*"; npass=$((npass + 1)); }
fail() { echo "FAIL $*"; nfail=$((nfail + 1)); }
ast() { asterisk -rx "$1"; }
nlines() { if [ -r "$1" ]; then wc -l < "$1"; else echo 0; fi; }
now_ms() { date +%s%3N; }
secs() { awk -v ms="$1" 'BEGIN { printf "%.2f", ms / 1000 }'; }

TMP="$(mktemp -d)"
chmod 700 "$TMP"
JAR="$TMP/jar"
SID=""
SPID=""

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
AGENT_SQL="SELECT id FROM agent WHERE name = 'zz_t11_agent'"
cleanup() {
    local ch f
    [ -n "$SPID" ] && kill "$SPID" 2>/dev/null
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
    sqlroot asterisk -e "DELETE FROM devices WHERE id = '$EP' AND description = 'zz_t11_device'"
    sqlcc "DELETE FROM current_call_entry WHERE id_agent IN ($AGENT_SQL);
        DELETE FROM call_progress_log WHERE id_agent IN ($AGENT_SQL);
        DELETE FROM audit WHERE id_agent IN ($AGENT_SQL);
        DELETE FROM audit WHERE id_break IN (SELECT id FROM \`break\` WHERE name = 'zz_t11_break');
        DELETE FROM agent WHERE name = 'zz_t11_agent';
        DELETE FROM \`break\` WHERE name = 'zz_t11_break';
        DELETE FROM eccp_authorized_clients WHERE username = 'zz_t11_eccp';"
    [ -n "$SID" ] && rm -f "$SESS_DIR/sess_$SID"
}

leftovers() {  # prints what is still seeded; empty when clean
    local f
    for f in "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF"; do
        grep -qF "$MARK_BEGIN" "$f" 2>/dev/null && echo "marker in $f"
    done
    ast "database show QPENALTY/$QUEUE/agents" 2>/dev/null | grep -q "P$EP" && echo "astdb QPENALTY/$QUEUE/agents/P$EP"
    [ "$(sqlroot asterisk -e "SELECT COUNT(*) FROM devices WHERE id = '$EP' AND description = 'zz_t11_device'")" = 0 ] ||
        echo "asterisk.devices $EP"
    [ "$(sqlcc "SELECT COUNT(*) FROM agent WHERE name = 'zz_t11_agent'")" = 0 ] || echo "call_center.agent zz_t11_agent"
    [ "$(sqlcc "SELECT COUNT(*) FROM \`break\` WHERE name = 'zz_t11_break'")" = 0 ] || echo "call_center.break zz_t11_break"
    [ "$(sqlcc "SELECT COUNT(*) FROM eccp_authorized_clients WHERE username = 'zz_t11_eccp'")" = 0 ] ||
        echo "call_center.eccp_authorized_clients zz_t11_eccp"
    [ -n "$SID" ] && [ -e "$SESS_DIR/sess_$SID" ] && echo "php session file"
    [ -n "$SPID" ] && kill -0 "$SPID" 2>/dev/null && echo "SSE curl process"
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
    echo "== T11 summary: $npass passed, $nfail failed"
    if [ "$nfail" -eq 0 ]; then echo "PASS T11"; exit 0; fi
    echo "FAIL T11"; exit 1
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
if [ -e /etc/apache2/conf-enabled/tlania-callcenter-sse.conf ]; then
    pass "precondition: Apache SSE snippet tlania-callcenter-sse.conf enabled"
else
    fail "precondition: /etc/apache2/conf-enabled/tlania-callcenter-sse.conf missing"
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
AGENT_PASS="$(head -c 32 /dev/urandom | md5sum | cut -d' ' -f1)"
export ECCP_PASS AGENT_PASS
if sqlroot asterisk -e "INSERT INTO devices (id, tech, dial, devicetype, user, description)
        VALUES ('$EP', 'pjsip', 'PJSIP/$EP', 'fixed', '$EP', 'zz_t11_device')" &&
   sqlcc "INSERT INTO agent (type, number, name, password, estatus, eccp_password)
            VALUES ('PJSIP', '$EP', 'zz_t11_agent', 'x', 'A', '$AGENT_PASS');
        INSERT INTO \`break\` (name, description, status, tipo) VALUES ('zz_t11_break', 'T11 break', 'A', 'B');
        INSERT INTO eccp_authorized_clients (username, md5_password) VALUES ('zz_t11_eccp', '$ECCP_PASS');"; then
    AGENT_ID=$(sqlcc "$AGENT_SQL")
    BREAK_ID=$(sqlcc "SELECT id FROM \`break\` WHERE name = 'zz_t11_break'")
    pass "seed: agent PJSIP/$EP (id $AGENT_ID), break zz_t11_break (id $BREAK_ID), temporary ECCP client zz_t11_eccp"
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
declare -A WSTART
for f in "${WEBLOGS[@]}"; do
    WSTART[$f]=$( [ -f "$f" ] && stat -c %s "$f" || echo 0 )
done

# ---- ECCP driver: one command per call, passwords from the environment ------
cat > "$TMP/eccp.php" <<'PHP'
<?php
require_once $argv[1];
list(, , $addr, $ep, $cmd) = $argv;
$arg = isset($argv[5]) ? $argv[5] : NULL;
$agent = "PJSIP/$ep";
function flat($x) { return ($x instanceof SimpleXMLElement) ? trim(preg_replace('/\s+/', ' ', $x->asXML())) : var_export($x, TRUE); }
$x = new ECCP();
try {
    $cr = $x->connect($addr, 'zz_t11_eccp', getenv('ECCP_PASS'));
} catch (Exception $e) {
    echo 'connect threw '.get_class($e).': '.$e->getMessage()."\n";
    exit(1);
}
if (!isset($cr->success)) { echo 'login failed: '.flat($cr)."\n"; exit(1); }
$x->setAgentNumber($agent);
$x->setAgentPass(getenv('AGENT_PASS'));
switch ($cmd) {
case 'login':   $r = $x->loginagent($ep); break;
case 'pause':   $r = $x->pauseagent($arg); break;
case 'unpause': $r = $x->unpauseagent(); break;
case 'logout':  $r = $x->logoutagent(); break;
default:        $r = $x->getagentstatus($agent); break;
}
$ok = ($r instanceof SimpleXMLElement) && !isset($r->failure);
echo ($cmd === 'status' ? (string)$r->status : flat($r))."\n";
try { $x->disconnect(); } catch (Exception $e) { }
exit($ok ? 0 : 1);
PHP
eccp() {  # cmd [arg]; prints the reply, returns 0 on success
    php8.4 -d error_reporting=E_ALL -d display_errors=1 "$TMP/eccp.php" "$ECCP_LIB" "$ECCP_ADDR" "$EP" "$@" 2>&1 |
        tee -a "$TMP/eccp.out"
    return "${PIPESTATUS[0]}"
}

# ---- (1) Agent login through ECCP -------------------------------------------
out="$(eccp login)"
st=""
for _ in $(seq 1 20); do
    st="$(eccp status)"
    [ "$st" = online ] && break
    sleep 1
done
if [ "$st" = online ]; then
    pass "login: ECCP loginagent PJSIP/$EP, getagentstatus online"
else
    fail "login: agent PJSIP/$EP status '${st:-none}' after loginagent ($out)"
    summary
fi

# ---- (1) Authenticated console session for that agent --------------------------
curl -sk -o /dev/null -c "$JAR" "$BASE"
SID="$(awk '$6 == "tlaniaSession" { print $7 }' "$JAR" | tail -n 1)"
if [ -n "$SID" ] && [ -f "$SESS_DIR/sess_$SID" ]; then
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
        $cc = array(
            "estado_consola" => "logged-in", "agente" => "PJSIP/".$argv[2],
            "agente_nombre" => "zz_t11_agent", "extension" => $argv[2],
            "ultimo_calltype" => NULL, "ultimo_callid" => NULL,
            "ultimo_callsurvey" => NULL, "ultimo_campaignform" => NULL,
            "break_acumulado" => 0, "break_iniciado" => NULL);
        $data = "tlania_user|".serialize("admin")."tlania_pass|".serialize($tok).
            "callcenter|".serialize($cc);
        exit(file_put_contents($argv[1], $data) === FALSE ? 1 : 0);
    ' "$SESS_DIR/sess_$SID" "$EP" && sessok=1 || sessok=0
else
    sessok=0
fi
if [ "$sessok" = 1 ]; then
    pass "session: framework session for admin with the console logged in as PJSIP/$EP"
else
    fail "session: could not create the authenticated framework session"
    summary
fi

# ---- Stream helpers -------------------------------------------------------------
# Decoded events of every 'data:' line so far, one "event break_id" per line.
cat > "$TMP/events.php" <<'PHP'
<?php
foreach (file($argv[1], FILE_IGNORE_NEW_LINES) ?: array() as $l) {
    if (strncmp($l, 'data: ', 6) != 0) continue;
    $d = json_decode(substr($l, 6), TRUE);
    if (!is_array($d)) { echo "undecodable\n"; continue; }
    foreach ($d as $e) echo (isset($e['event']) ? $e['event'] : '?').' '.(isset($e['break_id']) ? $e['break_id'] : '-')."\n";
}
PHP
events() { php8.4 "$TMP/events.php" "$TMP/stream.out"; }
wait_event() {  # regex timeout_s; sets ELAPSED (ms); 0 when an event line matches
    local t0 lim
    t0=$(now_ms); lim=$(( t0 + $2 * 1000 ))
    while [ "$(now_ms)" -lt "$lim" ]; do
        events | grep -qE "$1" && { ELAPSED=$(( $(now_ms) - t0 )); return 0; }
        sleep 0.1
    done
    ELAPSED=$(( $(now_ms) - t0 ))
    return 1
}
second_request() {  # label url; checks HTTP 200 within PROMPT s, not the login form
    local out code t open
    out="$(curl -gsk -b "$JAR" --max-time 30 -D "$TMP/req.hdr" -o "$TMP/req.body" -w '%{http_code} %{time_total}' "$2")"
    code="${out% *}"; t="${out#* }"
    open=closed; [ -n "$SPID" ] && kill -0 "$SPID" 2>/dev/null && open=open
    if [ "$code" = 200 ] && awk -v t="$t" -v l="$PROMPT" 'BEGIN { exit !(t < l) }' &&
       ! grep -q 'input_user' "$TMP/req.body"; then
        pass "session: $1 HTTP $code in ${t}s (stream $open, no session lock wait)"
        return 0
    fi
    fail "session: $1 HTTP $code in ${t}s (stream $open; limit ${PROMPT}s)"
    return 1
}

# ---- (2) Open the SSE stream ----------------------------------------------------
SSE_URL="$CHECK_URL&serverevents=true"
: > "$TMP/stream.out"
T_OPEN=$(now_ms)
curl -gsk -N -b "$JAR" --max-time "$STREAM_MAX" -D "$TMP/stream.hdr" -o "$TMP/stream.out" "$SSE_URL" &
SPID=$!

# ---- (3) Headers and unbuffered prelude -------------------------------------------
got=0
while [ $(( $(now_ms) - T_OPEN )) -lt $(( PROMPT * 1000 )) ]; do
    grep -q '^retry: 5000$' "$TMP/stream.out" && { got=1; break; }
    sleep 0.05
done
T_PRE=$(( $(now_ms) - T_OPEN ))
if [ "$got" = 1 ] && kill -0 "$SPID" 2>/dev/null; then
    pass "stream: ':' padding and 'retry: 5000' received after $(secs "$T_PRE")s while the stream stays open (unbuffered, timeout ${STREAM_MAX}s)"
else
    fail "stream: no 'retry: 5000' within ${PROMPT}s (got $(wc -c < "$TMP/stream.out") bytes: $(head -c 120 "$TMP/stream.out" | tr -s ' \n' ' '))"
fi
pad="$(head -n 1 "$TMP/stream.out")"
if [ "${pad:0:1}" = ":" ] && [ "${#pad}" -ge 4097 ]; then
    pass "stream: first line is the ':' comment with ${#pad} bytes of padding"
else
    fail "stream: first line is not the ':' 4 KB padding comment (${#pad} bytes)"
fi
hcode="$(head -n 1 "$TMP/stream.hdr" | awk '{ print $2 }')"
ctype="$(grep -i '^content-type:' "$TMP/stream.hdr" | tail -n 1 | tr -d '\r' | cut -d' ' -f2-)"
if [ "$hcode" = 200 ] && [[ "$ctype" == text/event-stream* ]]; then
    pass "stream: HTTP $hcode, Content-Type $ctype"
else
    fail "stream: HTTP ${hcode:-none}, Content-Type '${ctype:-none}' (expected 200 text/event-stream)"
fi
if grep -qi '^content-encoding:' "$TMP/stream.hdr"; then
    fail "stream: response is compressed ($(grep -i '^content-encoding:' "$TMP/stream.hdr" | tr -d '\r'))"
else
    pass "stream: no Content-Encoding (no gzip buffering)"
fi
if [ "$(events | wc -l)" -eq 0 ]; then
    pass "stream: no event before any state change (idle agent, matching clientstate)"
else
    fail "stream: unexpected events before any state change: $(events | paste -sd, -)"
fi

# ---- (4) ECCP pause -> breakenter on the stream -----------------------------------
out="$(eccp pause "$BREAK_ID")" || fail "pause: ECCP pauseagent failed: $out"
if wait_event "^breakenter $BREAK_ID\$" "$EVENT_MAX"; then
    pass "event: ECCP pauseagent (break $BREAK_ID) -> 'data:' breakenter break_id $BREAK_ID after $(secs "$ELAPSED")s"
else
    fail "event: no breakenter for break $BREAK_ID within ${EVENT_MAX}s (events: $(events | paste -sd, -))"
fi

# ---- (5) The same session answers while the stream is open -------------------------
second_request "console page menu=agent_console" "$BASE?menu=agent_console"
grep -qiE 'Fatal error|Warning: |Deprecated: |Notice: ' "$TMP/req.body" &&
    fail "session: PHP error text in the console page"
# A stale clientstate (no break) makes the long poll answer at once.
if second_request "checkStatus without serverevents" "$CHECK_URL"; then
    if grep -q '"breakenter"' "$TMP/req.body" && grep -qi '^content-type: application/json' "$TMP/req.hdr"; then
        pass "session: long-poll checkStatus returns JSON with the current breakenter state"
    else
        fail "session: long-poll checkStatus body: $(head -c 200 "$TMP/req.body")"
    fi
fi

# ---- (6) ECCP unpause -> breakexit ---------------------------------------------------
out="$(eccp unpause)" || fail "unpause: ECCP unpauseagent failed: $out"
if wait_event '^breakexit ' "$EVENT_MAX"; then
    pass "event: ECCP unpauseagent -> 'data:' breakexit after $(secs "$ELAPSED")s"
else
    fail "event: no breakexit within ${EVENT_MAX}s (events: $(events | paste -sd, -))"
fi

# ---- (7) ECCP logout -> logged-out, the server closes the stream ---------------------
if kill -0 "$SPID" 2>/dev/null; then
    pass "stream: still open $(secs $(( $(now_ms) - T_OPEN )))s after it started"
else
    fail "stream: closed before the logout check"
fi
out="$(eccp logout)" || fail "logout: ECCP logoutagent failed: $out"
if wait_event '^logged-out ' "$EVENT_MAX"; then
    pass "event: ECCP logoutagent -> 'data:' logged-out after $(secs "$ELAPSED")s"
else
    fail "event: no logged-out within ${EVENT_MAX}s (events: $(events | paste -sd, -))"
fi
closed=0
for _ in $(seq 1 50); do kill -0 "$SPID" 2>/dev/null || { closed=1; break; }; sleep 0.1; done
T_END=$(( $(now_ms) - T_OPEN ))
if [ "$closed" = 1 ] && [ "$T_END" -lt $(( STREAM_MAX * 1000 )) ]; then
    pass "stream: server ended the stream after the logged-out event ($(secs "$T_END")s, before the ${STREAM_MAX}s timeout)"
else
    fail "stream: still open $(secs "$T_END")s after start, after the logged-out event"
fi
wait "$SPID" 2>/dev/null
SPID=""
if grep -qiE 'Fatal error|Warning: |Deprecated: |Notice: |session_start|undecodable' "$TMP/stream.out" ||
   events | grep -q undecodable; then
    fail "stream: PHP error text or undecodable data in the stream"
else
    pass "stream: $(events | wc -l) events, all 'data:' lines decode as JSON, no PHP error text"
fi
if second_request "checkStatus right after the stream closed" "$CHECK_URL"; then
    if grep -q '"logged-out"' "$TMP/req.body"; then
        pass "session: the console state is logged out after the agent logout"
    else
        fail "session: checkStatus after logout body: $(head -c 200 "$TMP/req.body")"
    fi
fi
if grep -qF "$ECCP_PASS" "$TMP/eccp.out" || grep -qF "$AGENT_PASS" "$TMP/eccp.out" "$TMP/stream.out"; then
    fail "secrets: an ECCP password appears in the client or stream output"
fi
grep -qE "$PATTERN" "$TMP/eccp.out" && fail "eccp: PHP error lines in the ECCP driver output"
unset ECCP_PASS AGENT_PASS

# ---- (8) Logs and dialer health ---------------------------------------------------------
sleep 2
for f in "${WEBLOGS[@]}"; do
    [ -f "$f" ] || continue
    new="$(tail -c +"$(( WSTART[$f] + 1 ))" "$f")"
    if grep -qiE "$WEBPATTERN" <<<"$new"; then
        fail "logs: new error lines in $f:"
        grep -iE "$WEBPATTERN" <<<"$new" | head -n 10 | sed 's/^/     | /'
    else
        pass "logs: no new PHP error lines in $f"
    fi
done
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

# ---- Cleanup and verification ---------------------------------------------------------
cleanup >/dev/null 2>&1
restart_dialer
wait_active
CLEANED=1
left="$(leftovers)"
if [ -z "$left" ]; then
    pass "cleanup: seeded endpoints, queue, astdb key, devices/agent/break/ECCP client rows and session file removed"
else
    fail "cleanup: still present: $(echo "$left" | paste -sd, -)"
fi
state="$(systemctl is-active "$UNIT" 2>/dev/null)"
[ "$state" = active ] && pass "dialer: $UNIT active after cleanup" || fail "dialer: $UNIT ${state:-unknown} after cleanup"
summary
