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

# Tlania Call Center remove script (Debian 13 / Tlania PBX).
#
# Undoes what build/tlania/install-tlania-callcenter.sh installs: the
# tlania-dialer systemd unit and its tlania-helper program, the Call Center
# dialplan and parking lot blocks, the app_agent_pool changes, the web modules,
# the Call Center menu, the agent console SSE Apache snippet, the logrotate
# rules and the dialer under /opt/tlania/dialer. The database, its user, the
# dialer configuration (/etc/tlania/dialer) and the web module log directory
# are kept unless --purge is given.
#
# Run with --help for usage. Safe to run again: what is already gone is
# reported as not installed.
set -euo pipefail

PROG="$(basename "$0")"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Paths: keep in step with install-tlania-callcenter.sh.
LOG_FILE=/var/log/tlania-callcenter-remove.log
INSTALLER_NAME=install-tlania-callcenter.sh
DIALER_DIR=/opt/tlania/dialer
CONF_DIR=/etc/tlania/dialer
UNIT_NAME=tlania-dialer
UNIT_FILE="/etc/systemd/system/$UNIT_NAME.service"
DIALER_HELPER="/usr/share/tlania/privileged/callcenter_dialer"
DNC_CLI=/usr/bin/issabel-callcenter-local-dnc
WEB_MODULES_DIR=/var/www/html/modules
MODULE_STAGE_DIR=/usr/share/tlania/callcenter
MENU_REMOVE=/usr/bin/tlania-menuremove
# Top menu id of the Call Center (menu_remove in the staged module.conf).
MENU_ID=call_center
MENU_DB=/var/www/db/menu.db
SSE_CONF_NAME=tlania-callcenter-sse
SSE_CONF="/etc/apache2/conf-available/$SSE_CONF_NAME.conf"
SSE_LINK="/etc/apache2/conf-enabled/$SSE_CONF_NAME.conf"
MODULE_LOG_DIR=/var/log/callcenter-module
LOGROTATE_DIALER=/etc/logrotate.d/tlania-dialer
LOGROTATE_MODULES=/etc/logrotate.d/tlania-callcenter-modules
DB_NAME=call_center
DB_USER=callcenter
PHP_BIN=/usr/bin/php8.4

AST_ETC=/etc/asterisk
AST_MODULES_CONF="$AST_ETC/modules.conf"
AST_MODULES_CUSTOM="$AST_ETC/modules_custom.conf"
AST_MODULES_OWN="$AST_ETC/modules_callcenter.conf"
AST_MODULES_INCLUDE="#include modules_callcenter.conf"
AST_AGENTS_CONF="$AST_ETC/agents.conf"
AST_EXT_CUSTOM="$AST_ETC/extensions_custom.conf"
AST_PARK_CUSTOM="$AST_ETC/res_parking_custom_general.conf"
EXT_MARKER_BEGIN='; BEGIN ISSABEL CALL-CENTER CONTEXTS DO NOT REMOVE THIS LINE'
EXT_MARKER_END='; END ISSABEL CALL-CENTER CONTEXTS DO NOT REMOVE THIS LINE'
PARK_MARKER_BEGIN='; BEGIN ISSABEL CALL-CENTER PARKING LOT DO NOT REMOVE THIS LINE'
PARK_MARKER_END='; END ISSABEL CALL-CENTER PARKING LOT DO NOT REMOVE THIS LINE'
# Suffix the installer appends to the 'noload => app_agent_pool.so' line it
# comments out (step 5): "; <original line> ; disabled by <installer>: ...".
NOLOAD_SUFFIX=" ; disabled by $INSTALLER_NAME: the Call Center needs app_agent_pool"
# The [agent-defaults] template the installer writes into agents.conf.
AGENT_TEMPLATE=$'[agent-defaults](!)\nmusiconhold=default\nackcall=no\nautologoff=0\nwrapuptime=0'

DRY_RUN=false
PURGE=false

