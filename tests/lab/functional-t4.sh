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

# Phase 9 functional test T4: abandoned inbound call. An incoming call enters
# the Asterisk queue of an active incoming campaign, no agent is logged in,
# the caller hangs up while waiting, and the call is recorded as abandoned in
# call_center.call_entry and counted in the reports.
# Steps and pass criteria: tests/functional/T4.md.
#
# Runs as root ON the Tlania VM; from the operator machine:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/functional-t4.sh"
#
# Setup (temporary, removed before the run and on exit, so a re-run is
# idempotent; every seeded name starts with zz_t4_ or cc-t4-):
#   - Asterisk queue 9894 (queues_custom.conf, joinempty=yes so a caller can
#     wait with no member), dialplan context cc-t4-customer that sets the
#     caller ID 5550004 and runs Queue(9894);
#   - asterisk.queues_config row 9894 (so the web filters list the queue),
#     call_center queue_call_entry 9894 and the active incoming campaign
#     zz_t4_in on it.
# Database credentials are read at runtime: root from /etc/tlania.conf
# (mysqlrootpwd, for the asterisk DB) and the dialer user from
# /etc/tlania/dialer/db.conf (for call_center). They are written only to
# mode-600 option files in a private temporary directory, never printed. The
# web requests use the same password-less admin session as web-smoke.sh.
#
# Flow: restart tlania-dialer, "channel originate Local/9894@cc-t4-customer
# application Wait <T4_WAIT>" (the Local channel is the customer; it waits in
# the empty queue and hangs up after T4_WAIT seconds), then the call_entry
# row, the queue counters, the calls_detail, calls_per_hour and
# rep_incoming_calls_monitoring pages and the logs are checked, and the
# seeded data is removed and verified gone.
#
# Environment: T4_UNIT (default tlania-dialer), T4_WAIT (seconds the caller
# waits in the queue before hanging up, default 8).
# Prints one PASS/FAIL line per check and a summary; exit 0 only when every
# check passes.
set -uo pipefail

UNIT=${T4_UNIT:-tlania-dialer}
WAIT=${T4_WAIT:-8}
LOG=/opt/tlania/dialer/dialerd.log
QUEUES_CONF=/etc/asterisk/queues_custom.conf
EXT_CONF=/etc/asterisk/extensions_custom.conf
WEB_LOGS=(/var/log/apache2/error.log /var/log/php8.4-fpm.log /var/log/tlania-php/error.log)
BASE=https://127.0.0.1/index.php
SESS_DIR=/var/lib/php/session-asterisk
QUEUE=9894
CALLERID=5550004
CTX=cc-t4-customer
MARK_BEGIN='; BEGIN tests/lab/functional-t4.sh (temporary, removed on exit)'
MARK_END='; END tests/lab/functional-t4.sh'
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Fatal error|TypeError|Uncaught'
PAGE_ERR='Fatal error|Parse error|Uncaught|Warning: |Deprecated: |Notice: |TypeError|SQLSTATE|SQL syntax|Error when connecting to database|Validation Error'

case "$WAIT" in ''|*[!0-9]*) echo "T4_WAIT must be a number of seconds" >&2; exit 2 ;; esac
[ "$WAIT" -ge 3 ] && [ "$WAIT" -le 60 ] || { echo "T4_WAIT must be between 3 and 60" >&2; exit 2; }
case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T4_UNIT" >&2; exit 2 ;; esac
[ "$(id -u)" -eq 0 ] || { echo "FAIL run as root on the Tlania VM (tests/lab/lab.sh exec ...)"; exit 1; }

npass=0
nfail=0
pass() { echo "PASS $*"; npass=$((npass + 1)); }
fail() { echo "FAIL $*"; nfail=$((nfail + 1)); }
ast() { asterisk -rx "$1"; }
nlines() { if [ -r "$1" ]; then wc -l < "$1"; else echo 0; fi; }

TMP="$(mktemp -d)"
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

