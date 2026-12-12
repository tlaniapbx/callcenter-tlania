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

# Tlania Call Center update script (Debian 13 / Tlania PBX).
#
# Updates an installed Call Center module to the release of the checkout this
# script lives in. It stops the tlania-dialer service, deploys the new code by
# running build/tlania/install-tlania-callcenter.sh -l (a re-run of the
# installer is the update path: idempotent, keeps the database, its data, the
# database user and the password in /etc/tlania/dialer/db.conf, the ECCP
# certificate and the callcenter_config values), which also refreshes the
# staged menu and VERSION files in /usr/share/tlania/callcenter and re-runs
# the menu merge, then makes sure tlania-dialer is active again.
#
# Run with --help for usage. Safe to run again.
set -euo pipefail

PROG="$(basename "$0")"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Paths: keep in step with install-tlania-callcenter.sh.
LOG_FILE=/var/log/tlania-callcenter-update.log
INSTALLER_NAME=install-tlania-callcenter.sh
INSTALLER="$SCRIPT_DIR/$INSTALLER_NAME"
DIALER_DIR=/opt/tlania/dialer
CONF_DIR=/etc/tlania/dialer
UNIT_NAME=tlania-dialer
UNIT_FILE="/etc/systemd/system/$UNIT_NAME.service"
MODULE_STAGE_DIR=/usr/share/tlania/callcenter
STAGED_VERSION="$MODULE_STAGE_DIR/VERSION"
MENU_MERGE=/usr/bin/tlania-menumerge
# Seconds to wait for tlania-dialer to become active after the update.
ACTIVE_TIMEOUT=60

LOCAL_INSTALL=false
DRY_RUN=false

usage() {
    cat <<EOF
Tlania Call Center update script

Usage: $PROG -l [--dry-run]
       $PROG -h

Options:
  -l, --local   Update from the checkout this script lives in
                (the lab places it in /usr/src/callcenter-tlania).
      --dry-run Print what would be done, without changing anything (the
                dialer keeps running; no files, database or log file are
                changed). The installer runs with --dry-run too.
  -h, --help    Show this help and exit.

Requires root and an installed module (${DIALER_DIR} and the
${UNIT_NAME} systemd unit); otherwise it exits with an error and changes
nothing. Steps:
  1. print the installed version (${STAGED_VERSION});
  2. stop ${UNIT_NAME};
  3. run ${INSTALLER_NAME} -l from this checkout: it deploys the new
     dialer, unit, helper and web modules, refreshes menu.xml, module.conf
     and VERSION in ${MODULE_STAGE_DIR} and re-runs ${MENU_MERGE}
     (existing menu entries are updated, not duplicated);
  4. start ${UNIT_NAME} if it is not running and wait up to ${ACTIVE_TIMEOUT}s
     until it is active;
  5. print the installed version again.

Kept as they are: the database call_center and its data (including the
callcenter_config values), the callcenter@localhost user and the password in
${CONF_DIR}/db.conf, and the ECCP certificate in ${CONF_DIR}.

If the installer fails, ${UNIT_NAME} is started again before exiting with an
error. Output is appended to ${LOG_FILE} (the installer also writes its own
log, /var/log/tlania-callcenter-install.log).
EOF
}

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------
while [ $# -gt 0 ]; do
    case "$1" in
        -l|--local) LOCAL_INSTALL=true ;;
        --dry-run)  DRY_RUN=true ;;
        -h|--help)  usage; exit 0 ;;
        *)
            echo "Error: unknown option '$1'" >&2
            echo "Run '$PROG --help' for usage." >&2
            exit 2
            ;;
    esac
    shift
done

if [ "$LOCAL_INSTALL" != true ]; then
    echo "Error: only updates from a local checkout are supported for now; use -l." >&2
    echo "Run '$PROG --help' for usage." >&2
    exit 2
fi

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
info() { echo "[$(date '+%F %T')] $*"; }
err()  { echo "[$(date '+%F %T')] ERR: $*" >&2; }
die()  { echo "[$(date '+%F %T')] ERROR: $*" >&2; exit 1; }

# In dry-run mode report the action instead of doing it.
plan() { info "DRY-RUN: would $*"; }

# Content of the staged VERSION file, or "unknown".
installed_version() {
    local v=""
    [ -r "$STAGED_VERSION" ] && v="$(head -n1 "$STAGED_VERSION" | tr -d '[:space:]')"
    printf '%s' "${v:-unknown}"
}

# Wait until the unit is active (and not activating/deactivating).
wait_active() {
    local i state
    for ((i = 0; i < ACTIVE_TIMEOUT; i++)); do
        state="$(systemctl is-active "$UNIT_NAME.service" 2>/dev/null || true)"
        if [ "$state" = active ]; then
            return 0
        fi
        sleep 1
    done
    return 1
}

