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

# Lab helper for the Tlania port loop.
# Usage: tests/lab/lab.sh <command> [args]
#   status              show VM state and snapshots
#   rollback [snap]     roll VM back to snapshot (default: $LAB_SNAPSHOT) and wait for SSH
#   sync                copy the working tree to $LAB_SRC on the VM (excludes .git)
#   install             sync + run the Tlania installer from $LAB_SRC
#   exec <cmd...>       run a command on the VM as root
#   logs                tail dialer, installer, apache and asterisk logs
#   fresh               rollback + install (clean deploy)
#
# Configuration (environment, no secrets here; SSH keys come from ~/.ssh/config):
#   LAB_PVE       Proxmox host SSH alias   (default: tlania-pve)
#   LAB_VM        SSH alias of the test VM (default: tlania-vm211)
#   LAB_VMID      Proxmox VMID             (default: 211)
#   LAB_SNAPSHOT  clean snapshot name      (default: callcenter-baseline)
#   LAB_SRC       source dir on the VM     (default: /usr/src/callcenter-tlania)
#   LAB_INSTALLER installer path in repo   (default: build/tlania/install-tlania-callcenter.sh)
set -euo pipefail

LAB_PVE=${LAB_PVE:-tlania-pve}
LAB_VM=${LAB_VM:-tlania-vm211}
LAB_VMID=${LAB_VMID:-211}
LAB_SNAPSHOT=${LAB_SNAPSHOT:-callcenter-baseline}
LAB_SRC=${LAB_SRC:-/usr/src/callcenter-tlania}
LAB_INSTALLER=${LAB_INSTALLER:-build/tlania/install-tlania-callcenter.sh}

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=5)

pve() { ssh "${SSH_OPTS[@]}" "$LAB_PVE" "$@"; }
vm() { ssh "${SSH_OPTS[@]}" "$LAB_VM" "$@"; }

wait_ssh() {
    local i
    for i in $(seq 1 60); do
        if vm true 2>/dev/null; then
            return 0
        fi
        sleep 5
    done
    echo "VM $LAB_VM not reachable over SSH after 5 minutes" >&2
    return 1
}

cmd_status() {
    pve "qm status $LAB_VMID; qm listsnapshot $LAB_VMID"
}

cmd_rollback() {
    local snap=${1:-$LAB_SNAPSHOT}
    # Every step is checked explicitly: callers may run this inside an && list, where set -e is ignored.
    pve "qm rollback $LAB_VMID $snap && (qm status $LAB_VMID | grep -q running || qm start $LAB_VMID)" \
        || { echo "Rollback of VM $LAB_VMID to $snap failed" >&2; return 1; }
    # SSH host keys are part of the snapshot, so they stay stable across rollbacks.
    wait_ssh || return 1
    # Wait until Asterisk and MariaDB are up before handing over the VM.
    vm 'for i in $(seq 1 60); do systemctl is-active -q asterisk mariadb && asterisk -rx "core waitfullybooted" >/dev/null 2>&1 && exit 0; sleep 3; done; exit 1' \
        || { echo "VM $LAB_VMID did not become ready (asterisk/mariadb)" >&2; return 1; }
    echo "VM $LAB_VMID rolled back to $snap and ready"
}

cmd_sync() {
    vm "mkdir -p $LAB_SRC"
    tar -C "$REPO_ROOT" --exclude=.git --exclude=.atl -czf - . | vm "rm -rf $LAB_SRC && mkdir -p $LAB_SRC && tar -C $LAB_SRC -xzf - && chmod 755 $LAB_SRC"
    echo "Synced $(git -C "$REPO_ROOT" rev-parse --short HEAD)$(git -C "$REPO_ROOT" diff --quiet || echo '+dirty') to $LAB_VM:$LAB_SRC"
}

cmd_install() {
    cmd_sync
    # The installer appends its own output to /var/log/tlania-callcenter-install.log.
    vm "cd $LAB_SRC && bash $LAB_INSTALLER -l"
}

cmd_logs() {
    vm 'for f in /var/log/tlania-callcenter-install.log /opt/issabel/dialer/dialerd.log /opt/tlania/dialer/dialerd.log /var/log/callcenter-module/debug.log /var/log/apache2/error.log /var/log/asterisk/full; do [ -f "$f" ] && { echo "== $f"; tail -n 40 "$f"; }; done; journalctl -u "*dialer*" -n 40 --no-pager 2>/dev/null || true'
}

main() {
    local cmd=${1:-status}
    shift || true
    case "$cmd" in
        status) cmd_status ;;
        rollback) cmd_rollback "$@" ;;
        sync) cmd_sync ;;
        install) cmd_install ;;
        exec) vm "$@" ;;
        logs) cmd_logs ;;
        fresh)
            cmd_rollback || exit 1
            cmd_install
            ;;
        *) sed -n '12,30p' "$0"; exit 2 ;;
    esac
}

main "$@"