# ---- Cleanup (idempotent) ---------------------------------------------------
cleanup() {
    local ch f
    for ch in $(ast 'core show channels concise' 2>/dev/null | cut -d'!' -f1 |
        grep -E "^Local/$QUEUE@$CTX-"); do
        ast "channel request hangup $ch" >/dev/null
    done
    for f in "$QUEUES_CONF" "$EXT_CONF"; do
        grep -qF "$MARK_BEGIN" "$f" 2>/dev/null && sed -i "\\|^${MARK_BEGIN}\$|,\\|^${MARK_END}\$|d" "$f"
    done
    ast 'module reload app_queue.so' >/dev/null
    ast 'dialplan reload' >/dev/null
    sqlroot asterisk -e "DELETE FROM queues_config WHERE extension = '$QUEUE' AND descr = 'zz_t4_queue'"
    sqlcc "SET @qce = (SELECT GROUP_CONCAT(id) FROM queue_call_entry WHERE script = 'zz_t4_seed');
        DELETE FROM current_call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce);
        DELETE FROM call_progress_log WHERE id_call_incoming IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce))
            OR id_campaign_incoming IN (SELECT id FROM campaign_entry WHERE name = 'zz_t4_in');
        DELETE FROM call_recording WHERE id_call_incoming IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce));
        DELETE FROM form_data_recolected_entry WHERE id_call_entry IN
            (SELECT id FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce));
        DELETE FROM call_entry WHERE FIND_IN_SET(id_queue_call_entry, @qce);
        DELETE FROM campaign_form_entry WHERE id_campaign IN (SELECT id FROM campaign_entry WHERE name = 'zz_t4_in');
        DELETE FROM campaign_entry WHERE name = 'zz_t4_in';
        DELETE FROM queue_call_entry WHERE script = 'zz_t4_seed';"
    [ -n "$SID" ] && rm -f "$SESS_DIR/sess_$SID"
    SID=""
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
    echo "== T4 summary: $npass passed, $nfail failed"
    if [ "$nfail" -eq 0 ]; then echo "PASS T4"; exit 0; fi
    echo "FAIL T4"; exit 1
}

# ---- Preconditions ----------------------------------------------------------
state="$(systemctl is-active "$UNIT" 2>/dev/null)"
if [ "$state" = active ]; then
    pass "precondition: $UNIT active"
else
    fail "precondition: systemctl is-active $UNIT = ${state:-unknown} (expected active)"
    summary
fi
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
printf '%s\n' "$MARK_BEGIN" "[$QUEUE]" 'strategy=ringall' 'timeout=15' 'retry=2' \
    'joinempty=yes' 'leavewhenempty=no' "$MARK_END" >> "$QUEUES_CONF"
printf '%s\n' "$MARK_BEGIN" \
    "[$CTX]" \
    "exten => $QUEUE,1,Answer()" \
    " same => n,Set(CALLERID(all)=\"zz_t4 customer\" <$CALLERID>)" \
    " same => n,Queue($QUEUE,,,,60)" \
    ' same => n,Hangup()' \
    "$MARK_END" >> "$EXT_CONF"
ast 'module reload app_queue.so' >/dev/null
ast 'dialplan reload' >/dev/null
missing=""
for i in $(seq 1 20); do
    missing=""
    ast "queue show $QUEUE" | grep -q "^$QUEUE has" || missing+=" queue-$QUEUE"
    ast "dialplan show $QUEUE@$CTX" | grep -q "Queue($QUEUE" || missing+=" dialplan"
    [ -z "$missing" ] && break
    # Right after a boot or a fresh install a reload can be dropped; retry it.
    [ $((i % 5)) -eq 0 ] && { ast 'module reload app_queue.so'; ast 'dialplan reload'; } >/dev/null
    sleep 1
done
if [ -z "$missing" ]; then
    pass "seed: queue $QUEUE (no members) and dialplan $CTX loaded in Asterisk"
else
    fail "seed: not loaded in Asterisk after 20 s:$missing"
    summary
fi
qline="$(ast "queue show $QUEUE" | grep "^$QUEUE has")"
A_BEFORE=0
[[ "$qline" =~ A:([0-9]+) ]] && A_BEFORE="${BASH_REMATCH[1]}"