# ---------------------------------------------------------------------------
# Preflight (read-only)
# ---------------------------------------------------------------------------
[ "$(id -u)" -eq 0 ] || die "this script must be run as root (try: sudo bash $0 -l)"

REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
[ -f "$INSTALLER" ] || die "cannot find $INSTALLER - is $REPO_ROOT a callcenter-tlania checkout?"
[ -f "$REPO_ROOT/VERSION" ] || die "cannot find $REPO_ROOT/VERSION - is $REPO_ROOT a callcenter-tlania checkout?"

UNIT_KNOWN=false
if [ -f "$UNIT_FILE" ] || systemctl cat "$UNIT_NAME.service" >/dev/null 2>&1; then
    UNIT_KNOWN=true
fi
if [ ! -d "$DIALER_DIR" ] || [ "$UNIT_KNOWN" != true ]; then
    missing=()
    [ -d "$DIALER_DIR" ] || missing+=("$DIALER_DIR")
    [ "$UNIT_KNOWN" = true ] || missing+=("$UNIT_NAME.service")
    die "the Call Center module is not installed (missing: ${missing[*]}); nothing was changed. Install it with build/tlania/$INSTALLER_NAME -l"
fi

# Same reason as the installer: helpers that switch users must not inherit a
# cwd they cannot read.
cd /

if [ "$DRY_RUN" != true ]; then
    touch "$LOG_FILE"
    chmod 0640 "$LOG_FILE"
    exec > >(tee -a "$LOG_FILE") 2>&1
fi

VERSION_BEFORE="$(installed_version)"
info "Tlania Call Center update starting (source: $REPO_ROOT, dry-run: $DRY_RUN)"
info "Installed version before update: $VERSION_BEFORE (new release: $(head -n1 "$REPO_ROOT/VERSION" | tr -d '[:space:]'))"

# ---------------------------------------------------------------------------
# 1. Stop the dialer
# ---------------------------------------------------------------------------
DIALER_STOPPED=false
if [ "$DRY_RUN" = true ]; then
    plan "stop $UNIT_NAME.service"
elif systemctl is-active --quiet "$UNIT_NAME.service"; then
    info "Stopping $UNIT_NAME"
    systemctl stop "$UNIT_NAME.service" || die "systemctl stop $UNIT_NAME failed; nothing was updated"
    DIALER_STOPPED=true
else
    info "$UNIT_NAME is not running"
fi

# Should the installer fail, do not leave the dialer stopped.
restart_on_failure() {
    local rc=$?
    if [ "$rc" -ne 0 ] && [ "$DIALER_STOPPED" = true ] && ! systemctl is-active --quiet "$UNIT_NAME.service"; then
        err "update failed (exit $rc): starting $UNIT_NAME again"
        systemctl start "$UNIT_NAME.service" || err "systemctl start $UNIT_NAME failed; see journalctl -u $UNIT_NAME"
    fi
}
trap restart_on_failure EXIT

# ---------------------------------------------------------------------------
# 2. Deploy the new release through the installer (the update path)
# ---------------------------------------------------------------------------
installer_args=(-l)
if [ "$DRY_RUN" = true ]; then installer_args+=(--dry-run); fi
info "Running $INSTALLER ${installer_args[*]}"
installer_rc=0
bash "$INSTALLER" "${installer_args[@]}" || installer_rc=$?
[ "$installer_rc" -eq 0 ] || die "$INSTALLER_NAME failed (exit $installer_rc); see /var/log/tlania-callcenter-install.log"

# ---------------------------------------------------------------------------
# 3. Start the dialer and wait until it is active
# ---------------------------------------------------------------------------
if [ "$DRY_RUN" = true ]; then
    plan "start $UNIT_NAME.service if needed and wait up to ${ACTIVE_TIMEOUT}s until it is active"
else
    if ! systemctl is-active --quiet "$UNIT_NAME.service"; then
        info "Starting $UNIT_NAME"
        systemctl start "$UNIT_NAME.service" || die "systemctl start $UNIT_NAME failed; see journalctl -u $UNIT_NAME"
    fi
    wait_active || die "$UNIT_NAME is not active after ${ACTIVE_TIMEOUT}s; see journalctl -u $UNIT_NAME and $DIALER_DIR/dialerd.log"
    info "$UNIT_NAME is active"
fi
trap - EXIT

VERSION_AFTER="$(installed_version)"
if [ "$DRY_RUN" = true ]; then
    info "Installed version after update: $VERSION_AFTER (unchanged: dry run)"
    info "Dry run finished: nothing was changed"
else
    info "Installed version after update: $VERSION_AFTER"
    info "Tlania Call Center update finished ($VERSION_BEFORE -> $VERSION_AFTER)"
fi
