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

# Checks for build/tlania/update-tlania-callcenter.sh, run as root on the VM:
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/update-test.sh <step>"
#
# Steps:
#   notinstalled  on a clean rollback: the update exits non-zero with a
#                 'not installed' message and creates nothing
#   prepare       after an install: seed an agent, an inactive campaign with
#                 one calls row, an inactive incoming queue with one
#                 call_entry row (all named zz_upd_*), change a valor_config
#                 value, record the agent/campaign/calls/call_entry row
#                 counts, a fingerprint of the seeded rows, the db.conf and
#                 ECCP certificate hashes and the menu row count, and put a
#                 marker comment in the synced dialerd
#   dryrun        --dry-run prints a plan and leaves the dialer PID,
#                 /opt/tlania/dialer (dialerd.log aside) and the database untouched
#   update        a real update exits 0, the dialer is active, the recorded
#                 data is unchanged, the marker is deployed and no new
#                 Warning/Deprecated/Fatal lines appear in the dialer logs
#   again         a second update exits 0 with the same checks (menu merge
#                 idempotent: the menu row count is unchanged)
#   cycle         remove, then install -l again: both exit 0 and the dialer
#                 ends active
#   kept          the database part of what prepare recorded is unchanged
#                 (row counts, seeded rows, valor_config); for use after a
#                 remove without --purge
#   verify        everything prepare recorded is unchanged, the marker is
#                 deployed and the dialer is active (e.g. after a reinstall)
set -euo pipefail

SRC=/usr/src/callcenter-tlania
UPDATE="$SRC/build/tlania/update-tlania-callcenter.sh"
INSTALL="$SRC/build/tlania/install-tlania-callcenter.sh"
REMOVE="$SRC/build/tlania/remove-tlania-callcenter.sh"
DIALERD_SRC="$SRC/setup/dialer_process/dialer/dialerd"
DIALER_DIR=/opt/tlania/dialer
DIALER_LOG="$DIALER_DIR/dialerd.log"
STATE=/root/cc-update-pre
CONFIG_KEY=dialer.llamada_corta
CONFIG_VALUE=17
FAIL=0

ok()   { echo "PASS: $*"; }
bad()  { echo "FAIL: $*"; FAIL=1; }
check() { local what="$1"; shift; if "$@"; then ok "$what"; else bad "$what"; fi; }

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }

db() { mariadb -uroot -N -B -e "$1" call_center; }

# Seed rows the update must keep (idempotent; inactive and finished, so the
# dialer leaves them alone: at startup it closes Success calls that have no
# end_time). The numbers are placeholders, not real phone numbers.
seed() {
    db "INSERT INTO agent (type, number, name, password, estatus)
            SELECT 'Agent', '9161', 'zz_upd_agent', 'x', 'A' FROM DUAL
            WHERE NOT EXISTS (SELECT 1 FROM agent WHERE name = 'zz_upd_agent');
        INSERT INTO queue_call_entry (queue, estatus, script)
            SELECT '9160', 'I', 'zz_upd_seed' FROM DUAL
            WHERE NOT EXISTS (SELECT 1 FROM queue_call_entry WHERE script = 'zz_upd_seed');
        INSERT INTO campaign (name, datetime_init, datetime_end, daytime_init, daytime_end, retries, trunk, context, queue, max_canales, script, estatus)
            SELECT 'zz_upd_campaign', CURDATE(), CURDATE() + INTERVAL 30 DAY, '00:00:00', '23:59:00', 1, NULL, 'from-internal', '9160', 1, '', 'I' FROM DUAL
            WHERE NOT EXISTS (SELECT 1 FROM campaign WHERE name = 'zz_upd_campaign');
        INSERT INTO calls (id_campaign, phone, status, retries, start_time, end_time, duration)
            SELECT c.id, '000916001', 'Success', 1, NOW() - INTERVAL 20 MINUTE, NOW() - INTERVAL 19 MINUTE, 60 FROM campaign c
            WHERE c.name = 'zz_upd_campaign' AND NOT EXISTS (SELECT 1 FROM calls k WHERE k.id_campaign = c.id);
        INSERT INTO call_entry (id_agent, id_queue_call_entry, callerid, datetime_init, datetime_end, duration, status, datetime_entry_queue, duration_wait, id_campaign, trunk)
            SELECT a.id, q.id, '000916002', NOW() - INTERVAL 10 MINUTE, NOW() - INTERVAL 8 MINUTE, 120, 'terminada', NOW() - INTERVAL 11 MINUTE, 30, NULL, ''
            FROM agent a, queue_call_entry q
            WHERE a.name = 'zz_upd_agent' AND q.script = 'zz_upd_seed'
              AND NOT EXISTS (SELECT 1 FROM call_entry e WHERE e.id_queue_call_entry = q.id)"
}