usage() {
    cat <<EOF
Tlania Call Center remove script

Usage: $PROG [--purge] [--dry-run]
       $PROG -h

Options:
      --purge   Also drop the database ${DB_NAME} and its user
                ${DB_USER}@localhost, and delete ${CONF_DIR}
                (db.conf, ECCP certificate) and ${MODULE_LOG_DIR}.
      --dry-run Print what would be removed, without changing anything
                (no files, services, database or log file).
  -h, --help    Show this help and exit.

Requires root. It removes only what ${INSTALLER_NAME} installs:
  - the ${UNIT_NAME} service (stopped, disabled, ${UNIT_FILE} deleted,
    systemd reloaded), the tlania-helper program ${DIALER_HELPER}
    and the Do Not Call list tool ${DNC_CLI};
  - the Call Center marker-delimited blocks in ${AST_EXT_CUSTOM}
    and ${AST_PARK_CUSTOM} (other content is kept; a changed
    file is backed up as <file>.callcenter-bak.<timestamp>), then
    'dialplan reload' and 'module reload res_parking';
  - ${AST_MODULES_OWN} and its include line in modules_custom.conf;
    the 'noload => app_agent_pool.so' line the installer commented out in
    modules.conf is restored and app_agent_pool.so is unloaded; the
    [agent-defaults] template is removed with ${AST_AGENTS_CONF} only when
    that file holds nothing else (otherwise it is kept and a note is logged);
  - the web modules of this checkout under ${WEB_MODULES_DIR}, the Call
    Center menu (${MENU_REMOVE} ${MENU_ID}) and the staged files in
    ${MODULE_STAGE_DIR};
  - the Apache snippet ${SSE_CONF_NAME} (a2disconf, file deleted, apache2
    reloaded when 'apache2ctl configtest' passes; the proxy modules are kept);
  - the logrotate rules ${LOGROTATE_DIALER} and ${LOGROTATE_MODULES};
  - the dialer directory ${DIALER_DIR} (with its dialerd.log).

Kept unless --purge: the database ${DB_NAME}, the user ${DB_USER}@localhost,
${CONF_DIR} and ${MODULE_LOG_DIR}. Always kept: the backups the installer
left in ${AST_ETC} (*.callcenter-bak.*) and the Apache proxy modules.

With --purge, root access to MariaDB uses unix_socket, or else mysqlrootpwd
read at run time from /etc/tlania.conf (falling back to /etc/issabel.conf);
it is never printed or logged. Output is appended to ${LOG_FILE}.
EOF
}

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------
while [ $# -gt 0 ]; do
    case "$1" in
        --purge)   PURGE=true ;;
        --dry-run) DRY_RUN=true ;;
        -h|--help) usage; exit 0 ;;
        *)
            echo "Error: unknown option '$1'" >&2
            echo "Run '$PROG --help' for usage." >&2
            exit 2
            ;;
    esac
    shift
done

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
info() { echo "[$(date '+%F %T')] $*"; }
err()  { echo "[$(date '+%F %T')] ERR: $*" >&2; }
warn() { echo "[$(date '+%F %T')] WARNING: $*" >&2; }
die()  { echo "[$(date '+%F %T')] ERROR: $*" >&2; exit 1; }

# In dry-run mode report the action instead of doing it.
plan() { info "DRY-RUN: would $*"; }

# Value of key $1 in the first readable credentials file, or empty.
read_cred() {
    local key="$1" f v
    for f in /etc/tlania.conf /etc/issabel.conf; do
        [ -r "$f" ] || continue
        v="$(awk -v k="$key" '
            { line = $0; sub(/\r$/, "", line) }
            line ~ "^[[:space:]]*" k "[[:space:]]*=" { sub(/^[^=]*=[[:space:]]*/, "", line); sub(/[[:space:]]+$/, "", line); print line; exit }
        ' "$f")"
        if [ -n "$v" ]; then
            printf '%s' "$v"
            return 0
        fi
    done
    return 0
}

