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

# PHP syntax check for every PHP source in the module, including the dialer entry point.
# Usage: tests/lint.sh [php-binary]   (default: php)
set -uo pipefail

PHP=${1:-php}
REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$REPO_ROOT"

echo "Linting with $("$PHP" -r 'echo PHP_VERSION;')"
fail=0
count=0
while IFS= read -r -d '' f; do
    count=$((count + 1))
    out=$("$PHP" -d display_errors=1 -d error_reporting=-1 -l "$f" 2>&1) || { echo "$out"; fail=$((fail + 1)); continue; }
    # PHP reports compile-time deprecations during lint; surface them as failures too.
    if grep -qE 'Deprecated|Warning' <<<"$out"; then
        echo "$out"
        fail=$((fail + 1))
    fi
done < <(find modules setup -type f \( -name '*.php' -o -path 'setup/dialer_process/dialer/dialerd' \) -print0)

echo "Checked $count files, $fail with errors or deprecations"
[ "$fail" -eq 0 ]
