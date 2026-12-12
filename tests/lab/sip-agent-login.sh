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

# Live check of a SIP/<ext> callback agent on Asterisk 21+ (decision D5: SIP
# maps to PJSIP, chan_sip is absent). Run as root on the Tlania VM:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/sip-agent-login.sh"
#
# Setup (temporary, removed on exit and before the run, so a re-run is
# idempotent):
#   - PJSIP endpoint 9902 with a dynamic contact that Asterisk registers to
#     itself (outbound registration to 127.0.0.1:5060, no authentication) and
#     endpoint 9903 with a static contact on an unused loopback port, both
#     appended to pjsip_custom.conf between markers (no secrets);
#   - Asterisk queue 9890 in queues_custom.conf and the astdb key
#     QPENALTY/9890/agents/S9902 (issabelPBX dynamic member convention);
#   - asterisk.devices row 9902 (PJSIP/9902), call_center agent SIP/9902
#     (zz_sl_agent, no ECCP password) and a temporary ECCP client zz_sl_eccp
#     whose random password exists only in this run and is never printed.
# Then it restarts tlania-dialer and opens one ECCP session over TLS on :20005:
#   1. getextensionstatus SIP/9902 must answer registered=yes (PJSIP path),
#      PJSIP/9902 yes, SIP/9903 (unreachable static contact) no and SIP/9909
#      (no such endpoint) no;
#   2. loginagent for agent SIP/9902 on extension 9902 must not fail, and
#      getagentstatus must report online within 20 s; then logoutagent.
#      dialer.debug is set to 1 in valor_config for the run (restored on exit)
#      so dialerd.log records the QueueMemberAdded event of the login;
#   3. the call_center audit row of that login must have a datetime_init in
#      the run window (whole seconds, not NULL or 1970), proving the
#      microtime(TRUE) login timestamp reaches the INSERT as an int.
# With QUEUE_CHECK=1 (used by tests/lab/functional-t2.sh) step 2 also checks
# Asterisk: after login asterisk -rx 'queue show 9890' must list the member
# (SIP|PJSIP)/9902, after logout the member must be gone within 20 s and
# getagentstatus must report offline and the audit row must have a
# datetime_end.
# After logout it waits POST_WAIT seconds (default 60) so the window covers
# the minute after login and logout.
# Finally it checks the dialer window: tlania-dialer active, no "No such
# command" and no PHP Warning/Notice/Deprecated/Fatal lines in dialerd.log or
# the journal, and prints the dialerd.log lines about SIP/9902 as evidence.
# Exit code: 0 when every check passes, 1 otherwise.
set -uo pipefail

UNIT=tlania-dialer
LOG=/opt/tlania/dialer/dialerd.log
ECCP_LIB=/var/www/html/modules/agent_console/libs/ECCP.class.php
PJSIP_CONF=/etc/asterisk/pjsip_custom.conf
QUEUES_CONF=/etc/asterisk/queues_custom.conf
EP=9902
DEAD=9903
MISSING=9909
QUEUE=9890
REG=cc-sip-agent-login-reg
MARK_BEGIN='; BEGIN tests/lab/sip-agent-login.sh (temporary, removed on exit)'
MARK_END='; END tests/lab/sip-agent-login.sh'
POST_WAIT="${POST_WAIT:-60}"
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Notice:|Fatal error|TypeError'
WORK=""
rc=0

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }

ast() { asterisk -rx "$1"; }
sql() { mysql -N -B "$@"; }
ok()   { echo "OK   $*"; }
fail() { echo "FAIL $*"; rc=1; }

pjsip_contacts() {
    ast 'database show registrar/contact' |
        sed -n -E "s|^/registrar/contact/(($EP\|$DEAD);@[^ :]*).*|\1|p"
}

