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

# Asterisk version gate test for build/tlania/install-tlania-callcenter.sh and
# setup/installer.php. Run as root on the lab VM from the checkout:
#
#   cd /usr/src/callcenter-tlania && bash tests/asterisk-version-gate-test.sh
#
# A fake `asterisk` placed first in PATH prints a chosen version (it answers
# both `asterisk -V` and `asterisk -rx "core show version"`). Checks:
#   1. installer.php --check-asterisk-version (Tlania, /etc/tlania.conf is
#      present on the VM): 24.0.0 and 22.3.0 pass; 20.1.0, 18.0.0, empty and
#      garbage output exit 1 with the bilingual ERR.
#   1b. installer.php --check-asterisk-version issabel (the file is shared
#      with the Issabel packages): unchanged behaviour, every version passes,
#      18 is used when the version cannot be read.
#   2. installer.php full run (no arguments) with 20.1.0 and with empty output
#      exits 1 at the gate and leaves /etc/asterisk unchanged.
#   3. the Debian installer with 20.1.0 exits non-zero, names 20.1.0 and the
#      supported majors 22 24, and leaves /etc/asterisk and /opt/tlania
#      unchanged; with 22.0.0 (--dry-run) it passes the gate.
# Exit code: 0 when every check passes, 1 otherwise.
set -uo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PHP=${PHP:-/usr/bin/php8.4}
INSTALLER_PHP="$REPO_ROOT/setup/installer.php"
INSTALLER_SH="$REPO_ROOT/build/tlania/install-tlania-callcenter.sh"

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }

FAKE_DIR=$(mktemp -d)
trap 'rm -rf "$FAKE_DIR"' EXIT
cat > "$FAKE_DIR/asterisk" <<'EOF'
#!/bin/sh
# Fake asterisk for the version gate test: print $FAKE_AST_OUTPUT.
[ -n "$FAKE_AST_OUTPUT" ] && printf '%s\n' "$FAKE_AST_OUTPUT"
exit 0
EOF
chmod 0755 "$FAKE_DIR/asterisk"

failures=0
ok()   { echo "  ok   $*"; }
fail() { echo "  FAIL $*"; failures=$((failures + 1)); }

# Content snapshot of the given trees (log files excluded: the running dialer
# writes them at any time).
snapshot() {
    find "$@" -xdev -type f ! -name '*.log' -print0 2>/dev/null | sort -z | xargs -0 -r md5sum
    find "$@" -xdev ! -name '*.log' -printf '%p %m %u:%g\n' 2>/dev/null | sort
}

run_fake() { # run_fake <fake output> <command...>
    local out="$1"; shift
    FAKE_AST_OUTPUT="$out" PATH="$FAKE_DIR:$PATH" "$@"
}

ERR_RE='^ERR: .*supported majors: 22, 24.*\| Es: .*versiones mayores soportadas: 22, 24'

echo "1. installer.php --check-asterisk-version"
for v in "Asterisk 24.0.0 built by root" "Asterisk 22.3.0 built by root"; do
    out=$(run_fake "$v" "$PHP" "$INSTALLER_PHP" --check-asterisk-version 2>&1); rc=$?
    if [ "$rc" -eq 0 ] && grep -q '^INFO: Detected Asterisk' <<<"$out" && ! grep -q '^ERR' <<<"$out"; then
        ok "'$v' passes (exit 0)"
    else
        fail "'$v': exit $rc, output: $out"
    fi
done
for v in "Asterisk 20.1.0 built by root" "Asterisk 18.0.0 built by root" "" "Unable to connect to remote asterisk" "Asterisk GIT-master-abc123"; do
    out=$(run_fake "$v" "$PHP" "$INSTALLER_PHP" --check-asterisk-version 2>&1); rc=$?
    if [ "$rc" -ne 0 ] && grep -Eq "$ERR_RE" <<<"$out" && ! grep -q '^INFO' <<<"$out"; then
        ok "'$v' rejected (exit $rc): $(head -n1 <<<"$out")"
    else
        fail "'$v': exit $rc, output: $out"
    fi
done

echo "1b. installer.php --check-asterisk-version issabel (legacy behaviour kept)"
for pair in "Asterisk 13.38.3 built by root|13" "Asterisk 18.0.0 built by root|18" "Asterisk 20.1.0 built by root|20" "|18" "Unable to connect to remote asterisk|18"; do
    v="${pair%|*}"; want="${pair##*|}"
    out=$(run_fake "$v" "$PHP" "$INSTALLER_PHP" --check-asterisk-version issabel 2>&1); rc=$?
    if [ "$rc" -eq 0 ] && [ "$out" = "INFO: Detected Asterisk $want for installer decisions" ]; then
        ok "issabel '$v' passes as $want"
    else
        fail "issabel '$v': exit $rc, output: $out"
    fi
done
out=$(run_fake "Asterisk 24.0.0" "$PHP" "$INSTALLER_PHP" --check-asterisk-version bogus 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grep -q '^usage:' <<<"$out"; then
    ok "unknown platform argument rejected (exit 2)"
else
    fail "unknown platform argument: exit $rc, output: $out"
fi

echo "2. installer.php full run stops at the gate"
for v in "Asterisk 20.1.0 built by root" ""; do
    before=$(snapshot /etc/asterisk)
    out=$(cd "$REPO_ROOT/setup" && run_fake "$v" "$PHP" "$INSTALLER_PHP" 2>&1); rc=$?
    after=$(snapshot /etc/asterisk)
    if [ "$rc" -ne 0 ] && grep -Eq "$ERR_RE" <<<"$out" && [ "$(grep -c . <<<"$out")" -eq 1 ] && [ "$before" = "$after" ]; then
        ok "'$v' exit $rc, one ERR line, /etc/asterisk unchanged"
    else
        fail "'$v': exit $rc, /etc/asterisk $([ "$before" = "$after" ] && echo unchanged || echo CHANGED), output: $out"
    fi
done

echo "3. Debian installer gate"
before=$(snapshot /etc/asterisk /opt/tlania)
out=$(run_fake "Asterisk 20.1.0 built by root" bash "$INSTALLER_SH" -l 2>&1); rc=$?
after=$(snapshot /etc/asterisk /opt/tlania)
if [ "$rc" -ne 0 ] && grep -q 'Asterisk 20.1.0 is not supported (supported majors: 22 24); nothing was changed' <<<"$out" \
        && [ "$before" = "$after" ]; then
    ok "20.1.0 rejected (exit $rc), /etc/asterisk and /opt/tlania unchanged"
else
    fail "20.1.0: exit $rc, trees $([ "$before" = "$after" ] && echo unchanged || echo CHANGED), output: $out"
fi
out=$(run_fake "Asterisk 22.0.0 built by root" bash "$INSTALLER_SH" -l --dry-run 2>&1); rc=$?
if grep -q 'Asterisk 22.0.0: supported' <<<"$out" && ! grep -q 'is not supported' <<<"$out"; then
    ok "22.0.0 passes the gate (dry-run exit $rc)"
else
    fail "22.0.0: exit $rc, output: $out"
fi

echo "$failures failure(s)"
[ "$failures" -eq 0 ]