# ---- Seed DB ----------------------------------------------------------------
if sqlroot asterisk -e "INSERT INTO queues_config (extension, descr) VALUES ('$QUEUE', 'zz_t4_queue')" &&
   sqlcc "INSERT INTO queue_call_entry (queue, estatus, script) VALUES ('$QUEUE', 'A', 'zz_t4_seed');
        INSERT INTO campaign_entry (name, id_queue_call_entry, datetime_init, datetime_end,
                daytime_init, daytime_end, estatus, script)
            SELECT 'zz_t4_in', q.id, CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:59', 'A', 'T4 script'
            FROM queue_call_entry q WHERE q.script = 'zz_t4_seed';"; then
    QCE_ID=$(sqlcc "SELECT id FROM queue_call_entry WHERE script = 'zz_t4_seed'")
    CAMP_ID=$(sqlcc "SELECT id FROM campaign_entry WHERE name = 'zz_t4_in'")
    pass "seed: queues_config $QUEUE, queue_call_entry $QUEUE (id $QCE_ID), incoming campaign zz_t4_in (id $CAMP_ID)"
else
    fail "seed: DB inserts failed"
    summary
fi

# Restart so the dialer loads the queue and the campaign.
START_LINE=$(( $(nlines "$LOG") + 1 ))
systemctl restart "$UNIT"
for _ in $(seq 1 30); do
    tail -n +"$START_LINE" "$LOG" 2>/dev/null | grep -q 'ECCPProcess.*process started normally' && break
    sleep 2
done
sleep 5

# ---- Inbound call, abandoned ---------------------------------------------------
# No agent is logged in: the caller waits in the empty queue and the Local
# channel hangs up when "Wait $WAIT" ends.
ast "channel originate Local/$QUEUE@$CTX application Wait $WAIT" >/dev/null
waiting=""
for _ in $(seq 1 20); do
    waiting="$(ast "queue show $QUEUE" | grep -A5 '^ *Callers:' | grep -E "Local/$QUEUE@$CTX-" | head -n 1)"
    [ -n "$waiting" ] && break
    sleep 0.5
done
[ -n "$waiting" ] && pass "call: caller waits in queue $QUEUE with no agent: $(echo "$waiting" | sed 's/^ *//')" ||
    fail "call: the Local caller never showed in the callers of queue $QUEUE"
ROW=""
for _ in $(seq 1 10); do
    ROW=$(sqlcc "SELECT ce.status FROM call_entry ce WHERE ce.id_queue_call_entry = '$QCE_ID' ORDER BY ce.id DESC LIMIT 1")
    [ "$ROW" = en-cola ] && break
    sleep 0.5
done
[ "$ROW" = en-cola ] && pass "call: the dialer wrote the call_entry row with status en-cola while the caller waits" ||
    fail "call: call_entry status while waiting is '${ROW:-none}' (expected en-cola)"
gone=0
for _ in $(seq 1 $((WAIT + 20))); do
    if ! ast 'core show channels concise' | grep -qE "^Local/$QUEUE@$CTX-"; then gone=1; break; fi
    sleep 1
done
[ "$gone" -eq 1 ] && pass "hangup: the caller hung up before any agent answered (no $CTX channel left)" ||
    fail "hangup: the Local caller is still up $((WAIT + 20)) s after the originate"

# ---- Asterisk queue counters --------------------------------------------------
qline="$(ast "queue show $QUEUE" | grep "^$QUEUE has")"
if [[ "$qline" =~ A:([0-9]+) ]] && [ "${BASH_REMATCH[1]}" -eq $((A_BEFORE + 1)) ] && [[ "$qline" =~ C:0 ]]; then
    pass "queue: queue show $QUEUE counts the call as abandoned, none completed: $qline"
else
    fail "queue: queue show $QUEUE does not count one abandoned call: ${qline:-none}"
fi

