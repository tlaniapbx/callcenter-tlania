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

# Phase 9 functional test T12: every Call Center report module renders with
# seeded data and without SQL or PHP errors:
#   1. seed a small data set dated today: incoming and outgoing campaign,
#      two agents, a break, login sessions, break and Hold (tipo H) audit
#      rows, answered (one transferred), abandoned and agentless incoming
#      calls, answered/failed/no-answer/short/pending outgoing calls, and a trunk
#      name in asterisk.trunks for the trunk filter;
#   2. open an authenticated framework session for the web user admin (same
#      password-less token technique as tests/lab/web-smoke.sh);
#   3. for each report module request the plain page and the filtered request
#      (filter POST over a date range covering the seed with the module's
#      agent, queue, type, status or trunk fields, or the module's data
#      action for the live monitoring panels); each answers HTTP 200, is not
#      the login form, holds no PHP or SQL error text and, where the module
#      lists rows, shows the seeded agent, campaign, queue or caller;
#   4. the CSV and spreadsheet exports of every module with a grid export
#      answer HTTP 200 with a non-empty body holding the seeded data, and the
#      graphic_calls image endpoint answers image/png;
#   5. no new PHP Warning/Notice/Deprecated/Fatal/TypeError lines in the
#      Apache, php-fpm and Tlania PHP error logs, no new PHP error or SQL
#      error lines in dialerd.log; tlania-dialer active with NRestarts and
#      MainPID unchanged;
#   6. every seeded row, the session file and the temporary directory are
#      removed (also on an interrupted run), so a re-run is idempotent.
# Causes found and fixed by this test: the calls_detail and calls_per_agent
# exports went on after the framework grid had produced them, so the CSV
# ended with the module's HTML (player modal, charts), the spreadsheet with
# HTML after the BIFF data, and calls_detail logged "preg_replace(): Passing
# null to parameter #3" for the spreadsheet; NULL cells (calls_detail rows
# without agent/end time/transfer, agent_journey login/logout rows without
# detail) logged "mb_convert_encoding(): Passing null" in the spreadsheet
# writer on PHP 8.4. calls_detail rows of agentless calls logged
# "htmlentities(): Passing null to parameter #1" (fixed earlier by a string
# cast; this test keeps it covered). No SQL error showed up on MariaDB 11.8.
# The monitoring modules (rep_agents_monitoring, rep_incoming_calls_monitoring)
# list live ECCP state; their seeded-data check is left to the campaign panels
# and campaign_monitoring, which read the seeded campaigns. The graphic_calls
# image is the framework's PNG placeholder (Tlania ships no JpGraph).
#
# Runs as root ON the Tlania VM; from the operator machine:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/functional-t12.sh"
#
# Seeded names start with zz_t12_ (agent numbers 9814 and 9815, queues 9812
# incoming and 9813 outgoing, callers 555120x/555121x, trunk id 9812
# PJSIP/zz_t12_trunk). Database credentials are read at runtime:
# root from /etc/tlania.conf (mysqlrootpwd, for the asterisk DB) and the
# dialer user from /etc/tlania/dialer/db.conf (for call_center). They are
# written only to mode-600 option files in a private temporary directory and
# never printed; the session token is never printed either. Nothing is
# dialed and no PSTN line is used.
#
# Environment: T12_UNIT (default tlania-dialer).
# Prints one PASS/FAIL line per check, a PASS/FAIL line per report module and
# a summary; exit 0 only when every check passes.
set -uo pipefail

UNIT=${T12_UNIT:-tlania-dialer}
LOG=/opt/tlania/dialer/dialerd.log
BASE=https://127.0.0.1/index.php
SESS_DIR=/var/lib/php/session-asterisk
WEBLOGS=(/var/log/apache2/error.log /var/log/php8.4-fpm.log /var/log/tlania-php/error.log)
QIN=9812
QOUT=9813
AGENTNUM=9814
AGENTNUM2=9815
TRUNK=zz_t12_trunk
TRUNKID=9812
PATTERN='PHP (Warning|Notice|Deprecated|Fatal)|Deprecated:|Warning:|Notice:|Fatal error|TypeError|Uncaught'
CRASH='exited with code|terminated by signal|murió|died|worker.*(crash|restart)|Segmentation fault'
WEBPATTERN='fatal|warning|notice|deprecated|error|TypeError'
PHPBODY='Fatal error|Parse error|Uncaught|TypeError|Warning: |Deprecated: |Notice: '
SQLBODY='\bSQL\b|SQLSTATE|ONLY_FULL_GROUP_BY|Unknown column|Unknown table|doesn.t exist|in GROUP BY|syntax to use near|Query Error|DB Error|Incorrect (DATE|datetime|integer) value'