DB_ROOT_MODE=""
MYSQL_ROOT_PWD=""
db_root() {
    if [ "$DB_ROOT_MODE" = socket ]; then
        mariadb -uroot "$@"
    else
        MYSQL_PWD="$MYSQL_ROOT_PWD" mariadb -uroot "$@"
    fi
}
db_query() { db_root -N -B -e "$1"; }

ASTERISK_UP=false
ast_cmd() {
    if [ "$ASTERISK_UP" = true ]; then
        asterisk -rx "$1" >/dev/null 2>&1 || err "asterisk -rx '$1' failed"
    else
        warn "asterisk is not running: '$1' skipped"
    fi
}

# Remove path $1 (file or directory) and say so; "not installed" if absent.
remove_path() {
    local p="$1"
    if [ ! -e "$p" ] && [ ! -L "$p" ]; then
        info "$p: not installed"
    elif [ "$DRY_RUN" = true ]; then
        plan "remove $p"
    else
        rm -rf -- "$p"
        info "Removed $p"
    fi
}

# Number of lines of file $1 equal to $2 (0 when the file is missing).
count_lines() {
    if [ -f "$1" ]; then
        grep -Fxc -- "$2" "$1" || true
    else
        echo 0
    fi
}

# Replace the content of $1 with that of $2 when they differ: the original is
# backed up first and written in place, so its owner and mode are kept.
# Prints "changed" or "unchanged". The temporary file $2 is always removed.
apply_edit() {
    local f="$1" new="$2" bak
    if cmp -s "$f" "$new"; then
        rm -f "$new"
        echo unchanged
        return 0
    fi
    bak="$f.callcenter-bak.$(date '+%Y%m%d%H%M%S')"
    cp -a "$f" "$bak"
    cat "$new" > "$f"
    rm -f "$new"
    info "$f updated (backup: $bak)" >&2
    echo changed
}

# Remove the marker-delimited block $2..$3 from Asterisk file $1.
# Prints changed / unchanged / skipped.
remove_block() {
    local f="$1" b="$2" e="$3" nb ne tmp
    if [ ! -f "$f" ]; then
        info "$f: not found, no Call Center block" >&2
        echo unchanged
        return 0
    fi
    nb="$(count_lines "$f" "$b")"
    ne="$(count_lines "$f" "$e")"
    if [ "$nb" = 0 ] && [ "$ne" = 0 ]; then
        info "$f: no Call Center block (unchanged)" >&2
        echo unchanged
        return 0
    fi
    if [ "$nb" != 1 ] || [ "$ne" != 1 ]; then
        err "$f has $nb begin and $ne end Call Center marker lines; not edited, fix it by hand"
        echo skipped
        return 0
    fi
    if [ "$DRY_RUN" = true ]; then
        plan "remove the Call Center block from $f (backup as $f.callcenter-bak.<timestamp>)" >&2
        echo changed
        return 0
    fi
    tmp="$(mktemp "$AST_ETC/.$(basename "$f").XXXXXX")"
    awk -v b="$b" -v e="$e" '
        $0 == b { skip = 1; next }
        $0 == e { skip = 0; next }
        !skip
    ' "$f" > "$tmp"
    apply_edit "$f" "$tmp"
}

# ---------------------------------------------------------------------------
# Preflight (read-only)
# ---------------------------------------------------------------------------
[ "$(id -u)" -eq 0 ] || die "this script must be run as root (try: sudo bash $0)"

REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC_MODULES="$REPO_ROOT/modules"
[ -d "$SRC_MODULES" ] || die "cannot find $SRC_MODULES - is $REPO_ROOT a callcenter-tlania checkout?"

# Same reason as the installer: helpers that switch users must not inherit a
# cwd they cannot read.
cd /

if [ "$DRY_RUN" != true ]; then
    touch "$LOG_FILE"
    chmod 0640 "$LOG_FILE"
    exec > >(tee -a "$LOG_FILE") 2>&1
fi

