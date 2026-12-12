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

# ACL check for the Call Center menu, run as root on the Tlania VM:
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/acl-groups.sh [db|web [group]]"
#
# db  (default): shows, from the framework ACL database (/var/www/db/acl.db,
#     SQLite, opened by file: no DB password involved), which Tlania groups
#     hold an "access" permission row for each Call Center menu resource
#     defined in the staged menu.xml, and fails when the administrator group
#     misses one, when Operator/extension do not get what menu.xml grants
#     them, or when a permission row is repeated.
# web [group]: creates a temporary web user in <group> (Operator by default)
#     with a random password generated here and never printed, logs in through
#     the login form, opens the modules the group is meant to reach (HTTP 200,
#     no login form, no PHP error text) and one admin-only module (must not be
#     a 500 nor render that module), checks the Apache, php-fpm and Tlania PHP
#     logs for new notice/warning/deprecation/fatal lines, and removes the
#     user again (also on failure).
set -euo pipefail

MODE="${1:-db}"
GROUP="${2:-Operator}"
MENU_XML=/usr/share/tlania/callcenter/menu.xml
ACL_DB=/var/www/db/acl.db
BASE=https://127.0.0.1/index.php
LOGS=(/var/log/apache2/error.log /var/log/php8.4-fpm.log /var/log/tlania-php/error.log)
TEST_USER=cc_acl_test

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }
[ -r "$MENU_XML" ] || { echo "$MENU_XML not found: is the Call Center installed?" >&2; exit 2; }

# Menu ids that get an ACL resource (every entry with a parent) and the groups
# menu.xml grants them, as "menuid group" lines.
menu_grants() {
    php8.4 -r '
        $x = simplexml_load_file($argv[1]);
        foreach ($x->menulist->menuitem as $m) {
            if ((string)$m["parent"] === "") continue;
            $g = array();
            if (isset($m->permissions->group))
                foreach ($m->permissions->group as $e) $g[] = (string)$e["name"];
            if (count($g) == 0) $g[] = "administrator";
            foreach ($g as $n) echo $m["menuid"], " ", $n, "\n";
        }' "$MENU_XML"
}

q() { sqlite3 -batch -noheader "$ACL_DB" "$1"; }

