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

# Phase 9 functional test T17: outbound campaign through the DAHDI/FXO trunk
# of VM 205 (Wildcard TDM410P). Only DAHDI channel 3 has a live analog line
# (channels 1, 2 and 4 are in red alarm), so the campaign trunk is DAHDI/3 and
# the dialer originates DAHDI/3/<number>. A real person answers that number:
# the run places exactly ONE real call (campaign retries 1 = one attempt, no
# retry), ring timeout 25 s (dialer.timeout_originate), and the call is hung
# up at most T17_MAXUP seconds (default 55) after the line went Up.
#
# Runs as root ON VM 205; from the operator machine (steps in
# tests/functional/T17.md):
#   export PATH=$HOME/.config/tlania/bin:$PATH LAB_VM=tlania-vm205 LAB_VMID=205
#   tests/lab/lab.sh fresh
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/functional-t17.sh" \
#       < ~/.config/tlania/pstn-test-number
#
# The number (PSTN_TEST_NUMBER in this text) is read at run time, in this
# order, from: $T17_NUMBER, the file $T17_NUMBER_FILE (default
# /root/.config/tlania/pstn-test-number on the VM) or the first line of
# stdin. It is never written to the repository: every line this script
# prints goes through a filter that replaces it with PSTN_TEST_NUMBER, the
# temporary files that hold it are removed on exit, and the log files and
# CDR/CEL rows of the run that contain it are redacted the same way at the
# end (then checked).
#
# Setup (temporary, removed before the run and on exit; every seeded name
# starts with zz_t17_ or cc-t17-):
#   - PJSIP endpoint 9917 (the agent phone) whose static contact points back
#     to Asterisk itself (sip:cc-t17-uas@127.0.0.1:5060, from_user
#     cc-t17-uas) and endpoint cc-t17-uas whose context answers, talks
#     T17_TALK seconds and hangs up (the agent side ends the call);
#   - Asterisk queue 9899 (queues_custom.conf), astdb member key
#     QPENALTY/9899/agents/P9917, dialplan context cc-t17-campaign (exten
#     9899 runs Queue(9899), the campaign context);
#   - asterisk.devices row 9917, call_center agent PJSIP/9917, a temporary
#     ECCP client (random password, never printed), valor_config
#     dialer.timeout_originate = 25 (restored afterwards) and the outgoing
#     campaign zz_t17_out (trunk DAHDI/3, context cc-t17-campaign, queue
#     9899, retries 1, max_canales 1) with the single number.
# Credentials are read at runtime exactly like functional-t5.sh (root from
# /etc/tlania.conf, dialer user from /etc/tlania/dialer/db.conf, AMI admin
# password read by the AMI listener) and never printed.
#
# Flow: restart the dialer, start an AMI event listener, ECCP loginagent
# PJSIP/9917, set the campaign active, watch `core show channels` every
# second (a DAHDI/3 channel Up for T17_MAXUP seconds or alive for 90 s is
# hung up by the watchdog) until the campaign is finished or T17_TIMEOUT
# expires, logout; then check the AMI events, the calls row, the CDR, the
# dialer log, clean up, redact and check the logs.
#
# Outcome: an analog FXO line has no answer supervision, so Asterisk marks
# DAHDI/3 Up as soon as the digits are sent and the call goes to the agent;
# the outcome "answered" then means "line Up and bridged to the agent". If
# the line does not go Up (busy, no dial tone, ring timeout) the observed
# result is recorded as "no answer" and asserted as such (Failure/NoAnswer,
# no agent, one attempt), without any retry.
#
# Environment: T17_UNIT (default tlania-dialer), T17_TALK (agent talk time,
# default 30, 11..45), T17_MAXUP (watchdog, default 55, at most 58),
# T17_TIMEOUT (seconds to wait for the campaign to finish, default 150),
# T17_DRYRUN=1 (no real call: trunk Local/$OUTNUM$@cc-t17-fake to a fake
# number that answers, DAHDI checks skipped; prints DRYRUN T17, never PASS).
# Prints one PASS/FAIL line per check and a summary; exit 0 only when every
# check passes.
set -uo pipefail

UNIT=${T17_UNIT:-tlania-dialer}
TALK=${T17_TALK:-30}
MAXUP=${T17_MAXUP:-55}
TIMEOUT=${T17_TIMEOUT:-150}
DRYRUN=${T17_DRYRUN:-0}
RING=25
MAXLIFE=90