# ---- call_entry row -----------------------------------------------------------
ROW=""
for _ in $(seq 1 10); do
    ROW=$(sqlcc "SELECT ce.id, IFNULL(ce.id_agent, 'NULL'), q.queue, IFNULL(ce.id_campaign, 'NULL'), ce.callerid,
            IFNULL(ce.datetime_entry_queue, 'NULL'), IFNULL(ce.datetime_init, 'NULL'), IFNULL(ce.datetime_end, 'NULL'),
            IFNULL(ce.duration_wait, 'NULL'), IFNULL(ce.duration, 'NULL'), IFNULL(ce.status, 'NULL'), IFNULL(ce.uniqueid, 'NULL')
        FROM call_entry ce JOIN queue_call_entry q ON q.id = ce.id_queue_call_entry
        WHERE q.script = 'zz_t4_seed' ORDER BY ce.id DESC")
    printf '%s\n' "$ROW" | head -n 1 | grep -qP '\tabandonada\t' && break
    sleep 1
done
echo "     | call_entry (id, id_agent, queue, id_campaign, callerid, entry_queue, init, end, duration_wait, duration, status, uniqueid):"
printf '%s\n' "${ROW:-none}" | sed 's/^/     | /'
NROWS=$(printf '%s' "$ROW" | grep -c .)
IFS=$'\t' read -r CE_ID CE_AGENT CE_QUEUE CE_CAMP CE_CID CE_ENTRY CE_INIT CE_END CE_WAIT CE_DUR CE_STATUS CE_UID <<<"$(printf '%s\n' "$ROW" | head -n 1)"
DT='^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$'
[ "$NROWS" -eq 1 ] && pass "call_entry: exactly one row for queue_call_entry $QCE_ID (id ${CE_ID:-none})" ||
    fail "call_entry: $NROWS rows for queue_call_entry $QCE_ID (expected 1)"
[ "${CE_STATUS:-}" = abandonada ] && pass "call_entry: status abandonada" ||
    fail "call_entry: status '${CE_STATUS:-}' (expected abandonada)"
[ "${CE_QUEUE:-}" = "$QUEUE" ] && pass "call_entry: queue $QUEUE" || fail "call_entry: queue '${CE_QUEUE:-}' (expected $QUEUE)"
[ "${CE_CAMP:-}" = "$CAMP_ID" ] && pass "call_entry: id_campaign $CAMP_ID (zz_t4_in)" ||
    fail "call_entry: id_campaign '${CE_CAMP:-}' (expected $CAMP_ID)"
[ "${CE_AGENT:-}" = NULL ] && pass "call_entry: id_agent NULL (no agent took the call)" ||
    fail "call_entry: id_agent '${CE_AGENT:-}' (expected NULL)"
[ "${CE_CID:-}" = "$CALLERID" ] && pass "call_entry: callerid $CALLERID" || fail "call_entry: callerid '${CE_CID:-}' (expected $CALLERID)"
if [[ "${CE_WAIT:-}" =~ ^[0-9]+$ ]] && [ "$CE_WAIT" -ge $((WAIT - 3)) ] && [ "$CE_WAIT" -le $((WAIT + 10)) ]; then
    pass "call_entry: duration_wait $CE_WAIT s (caller waited about $WAIT s)"
else
    fail "call_entry: duration_wait '${CE_WAIT:-}' (expected a number near $WAIT)"
fi
if [[ "${CE_ENTRY:-}" =~ $DT ]] && [[ "${CE_END:-}" =~ $DT ]] &&
    [[ ! "$CE_ENTRY" < "$TS0" ]] && [[ ! "$CE_END" < "$CE_ENTRY" ]]; then
    pass "call_entry: datetime_entry_queue $CE_ENTRY <= datetime_end $CE_END (in the run window)"
else
    fail "call_entry: datetimes entry_queue='${CE_ENTRY:-}' end='${CE_END:-}' not set or out of order"
fi
[ "${CE_INIT:-}" = NULL ] && [ "${CE_DUR:-}" = NULL ] && pass "call_entry: datetime_init and duration NULL (never answered)" ||
    fail "call_entry: datetime_init '${CE_INIT:-}', duration '${CE_DUR:-}' (expected NULL for an unanswered call)"
[ -n "${CE_UID:-}" ] && [ "$CE_UID" != NULL ] && pass "call_entry: uniqueid $CE_UID" || fail "call_entry: uniqueid not set"
n=$(sqlcc "SELECT COUNT(*) FROM current_call_entry WHERE id_queue_call_entry = '$QCE_ID'")
[ "$n" = 0 ] && pass "current_call_entry: no row left for the abandoned call" || fail "current_call_entry: $n row(s) left after the hangup"
n=$(sqlcc "SELECT COUNT(*) FROM call_progress_log WHERE id_call_incoming = '${CE_ID:-0}' AND new_status = 'Abandoned'")
[ "$n" = 1 ] && pass "call_progress_log: one Abandoned entry for call_entry ${CE_ID:-}" ||
    fail "call_progress_log: $n Abandoned entries for call_entry ${CE_ID:-} (expected 1)"

# ---- Reports ------------------------------------------------------------------
# Admin framework session (see web-smoke.sh), no password involved.
curl -sk -o /dev/null -c "$TMP/jar" "$BASE"
SID="$(awk '$6 == "tlaniaSession" { print $7 }' "$TMP/jar" | tail -n 1)"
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
    pass "web: admin framework session for the report requests"
else
    fail "web: could not create an admin framework session"
fi

# page <name> <query string> [curl args...]: fetches into $TMP/<name>.html,
# fails on HTTP != 200, the login form or PHP/SQL error text.
page() {
    local name="$1" qs="$2" code size; shift 2
    code="$(curl -sk -b "$TMP/jar" -o "$TMP/$name.html" -w '%{http_code}' --max-time 60 "$@" "$BASE?$qs")"
    size="$(stat -c %s "$TMP/$name.html" 2>/dev/null || echo 0)"
    if [ "$code" != 200 ] || [ "$size" -lt 200 ]; then
        fail "report: $name HTTP $code, $size bytes"; return 1
    elif grep -q 'input_user' "$TMP/$name.html"; then
        fail "report: $name got the login form (session not accepted)"; return 1
    elif grep -qE "$PAGE_ERR" "$TMP/$name.html"; then
        fail "report: $name has PHP/SQL error text:"
        grep -oE ".{0,80}($PAGE_ERR).{0,120}" "$TMP/$name.html" | head -n 3 | sed 's/^/     | /'
        return 1
    fi
    return 0
}
TODAY="$(LC_ALL=C date '+%d %b %Y')"
TODAY_ISO="$(date '+%Y-%m-%d')"
# calls_detail prints the status in the UI language (Abandoned, Abandonado...).
ABANDONED='>?[[:space:]]*abandon'
CD=(-G --data-urlencode "date_start=$TODAY" --data-urlencode "date_end=$TODAY"
    --data-urlencode calltype=incoming --data-urlencode "queue=$QUEUE" --data-urlencode "phone=$CALLERID")

# calls_detail: the abandoned row (filter Abandoned) in the HTML grid and the CSV export.
if page calls_detail "menu=calls_detail" "${CD[@]}" --data-urlencode status=Abandoned; then
    # One grid row per line; the row is the one with a cell holding the caller ID.
    rowhtml="$(tr -d '\n' < "$TMP/calls_detail.html" | sed 's|</tr>|</tr>\n|g' | grep -F '<td' |
        grep -E ">[[:space:]]*$CALLERID[[:space:]]*<" | head -n 1)"
    if [ -n "$rowhtml" ] && grep -qiE "$ABANDONED" <<<"$rowhtml" && grep -qE ">[[:space:]]*$QUEUE[[:space:]]*<" <<<"$rowhtml"; then
        pass "report: calls_detail (incoming, queue $QUEUE, status Abandoned, $TODAY) HTTP 200 lists the call $CALLERID as Abandoned"
    else
        fail "report: calls_detail HTTP 200 but no Abandoned row for $CALLERID in queue $QUEUE"
    fi