cleanup() {
    local k f
    if [[ $(ast 'pjsip show registrations') == *"$REG/"* ]]; then
        ast "pjsip send unregister $REG" >/dev/null
        for _ in $(seq 1 10); do [ -z "$(pjsip_contacts)" ] && break; sleep 1; done
    fi
    for f in "$PJSIP_CONF" "$QUEUES_CONF"; do
        grep -qF "$MARK_BEGIN" "$f" 2>/dev/null && sed -i "\\|^${MARK_BEGIN}\$|,\\|^${MARK_END}\$|d" "$f"
    done
    ast 'module reload res_pjsip.so' >/dev/null
    ast 'module reload app_queue.so' >/dev/null
    for k in $(pjsip_contacts); do ast "database del registrar/contact $k" >/dev/null; done
    ast "database del QPENALTY/$QUEUE/agents S$EP" >/dev/null
    sql asterisk -e "DELETE FROM devices WHERE id = '$EP' AND description = 'zz_sl_device'"
    sql call_center -e "DELETE FROM audit WHERE id_agent IN (SELECT id FROM agent WHERE name = 'zz_sl_agent');
        DELETE FROM agent WHERE name = 'zz_sl_agent';
        DELETE FROM eccp_authorized_clients WHERE username = 'zz_sl_eccp';"
    if [ -z "$DEBUG_PREV" ]; then
        sql call_center -e "DELETE FROM valor_config WHERE config_key = 'dialer.debug'"
    else
        sql call_center -e "UPDATE valor_config SET config_value = '$DEBUG_PREV' WHERE config_key = 'dialer.debug'"
    fi
    [ -n "$WORK" ] && rm -rf "$WORK"
}

on_exit() {
    cleanup
    # Let the dialer drop the removed agent.
    systemctl restart "$UNIT"
}

DEBUG_PREV=$(sql call_center -e "SELECT config_value FROM valor_config WHERE config_key = 'dialer.debug'")
cleanup
WORK="$(mktemp -d)"
trap on_exit EXIT

# ---- Setup ----------------------------------------------------------------
printf '%s\n' "$MARK_BEGIN" \
    "[$EP]" 'type=aor' 'max_contacts=1' 'remove_existing=yes' 'qualify_frequency=5' 'qualify_timeout=1.0' \
    "[$EP]" 'type=endpoint' "aors=$EP" 'context=from-internal' 'disallow=all' 'allow=ulaw' \
    "[$DEAD]" 'type=aor' "contact=sip:$DEAD@127.0.0.1:5999" 'qualify_frequency=3' 'qualify_timeout=1.0' \
    "[$DEAD]" 'type=endpoint' "aors=$DEAD" 'context=from-internal' 'disallow=all' 'allow=ulaw' \
    "[$REG]" 'type=registration' 'transport=transport-udp' \
    'server_uri=sip:127.0.0.1:5060' "client_uri=sip:$EP@127.0.0.1:5060" \
    "contact_user=$EP" 'retry_interval=60' 'expiration=120' \
    "$MARK_END" >> "$PJSIP_CONF"
printf '%s\n' "$MARK_BEGIN" "[$QUEUE]" 'strategy=ringall' 'timeout=15' "$MARK_END" >> "$QUEUES_CONF"
ast 'module reload res_pjsip.so' >/dev/null
ast 'module reload app_queue.so' >/dev/null
ast "database put QPENALTY/$QUEUE/agents S$EP 0" >/dev/null
sql asterisk -e "INSERT INTO devices (id, tech, dial, devicetype, user, description)
    VALUES ('$EP', 'pjsip', 'PJSIP/$EP', 'fixed', '$EP', 'zz_sl_device')" || { echo "devices seed failed" >&2; exit 1; }
sql call_center -e "INSERT INTO agent (type, number, name, password, estatus) VALUES ('SIP', '$EP', 'zz_sl_agent', 'x', 'A')" \
    || { echo "agent seed failed" >&2; exit 1; }
sql call_center -e "DELETE FROM valor_config WHERE config_key = 'dialer.debug';
    INSERT INTO valor_config (config_key, config_value) VALUES ('dialer.debug', '1')" \
    || { echo "dialer.debug seed failed" >&2; exit 1; }
ECCP_PASS="$(head -c 32 /dev/urandom | md5sum | cut -d' ' -f1)"
export ECCP_PASS
sql call_center -e "INSERT INTO eccp_authorized_clients (username, md5_password) VALUES ('zz_sl_eccp', '$ECCP_PASS')" \
    || { echo "ECCP client seed failed" >&2; exit 1; }

for _ in $(seq 1 20); do
    ast 'pjsip show contacts' | grep -qE "Contact: +$EP/.* Avail " && break
    sleep 1
done
echo "== pjsip show contacts:"
ast 'pjsip show contacts' | grep -E "Contact: +($EP|$DEAD)/"
ast 'pjsip show contacts' | grep -qE "Contact: +$EP/.* Avail " || fail "endpoint $EP contact not Avail"