# The seeded rows, one line each (empty when they are missing).
seeded_rows() {
    db "SELECT 'agent', id, type, number, name, estatus FROM agent WHERE name = 'zz_upd_agent';
        SELECT 'campaign', c.id, c.name, c.queue, c.estatus, k.id, k.phone, k.status, k.retries, k.end_time
            FROM campaign c JOIN calls k ON k.id_campaign = c.id WHERE c.name = 'zz_upd_campaign';
        SELECT 'call_entry', q.id, q.queue, e.id, e.id_agent, e.callerid, e.status, e.duration, e.datetime_init
            FROM queue_call_entry q JOIN call_entry e ON e.id_queue_call_entry = q.id WHERE q.script = 'zz_upd_seed'"
}

# The database part of what the update must keep, one line per item.
record_db() {
    echo "agents=$(db 'SELECT COUNT(*) FROM agent')"
    echo "campaigns=$(db 'SELECT COUNT(*) FROM campaign')"
    echo "calls=$(db 'SELECT COUNT(*) FROM calls')"
    echo "call_entry=$(db 'SELECT COUNT(*) FROM call_entry')"
    echo "seeded=$(seeded_rows | grep -c .) rows, sha256 $(seeded_rows | sha256sum | cut -d' ' -f1)"
    echo "valor=$(db "SELECT config_value FROM valor_config WHERE config_key='$CONFIG_KEY'")"
}

# Everything the update must keep, one line per item.
record() {
    record_db
    echo "dbconf=$(sha256sum /etc/tlania/dialer/db.conf | cut -d' ' -f1)"
    echo "eccp_cert=$(sha256sum /etc/tlania/dialer/eccp.pem | cut -d' ' -f1)"
    echo "eccp_key=$(sha256sum /etc/tlania/dialer/eccp.key | cut -d' ' -f1)"
    echo "menu_total=$(sqlite3 -readonly /var/www/db/menu.db 'SELECT COUNT(*) FROM menu')"
}

# New Warning/Deprecated/Fatal lines in dialerd.log after byte offset $1 and
# in the tlania-dialer journal since time $2.
new_log_problems() {
    tail -c +"$(( $1 + 1 ))" "$DIALER_LOG" 2>/dev/null | grep -Ei 'warning|deprecated|fatal' || true
    journalctl -u tlania-dialer --since "$2" --no-pager -q 2>/dev/null | grep -Ei 'warning|deprecated|fatal' || true
}

run_update() {
    local out="$1"; shift
    local logsize since rc=0
    logsize="$(stat -c %s "$DIALER_LOG" 2>/dev/null || echo 0)"
    since="$(date '+%F %T')"
    bash "$UPDATE" "$@" > "$out" 2>&1 || rc=$?
    sed 's/^/  | /' "$out"
    check "update exits 0" test "$rc" = 0
    check "tlania-dialer active (systemctl is-active)" systemctl is-active --quiet tlania-dialer.service
    check "version printed before and after" bash -c 'grep -q "Installed version before update:" "$1" && grep -q "Installed version after update:" "$1"' _ "$out"
    check "recorded data unchanged" bash -c 'diff <(grep -v "^marker=" "$1") <(cat)' _ "$STATE" < <(record)
    check "marker deployed to $DIALER_DIR/dialerd" grep -Fqx -- "$(sed -n 's/^marker=//p' "$STATE")" "$DIALER_DIR/dialerd"
    sleep 5
    local probs; probs="$(new_log_problems "$logsize" "$since")"
    [ -z "$probs" ] || printf '%s\n' "$probs" | sed 's/^/  ! /'
    check "no new Warning/Deprecated/Fatal lines in dialerd.log or journal" test -z "$probs"
    check "menu call_center present" test "$(sqlite3 -readonly /var/www/db/menu.db "SELECT COUNT(*) FROM menu WHERE id='call_center'")" = 1
}