case "$UNIT" in ''|*[!A-Za-z0-9_.@-]*) echo "invalid T12_UNIT" >&2; exit 2 ;; esac
[ "$(id -u)" -eq 0 ] || { echo "FAIL run as root on the Tlania VM (tests/lab/lab.sh exec ...)"; exit 1; }

npass=0
nfail=0
pass() { echo "PASS $*"; npass=$((npass + 1)); }
fail() { echo "FAIL $*"; nfail=$((nfail + 1)); }
nlines() { if [ -r "$1" ]; then wc -l < "$1"; else echo 0; fi; }

TMP="$(mktemp -d)"
chmod 700 "$TMP"
JAR="$TMP/jar"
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
AGENT_SQL="SELECT id FROM agent WHERE name LIKE 'zz\\_t12\\_%'"
QCE_SQL="SELECT id FROM queue_call_entry WHERE script = 'zz_t12_seed'"
CAMP_SQL="SELECT id FROM campaign WHERE name LIKE 'zz\\_t12\\_%'"
cleanup() {
    sqlcc "DELETE FROM call_entry WHERE id_queue_call_entry IN ($QCE_SQL);
        DELETE FROM call_entry WHERE id_agent IN ($AGENT_SQL);
        DELETE FROM campaign_entry WHERE name LIKE 'zz\\_t12\\_%';
        DELETE FROM calls WHERE id_campaign IN ($CAMP_SQL);
        DELETE FROM calls WHERE id_agent IN ($AGENT_SQL);
        DELETE FROM campaign WHERE name LIKE 'zz\\_t12\\_%';
        DELETE FROM audit WHERE id_agent IN ($AGENT_SQL);
        DELETE FROM audit WHERE id_break IN (SELECT id FROM \`break\` WHERE name LIKE 'zz\\_t12\\_%');
        DELETE FROM agent WHERE name LIKE 'zz\\_t12\\_%';
        DELETE FROM \`break\` WHERE name LIKE 'zz\\_t12\\_%';
        DELETE FROM queue_call_entry WHERE script = 'zz_t12_seed';"
    sqlroot asterisk -e "DELETE FROM queues_config WHERE descr LIKE 'zz\\_t12\\_%';
        DELETE FROM trunks WHERE trunkid = $TRUNKID AND name = '$TRUNK'"
    [ -n "$SID" ] && rm -f "$SESS_DIR/sess_$SID"
}

leftovers() {  # prints what is still seeded; empty when clean
    local n
    n="$(sqlcc "SELECT (SELECT COUNT(*) FROM agent WHERE name LIKE 'zz\\_t12\\_%')
        + (SELECT COUNT(*) FROM \`break\` WHERE name LIKE 'zz\\_t12\\_%')
        + (SELECT COUNT(*) FROM campaign WHERE name LIKE 'zz\\_t12\\_%')
        + (SELECT COUNT(*) FROM campaign_entry WHERE name LIKE 'zz\\_t12\\_%')
        + (SELECT COUNT(*) FROM queue_call_entry WHERE script = 'zz_t12_seed')
        + (SELECT COUNT(*) FROM call_entry WHERE callerid LIKE '555120%')
        + (SELECT COUNT(*) FROM calls WHERE phone LIKE '555121%')")"
    [ "$n" = 0 ] || echo "call_center rows: $n"
    n="$(sqlroot asterisk -e "SELECT COUNT(*) FROM queues_config WHERE descr LIKE 'zz\\_t12\\_%'")"
    [ "$n" = 0 ] || echo "asterisk.queues_config rows: $n"
    n="$(sqlroot asterisk -e "SELECT COUNT(*) FROM trunks WHERE trunkid = $TRUNKID AND name = '$TRUNK'")"
    [ "$n" = 0 ] || echo "asterisk.trunks rows: $n"
    [ -n "$SID" ] && [ -e "$SESS_DIR/sess_$SID" ] && echo "php session file"
}

CLEANED=0
on_exit() {
    [ "$CLEANED" -eq 0 ] && cleanup >/dev/null 2>&1
    rm -rf "$TMP"
}
trap on_exit EXIT

summary() {
    echo "== T12 summary: $npass passed, $nfail failed"
    if [ "$nfail" -eq 0 ]; then echo "PASS T12"; exit 0; fi
    echo "FAIL T12"; exit 1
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

# ---- (1) Seed -----------------------------------------------------------------
# Every timestamp is today: @t0 is 50 minutes ago, or midnight when that is
# earlier than today, so the monitoring panels (today only) see the rows too.
if sqlroot asterisk -e "INSERT INTO queues_config (extension, descr)
        VALUES ('$QIN', 'zz_t12_in'), ('$QOUT', 'zz_t12_out');
        INSERT INTO trunks (trunkid, name, tech, channelid) VALUES ($TRUNKID, '$TRUNK', 'pjsip', '$TRUNK')" &&
   sqlcc "SET @t0 = GREATEST(CURDATE(), NOW() - INTERVAL 50 MINUTE);
    INSERT INTO queue_call_entry (queue, estatus, script) VALUES ('$QIN', 'A', 'zz_t12_seed');
    INSERT INTO agent (type, number, name, password, estatus) VALUES ('Agent', '$AGENTNUM', 'zz_t12_agent', 'x', 'A'),
        ('PJSIP', '$AGENTNUM2', 'zz_t12_agent2', 'x', 'A');
    INSERT INTO \`break\` (name, description, status, tipo) VALUES ('zz_t12_break', 'T12 break', 'A', 'B');
    SET @agent = (SELECT id FROM agent WHERE name = 'zz_t12_agent');
    SET @agent2 = (SELECT id FROM agent WHERE name = 'zz_t12_agent2');
    SET @brk = (SELECT id FROM \`break\` WHERE name = 'zz_t12_break');
    SET @hold = (SELECT id FROM \`break\` WHERE tipo = 'H' AND status = 'A' ORDER BY id LIMIT 1);
    SET @qce = (SELECT id FROM queue_call_entry WHERE script = 'zz_t12_seed');
    INSERT INTO audit (id_agent, id_break, datetime_init, datetime_end, duration, login_extension) VALUES
        (@agent, NULL, @t0, @t0 + INTERVAL 40 MINUTE, '00:40:00', '$AGENTNUM'),
        (@agent, @brk, @t0 + INTERVAL 20 MINUTE, @t0 + INTERVAL 30 MINUTE, '00:10:00', NULL),
        (@agent2, NULL, @t0 + INTERVAL 2 MINUTE, @t0 + INTERVAL 45 MINUTE, '00:43:00', '$AGENTNUM2');
    INSERT INTO audit (id_agent, id_break, datetime_init, datetime_end, duration, ext_parked)
        SELECT @agent2, @hold, @t0 + INTERVAL 8 MINUTE, @t0 + INTERVAL 9 MINUTE, '00:01:00', '71' FROM DUAL WHERE @hold IS NOT NULL;
    INSERT INTO campaign_entry (name, id_queue_call_entry, datetime_init, datetime_end, daytime_init, daytime_end, estatus, script)
        VALUES ('zz_t12_in', @qce, CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:00', 'A', '');
    SET @cin = (SELECT id FROM campaign_entry WHERE name = 'zz_t12_in');
    INSERT INTO call_entry (id_agent, id_queue_call_entry, callerid, datetime_init, datetime_end, duration, status,
            transfer, datetime_entry_queue, duration_wait, uniqueid, id_campaign, trunk) VALUES
        (@agent, @qce, '5551201', @t0 + INTERVAL 5 MINUTE, @t0 + INTERVAL 7 MINUTE, 120, 'terminada',
            NULL, @t0 + INTERVAL 4 MINUTE, 45, 'zz_t12_1', @cin, 'PJSIP/zz_t12_trunk'),
        (NULL, @qce, '5551202', NULL, @t0 + INTERVAL 625 SECOND, NULL, 'abandonada',
            NULL, @t0 + INTERVAL 10 MINUTE, 25, 'zz_t12_2', @cin, 'PJSIP/zz_t12_trunk'),
        (@agent2, @qce, '5551203', @t0 + INTERVAL 6 MINUTE, @t0 + INTERVAL 9 MINUTE, 180, 'terminada',
            '9001', @t0 + INTERVAL 5 MINUTE, 30, 'zz_t12_3', @cin, 'PJSIP/zz_t12_trunk'),
        (NULL, @qce, '5551204', NULL, NULL, NULL, 'en-cola',
            NULL, @t0 + INTERVAL 11 MINUTE, NULL, 'zz_t12_4', @cin, 'PJSIP/zz_t12_trunk');
    INSERT INTO campaign (name, datetime_init, datetime_end, daytime_init, daytime_end, retries, trunk, context, queue, max_canales, script, estatus)
        VALUES ('zz_t12_out', CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:00', 1, NULL, 'from-internal', '$QOUT', 1, '', 'A');
    SET @cout = (SELECT id FROM campaign WHERE name = 'zz_t12_out');
    INSERT INTO calls (id_campaign, phone, status, uniqueid, fecha_llamada, start_time, end_time, retries, duration,
            id_agent, datetime_entry_queue, duration_wait, datetime_originate, trunk) VALUES
        (@cout, '5551211', 'Success', 'zz_t12_11', @t0 + INTERVAL 12 MINUTE, @t0 + INTERVAL 13 MINUTE, @t0 + INTERVAL 14 MINUTE, 1, 60,
            @agent, @t0 + INTERVAL 12 MINUTE, 15, @t0 + INTERVAL 12 MINUTE, 'PJSIP/zz_t12_trunk'),
        (@cout, '5551212', 'Failure', NULL, @t0 + INTERVAL 15 MINUTE, NULL, NULL, 1, NULL,
            NULL, NULL, NULL, @t0 + INTERVAL 15 MINUTE, 'PJSIP/zz_t12_trunk'),
        (@cout, '5551213', NULL, NULL, NULL, NULL, NULL, 0, NULL, NULL, NULL, NULL, NULL, NULL),
        (@cout, '5551214', 'NoAnswer', NULL, @t0 + INTERVAL 16 MINUTE, NULL, @t0 + INTERVAL 16 MINUTE, 1, NULL,
            NULL, NULL, NULL, @t0 + INTERVAL 16 MINUTE, 'PJSIP/zz_t12_trunk'),
        (@cout, '5551215', 'ShortCall', 'zz_t12_15', @t0 + INTERVAL 17 MINUTE, @t0 + INTERVAL 17 MINUTE, @t0 + INTERVAL 1023 SECOND, 1, 3,
            @agent, @t0 + INTERVAL 17 MINUTE, 2, @t0 + INTERVAL 17 MINUTE, 'PJSIP/zz_t12_trunk');"; then
    AGENT_ID="$(sqlcc "SELECT id FROM agent WHERE name = 'zz_t12_agent'")"
    COUT_ID="$(sqlcc "SELECT id FROM campaign WHERE name = 'zz_t12_out'")"
    CIN_ID="$(sqlcc "SELECT id FROM campaign_entry WHERE name = 'zz_t12_in'")"
    AGENT2_ID="$(sqlcc "SELECT id FROM agent WHERE name = 'zz_t12_agent2'")"
    HOLD_NAME="$(sqlcc "SELECT b.name FROM audit a JOIN \`break\` b ON b.id = a.id_break WHERE a.id_agent = $AGENT2_ID AND b.tipo = 'H'")"
    pass "seed: agents zz_t12_agent (id $AGENT_ID, Agent/$AGENTNUM) and zz_t12_agent2 (id $AGENT2_ID, PJSIP/$AGENTNUM2), break zz_t12_break, campaigns zz_t12_in (id $CIN_ID, queue $QIN) and zz_t12_out (id $COUT_ID, queue $QOUT), 4 incoming calls (answered, transferred, abandoned, agentless queued), 5 outgoing calls (answered, failed, no answer, short call, pending), trunk PJSIP/$TRUNK, login, break and Hold audit rows"
else
    fail "seed: DB inserts failed"
    summary
fi
[ -n "$HOLD_NAME" ] && pass "seed: Hold break audit row for zz_t12_agent2 (break '$HOLD_NAME')" ||
    fail "seed: no active Hold (tipo H) break in call_center.break"

# ---- (2) Authenticated framework session -----------------------------------------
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
        $data = "tlania_user|".serialize("admin")."tlania_pass|".serialize($tok);
        exit(file_put_contents($argv[1], $data) === FALSE ? 1 : 0);
    ' "$SESS_DIR/sess_$SID" && sessok=1 || sessok=0
else
    sessok=0
fi
if [ "$sessok" = 1 ]; then
    pass "session: authenticated framework session for admin"
else
    fail "session: could not create the authenticated framework session"
    summary
fi

# ---- Baselines ------------------------------------------------------------------
NR0="$(systemctl show -p NRestarts --value "$UNIT")"
PID0="$(systemctl show -p MainPID --value "$UNIT")"
LOG0=$(( $(nlines "$LOG") + 1 ))
declare -A WSTART WPREV
for f in "${WEBLOGS[@]}"; do
    WSTART[$f]=$( [ -f "$f" ] && stat -c %s "$f" || echo 0 )
    WPREV[$f]=${WSTART[$f]}
done

# ---- Request helpers ------------------------------------------------------------
# Date range covering the seed: a week back through today, in the
# 'd M Y' form of the report filters and the Y-m-d form of the image URL.
DFROM="$(LC_ALL=C date -d -7days '+%d %b %Y')"
DTO="$(LC_ALL=C date '+%d %b %Y')"
IFROM="$(date -d -7days '+%Y-%m-%d')"
ITO="$(date '+%Y-%m-%d')"

MODFAIL=0     # failed checks of the current module
nreq=0
# req <kind> <label> <expected strings separated by '|', or ''> <query string> [curl args...]
#   kind page:   HTML page, at least 200 bytes, not the login form
#   kind data:   raw response (JSON/HTML fragment), non-empty
#   kind csv:    non-empty body, Content-Type text/csv
#   kind xls:    non-empty body, Content-Type application/vnd.ms-excel, BIFF
#                record signature (numeric cells are binary there, so only
#                text cells can be matched)
#   kind image:  Content-Type image/png, PNG signature
req() {
    local kind="$1" label="$2" expect="$3" qs="$4"; shift 4
    local code ctype size why="" s
    nreq=$((nreq + 1))
    code="$(curl -gsk -b "$JAR" --max-time 60 -D "$TMP/hdr" -o "$TMP/body" -w '%{http_code}' "$@" "$BASE?$qs")"
    ctype="$(grep -i '^content-type:' "$TMP/hdr" | tail -n 1 | tr -d '\r' | cut -d' ' -f2-)"
    size="$(stat -c %s "$TMP/body" 2>/dev/null || echo 0)"
    [ "$code" = 200 ] || why+=" HTTP $code;"
    case "$kind" in
    page)
        [ "$size" -ge 200 ] || why+=" only $size bytes;"
        grep -q 'input_user' "$TMP/body" && why+=" login form (session not accepted);"
        ;;
    data)
        [ "$size" -gt 0 ] || why+=" empty body;"
        ;;
    csv)
        [ "$size" -gt 0 ] || why+=" empty body;"
        [[ "$ctype" == text/csv* ]] || why+=" Content-Type '${ctype:-none}' (expected text/csv);"
        grep -qaiE '<(html|div|script|table|form)' "$TMP/body" && why+=" HTML markup in the CSV;"
        ;;
    xls)
        [ "$size" -gt 0 ] || why+=" empty body;"
        [[ "$ctype" == application/vnd.ms-excel* ]] ||
            why+=" Content-Type '${ctype:-none}' (expected application/vnd.ms-excel);"
        [ "$(head -c 2 "$TMP/body" | od -An -tx1 | tr -d ' ')" = 0908 ] || why+=" no BIFF signature;"
        grep -qaiE '<(html|div|script|table|form)' "$TMP/body" && why+=" HTML markup in the spreadsheet;"
        ;;
    image)
        [[ "$ctype" == image/png* ]] || why+=" Content-Type '${ctype:-none}' (expected image/png);"
        [ "$(head -c 4 "$TMP/body" | tail -c 3)" = PNG ] || why+=" no PNG signature;"
        ;;
    esac
    if [ "$kind" != image ] && [ "$kind" != xls ]; then
        s="$(grep -oaE "$PHPBODY" "$TMP/body" | head -n 1)"
        [ -n "$s" ] && why+=" PHP error text '$s';"
        s="$(grep -oaE "$SQLBODY" "$TMP/body" | head -n 1)"
        [ -n "$s" ] && why+=" SQL error text '$s';"
    fi
    # PHP log lines this request added (attributes a log failure to its request)
    for f in "${WEBLOGS[@]}"; do
        [ -f "$f" ] || continue
        s="$(tail -c +"$(( WPREV[$f] + 1 ))" "$f" | grep -iE "$WEBPATTERN" | head -n 1 | cut -c1-240)"
        WPREV[$f]=$(stat -c %s "$f")
        [ -n "$s" ] && why+=" new line in $f: $s;"
    done
    if [ -n "$expect" ]; then
        local IFS='|' e
        for e in $expect; do
            grep -qaF -- "$e" "$TMP/body" || why+=" missing seeded '$e';"
        done
    fi
    if [ -z "$why" ]; then
        pass "  $label: HTTP $code, $size bytes${ctype:+, $ctype}${expect:+, shows $expect}"
    else
        fail "  $label:$why"
        MODFAIL=$((MODFAIL + 1))
        grep -aE "$PHPBODY|$SQLBODY" "$TMP/body" | sed -e 's/<[^>]*>//g' | cut -c1-240 | head -n 3 | sed 's/^/     | /'
    fi
}
COVERED=()
begin_module() { MODFAIL=0; MOD="$1"; COVERED+=("$1"); echo "-- $MOD"; }
end_module() {
    if [ "$MODFAIL" -eq 0 ]; then pass "module $MOD"; else fail "module $MOD ($MODFAIL failed requests)"; fi
}
# exports <module> <expected in CSV> <expected text in XLS> [curl args with the filter as GET data]
exports() {
    local m="$1" expect="$2" xexpect="$3"; shift 3
    req csv "CSV export" "$expect" "menu=$m&exportcsv=yes&rawmode=yes" -G "$@"
    req xls "spreadsheet export" "$xexpect" "menu=$m&exportspreadsheet=yes&rawmode=yes" -G "$@"
}
DATES=(--data-urlencode "date_start=$DFROM" --data-urlencode "date_end=$DTO")

# ---- (3)(4) Report modules ----------------------------------------------------------
M=calls_detail
begin_module $M
req page "plain page" "" "menu=$M"
req page "filter POST" "zz_t12_agent|5551201|5551211" "menu=$M" "${DATES[@]}" -d filter=Filter
req page "filter incoming" "5551201|5551202" "menu=$M" "${DATES[@]}" -d calltype=incoming
req page "filter outgoing by agent" "5551211" "menu=$M" "${DATES[@]}" -d calltype=outgoing -d "agent=$AGENTNUM"
req page "filter incoming by queue and campaign" "5551201|5551203|5551204" "menu=$M" "${DATES[@]}" -d calltype=incoming -d "queue=$QIN" -d "id_campaign_in=$CIN_ID"
req page "filter status Abandoned (agentless)" "5551202" "menu=$M" "${DATES[@]}" -d status=Abandoned
req page "filter outgoing campaign, status NoAnswer" "5551214" "menu=$M" "${DATES[@]}" -d calltype=outgoing -d "id_campaign_out=$COUT_ID" -d status=NoAnswer
req page "filter status ShortCall" "5551215" "menu=$M" "${DATES[@]}" -d calltype=outgoing -d status=ShortCall
req page "filter transferred" "5551203" "menu=$M" "${DATES[@]}" -d transfer=yes
req page "filter phone" "5551202" "menu=$M" "${DATES[@]}" -d phone=5551202
req page "pager next (GET)" "" "menu=$M&nav=next&start=1" -G "${DATES[@]}"
exports $M "5551201|5551202|5551211" "zz_t12_agent" "${DATES[@]}"
end_module

M=calls_per_agent
begin_module $M
req page "plain page" "" "menu=$M"
req page "filter POST" "zz_t12_agent|$AGENTNUM" "menu=$M" "${DATES[@]}" -d filter=Query
req page "filter type IN" "zz_t12_agent|$QIN" "menu=$M" "${DATES[@]}" -d type=IN -d filter=Query
req page "filter type OUT, queue $QOUT" "zz_t12_agent|$QOUT" "menu=$M" "${DATES[@]}" -d type=OUT -d "queue=$QOUT" -d filter=Query
req page "filter agent number (GET)" "zz_t12_agent2" "menu=$M" -G "${DATES[@]}" -d type=IN -d "number=$AGENTNUM2"
exports $M "zz_t12_agent" "zz_t12_agent" "${DATES[@]}"
end_module

M=calls_per_hour
begin_module $M
FECHAS=(--data-urlencode "fecha_ini=$DFROM" --data-urlencode "fecha_fin=$DTO")
req page "plain page" "" "menu=$M"
req page "filter POST incoming" "$QIN" "menu=$M" "${FECHAS[@]}" -d tipo=E -d estado=T -d queue=
req page "filter POST incoming abandoned" "$QIN" "menu=$M" "${FECHAS[@]}" -d tipo=E -d estado=A
req page "filter POST outgoing" "$QOUT" "menu=$M" "${FECHAS[@]}" -d tipo=S -d estado=T
req page "filter POST outgoing no answer/short call" "$QOUT" "menu=$M" "${FECHAS[@]}" -d tipo=S -d estado=N
req page "filter GET incoming completed, queue $QIN" "$QIN" "menu=$M" -G "${FECHAS[@]}" -d tipo=E -d estado=E -d "queue=$QIN"
exports $M "$QIN" "" "${FECHAS[@]}" -d tipo=E -d estado=T
end_module

M=graphic_calls
begin_module $M
req page "plain page" "" "menu=$M"
req page "filter POST incoming" "$QIN|chart-container" "menu=$M" "${FECHAS[@]}" -d tipo=E -d estado=T -d queue=
req page "filter POST outgoing" "$QOUT" "menu=$M" "${FECHAS[@]}" -d tipo=S -d estado=T
req page "filter POST incoming abandoned, queue $QIN" "$QIN" "menu=$M" "${FECHAS[@]}" -d tipo=E -d estado=A -d "queue=$QIN"
exports $M "$QIN" "" "${FECHAS[@]}" -d tipo=E -d estado=T
req image "image endpoint (graph_histogram)" "" "menu=$M&rawmode=yes&action=graph_histogram&tipo=E&estado=T&queue=&fecha_ini=$IFROM&fecha_fin=$ITO"
req image "image endpoint for queue $QIN" "" "menu=$M&rawmode=yes&action=graph_histogram&tipo=E&estado=T&queue=$QIN&fecha_ini=$IFROM&fecha_fin=$ITO"
end_module

M=hold_time
begin_module $M
req page "plain page" "" "menu=$M"
req page "filter POST incoming" "$QIN" "menu=$M" "${DATES[@]}" -d call_type=incoming -d call_state=any
req page "filter POST outgoing" "$QOUT" "menu=$M" "${DATES[@]}" -d call_type=outgoing -d call_state=any
req page "filter POST incoming abandoned" "$QIN" "menu=$M" "${DATES[@]}" -d call_type=incoming -d call_state=Abandoned
req page "filter POST outgoing no answer" "" "menu=$M" "${DATES[@]}" -d call_type=outgoing -d call_state=NoAnswer
req page "filter POST incoming success" "$QIN" "menu=$M" "${DATES[@]}" -d call_type=incoming -d call_state=Success
exports $M "$QIN" "" "${DATES[@]}" -d call_type=incoming -d call_state=any
end_module

M=ingoings_calls_success
begin_module $M
TXT=(--data-urlencode "txt_fecha_init=$DFROM" --data-urlencode "txt_fecha_end=$DTO")
req page "plain page" "" "menu=$M"
req page "filter POST" "$QIN" "menu=$M" "${TXT[@]}"
exports $M "$QIN" "" "${TXT[@]}"
end_module

M=login_logout
begin_module $M
req page "plain page" "" "menu=$M"
req page "filter POST detailed" "zz_t12_agent|$AGENTNUM" "menu=$M" "${DATES[@]}" -d detailtype=D
req page "filter POST grouped" "zz_t12_agent" "menu=$M" "${DATES[@]}" -d detailtype=G
req page "filter POST queue $QIN" "" "menu=$M" "${DATES[@]}" -d detailtype=D -d "queue=$QIN"
exports $M "zz_t12_agent" "zz_t12_agent" "${DATES[@]}" -d detailtype=D
end_module

M=agent_break
begin_module $M
req page "plain page" "" "menu=$M"
req page "filter POST detailed" "zz_t12_agent|zz_t12_break" "menu=$M" "${DATES[@]}" -d detailtype=D -d holdincluded=no
req page "filter POST grouped" "zz_t12_agent|zz_t12_break" "menu=$M" "${DATES[@]}" -d detailtype=G -d holdincluded=no
req page "filter POST detailed, Hold included" "zz_t12_agent2|$HOLD_NAME" "menu=$M" "${DATES[@]}" -d detailtype=D -d holdincluded=yes
req page "filter GET grouped, Hold included" "zz_t12_agent2|$HOLD_NAME" "menu=$M" -G "${DATES[@]}" -d detailtype=G -d holdincluded=yes
exports $M "zz_t12_agent|zz_t12_break" "zz_t12_agent|zz_t12_break" "${DATES[@]}" -d detailtype=D -d holdincluded=yes
end_module

M=reports_break
begin_module $M
req page "plain page" "" "menu=$M"
req page "filter POST" "zz_t12_agent|zz_t12_break" "menu=$M" "${TXT[@]}"
exports $M "zz_t12_agent|zz_t12_break" "zz_t12_agent|zz_t12_break" "${TXT[@]}"
end_module

M=rep_trunks_used_per_hour
begin_module $M
TRK=(--data-urlencode "date_from=$DFROM" --data-urlencode "date_to=$DTO")
req page "plain page" "" "menu=$M"
req page "filter POST all trunks" "" "menu=$M" "${TRK[@]}" -d filter_field=trunk -d filter_value= -d show=Show
req page "trunk combo lists the seeded trunk" "PJSIP/$TRUNK" "menu=$M"
req page "filter POST seeded trunk" "zz_t12_trunk" "menu=$M" "${TRK[@]}" -d filter_field=trunk -d filter_value=PJSIP/zz_t12_trunk -d show=Show
# Seeded trunk: 4 entered, 2 answered, 1 abandoned, 1 queued, 0 unmonitored.
exports $M '"4","2","1","1","0",' "" "${TRK[@]}" -d filter_value=PJSIP/zz_t12_trunk
end_module

M=rep_agent_information
begin_module $M
req page "plain page" "" "menu=$M"
req page "filter POST" "zz_t12_agent" "menu=$M" "${DATES[@]}" -d queue=$QIN -d agent=$AGENTNUM
req page "filter GET second agent" "zz_t12_agent2" "menu=$M" -G "${DATES[@]}" -d queue=$QIN -d agent=$AGENTNUM2
exports $M "zz_t12_agent" "zz_t12_agent" "${DATES[@]}" -d queue=$QIN -d agent=$AGENTNUM
end_module

M=rep_agents_monitoring
begin_module $M
req page "plain page" "" "menu=$M"
req page "shift filter 0-23" "" "menu=$M&shift_from=0&shift_to=23"
end_module

M=rep_incoming_calls_monitoring
begin_module $M
req page "plain page" "" "menu=$M"
req data "checkStatus (stale client state)" "" "menu=$M&action=checkStatus&clientstatehash=zz&rawmode=yes"
end_module

M=rep_incoming_campaigns_panel
begin_module $M
req page "plain page" "" "menu=$M"
req data "getIncomingPanelData" "zz_t12_in" "menu=$M&action=getIncomingPanelData&rawmode=yes"
req data "getIncomingPanelData shift 0-23" "zz_t12_in" "menu=$M&action=getIncomingPanelData&shift_from=0&shift_to=23&rawmode=yes"
end_module

M=rep_outgoing_campaigns_panel
begin_module $M
req page "plain page" "" "menu=$M"
req data "getOutgoingPanelData" "zz_t12_out" "menu=$M&action=getOutgoingPanelData&rawmode=yes"
req data "getOutgoingPanelData shift 0-23" "zz_t12_out" "menu=$M&action=getOutgoingPanelData&shift_from=0&shift_to=23&rawmode=yes"
end_module

M=campaign_monitoring
begin_module $M
req page "plain page" "" "menu=$M"
req data "getCampaigns" "zz_t12_out|zz_t12_in" "menu=$M&action=getCampaigns&rawmode=yes"
req data "getCampaignDetail outgoing" "" "menu=$M&action=getCampaignDetail&campaigntype=outgoing&campaignid=$COUT_ID&rawmode=yes"
req data "getCampaignDetail incoming" "" "menu=$M&action=getCampaignDetail&campaigntype=incoming&campaignid=$CIN_ID&rawmode=yes"
end_module

M=agent_journey
begin_module $M
req page "plain page" "" "menu=$M"
req page "filter POST all agents" "zz_t12_agent" "menu=$M" "${DATES[@]}" -d agent= -d holdincluded=no
req page "filter POST seeded agent, hold included" "zz_t12_agent|zz_t12_break" "menu=$M" "${DATES[@]}" -d "agent=$AGENT_ID" -d holdincluded=yes
req page "filter POST second agent, Hold included" "zz_t12_agent2|$HOLD_NAME" "menu=$M" "${DATES[@]}" -d "agent=$AGENT2_ID" -d holdincluded=yes
exports $M "zz_t12_agent" "zz_t12_agent" "${DATES[@]}" -d "agent=$AGENT_ID"
end_module

# Every report module of the menu (children of reports_ingoing_call in the
# installed menu.xml, or the source tree's copy) must have been covered above.
MENU_XML=/usr/src/callcenter-tlania/menu.xml
[ -r "$MENU_XML" ] || MENU_XML="$(dirname "$0")/../../menu.xml"
REPORTS="$(grep -oE 'menuid="[a-z_]+"[^>]*parent="reports_ingoing_call"' "$MENU_XML" 2>/dev/null |
    sed -E 's/^menuid="([a-z_]+)".*/\1/' | sort)"
missing="$(comm -23 <(echo "$REPORTS") <(printf '%s\n' "${COVERED[@]}" | sort))"
if [ -n "$REPORTS" ] && [ -z "$missing" ]; then
    pass "coverage: all $(echo "$REPORTS" | wc -l) report modules of menu.xml opened"
else
    fail "coverage: report modules not opened: ${missing:-menu.xml unreadable}"
fi

# ---- (5) Logs and dialer health -----------------------------------------------------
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
    pass "dialer: $UNIT active, NRestarts $NR0 -> $NR1, MainPID unchanged"
else
    fail "dialer: $UNIT ${state:-unknown}, NRestarts $NR0 -> $NR1, MainPID $PID0 -> $PID1"
fi
tail -n +"$LOG0" "$LOG" > "$TMP/dialerd.new" 2>/dev/null
nd=$(grep -cE "$PATTERN|$CRASH|$SQLBODY" "$TMP/dialerd.new")
if [ "$nd" -eq 0 ]; then
    pass "dialerd.log: no new PHP error, SQL error or worker-crash lines ($(wc -l < "$TMP/dialerd.new") new lines)"
else
    fail "dialerd.log: $nd new error lines:"
    grep -E "$PATTERN|$CRASH|$SQLBODY" "$TMP/dialerd.new" | sort | uniq -c | sort -rn | head -n 20 | sed 's/^/     | /'
fi
echo "requests sent: $nreq"

# ---- (6) Cleanup and verification -----------------------------------------------------
cleanup >/dev/null 2>&1
CLEANED=1
left="$(leftovers)"
if [ -z "$left" ]; then
    pass "cleanup: zz_t12_ rows (agents, break, campaigns, queues, trunk, calls, audit) and the session file removed"
else
    fail "cleanup: still present: $(echo "$left" | paste -sd, -)"
fi
summary