# Restart so the dialer loads agent SIP/9902; the window starts here.
START_LINE=$(( $(wc -l < "$LOG" 2>/dev/null || echo 0) + 1 ))
START_TS="$(date '+%Y-%m-%d %H:%M:%S')"
systemctl restart "$UNIT" || { echo "restart of $UNIT failed" >&2; exit 1; }
for _ in $(seq 1 30); do
    tail -n +"$START_LINE" "$LOG" 2>/dev/null | grep -q 'ECCPProcess.*process started normally' && break
    sleep 2
done
sleep 3
echo "== window start $START_TS (dialerd.log line $START_LINE)"

# ---- ECCP session -----------------------------------------------------------
# shellcheck disable=SC2016  # PHP code, expanded by PHP
php8.4 -d error_reporting=E_ALL -d display_errors=1 -r '
    require_once $argv[1];
    $ep = $argv[2]; $dead = $argv[3]; $missing = $argv[4];
    $fail = 0;
    $x = new ECCP();
    $cr = $x->connect("localhost", "zz_sl_eccp", getenv("ECCP_PASS"));
    if (isset($cr->failure)) { echo "FAIL ECCP login: ".$cr->failure->message."\n"; exit(1); }
    foreach (array("SIP/$ep" => "yes", "PJSIP/$ep" => "yes", "SIP/$dead" => "no", "SIP/$missing" => "no") as $ext => $want) {
        $r = $x->getextensionstatus($ext);
        $got = (string)$r->registered;
        $xml = trim(preg_replace("/\s+/", " ", $r->asXML()));
        if ($got === $want && !isset($r->failure) && stripos($xml, "No such command") === FALSE) {
            echo "OK   getextensionstatus $ext registered=$got: $xml\n";
        } else {
            echo "FAIL getextensionstatus $ext: want registered=$want, got: $xml\n"; $fail++;
        }
    }
    $x->setAgentNumber("SIP/$ep");
    $x->setAgentPass("");
    $r = $x->loginagent($ep);
    $xml = trim(preg_replace("/\s+/", " ", $r->asXML()));
    if (isset($r->failure)) { echo "FAIL loginagent SIP/$ep: $xml\n"; $fail++; }
    else echo "OK   loginagent SIP/$ep extension $ep: $xml\n";
    $status = "";
    for ($i = 0; $i < 20 && !isset($r->failure); $i++) {
        $s = $x->getagentstatus("SIP/$ep");
        $status = (string)$s->status;
        if ($status == "online" || $status == "paused" || $status == "logged-in") break;
        sleep(1);
    }
    if (!isset($r->failure)) {
        if (in_array($status, array("online", "paused", "logged-in")))
            echo "OK   getagentstatus SIP/$ep: $status after ".($i + 1)." s\n";
        else { echo "FAIL getagentstatus SIP/$ep: \"$status\" after 20 s\n"; $fail++; }
    }
    $qcheck = (getenv("QUEUE_CHECK") === "1");
    $queue = $argv[5];
    $inQueue = function () use ($queue, $ep) {
        $out = (string)shell_exec("asterisk -rx ".escapeshellarg("queue show $queue")." 2>&1");
        $out = preg_replace("/\x1b\\[[0-9;]*m/", "", $out);
        return array(preg_match("#^\s+.*\b(SIP|PJSIP)/$ep\b.*$#m", $out, $m) ? trim($m[0]) : "", $out);
    };
    if ($qcheck && !isset($r->failure)) {
        for ($i = 0; $i < 20; $i++) { list($member, $qout) = $inQueue(); if ($member !== "") break; sleep(1); }
        if ($member !== "") echo "OK   queue show $queue lists member after login: $member\n";
        else { echo "FAIL queue show $queue does not list (SIP|PJSIP)/$ep after login:\n$qout\n"; $fail++; }
    }
    $r = $x->logoutagent();
    echo "INFO logoutagent: ".trim(preg_replace("/\s+/", " ", $r->asXML()))."\n";
    if ($qcheck) {
        if (isset($r->failure)) { echo "FAIL logoutagent SIP/$ep failed\n"; $fail++; }
        for ($i = 0; $i < 20; $i++) { list($member, $qout) = $inQueue(); if ($member === "") break; sleep(1); }
        if ($member === "") echo "OK   queue show $queue no longer lists (SIP|PJSIP)/$ep after logout (".($i + 1)." s)\n";
        else { echo "FAIL queue show $queue still lists member 20 s after logout: $member\n"; $fail++; }
        for ($i = 0; $i < 20; $i++) { $status = (string)$x->getagentstatus("SIP/$ep")->status; if ($status == "offline") break; sleep(1); }
        if ($status == "offline") echo "OK   getagentstatus SIP/$ep after logout: offline\n";
        else { echo "FAIL getagentstatus SIP/$ep after logout: \"$status\" (expected offline)\n"; $fail++; }
    }
    $x->disconnect();
    exit($fail == 0 ? 0 : 1);