case "${1:-}" in
    notinstalled)
        out="$(mktemp)"; rc=0
        bash "$UPDATE" -l > "$out" 2>&1 || rc=$?
        sed 's/^/  | /' "$out"
        check "update exits non-zero" test "$rc" != 0
        check "'not installed' message" grep -q 'not installed' "$out"
        check "/opt/tlania/dialer not created" test ! -e "$DIALER_DIR"
        check "no tlania-dialer unit" bash -c '! systemctl cat tlania-dialer.service >/dev/null 2>&1'
        check "no update log written" test ! -e /var/log/tlania-callcenter-update.log
        rm -f "$out"
        ;;
    prepare)
        seed
        db "INSERT INTO valor_config (config_key, config_value) VALUES ('$CONFIG_KEY', '$CONFIG_VALUE') ON DUPLICATE KEY UPDATE config_value='$CONFIG_VALUE'"
        marker="// update-test marker $(date '+%s')"
        # After the '<?php' line, so the comment is PHP and prints nothing.
        sed -i "2a $marker" "$DIALERD_SRC"
        { record; echo "marker=$marker"; } > "$STATE"
        sed 's/^/  /' "$STATE"
        check "seeded agent, campaign + calls row, queue + call_entry row present" grep -q '^seeded=3 rows' "$STATE"
        check "valor_config $CONFIG_KEY set" test "$(db "SELECT config_value FROM valor_config WHERE config_key='$CONFIG_KEY'")" = "$CONFIG_VALUE"
        check "marker not yet deployed" bash -c '! grep -Fq -- "$1" "$2"' _ "$marker" "$DIALER_DIR/dialerd"
        ;;
    dryrun)
        pid="$(systemctl show -p MainPID --value tlania-dialer.service)"
        tree="$(cd "$DIALER_DIR" && find . -type f ! -name "*.log" -print0 | sort -z | xargs -0 sha256sum)"
        dbsum="$(mariadb -uroot -N -B -e 'CHECKSUM TABLE agent, campaign, valor_config, eccp_authorized_clients' call_center)"
        out="$(mktemp)"; rc=0
        bash "$UPDATE" -l --dry-run > "$out" 2>&1 || rc=$?
        sed 's/^/  | /' "$out"
        check "dry-run exits 0" test "$rc" = 0
        check "dry-run prints planned actions" grep -q 'DRY-RUN: would stop tlania-dialer' "$out"
        check "dialer PID unchanged" test "$pid" = "$(systemctl show -p MainPID --value tlania-dialer.service)"
        check "$DIALER_DIR contents unchanged" test "$tree" = "$(cd "$DIALER_DIR" && find . -type f ! -name "*.log" -print0 | sort -z | xargs -0 sha256sum)"
        check "database unchanged" test "$dbsum" = "$(mariadb -uroot -N -B -e 'CHECKSUM TABLE agent, campaign, valor_config, eccp_authorized_clients' call_center)"
        check "recorded data unchanged" bash -c 'diff <(grep -v "^marker=" "$1") <(cat)' _ "$STATE" < <(record)
        rm -f "$out"
        ;;
    update|again)
        out="$(mktemp)"
        run_update "$out" -l
        rm -f "$out"
        ;;
    cycle)
        rc=0; bash "$REMOVE" > /dev/null 2>&1 || rc=$?
        check "remove exits 0" test "$rc" = 0
        check "tlania-dialer gone after remove" bash -c '! systemctl cat tlania-dialer.service >/dev/null 2>&1'
        rc=0; bash "$INSTALL" -l > /dev/null 2>&1 || rc=$?
        check "install -l exits 0" test "$rc" = 0
        check "tlania-dialer active after reinstall" systemctl is-active --quiet tlania-dialer.service
        ;;
    kept)
        sed 's/^/  /' < <(record_db)
        check "seeded rows, row counts and valor_config unchanged" bash -c 'diff <(grep -E "^(agents|campaigns|calls|call_entry|seeded|valor)=" "$1") <(cat)' _ "$STATE" < <(record_db)
        ;;
    verify)
        check "recorded data unchanged (rows, valor_config, db.conf, ECCP certificate, menu rows)" bash -c 'diff <(grep -v "^marker=" "$1") <(cat)' _ "$STATE" < <(record)
        check "marker deployed to $DIALER_DIR/dialerd" grep -Fqx -- "$(sed -n 's/^marker=//p' "$STATE")" "$DIALER_DIR/dialerd"
        check "tlania-dialer active (systemctl is-active)" systemctl is-active --quiet tlania-dialer.service
        ;;
    *)
        echo "usage: $0 notinstalled|prepare|dryrun|update|again|cycle|kept|verify" >&2
        exit 2
        ;;
esac

[ "$FAIL" = 0 ] && echo "ALL PASS (${1})" || { echo "SOME CHECKS FAILED (${1})"; exit 1; }