info "Tlania Call Center remove starting (source: $REPO_ROOT, purge: $PURGE, dry-run: $DRY_RUN)"

if command -v asterisk >/dev/null 2>&1 && systemctl is-active --quiet asterisk.service; then
    ASTERISK_UP=true
fi

if [ "$PURGE" = true ]; then
    command -v mariadb >/dev/null 2>&1 || die "mariadb client not found: cannot purge the database"
    MYSQL_ROOT_PWD="$(read_cred mysqlrootpwd)"
    if mariadb -uroot -N -B -e 'SELECT 1' >/dev/null 2>&1; then
        DB_ROOT_MODE=socket
    elif [ -n "$MYSQL_ROOT_PWD" ] && MYSQL_PWD="$MYSQL_ROOT_PWD" mariadb -uroot -N -B -e 'SELECT 1' >/dev/null 2>&1; then
        DB_ROOT_MODE=password
    else
        die "cannot connect to MariaDB as root (unix_socket failed and mysqlrootpwd from /etc/tlania.conf or /etc/issabel.conf did not work); nothing was changed"
    fi
    info "MariaDB root access: $DB_ROOT_MODE"
fi

# ---------------------------------------------------------------------------
# 1. systemd unit, tlania-helper program and Do Not Call list tool
# ---------------------------------------------------------------------------
UNIT_KNOWN=false
if [ -f "$UNIT_FILE" ] || systemctl cat "$UNIT_NAME.service" >/dev/null 2>&1; then
    UNIT_KNOWN=true
fi
if [ "$UNIT_KNOWN" != true ]; then
    info "$UNIT_NAME.service: not installed"
elif [ "$DRY_RUN" = true ]; then
    plan "stop and disable $UNIT_NAME.service, remove $UNIT_FILE and run systemctl daemon-reload"
else
    info "Stopping and disabling $UNIT_NAME.service"
    systemctl stop "$UNIT_NAME.service" || err "systemctl stop $UNIT_NAME failed"
    systemctl disable --quiet "$UNIT_NAME.service" 2>/dev/null || true
    rm -f "$UNIT_FILE"
    systemctl daemon-reload
    systemctl reset-failed "$UNIT_NAME.service" 2>/dev/null || true
    info "Removed $UNIT_FILE"
fi
remove_path "$DIALER_HELPER"
remove_path "$DNC_CLI"

# ---------------------------------------------------------------------------
# 2. Dialplan contexts and the callcenter_hold parking lot
# ---------------------------------------------------------------------------
ext_state="$(remove_block "$AST_EXT_CUSTOM" "$EXT_MARKER_BEGIN" "$EXT_MARKER_END")"
park_state="$(remove_block "$AST_PARK_CUSTOM" "$PARK_MARKER_BEGIN" "$PARK_MARKER_END")"
if [ "$ext_state" = changed ]; then
    if [ "$DRY_RUN" = true ]; then plan "run 'dialplan reload'"; else ast_cmd 'dialplan reload'; info "Dialplan reloaded"; fi
fi
if [ "$park_state" = changed ]; then
    if [ "$DRY_RUN" = true ]; then plan "run 'module reload res_parking'"; else ast_cmd 'module reload res_parking'; info "res_parking reloaded"; fi
fi

# ---------------------------------------------------------------------------
# 3. app_agent_pool (installer step 5)
# ---------------------------------------------------------------------------
remove_path "$AST_MODULES_OWN"

if [ "$(count_lines "$AST_MODULES_CUSTOM" "$AST_MODULES_INCLUDE")" = 0 ]; then
    info "$AST_MODULES_CUSTOM: no '$AST_MODULES_INCLUDE' line (unchanged)"
elif [ "$DRY_RUN" = true ]; then
    plan "remove '$AST_MODULES_INCLUDE' from $AST_MODULES_CUSTOM"
else
    tmp="$(mktemp "$AST_ETC/.modules_custom.conf.XXXXXX")"
    grep -Fxv -- "$AST_MODULES_INCLUDE" "$AST_MODULES_CUSTOM" > "$tmp" || true
    apply_edit "$AST_MODULES_CUSTOM" "$tmp" >/dev/null
