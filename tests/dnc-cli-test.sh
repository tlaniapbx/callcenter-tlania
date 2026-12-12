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

# Offline regression test for setup/usr/bin/issabel-callcenter-local-dnc.
# Verifies that all non-DB CLI usage and input-validation paths run cleanly
# with PHP CLI without /var/www/html/libs or a database connection, and pins
# their exact exit codes, stdout, and stderr output.
#
# Usage: bash tests/dnc-cli-test.sh
# Exit code: 0 when every check passes, 1 otherwise.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI="$REPO_ROOT/setup/usr/bin/issabel-callcenter-local-dnc"
PHP="${PHP:-$(command -v php8.4 || command -v php)}"
[ -n "$PHP" ] || { echo "php not found" >&2; exit 1; }
[ -f "$CLI" ] || { echo "DNC CLI not found at $CLI" >&2; exit 1; }

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
mkdir -p "$WORK_DIR/empty"

failures=0
passed=0

ok()   { echo "  ok   $*"; passed=$((passed + 1)); }
fail() { echo "  FAIL $*" >&2; failures=$((failures + 1)); }

run_cli() {
    local case_id="$1"
    shift
    OUT_FILE="$WORK_DIR/${case_id}.out"
    ERR_FILE="$WORK_DIR/${case_id}.err"
    (
        cd "$WORK_DIR/empty" && \
        "$PHP" -d error_reporting=E_ALL -d display_errors=stderr \
            -d include_path="$WORK_DIR/empty" \
            "$CLI" "$@" >"$OUT_FILE" 2>"$ERR_FILE"
    )
    RC=$?
    OUT="$(cat "$OUT_FILE")"
    ERR="$(cat "$ERR_FILE")"
}

assert_no_php_errors() {
    local label="$1"
    if grep -Eq '(Fatal error|Parse error|Warning:|Notice:|Deprecated:)' "$ERR_FILE"; then
        fail "$label: unexpected PHP diagnostic in stderr: $ERR"
        return 1
    fi
    return 0
}

assert_empty_stdout() {
    local label="$1"
    if [ -n "$OUT" ]; then
        fail "$label: expected empty stdout, got: $OUT"
        return 1
    fi
    return 0
}

echo "DNC CLI offline regression tests ($CLI)"

# 1. --help: exit 2, empty stdout, stderr has Tlania Call Center & Exit codes 0/1/2/3
run_cli "help" --help
if [ "$RC" -eq 2 ] \
    && assert_empty_stdout "--help" \
    && assert_no_php_errors "--help" \
    && grep -Fq "Tlania Call Center" "$ERR_FILE" \
    && grep -Fq "Exit codes:" "$ERR_FILE" \
    && grep -Eq '^[[:space:]]+0[[:space:]]+' "$ERR_FILE" \
    && grep -Eq '^[[:space:]]+1[[:space:]]+' "$ERR_FILE" \
    && grep -Eq '^[[:space:]]+2[[:space:]]+' "$ERR_FILE" \
    && grep -Eq '^[[:space:]]+3[[:space:]]+' "$ERR_FILE"; then
    ok "--help exits 2 with Tlania Call Center header and Exit codes 0/1/2/3 on stderr"
else
    fail "--help check failed (rc=$RC, stderr=$ERR)"
fi

# 2. No arguments: exit 2, empty stdout, usage on stderr
run_cli "noargs"
if [ "$RC" -eq 2 ] \
    && assert_empty_stdout "no arguments" \
    && assert_no_php_errors "no arguments" \
    && grep -Fq "Tlania Call Center" "$ERR_FILE" \
    && grep -Fq "Usage:" "$ERR_FILE"; then
    ok "no arguments exits 2 with usage on stderr"
else
    fail "no arguments check failed (rc=$RC, stderr=$ERR)"
fi

# 3. Unknown option --bogus: exit 2, empty stdout, unknown option + usage on stderr
run_cli "bogus" --bogus
if [ "$RC" -eq 2 ] \
    && assert_empty_stdout "--bogus" \
    && assert_no_php_errors "--bogus" \
    && grep -Fq "Unknown option: --bogus" "$ERR_FILE" \
    && grep -Fq "Usage:" "$ERR_FILE"; then
    ok "--bogus exits 2 with unknown option message and usage on stderr"
else
    fail "--bogus check failed (rc=$RC, stderr=$ERR)"
fi

# 4. --add abc: exit 2, empty stdout, exact invalid-number error on stderr
run_cli "add_abc" --add abc
if [ "$RC" -eq 2 ] \
    && assert_empty_stdout "--add abc" \
    && assert_no_php_errors "--add abc" \
    && [ "$ERR" = "ERR: invalid number 'abc': digits only" ]; then
    ok "--add abc exits 2 with exact invalid-number stderr"
else
    fail "--add abc check failed (rc=$RC, stderr=$ERR)"
fi

# 5. --check 12x: exit 2, empty stdout, exact invalid-number error on stderr
run_cli "check_12x" --check 12x
if [ "$RC" -eq 2 ] \
    && assert_empty_stdout "--check 12x" \
    && assert_no_php_errors "--check 12x" \
    && [ "$ERR" = "ERR: invalid number '12x': digits only" ]; then
    ok "--check 12x exits 2 with exact invalid-number stderr"
else
    fail "--check 12x check failed (rc=$RC, stderr=$ERR)"
fi

# 6. --load /nonexistent/dnc.csv: exit 1, empty stdout, exact file-open error on stderr
run_cli "load_missing" --load /nonexistent/dnc.csv
if [ "$RC" -eq 1 ] \
    && assert_empty_stdout "--load /nonexistent/dnc.csv" \
    && assert_no_php_errors "--load /nonexistent/dnc.csv" \
    && [ "$ERR" = "ERR: could not open /nonexistent/dnc.csv" ]; then
    ok "--load /nonexistent/dnc.csv exits 1 with exact file-open error on stderr"
else
    fail "--load /nonexistent/dnc.csv check failed (rc=$RC, stderr=$ERR)"
fi

echo "Summary: $passed passed, $failures failed"
[ "$failures" -eq 0 ]
