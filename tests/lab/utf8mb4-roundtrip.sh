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

# utf8mb4 round-trip check for the web-module PDO connections, run as root on
# the Tlania VM after tests/lab/lab.sh install:
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/utf8mb4-roundtrip.sh"
#
# Seeds an active Hold-type break whose name holds a 2-byte (é) and a 4-byte
# (U+1F3A7, emoji) UTF-8 character, then calls the installed module functions
# that open the checkStatus PDO connections and read break.name:
#   - rep_agents_monitoring: consultarTiempoBreakAgentes()
#   - agent_console:         agentConsole_consultarTiempoBreakAgentes()
# Both run as the asterisk user (as php-fpm does) and must return the exact
# bytes. The same SELECT is also run through a PDO DSN with the old
# charset=utf8 (utf8mb3) to show what the previous DSN returned.
# The seeded row is removed on exit.
set -uo pipefail

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }

WEBROOT=/var/www/html
PREFIX=zz_u8mb4
# 'zz_u8mb4 café ' + U+1F3A7, built from bytes so the script stays ASCII.
NAME="$(printf '%s caf\xc3\xa9 \xf0\x9f\x8e\xa7' "$PREFIX")"
HEX="$(printf '%s' "$NAME" | od -An -tx1 | tr -d ' \n')"

sql() { mysql -N -B call_center -e "$1"; }
cleanup() { sql "DELETE FROM break WHERE name LIKE '${PREFIX}%'"; }
trap cleanup EXIT

cleanup
sql "INSERT INTO break (name, description, status, tipo) VALUES (UNHEX('$HEX'), 'utf8mb4 round-trip test', 'A', 'H')"
stored="$(sql "SELECT HEX(name) FROM break WHERE name LIKE '${PREFIX}%'")"
echo "seeded  : $NAME (hex $HEX)"
echo "stored  : hex $(printf '%s' "$stored" | tr 'A-F' 'a-f')"

# Prints the hold name returned by a module function, hex encoded.
# $1 module dir, $2 function name
module_name() {
    runuser -u asterisk -- php8.4 -d display_errors=stderr -r '
        chdir($argv[1]);
        require_once "modules/".$argv[2]."/index.php";
        $r = call_user_func($argv[3]);
        foreach ($r["holdNames"] as $n) {
            if (strpos($n, $argv[4]) === 0) { echo bin2hex($n); exit(0); }
        }
        exit(1);
    ' "$WEBROOT" "$1" "$2" "$PREFIX"
}

# Same SELECT through an explicit charset; prints the hex of the name.
pdo_name() {
    runuser -u asterisk -- php8.4 -d display_errors=stderr -r '
        chdir($argv[1]);
        require_once "modules/agent_console/libs/callcenter_db.lib.php";
        list($h, $u, $p) = callcenter_db_login();
        $db = new PDO("mysql:host=$h;dbname=call_center;charset=".$argv[2], $u, $p);
        $st = $db->query("SELECT name FROM break WHERE tipo = \x27H\x27 AND status = \x27A\x27");
        foreach ($st as $row) {
            if (strpos($row["name"], $argv[3]) === 0) { echo bin2hex($row["name"]); exit(0); }
        }
        exit(1);
    ' "$WEBROOT" "$1" "$PREFIX"
}

# Decodes hex from stdin (xxd is not installed on the VM).
unhex() { printf '%b' "$(sed 's/../\\x&/g')"; }

rc=0
check() {
    local label=$1 got=$2
    if [ "$got" = "$HEX" ]; then
        echo "OK   $label: $(printf '%s' "$got" | unhex)"
    else
        echo "FAIL $label: hex ${got:-<none>} ($(printf '%s' "$got" | unhex))"; rc=1
    fi
}

check "rep_agents_monitoring consultarTiempoBreakAgentes" "$(module_name rep_agents_monitoring consultarTiempoBreakAgentes)"
check "agent_console agentConsole_consultarTiempoBreakAgentes" "$(module_name agent_console agentConsole_consultarTiempoBreakAgentes)"
check "PDO charset=utf8mb4" "$(pdo_name utf8mb4)"

old="$(pdo_name utf8)"
if [ "$old" = "$HEX" ]; then
    echo "INFO PDO charset=utf8 (old DSN): returned the exact bytes"
else
    echo "INFO PDO charset=utf8 (old DSN): $(printf '%s' "$old" | unhex) (hex $old) - 4-byte character lost"
fi

exit $rc