fi

# The installer turned the line into "; <line><NOLOAD_SUFFIX>"; only lines
# carrying that marker are restored.
NOLOAD_RESTORED=false
if [ -f "$AST_MODULES_CONF" ] && grep -Fq -- "$NOLOAD_SUFFIX" "$AST_MODULES_CONF"; then
    if [ "$DRY_RUN" = true ]; then
        plan "restore the 'noload => app_agent_pool.so' line the installer commented out in $AST_MODULES_CONF and unload app_agent_pool.so"
    else
        tmp="$(mktemp "$AST_ETC/.modules.conf.XXXXXX")"
        awk -v s="$NOLOAD_SUFFIX" '
            {
                n = length($0); m = length(s)
                if (substr($0, 1, 2) == "; " && n > m + 2 && substr($0, n - m + 1) == s) {
                    print substr($0, 3, n - m - 2)
                } else {
                    print
                }
            }
        ' "$AST_MODULES_CONF" > "$tmp"
        apply_edit "$AST_MODULES_CONF" "$tmp" >/dev/null
        NOLOAD_RESTORED=true
        info "Restored the 'noload => app_agent_pool.so' line in $AST_MODULES_CONF"
    fi
else
    info "$AST_MODULES_CONF: no app_agent_pool line commented out by the installer (unchanged)"
fi

# agents.conf: the template is removed only when the file holds nothing else
# (blank lines aside), i.e. it is exactly what the installer wrote.
if [ ! -f "$AST_AGENTS_CONF" ]; then
    info "$AST_AGENTS_CONF: not installed"
elif ! grep -Fxq '[agent-defaults](!)' "$AST_AGENTS_CONF"; then
    info "$AST_AGENTS_CONF: no [agent-defaults] template (unchanged)"
elif [ "$(grep -v '^[[:space:]]*$' "$AST_AGENTS_CONF")" = "$AGENT_TEMPLATE" ]; then
    if [ "$DRY_RUN" = true ]; then
        plan "remove $AST_AGENTS_CONF (it holds only the installer's [agent-defaults] template)"
    else
        rm -f "$AST_AGENTS_CONF"
        info "Removed $AST_AGENTS_CONF (it held only the installer's [agent-defaults] template)"
    fi
else
    info "NOTE: $AST_AGENTS_CONF holds more than the installer's [agent-defaults] template: kept as is"
fi

if [ "$NOLOAD_RESTORED" = true ]; then
    ast_cmd 'module unload app_agent_pool.so'
    info "app_agent_pool.so unloaded (modules.conf noloads it again)"
fi