case "$TALK" in ''|*[!0-9]*) echo "T17_TALK must be a number of seconds" >&2; exit 2 ;; esac
case "$MAXUP" in ''|*[!0-9]*) echo "T17_MAXUP must be a number of seconds" >&2; exit 2 ;; esac
case "$TIMEOUT" in ''|*[!0-9]*) echo "T17_TIMEOUT must be a number of seconds" >&2; exit 2 ;; esac
[ "$TALK" -ge 11 ] && [ "$TALK" -le 45 ] || { echo "T17_TALK must be between 11 and 45" >&2; exit 2; }
[ "$MAXUP" -ge 20 ] && [ "$MAXUP" -le 58 ] || { echo "T17_MAXUP must be between 20 and 58" >&2; exit 2; }
case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T17_UNIT" >&2; exit 2 ;; esac
case "$DRYRUN" in 0|1) ;; *) echo "T17_DRYRUN must be 0 or 1" >&2; exit 2 ;; esac
[ "$(id -u)" -eq 0 ] || { echo "FAIL run as root on VM 205 (tests/lab/lab.sh exec ...)"; exit 1; }

# ---- The number (never printed) ---------------------------------------------
if [ "$DRYRUN" = 1 ]; then
    NUM=4449701
else
    NUM=${T17_NUMBER:-}
    NFILE=${T17_NUMBER_FILE:-/root/.config/tlania/pstn-test-number}
    [ -z "$NUM" ] && [ -r "$NFILE" ] && NUM=$(head -n 1 "$NFILE")
    [ -z "$NUM" ] && [ ! -t 0 ] && IFS= read -r NUM
fi
unset T17_NUMBER
exec < /dev/null
NUM=$(tr -d ' \t\r\n-' <<<"$NUM")
if ! [[ "$NUM" =~ ^[0-9]{3,20}$ ]]; then
    echo "FAIL no valid test number (set T17_NUMBER, T17_NUMBER_FILE or pipe ~/.config/tlania/pstn-test-number on stdin)"
    exit 2
fi
# Every line printed from here on (stdout and stderr) is masked.
exec > >(sed -u "s/$NUM/PSTN_TEST_NUMBER/g") 2>&1
MASK_PID=$!

LOG=/opt/tlania/dialer/dialerd.log
ECCP_LIB=/var/www/html/modules/agent_console/libs/ECCP.class.php
PJSIP_CONF=/etc/asterisk/pjsip_custom.conf
QUEUES_CONF=/etc/asterisk/queues_custom.conf
EXT_CONF=/etc/asterisk/extensions_custom.conf
WEB_LOGS=(/var/log/apache2/error.log /var/log/php8.4-fpm.log /var/log/tlania-php/error.log)
EP=9917
UAS=cc-t17-uas
QUEUE=9899
CTX=cc-t17-campaign
FAKE=cc-t17-fake
RETRIES=1
CAMP=zz_t17_out
TAG=zz_t17
if [ "$DRYRUN" = 1 ]; then
    TRUNK="Local/\$OUTNUM\$@$FAKE"
    LINE_RE="Local/$NUM@$FAKE-"
else
    TRUNK=DAHDI/3
    LINE_RE='DAHDI/3-'
fi
MARK_BEGIN='; BEGIN tests/lab/functional-t17.sh (temporary, removed on exit)'
MARK_END='; END tests/lab/functional-t17.sh'
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Fatal error|TypeError|Uncaught'

npass=0
nfail=0
pass() { echo "PASS $*"; npass=$((npass + 1)); }
fail() { echo "FAIL $*"; nfail=$((nfail + 1)); }
note() { echo "     | $*"; }
ast() { asterisk -rx "$1"; }
nlines() { if [ -r "$1" ]; then wc -l < "$1"; else echo 0; fi; }

TMP="$(mktemp -d)"
chmod 700 "$TMP"
touch "$TMP/t0"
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

CHANRE="^(PJSIP/($EP|$UAS)-|$LINE_RE|Local/$QUEUE@$CTX-)"
line_channels() { ast 'core show channels concise' 2>/dev/null | grep -E "^$LINE_RE"; }

# dialer.timeout_originate (seconds, read at dialer start) is the ring
# timeout of the originate; set for the run and put back as it was. A row
# left marked zz_t17 by an interrupted run counts as "no row".
TMO_SAVED=""
timeout_set() {
    TMO_SAVED=$(sqlcc "SELECT IF(IFNULL(config_blob, '') = '$TAG', '-', config_value) FROM valor_config WHERE config_key = 'dialer.timeout_originate'")
    [ -n "$TMO_SAVED" ] || TMO_SAVED=-
    sqlcc "INSERT INTO valor_config (config_key, config_value, config_blob) VALUES ('dialer.timeout_originate', '$RING', '$TAG')
        ON DUPLICATE KEY UPDATE config_value = '$RING', config_blob = '$TAG'"
}
timeout_restore() {
    if [ -z "$TMO_SAVED" ] || [ "$TMO_SAVED" = - ]; then
        sqlcc "DELETE FROM valor_config WHERE config_key = 'dialer.timeout_originate' AND config_blob = '$TAG'"
    else
        sqlcc "UPDATE valor_config SET config_value = '$TMO_SAVED', config_blob = NULL WHERE config_key = 'dialer.timeout_originate'"
    fi
    TMO_SAVED=""
}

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
    timeout_restore
    sqlroot asterisk -e "DELETE FROM devices WHERE id = '$EP' AND description = 'zz_t17_device'"
    sqlcc "SET @camp = (SELECT GROUP_CONCAT(id) FROM campaign WHERE name = '$CAMP');
        SET @agt = (SELECT GROUP_CONCAT(id) FROM agent WHERE name = 'zz_t17_agent');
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
        DELETE FROM agent WHERE name = 'zz_t17_agent';
        DELETE FROM eccp_authorized_clients WHERE username = 'zz_t17_eccp';"
}