' "$ECCP_LIB" "$EP" "$DEAD" "$MISSING" "$QUEUE" > "$WORK/eccp.out" 2>&1 || rc=1
cat "$WORK/eccp.out"
grep -qE "$PATTERN" "$WORK/eccp.out" && fail "PHP error lines in the ECCP client output"
sleep 3

# ---- Audit row of the login ---------------------------------------------------
END_TS="$(date '+%Y-%m-%d %H:%M:%S')"
AUDIT=$(sql call_center -e "SELECT a.id, a.datetime_init, IFNULL(a.datetime_end, 'NULL')
    FROM audit a JOIN agent g ON g.id = a.id_agent
    WHERE g.name = 'zz_sl_agent' AND a.id_break IS NULL ORDER BY a.id DESC LIMIT 1")
echo "== audit (id, datetime_init, datetime_end): ${AUDIT:-none}"
INIT=$(printf '%s' "$AUDIT" | cut -f2)
if [[ "$INIT" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ ]] &&
    [[ ! "$INIT" < "$START_TS" ]] && [[ ! "$INIT" > "$END_TS" ]]; then
    ok "audit datetime_init $INIT within the run window [$START_TS, $END_TS]"
else
    fail "audit datetime_init '${INIT:-none}' not within [$START_TS, $END_TS]"
fi
if [ "${QUEUE_CHECK:-0}" = 1 ]; then
    FIN=$(printf '%s' "$AUDIT" | cut -f3)
    if [[ "$FIN" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ ]] && [[ ! "$FIN" < "$INIT" ]]; then
        ok "audit datetime_end $FIN set by the logout (agent session closed in call_center)"
    else
        fail "audit datetime_end '${FIN:-none}' not set after logout"
    fi
fi
echo "== waiting ${POST_WAIT} s after login/logout before scanning the dialer window"
sleep "$POST_WAIT"

# ---- Dialer window ------------------------------------------------------------
systemctl is-active -q "$UNIT" && ok "$UNIT active" || fail "$UNIT not active"
tail -n +"$START_LINE" "$LOG" > "$WORK/dialerd.log"
journalctl -u "$UNIT" --since "$START_TS" --no-pager -o cat > "$WORK/journal.log"
echo "== dialerd.log (dialer.debug) ECCP requests and queue member events for SIP/$EP:"
grep -E "<request id=\"[0-9]+\"><(getextensionstatus|loginagent|logoutagent)>|requerimiento loginagent procesado" "$WORK/dialerd.log" |
    sed -E -e 's/^([0-9-]+ [0-9:]+) PID= *[0-9]+ :/\1/' -e 's|<agent_hash>[^<]*</agent_hash>||' | cut -c1-200
grep -A25 -E '\[Event\] => QueueMember(Added|Removed)$' "$WORK/dialerd.log" |
    grep -E "\[(Event|Queue|Interface|StateInterface|Status|Paused)\] =>"
nsuch=$(cat "$WORK/dialerd.log" "$WORK/journal.log" | grep -c 'No such command')
cat "$WORK/dialerd.log" "$WORK/journal.log" | grep -E "$PATTERN" |
    sed -E 's/^[0-9-]+ [0-9:]+ PID= *[0-9]+ : //' > "$WORK/php.log"
nfloat=$(grep -c 'Implicit conversion from float' "$WORK/php.log")
nphp=$(wc -l < "$WORK/php.log")
[ "$nsuch" -eq 0 ] && ok "no 'No such command' in the dialer window" || fail "$nsuch 'No such command' lines in the dialer window"
[ "$nfloat" -eq 0 ] && ok "no 'Implicit conversion from float' Deprecated line in the dialer window" ||
    fail "$nfloat 'Implicit conversion from float' Deprecated line(s) in the dialer window"
if [ "$nphp" -eq 0 ]; then
    ok "no PHP Warning/Notice/Deprecated/Fatal lines in dialerd.log ($(wc -l < "$WORK/dialerd.log") lines) or the journal"
else
    fail "$nphp PHP error lines in the dialer window:"
    sort "$WORK/php.log" | uniq -c | sort -rn | head -n 20
fi
[ "$rc" -eq 0 ] && echo "PASS" || echo "FAIL"
exit "$rc"