# ---------------------------------------------------------------------------
# 4. Web modules, menu and staged module files
# ---------------------------------------------------------------------------
for d in "$SRC_MODULES"/*/; do
    remove_path "$WEB_MODULES_DIR/$(basename "$d")"
done

menu_present=unknown
if [ -r "$MENU_DB" ] && [ -x "$PHP_BIN" ]; then
    # shellcheck disable=SC2016
    menu_present="$("$PHP_BIN" -r '
        try {
            $db = new PDO("sqlite:" . $argv[1]);
            $st = $db->prepare("SELECT COUNT(*) FROM menu WHERE id = ?");
            $st->execute(array($argv[2]));
            echo ($st->fetchColumn() > 0) ? "yes" : "no";
        } catch (Exception $e) { echo "unknown"; }
    ' "$MENU_DB" "$MENU_ID" 2>/dev/null || echo unknown)"
fi
if [ "$menu_present" = no ]; then
    info "Menu $MENU_ID: not installed"
elif [ ! -x "$MENU_REMOVE" ]; then
    err "$MENU_REMOVE not found: menu $MENU_ID not removed"
elif [ "$DRY_RUN" = true ]; then
    plan "remove the Call Center menu with $MENU_REMOVE $MENU_ID"
elif "$MENU_REMOVE" "$MENU_ID"; then
    info "Removed the Call Center menu ($MENU_ID)"
else
    err "$MENU_REMOVE $MENU_ID failed"
fi
remove_path "$MODULE_STAGE_DIR"

# ---------------------------------------------------------------------------
# 5. Apache snippet for the agent console Server-Sent Events
# ---------------------------------------------------------------------------
if [ ! -e "$SSE_CONF" ] && [ ! -L "$SSE_LINK" ]; then
    info "SSE conf $SSE_CONF_NAME: not installed"
elif [ "$DRY_RUN" = true ]; then
    plan "a2disconf $SSE_CONF_NAME, remove $SSE_CONF, run 'apache2ctl configtest' and reload apache2"
else
    if [ -L "$SSE_LINK" ] || [ -e "$SSE_LINK" ]; then
        if command -v a2disconf >/dev/null 2>&1 && a2disconf -q "$SSE_CONF_NAME" >/dev/null; then
            info "Disabled $SSE_CONF_NAME (a2disconf)"
        else
            rm -f "$SSE_LINK"
            info "Removed $SSE_LINK"
        fi
    fi
    rm -f "$SSE_CONF"
    info "Removed $SSE_CONF"
    sse_test_rc=0
    sse_test="$(apache2ctl configtest 2>&1)" || sse_test_rc=$?
    if [ "$sse_test_rc" -ne 0 ]; then
        printf '%s\n' "$sse_test" | sed 's/^/  apache2ctl: /' >&2
        err "apache2ctl configtest failed: apache2 not reloaded"
    elif systemctl is-active --quiet apache2.service; then
        info "apache2ctl configtest: $(tail -n1 <<<"$sse_test")"
        if systemctl reload apache2.service; then
            info "apache2 reloaded"
        else
            err "systemctl reload apache2 failed; see journalctl -u apache2"
        fi
    else
        warn "apache2 is not active: not reloaded"
    fi
fi

# ---------------------------------------------------------------------------
# 6. logrotate rules and dialer files
# ---------------------------------------------------------------------------
remove_path "$LOGROTATE_DIALER"
remove_path "$LOGROTATE_MODULES"
remove_path "$DIALER_DIR"
if [ "$DRY_RUN" != true ] && [ -d /opt/tlania ] && rmdir /opt/tlania 2>/dev/null; then
    info "Removed the empty directory /opt/tlania"
fi

# ---------------------------------------------------------------------------
# 7. Data (only with --purge)
# ---------------------------------------------------------------------------
if [ "$PURGE" != true ]; then
    info "Kept: database $DB_NAME, user $DB_USER@localhost, $CONF_DIR and $MODULE_LOG_DIR (use --purge to remove them)"
else
    DB_EXISTS="$(db_query "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='$DB_NAME'")"
    USER_EXISTS="$(db_query "SELECT COUNT(*) FROM mysql.user WHERE user='$DB_USER' AND host='localhost'")"
    if [ "$DB_EXISTS" = 0 ]; then
        info "Database $DB_NAME: not installed"
    elif [ "$DRY_RUN" = true ]; then
        plan "drop database $DB_NAME"
    else
        db_query "DROP DATABASE IF EXISTS \`$DB_NAME\`"
        info "Dropped database $DB_NAME"
    fi
    if [ "$USER_EXISTS" = 0 ]; then
        info "Database user $DB_USER@localhost: not installed"
    elif [ "$DRY_RUN" = true ]; then
        plan "drop database user $DB_USER@localhost"
    else
        db_query "DROP USER IF EXISTS '$DB_USER'@'localhost'"
        info "Dropped database user $DB_USER@localhost"
    fi
    remove_path "$CONF_DIR"
    remove_path "$MODULE_LOG_DIR"
fi

unset MYSQL_ROOT_PWD
if [ "$DRY_RUN" = true ]; then
    info "Dry run finished: nothing was changed"
else
    info "Tlania Call Center removal finished"
fi
