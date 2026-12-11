#!/usr/bin/env bash
# Checks for build/tlania/update-tlania-callcenter.sh, run as root on the VM:
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/update-test.sh <step>"
#
# Steps:
#   notinstalled  on a clean rollback: the update exits non-zero with a
#                 'not installed' message and creates nothing
#   prepare       after an install: change a valor_config value, record the
#                 agent/campaign row counts, the db.conf and ECCP certificate
#                 hashes and the menu row count, and put a marker comment in
#                 the synced dialerd
#   dryrun        --dry-run prints a plan and leaves the dialer PID,
#                 /opt/tlania/dialer (dialerd.log aside) and the database untouched
#   update        a real update exits 0, the dialer is active, the recorded
#                 data is unchanged, the marker is deployed and no new
#                 Warning/Deprecated/Fatal lines appear in the dialer logs
#   again         a second update exits 0 with the same checks (menu merge
#                 idempotent: the menu row count is unchanged)
#   cycle         remove, then install -l again: both exit 0 and the dialer
#                 ends active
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

# Everything the update must keep, one line per item.
record() {
    echo "agents=$(db 'SELECT COUNT(*) FROM agent')"
    echo "campaigns=$(db 'SELECT COUNT(*) FROM campaign')"
    echo "valor=$(db "SELECT config_value FROM valor_config WHERE config_key='$CONFIG_KEY'")"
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
        db "INSERT INTO valor_config (config_key, config_value) VALUES ('$CONFIG_KEY', '$CONFIG_VALUE') ON DUPLICATE KEY UPDATE config_value='$CONFIG_VALUE'"
        marker="// update-test marker $(date '+%s')"
        # After the '<?php' line, so the comment is PHP and prints nothing.
        sed -i "2a $marker" "$DIALERD_SRC"
        { record; echo "marker=$marker"; } > "$STATE"
        sed 's/^/  /' "$STATE"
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
    *)
        echo "usage: $0 notinstalled|prepare|dryrun|update|again|cycle" >&2
        exit 2
        ;;
esac

[ "$FAIL" = 0 ] && echo "ALL PASS (${1})" || { echo "SOME CHECKS FAILED (${1})"; exit 1; }