fi
if page calls_detail_csv "menu=calls_detail&exportcsv=yes&rawmode=yes" "${CD[@]}"; then
    csvrow="$(grep -F "$CALLERID" "$TMP/calls_detail_csv.html" | head -n 1)"
    nrow="$(grep -cF "$CALLERID" "$TMP/calls_detail_csv.html")"
    if [ "$nrow" -eq 1 ] && grep -qiE "$ABANDONED" <<<"$csvrow" && grep -qF "\"$QUEUE\"" <<<"$csvrow"; then
        pass "report: calls_detail CSV export (incoming, queue $QUEUE, all statuses) has one row, Abandoned: $(tr -d '\r' <<<"$csvrow")"
    else
        fail "report: calls_detail CSV export has $nrow row(s) for $CALLERID: ${csvrow:-none}"
    fi
fi

# calls_per_hour: incoming (E), abandoned (A), today; queue column and total row.
if page calls_per_hour "menu=calls_per_hour&tipo=E&estado=A&queue=$QUEUE&fecha_ini=$TODAY_ISO&fecha_fin=$TODAY_ISO&exportcsv=yes&rawmode=yes"; then
    # CSV: a header line (Hour, one column per queue, All), 24 hour lines and
    # the total line; labels follow the UI language, so go by position.
    tr -d '\r' < "$TMP/calls_per_hour.html" > "$TMP/cph.csv"
    col="$(head -n 1 "$TMP/cph.csv" | awk -F'","' -v q="$QUEUE" '{gsub(/^"|",?$/, ""); for (i = 1; i <= NF; i++) if ($i == q) print i}')"
    # Abandoned calls are counted in the hour of datetime_entry_queue.
    ehour="${CE_ENTRY:11:2}"
    hour=$(( 10#${ehour:-0} + 2 ))
    cnt() { sed -n "${1}p" "$TMP/cph.csv" | awk -F'","' -v c="$col" '{gsub(/^"|",?$/, ""); print $c}'; }
    if [ -n "$col" ]; then totq="$(cnt 26)"; hourq="$(cnt "$hour")"; else totq=""; hourq=""; fi
    if [ "$totq" = 1 ] && [ "$hourq" = 1 ]; then
        pass "report: calls_per_hour CSV (incoming, abandoned, $TODAY_ISO, queue $QUEUE) counts 1 abandoned call in hour $ehour:00 and in the total"
    else
        fail "report: calls_per_hour abandoned count for queue $QUEUE: total '${totq:-}', this hour '${hourq:-}' (expected 1); header: $(head -n 1 "$TMP/cph.csv")"
    fi
fi

# rep_incoming_calls_monitoring: today's abandoned counter of queue 9894.
if page rep_incoming_calls_monitoring "menu=rep_incoming_calls_monitoring"; then
    nab="$(grep -oE "id=\"queue-$QUEUE-abandoned\">[0-9]+<" "$TMP/rep_incoming_calls_monitoring.html" | grep -oE '[0-9]+<' | tr -d '<' | head -n 1)"
    if [[ "${nab:-}" =~ ^[0-9]+$ ]] && [ "$nab" -ge 1 ]; then
        pass "report: rep_incoming_calls_monitoring HTTP 200 shows abandoned=$nab for queue $QUEUE today"
    else
        fail "report: rep_incoming_calls_monitoring has no abandoned count >= 1 for queue $QUEUE (got '${nab:-none}')"
    fi
fi

# ---- Cleanup and leftovers ------------------------------------------------------
cleanup >/dev/null 2>&1
systemctl restart "$UNIT"
CLEANED=1
wait_active
left=$(sqlcc "SELECT
    (SELECT COUNT(*) FROM queue_call_entry WHERE script = 'zz_t4_seed') +
    (SELECT COUNT(*) FROM campaign_entry WHERE name = 'zz_t4_in') +
    (SELECT COUNT(*) FROM call_entry WHERE callerid = '$CALLERID' AND id_queue_call_entry = '${QCE_ID:-0}')")
left=$(( left + $(sqlroot asterisk -e "SELECT COUNT(*) FROM queues_config WHERE descr = 'zz_t4_queue'") ))
[ "$left" -eq 0 ] && pass "cleanup: no zz_t4 row (queue, campaign, call_entry) left in call_center or asterisk.queues_config" ||
    fail "cleanup: $left seeded row(s) left in the DB"
aleft=""
grep -qF "$MARK_BEGIN" "$QUEUES_CONF" "$EXT_CONF" && aleft+=" config-markers"
ast "queue show $QUEUE" | grep -q "^$QUEUE has" && aleft+=" queue-$QUEUE"
ast "dialplan show $CTX" 2>&1 | grep -q "Queue($QUEUE" && aleft+=" dialplan"
ast 'core show channels concise' | grep -qE "^Local/$QUEUE@$CTX-" && aleft+=" channels"
[ -z "$aleft" ] && pass "cleanup: no queue, dialplan or channel left in Asterisk" ||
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