check_db() {
    local rc=0 id grp n ids=() admin_ok=0 total=0
    while read -r id grp; do
        n="$(q "SELECT COUNT(*) FROM acl_group_permission p JOIN acl_resource r ON r.id = p.id_resource
                JOIN acl_group g ON g.id = p.id_group JOIN acl_action a ON a.id = p.id_action
                WHERE r.name = '$id' AND g.name = '$grp' AND a.name = 'access'")"
        if [ "$n" != 1 ]; then echo "FAIL $id: $n access rows for group $grp (want 1)"; rc=1; fi
        [ "$grp" = administrator ] && { total=$((total + 1)); [ "$n" = 1 ] && admin_ok=$((admin_ok + 1)); }
        ids+=("'$id'")
    done < <(menu_grants)
    echo "administrator: $admin_ok of $total Call Center resources"
    local inlist
    inlist="$(printf '%s\n' "${ids[@]}" | sort -u | paste -sd,)"
    echo "Groups per Call Center resource (from $ACL_DB):"
    q "SELECT g.name || ': ' || COUNT(*) || ' -> ' || GROUP_CONCAT(r.name, ' ')
       FROM acl_group_permission p JOIN acl_resource r ON r.id = p.id_resource
       JOIN acl_group g ON g.id = p.id_group
       WHERE r.name IN ($inlist) GROUP BY g.id ORDER BY g.id"
    n="$(q "SELECT COUNT(*) FROM (SELECT 1 FROM acl_group_permission
            GROUP BY id_action, id_group, id_resource HAVING COUNT(*) > 1)")"
    echo "repeated permission rows: $n"
    [ "$n" = 0 ] || rc=1
    n="$(q "SELECT COUNT(*) FROM (SELECT 1 FROM acl_resource GROUP BY name HAVING COUNT(*) > 1)")"
    echo "repeated resources: $n"
    [ "$n" = 0 ] || rc=1
    [ $rc = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
    return $rc
}

acl_php() {
    # $1 = action (create|delete); password, when needed, comes in CC_PW.
    runuser -u asterisk -- env CC_PW="${CC_PW:-}" php8.4 -r '
        chdir("/var/www/html");
        require_once "libs/misc.lib.php";
        require_once "libs/paloSantoDB.class.php";
        require_once "libs/paloSantoACL.class.php";
        $db = new paloDB("sqlite3:////var/www/db/acl.db");
        $acl = new paloACL($db);
        list(, $action, $user, $group) = $argv;
        $id = $acl->getIdUser($user);
        if ($action === "delete") {
            if ($id !== FALSE && !$acl->deleteUser($id)) { fwrite(STDERR, $acl->errMsg."\n"); exit(1); }
            exit(0);
        }
        if ($id !== FALSE) $acl->deleteUser($id);
        $gid = $acl->getIdGroup($group);
        if (!$gid) { fwrite(STDERR, "no Tlania group named $group\n"); exit(1); }
        if (!$acl->createUser($user, "Call Center ACL test", getenv("CC_PW"))) { fwrite(STDERR, $acl->errMsg."\n"); exit(1); }
        $id = $acl->getIdUser($user);
        if (!$acl->addToGroup($id, $gid)) { fwrite(STDERR, $acl->errMsg."\n"); exit(1); }
    ' "$1" "$TEST_USER" "$GROUP"
}

check_web() {
    local work jar rc=0 m code size allowed=() denied=(callcenter_config campaign_out)
    work="$(mktemp -d)"
    jar="$work/jar"
    # shellcheck disable=SC2064  # expand now: the trap must remove this run's dir
    trap "acl_php delete >/dev/null 2>&1 || true; rm -rf '$work'" EXIT

    mapfile -t allowed < <(menu_grants | awk -v g="$GROUP" '$2 == g { print $1 }' | grep -v '^reports_ingoing_call$' || true)
    [ ${#allowed[@]} -gt 0 ] || { echo "menu.xml grants nothing to group $GROUP" >&2; return 1; }

    CC_PW="$(openssl rand -hex 16)"
    export CC_PW
    acl_php create
    umask 077
    printf 'input_user=%s&input_pass=%s&submit_login=1' "$TEST_USER" "$CC_PW" > "$work/form"
    unset CC_PW

    declare -A start
    for f in "${LOGS[@]}"; do start[$f]=$( [ -f "$f" ] && stat -c %s "$f" || echo 0 ); done

    curl -sk -o /dev/null -c "$jar" -b "$jar" "$BASE"
    code="$(curl -sk -o "$work/login.html" -w '%{http_code}' -c "$jar" -b "$jar" --data @"$work/form" "$BASE")"
    rm -f "$work/form"
    if grep -q 'input_user' "$work/login.html" && [ "$code" = 200 ]; then
        echo "FAIL login as $TEST_USER ($GROUP): login form returned"; return 1
    fi
    echo "OK   login as $TEST_USER (group $GROUP): HTTP $code"

    for m in "${allowed[@]}"; do
        code="$(curl -sk -b "$jar" -c "$jar" -o "$work/$m.html" -w '%{http_code}' "$BASE?menu=$m")"
        size="$(stat -c %s "$work/$m.html")"
        if [ "$code" != 200 ] || [ "$size" -lt 200 ]; then
            echo "FAIL $m: HTTP $code, $size bytes"; rc=1
        elif grep -q 'input_user' "$work/$m.html"; then
            echo "FAIL $m: got the login form"; rc=1
        elif grep -qiE 'Fatal error|Parse error|Uncaught|Warning: |Deprecated: |Notice: ' "$work/$m.html"; then
            echo "FAIL $m: PHP error text in the page"; rc=1
        elif ! grep -q "id=\"tlania_framework_module_id\" value=\"$m\"" "$work/$m.html"; then
            echo "FAIL $m: HTTP $code but the module was not rendered"; rc=1
        else
            echo "OK   $m: HTTP $code, $size bytes"
        fi
    done
    for m in "${denied[@]}"; do
        code="$(curl -sk -b "$jar" -c "$jar" -o "$work/$m.html" -w '%{http_code}' "$BASE?menu=$m")"
        if [ "$code" = 500 ] || [ "$code" = 000 ]; then
            echo "FAIL $m (not granted): HTTP $code"; rc=1
        elif grep -q "id=\"tlania_framework_module_id\" value=\"$m\"" "$work/$m.html"; then
            echo "FAIL $m (not granted): module rendered, HTTP $code"; rc=1
        else
            echo "OK   $m (not granted): denied, HTTP $code"
        fi
    done
    sleep 1
    for f in "${LOGS[@]}"; do
        [ -f "$f" ] || continue
        new="$(tail -c +"$(( start[$f] + 1 ))" "$f")"
        if grep -iE 'fatal|warning|notice|deprecated' <<<"$new" >/dev/null; then
            echo "FAIL new lines in $f:"; printf '%s\n' "$new"; rc=1
        else
            echo "OK   $f: no new PHP errors"
        fi
    done
    acl_php delete
    if [ -n "$(q "SELECT id FROM acl_user WHERE name = '$TEST_USER'")" ]; then
        echo "FAIL test user $TEST_USER still present"; rc=1
    else
        echo "OK   test user $TEST_USER removed"
    fi
    [ $rc = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
    return $rc
}

case "$MODE" in
    db)  check_db ;;
    web) check_web ;;
    *)   echo "usage: $0 [db|web [group]]" >&2; exit 2 ;;
esac