# Replace the number with PSTN_TEST_NUMBER in the log files written during
# the run (dialer and Asterisk logs, CDR/CEL CSV) and in the CDR/CEL rows of
# the run. Returns the number of places still holding it.
redact() {
    local f col left=0
    while IFS= read -r f; do
        grep -qF "$NUM" "$f" 2>/dev/null && sed -i "s/$NUM/PSTN_TEST_NUMBER/g" "$f"
    done < <(find /var/log/asterisk /opt/tlania/dialer "${WEB_LOGS[@]}" -maxdepth 2 -type f -newer "$TMP/t0" 2>/dev/null)
    for t in cdr cel; do
        sqlroot -e "SELECT 1 FROM asteriskcdrdb.$t LIMIT 0" >/dev/null 2>&1 || continue
        for col in $(sqlroot -e "SELECT column_name FROM information_schema.columns
                WHERE table_schema = 'asteriskcdrdb' AND table_name = '$t'
                AND data_type IN ('varchar', 'char', 'text', 'tinytext', 'mediumtext')"); do
            sqlroot -e "UPDATE asteriskcdrdb.$t SET \`$col\` = REPLACE(\`$col\`, '$NUM', 'PSTN_TEST_NUMBER')
                WHERE \`$col\` LIKE '%$NUM%'" 2>/dev/null
            left=$(( left + $(sqlroot -e "SELECT COUNT(*) FROM asteriskcdrdb.$t WHERE \`$col\` LIKE '%$NUM%'" 2>/dev/null || echo 0) ))
        done
    done
    while IFS= read -r f; do
        grep -qF "$NUM" "$f" 2>/dev/null && left=$((left + 1))
    done < <(find /var/log/asterisk /opt/tlania/dialer "${WEB_LOGS[@]}" -maxdepth 2 -type f -newer "$TMP/t0" 2>/dev/null)
    echo "$left"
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
        redact > /dev/null 2>&1
    fi
    rm -rf "$TMP"
    exec 1>&- 2>&-
    wait "$MASK_PID" 2>/dev/null
}
trap on_exit EXIT

summary() {
    echo "== T17 summary: $npass passed, $nfail failed"
    if [ "$DRYRUN" = 1 ]; then
        echo "DRYRUN T17 (fake Local trunk, no real call, DAHDI checks skipped)"
        [ "$nfail" -eq 0 ] && exit 0
        exit 1
    fi
    if [ "$nfail" -eq 0 ]; then echo "PASS T17"; exit 0; fi
    echo "FAIL T17"; exit 1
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
pass "precondition: test number read at run time (${#NUM} digits, shown as PSTN_TEST_NUMBER)"
if [ "$DRYRUN" = 0 ]; then
    d3=$(ast 'dahdi show channels' 2>&1 | awk '$1 == 3')
    if [ -n "$d3" ] && grep -q 'No Alarm' <<<"$d3"; then
        pass "precondition: DAHDI channel 3 present with No Alarm: $(tr -s ' ' <<<"$d3")"
    else
        fail "precondition: DAHDI channel 3 missing or in alarm: ${d3:-not listed}"
        summary
    fi
    if [ -n "$(line_channels)" ]; then
        fail "precondition: a DAHDI/3 channel is already up before the test (line busy)"
        summary
    fi
    pass "precondition: no DAHDI/3 channel up before the test"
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
    'disallow=all' 'allow=ulaw,alaw' 'direct_media=no' \
    "[$UAS]" 'type=endpoint' "context=$UAS" 'disallow=all' 'allow=ulaw,alaw' 'direct_media=no' \
    "$MARK_END" >> "$PJSIP_CONF"
printf '%s\n' "$MARK_BEGIN" "[$QUEUE]" 'strategy=ringall' 'timeout=15' 'retry=2' 'ringinuse=no' \
    "$MARK_END" >> "$QUEUES_CONF"
{
    printf '%s\n' "$MARK_BEGIN" \
        "[$CTX]" \
        "exten => $QUEUE,1,Queue($QUEUE,,,,40)" \
        ' same => n,Hangup()' \
        "[$UAS]" \
        "exten => $UAS,1,Answer()" \
        " same => n,Wait($TALK)" \
        ' same => n,Hangup()'
    if [ "$DRYRUN" = 1 ]; then
        printf '%s\n' "[$FAKE]" "exten => $NUM,1,Answer()" ' same => n,Wait(60)' ' same => n,Hangup()'
    fi
    printf '%s\n' "$MARK_END"
} >> "$EXT_CONF"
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
    [ "$DRYRUN" = 1 ] && { grep -q "Answer" <<<"$(ast "dialplan show $FAKE" 2>&1)" || missing+=" dialplan-$FAKE"; }
    [ -z "$missing" ] && break
    # Right after a boot or a fresh install a reload can be dropped; retry it.
    [ $((i % 5)) -eq 0 ] && { ast 'module reload res_pjsip.so'; ast 'module reload app_queue.so'; ast 'dialplan reload'; } >/dev/null
    sleep 1
done
if [ -z "$missing" ]; then
    pass "seed: PJSIP endpoints $EP/$UAS, queue $QUEUE and dialplan $CTX/$UAS loaded in Asterisk"
else
    fail "seed: not loaded in Asterisk after 20 s:$missing"
    summary
fi

# ---- Seed DB ----------------------------------------------------------------
ECCP_PASS="$(head -c 32 /dev/urandom | md5sum | cut -d' ' -f1)"
export ECCP_PASS
timeout_set
if sqlroot asterisk -e "INSERT INTO devices (id, tech, dial, devicetype, user, description)
        VALUES ('$EP', 'pjsip', 'PJSIP/$EP', 'fixed', '$EP', 'zz_t17_device')" &&
   sqlcc "INSERT INTO agent (type, number, name, password, estatus) VALUES ('PJSIP', '$EP', 'zz_t17_agent', 'x', 'A');
        INSERT INTO campaign (name, datetime_init, datetime_end, daytime_init, daytime_end, retries, trunk,
                context, queue, max_canales, script, estatus)
            VALUES ('$CAMP', CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:59', $RETRIES, '$TRUNK',
                '$CTX', '$QUEUE', 1, 'T17 script', 'I');
        INSERT INTO calls (id_campaign, phone, retries, dnc)
            SELECT c.id, '$NUM', 0, 0 FROM campaign c WHERE c.name = '$CAMP';
        INSERT INTO eccp_authorized_clients (username, md5_password) VALUES ('zz_t17_eccp', '$ECCP_PASS');"; then
    AGENT_ID=$(sqlcc "SELECT id FROM agent WHERE name = 'zz_t17_agent'")
    CAMP_ID=$(sqlcc "SELECT id FROM campaign WHERE name = '$CAMP'")
    NCALLS=$(sqlcc "SELECT COUNT(*) FROM calls WHERE id_campaign = '$CAMP_ID'")
    TMO=$(sqlcc "SELECT config_value FROM valor_config WHERE config_key = 'dialer.timeout_originate'")
    if [ "$NCALLS" = 1 ] && [ "$TMO" = "$RING" ]; then
        pass "seed: agent PJSIP/$EP (id $AGENT_ID), campaign $CAMP (id $CAMP_ID, inactive, trunk $TRUNK, retries $RETRIES, max_canales 1) with 1 number, ring timeout $TMO s"
    else
        fail "seed: campaign has $NCALLS number(s) (expected 1), dialer.timeout_originate '$TMO' (expected $RING)"
        summary
    fi
else
    fail "seed: DB inserts failed"
    summary
fi

# Restart so the dialer loads the agent, its queue and the ring timeout.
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
    } elseif (preg_match('/^Event: (OriginateResponse|Newchannel|Newstate|Hangup|DialBegin|DialEnd|BridgeEnter|QueueCallerJoin|AgentConnect|AgentComplete)$/m', $block)
        && preg_match("#$re#", $block)) {
        fwrite($fh, $block."\n"); fflush($fh);
    }
    $block = '';
}
fclose($fh);
fclose($s);
PHP
if [ "$DRYRUN" = 1 ]; then AMIRE="$EP|$UAS|@$FAKE|$QUEUE@$CTX"; else AMIRE="$EP|$UAS|DAHDI/3|$QUEUE@$CTX"; fi
php8.4 "$TMP/ami.php" "$TMP/ami.txt" "$TMP/stop" "$AMIRE" > "$TMP/ami.err" 2>&1 &
AMI_PID=$!
for _ in $(seq 1 20); do grep -q '^LOGGED-IN' "$TMP/ami.txt" 2>/dev/null && break; sleep 0.5; done
grep -q '^LOGGED-IN' "$TMP/ami.txt" 2>/dev/null && pass "ami: event listener logged in (admin, Events: call)" ||
    fail "ami: event listener could not log in: $(head -c 200 "$TMP/ami.txt" 2>/dev/null)"

# ---- ECCP agent session ---------------------------------------------------------
# Logs the agent in, writes $TMP/online, records every outgoing call the
# agent gets while it waits for $TMP/stop, then logs out. The number comes
# from the environment (T17_NUM), never from the command line.
cat > "$TMP/t17.php" <<'PHP'
<?php
require_once $argv[1];
list(, , $ep, $queue, $campId, $online, $stop) = $argv;
$num = getenv('T17_NUM');
$agent = "PJSIP/$ep";
$fail = 0;
function out($ok, $msg) { global $fail; echo ($ok ? "PASS " : "FAIL ").$msg."\n"; if (!$ok) $fail++; }
function flat($x) { return trim(preg_replace('/\s+/', ' ', $x->asXML())); }
function ast($cmd) { return preg_replace("/\x1b\\[[0-9;]*m/", '', (string)shell_exec('asterisk -rx '.escapeshellarg($cmd).' 2>&1')); }

$x = new ECCP();
$cr = $x->connect('localhost', 'zz_t17_eccp', getenv('ECCP_PASS'));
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
    if ((string)$ci->calltype === 'outgoing' && (string)$ci->campaign_id === $campId && (string)$ci->callnumber === $num) $ok = $ci;
echo "ONCALLSEEN ".count($seen)." ".(is_null($ok) ? 0 : 1)."\n";

for ($i = 0; $i < 30; $i++) { $status = (string)$x->getagentstatus($agent)->status; if ($status === 'online') break; sleep(1); }
out($status === 'online', "hangup: getagentstatus $agent online after the run (got '$status')");
$r = $x->logoutagent();
for ($i = 0; $i < 20; $i++) { $status = (string)$x->getagentstatus($agent)->status; if ($status === 'offline') break; sleep(1); }
out(!isset($r->failure) && $status === 'offline', "logout: logoutagent, getagentstatus $agent offline (got '$status')");
$x->disconnect();
exit($fail == 0 ? 0 : 1);
PHP
T17_NUM="$NUM" php8.4 -d error_reporting=E_ALL -d display_errors=1 "$TMP/t17.php" \
    "$ECCP_LIB" "$EP" "$QUEUE" "$CAMP_ID" "$TMP/online" "$TMP/stop" > "$TMP/eccp.out" 2>&1 &
ECCP_PID=$!
for _ in $(seq 1 60); do
    [ -e "$TMP/online" ] && break
    kill -0 "$ECCP_PID" 2>/dev/null || break
    sleep 1
done
if [ ! -e "$TMP/online" ]; then
    fail "login: the ECCP agent session did not get online (no call placed)"
    touch "$TMP/stop"; wait "$ECCP_PID" 2>/dev/null; ECCP_PID=""
    grep -E '^(PASS|FAIL) ' "$TMP/eccp.out"
    summary
fi

# ---- Start the campaign, watch the line -----------------------------------------
sqlcc "UPDATE campaign SET estatus = 'A' WHERE id = '$CAMP_ID'"
T_START=$(date +%s)
pass "campaign: $CAMP (id $CAMP_ID) set active with the agent online"
ACTIVE='"Placing", "Ringing", "OnQueue", "OnHold"'
st=""
SEEN_CHAN=""
declare -A FIRST UPAT
KILLED=""
MAXUPSEEN=0
for _ in $(seq 1 "$TIMEOUT"); do
    now=$(date +%s)
    # Watchdog: name!context!exten!prio!state!... per line channel.
    while IFS='!' read -r ch _ _ _ cstate _; do
        [ -n "$ch" ] || continue
        [ -n "$SEEN_CHAN" ] || SEEN_CHAN="$ch"
        [ -n "${FIRST[$ch]:-}" ] || FIRST[$ch]=$now
        if [ "$cstate" = Up ] && [ -z "${UPAT[$ch]:-}" ]; then UPAT[$ch]=$now; fi
        up=0; [ -n "${UPAT[$ch]:-}" ] && up=$((now - UPAT[$ch]))
        [ "$up" -gt "$MAXUPSEEN" ] && MAXUPSEEN=$up
        if [ "$up" -ge "$MAXUP" ] || [ $((now - FIRST[$ch])) -ge "$MAXLIFE" ]; then
            ast "channel request hangup $ch" >/dev/null
            KILLED+=" $ch(up ${up}s)"
        fi
    done < <(line_channels)
    st=$(sqlcc "SELECT c.estatus, (SELECT COUNT(*) FROM calls WHERE id_campaign = c.id
            AND (status IN ($ACTIVE) OR (status = 'Success' AND end_time IS NULL)))
        FROM campaign c WHERE c.id = '$CAMP_ID'")
    if [ "$st" = "T	0" ] && ! grep -qE "$CHANRE" <<<"$(ast 'core show channels concise' 2>&1)"; then break; fi
    sleep 1
done
ELAPSED=$(( $(date +%s) - T_START ))
[ "$st" = "T	0" ] && pass "campaign: the dialer marked $CAMP finished (estatus T) after $ELAPSED s, no call in progress" ||
    fail "campaign: not finished after $ELAPSED s (estatus, calls in progress: $(tr '\t' ' ' <<<"${st:-none}"))"
# Stop the campaign in any case: nothing more may be dialed.
sqlcc "UPDATE campaign SET estatus = 'I' WHERE id = '$CAMP_ID' AND estatus = 'A'"
for ch in $(line_channels | cut -d'!' -f1); do ast "channel request hangup $ch" >/dev/null; KILLED+=" $ch(end)"; done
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
if grep -vE '^(PASS|FAIL|ONCALL|ONCALLSEEN|AGENTUP) ' "$TMP/eccp.out" | grep -qE "$PATTERN"; then
    fail "eccp: PHP error lines in the ECCP client output:"
    grep -E "$PATTERN" "$TMP/eccp.out" | head -n 10 | sed 's/^/     | /'
fi
if [ -n "$SEEN_CHAN" ]; then
    pass "asterisk: core show channels showed the line channel $SEEN_CHAN during the run (longest Up ${MAXUPSEEN} s)"
else
    note "core show channels never sampled a line channel (checked again in the AMI events and the CDR)"
fi
if [ -z "$KILLED" ]; then
    pass "budget: the call ended by itself (no watchdog hangup needed, longest Up ${MAXUPSEEN} s < $MAXUP s)"
else
    note "watchdog hung up:$KILLED"
    [ "$MAXUPSEEN" -le 60 ] && pass "budget: watchdog ended the line within 60 s of Up (longest Up ${MAXUPSEEN} s)" ||
        fail "budget: line Up ${MAXUPSEEN} s (more than 60 s)"
fi

# ---- AMI events -------------------------------------------------------------------
awk 'BEGIN { RS = ""; FS = "\n" } /(^|\n)Event: OriginateResponse/ {
        r = ""; c = ""; why = "";
        for (i = 1; i <= NF; i++) {
            if ($i ~ /^Response: /) r = substr($i, 11);
            if ($i ~ /^Channel: /) c = substr($i, 10);
            if ($i ~ /^Reason: /) why = substr($i, 9);
        }
        print r, c, why }' "$TMP/ami.txt" > "$TMP/orig.txt"
note "AMI OriginateResponse (Response Channel Reason):"
sed 's/^/     | /' "$TMP/orig.txt"
if [ "$DRYRUN" = 1 ]; then DIALRE="Local/$NUM@$FAKE"; else DIALRE="DAHDI/3/$NUM"; fi
NORIG=$(wc -l < "$TMP/orig.txt")
# Channel is the new channel (DAHDI/3-<n>) on Success, the dial string
# (DAHDI/3/<number>) when Asterisk could not create it.
NOK=$(grep -cE "^[A-Za-z]+ ($DIALRE( |$)|$LINE_RE)" "$TMP/orig.txt")
if [ "$NORIG" -eq 1 ] && [ "$NOK" -eq 1 ]; then
    pass "ami: exactly 1 originate (budget <= 3 real calls), through $TRUNK to PSTN_TEST_NUMBER only"
else
    fail "ami: $NORIG OriginateResponse event(s), $NOK through $TRUNK (expected exactly 1)"
fi
ORIG_RESP=$(awk '{ print $1; exit }' "$TMP/orig.txt")
if [ "$DRYRUN" = 0 ]; then
    if grep -qE "^(Channel|DestChannel): DAHDI/3-[0-9]+" "$TMP/ami.txt"; then
        pass "ami: events show the line channel $(grep -oE 'DAHDI/3-[0-9]+' "$TMP/ami.txt" | sort -u | tr '\n' ' ')"
    elif [ "$ORIG_RESP" = Failure ]; then
        note "ami: no DAHDI/3-<n> channel event (originate failed before the channel came up)"
    else
        fail "ami: no event with a DAHDI/3-<n> channel"
    fi
    if grep -E '^(Channel|DestChannel): DAHDI/' "$TMP/ami.txt" | grep -vqE ': DAHDI/3-'; then
        fail "ami: a DAHDI channel other than 3 was used: $(grep -oE 'DAHDI/[0-9]+-[0-9]+' "$TMP/ami.txt" | sort -u | tr '\n' ' ')"
    else
        pass "ami: no DAHDI channel other than 3 (channels 1, 2, 4 in red alarm) used"
    fi
fi

# ---- calls row ----------------------------------------------------------------------
ROW=$(sqlcc "SELECT IFNULL(status, 'NULL'), retries, IFNULL(id_agent, 'NULL'), IFNULL(duration, 'NULL'),
        IFNULL(trunk, 'NULL'), IFNULL(failure_cause, 'NULL'), IFNULL(failure_cause_txt, 'NULL'),
        IFNULL(uniqueid, 'NULL'), IFNULL(start_time, 'NULL'), IFNULL(end_time, 'NULL')
    FROM calls WHERE id_campaign = '$CAMP_ID'")
note "calls (status, retries, id_agent, duration, trunk, failure_cause, failure_cause_txt, uniqueid, start_time, end_time):"
note "${ROW:-none}"
IFS=$'\t' read -r S R A D TR FC FT U ST ET <<<"$ROW"
[ "${R:-}" = 1 ] && pass "calls: retries 1 = one attempt, campaign retries $RETRIES (no retry beyond the budget)" ||
    fail "calls: retries '${R:-}' (expected 1)"
EXP_TRUNK=$TRUNK
[ "${TR:-}" = "$EXP_TRUNK" ] && pass "calls: trunk recorded as $TR" ||
    fail "calls: trunk '${TR:-}' (expected $EXP_TRUNK)"
ONCALL_OK=$(awk '/^ONCALLSEEN / { print $3 }' "$TMP/eccp.out")
case "${S:-}" in
    Success)
        OUTCOME="answered: line Up and bridged to agent PJSIP/$EP"
        pass "calls: status Success (observed result: $OUTCOME)"
        [ "${A:-}" = "$AGENT_ID" ] && pass "calls: id_agent $AGENT_ID (PJSIP/$EP)" ||
            fail "calls: id_agent '${A:-}' (expected $AGENT_ID)"
        [ "$ONCALL_OK" = 1 ] && pass "call: getagentstatus PJSIP/$EP was oncall with calltype=outgoing campaign_id=$CAMP_ID callnumber=PSTN_TEST_NUMBER" ||
            fail "call: the agent was never oncall with this campaign call"
        grep -q '^AGENTUP 1' "$TMP/eccp.out" && pass "call: agent channel PJSIP/$EP-* Up while oncall (bridged)" ||
            fail "call: agent channel PJSIP/$EP-* never seen Up while oncall"
        if awk 'BEGIN { RS = "" } /Event: (AgentConnect|BridgeEnter)/ && /PJSIP\/'"$EP"'-/' "$TMP/ami.txt" | grep -q .; then
            pass "ami: AgentConnect/BridgeEnter with the agent channel PJSIP/$EP-*"
        else
            fail "ami: no AgentConnect/BridgeEnter event for PJSIP/$EP-*"
        fi
        if [[ "${D:-}" =~ ^[0-9]+$ ]] && [ "$D" -le 60 ]; then
            pass "calls: duration $D s (<= 60 s after answer)"
        else
            fail "calls: duration '${D:-}' (expected a number <= 60)"
        fi
        ;;
    Failure|NoAnswer)
        OUTCOME="no answer ($S, failure_cause $FC $FT)"
        pass "calls: status $S (observed result: $OUTCOME; not retried)"
        [ "${A:-}" = NULL ] && pass "calls: id_agent NULL (never reached the agent)" ||
            fail "calls: id_agent '${A:-}' (expected NULL)"
        [ "$ONCALL_OK" != 1 ] && pass "call: the agent was never oncall (no answer)" ||
            fail "call: the agent was oncall although the call failed"
        ;;
    *)
        OUTCOME="unexpected status ${S:-none}"
        fail "calls: status '${S:-}' (expected Success, Failure or NoAnswer)"
        ;;
esac
n=$(sqlcc "SELECT COUNT(*) FROM current_calls WHERE id_call IN (SELECT id FROM calls WHERE id_campaign = '$CAMP_ID')")
[ "$n" = 0 ] && pass "current_calls: no row left for the campaign" || fail "current_calls: $n row(s) left after the run"

# ---- CDR ----------------------------------------------------------------------------
if [ "$DRYRUN" = 0 ]; then
    CDR=$(sqlroot -e "SELECT channel, disposition, duration, billsec FROM asteriskcdrdb.cdr
        WHERE channel LIKE 'DAHDI/3-%' AND calldate >= '$TS0' ORDER BY calldate" 2>/dev/null)
    if [ -n "$CDR" ]; then
        note "CDR (channel, disposition, duration, billsec):"
        printf '%s\n' "$CDR" | sed 's/^/     | /'
        pass "cdr: $(wc -l <<<"$CDR") CDR row(s) with channel DAHDI/3-<n> for the run"
        maxbill=$(awk -F'\t' 'BEGIN { m = 0 } $4 > m { m = $4 } END { print m }' <<<"$CDR")
        [ "$maxbill" -le 60 ] && pass "cdr: longest billsec $maxbill s (<= 60 s after answer)" ||
            fail "cdr: billsec $maxbill s (more than 60 s)"
    elif [ "${S:-}" = Success ] || [ -n "$SEEN_CHAN" ]; then
        fail "cdr: no CDR row with channel DAHDI/3-<n> since $TS0"
    else
        note "cdr: no DAHDI/3 CDR row (originate failed before a channel existed)"
    fi
    if [ -n "$SEEN_CHAN$CDR" ] || grep -qE 'DAHDI/3-[0-9]+' "$TMP/ami.txt"; then
        pass "evidence: the dialer originated through DAHDI/3 (core show channels, AMI or CDR)"
    else
        fail "evidence: no DAHDI/3-<n> channel in core show channels, AMI events or CDR"
    fi
fi

# ---- Dialer log of the run ----------------------------------------------------------
tail -n +"$LOG0" "$LOG" 2>/dev/null > "$TMP/dialerd.log"
if grep -q "cannot build dial template from trunk" "$TMP/dialerd.log"; then
    fail "dialerd: 'cannot build dial template from trunk' logged for $TRUNK"
else
    pass "dialerd: dial template built for trunk $TRUNK (no 'cannot build dial template')"
fi
grep -q "trunk '$TRUNK' is not in asterisk.trunks" "$TMP/dialerd.log" &&
    note "dialerd: trunk $TRUNK has no asterisk.trunks row, dialed directly without prefix"

# ---- Cleanup and leftovers ------------------------------------------------------------
cleanup >/dev/null 2>&1
systemctl restart "$UNIT"
CLEANED=1
wait_active
n=$(sqlcc "SELECT COUNT(*) FROM campaign WHERE estatus = 'A' AND name = '$CAMP'")
left=$(sqlcc "SELECT
    (SELECT COUNT(*) FROM agent WHERE name = 'zz_t17_agent') +
    (SELECT COUNT(*) FROM campaign WHERE name = '$CAMP') +
    (SELECT COUNT(*) FROM calls WHERE id_campaign = '${CAMP_ID:-0}') +
    (SELECT COUNT(*) FROM eccp_authorized_clients WHERE username = 'zz_t17_eccp') +
    (SELECT COUNT(*) FROM valor_config WHERE config_blob = '$TAG')")
left=$(( left + $(sqlroot asterisk -e "SELECT COUNT(*) FROM devices WHERE description = 'zz_t17_device'") ))
[ "$n" -eq 0 ] && [ "$left" -eq 0 ] &&
    pass "cleanup: no active campaign, no zz_t17 row (agent, campaign, calls, ECCP client, valor_config, device) left" ||
    fail "cleanup: $n active campaign(s), $left seeded row(s) left in the DB"
aleft=""
grep -qF "$MARK_BEGIN" "$PJSIP_CONF" "$QUEUES_CONF" "$EXT_CONF" && aleft+=" config-markers"
grep -q "^$QUEUE has" <<<"$(ast "queue show $QUEUE" 2>&1)" && aleft+=" queue-$QUEUE"
grep -q "Endpoint: *$UAS" <<<"$(ast "pjsip show endpoint $UAS" 2>&1)" && aleft+=" endpoint-$UAS"
grep -q "Endpoint: *$EP" <<<"$(ast "pjsip show endpoint $EP" 2>&1)" && aleft+=" endpoint-$EP"
grep -q "P$EP" <<<"$(ast "database show QPENALTY/$QUEUE" 2>&1)" && aleft+=" astdb-key"
grep -q "Queue($QUEUE" <<<"$(ast "dialplan show $CTX" 2>&1)" && aleft+=" dialplan-$CTX"
grep -qE "$CHANRE" <<<"$(ast 'core show channels concise' 2>&1)" && aleft+=" channels"
[ "$DRYRUN" = 0 ] && [ -n "$(ast 'core show channels concise' 2>&1 | grep '^DAHDI/3-')" ] && aleft+=" DAHDI/3-channel"
[ -z "$aleft" ] && pass "cleanup: no queue, endpoint, astdb key, dialplan or channel (no DAHDI/3 up) left in Asterisk" ||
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
        pass "logs: no PHP Warning/Notice/Deprecated/Fatal/TypeError lines in $src since $TS0 ($(wc -l < "$f") lines)"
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
        tail -n +"${WEB0[$f]}" "$f" | grep -E "$PATTERN" | head -n 5 | sed 's/^/     | /'
    fi
done

# ---- The number leaves no trace ------------------------------------------------------
if [ "$DRYRUN" = 0 ]; then
    left=$(redact)
    [ "$left" = 0 ] && pass "privacy: test number redacted to PSTN_TEST_NUMBER in the run's log files and CDR/CEL rows" ||
        fail "privacy: $left log file(s) or CDR/CEL column(s) still hold the test number"
    n=$(journalctl --since "$TS0" --no-pager -o cat 2>/dev/null | grep -cF "$NUM")
    [ "$n" -eq 0 ] && pass "privacy: test number absent from the system journal since $TS0" ||
        fail "privacy: test number in $n journal line(s) since $TS0"
fi
echo "== T17 observed result: $OUTCOME"
summary
