#!/usr/bin/env bash
# Database step of setup/installer.php on Tlania, run as root on the lab VM
# right after "tests/lab/lab.sh rollback" and "tests/lab/lab.sh sync":
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/installer-db-test.sh"
#
# 1. Stages setup/call_center.sql at /tmp/new_module/callcenter/setup and runs
#    "php setup/installer.php" as root (unix_socket root access): exit 0, only
#    INFO lines, call_center with 24 tables, callcenter@localhost granted.
# 2. Runs it again: exit 0, only INFO lines, SHOW CREATE TABLE unchanged.
# 3. Runs it as asterisk (mysqlrootpwd through MYSQL_PWD) with a PATH shim in
#    a scratch dir that offers only "mysql" (no "mariadb"): the schema load
#    still succeeds through the fallback client; the shim is removed.
# 4. The root password never shows in the process list sampled during run 3,
#    in the runs' output, in the checkout or in the install log.
# Prints "N failure(s)" and exits 1 on any failure. The password is never
# printed.
set -u

REPO=/usr/src/callcenter-tlania
STAGE=/tmp/new_module/callcenter/setup
FAILS=0
ok()   { echo "  ok   $*"; }
fail() { echo "  FAIL $*"; FAILS=$((FAILS + 1)); }

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }
[ -f /etc/tlania.conf ] || { echo "/etc/tlania.conf not found: not a Tlania box" >&2; exit 2; }

SCRATCH="$(mktemp -d /var/tmp/cc-installer-db.XXXXXX)"
chmod 0755 "$SCRATCH"
trap 'rm -rf "$SCRATCH"' EXIT

schema_snapshot() {
    local t
    for t in $(mariadb -N -B -e 'SHOW TABLES' call_center); do
        mariadb -N -B -e "SHOW CREATE TABLE \`$t\`" call_center | sed -E 's/ AUTO_INCREMENT=[0-9]+//'
    done | md5sum
}

check_run() { # name exit-code output-file
    if [ "$2" -eq 0 ]; then ok "$1 exit 0"; else fail "$1 exit $2"; fi
    if grep -qvE '^INFO' "$3"; then
        fail "$1 printed non-INFO lines:"; grep -vE '^INFO' "$3" | head -5
    else
        ok "$1 printed only INFO lines"
    fi
}

mkdir -p "$STAGE"
cp "$REPO/setup/call_center.sql" "$STAGE/"
cd "$REPO" || exit 2

# 1. First run (root, unix_socket)
php setup/installer.php > "$SCRATCH/run1.out" 2>&1
check_run "run 1 (root)" $? "$SCRATCH/run1.out"
grep -q '^INFO: MariaDB root access: socket' "$SCRATCH/run1.out" && ok "run 1 used unix_socket" || fail "run 1 did not report unix_socket access"
N="$(mariadb -N -B -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'call_center'")"
[ "$N" = 24 ] && ok "call_center has 24 tables" || fail "call_center has ${N:-no} tables (want 24)"
if mariadb -N -B -e "SHOW GRANTS FOR 'callcenter'@'localhost'" | grep -q 'ALL PRIVILEGES ON `call_center`'; then
    ok "callcenter@localhost granted on call_center"
else
    fail "callcenter@localhost lacks grants on call_center"
fi
SNAP1="$(schema_snapshot)"

# 2. Second run (idempotent)
php setup/installer.php > "$SCRATCH/run2.out" 2>&1
check_run "run 2 (root)" $? "$SCRATCH/run2.out"
[ "$(schema_snapshot)" = "$SNAP1" ] && ok "schema unchanged after run 2" || fail "schema changed after run 2"

# 3. Third run as asterisk with only "mysql" on PATH
SHIM="$SCRATCH/bin"
mkdir "$SHIM"
ln -s "$(command -v mysql)" "$SHIM/mysql"
ln -s "$(command -v php)" "$SHIM/php"
chmod 0755 "$SHIM"
( for _ in $(seq 1 100); do ps -eo args; sleep 0.05; done ) > "$SCRATCH/ps.out" 2>/dev/null &
PSPID=$!
su -s /bin/sh asterisk -c "cd $REPO && PATH=$SHIM:/usr/sbin:/sbin php setup/installer.php" > "$SCRATCH/run3.out" 2>&1
RC=$?
wait "$PSPID"
check_run "run 3 (asterisk, mysql-only PATH)" "$RC" "$SCRATCH/run3.out"
grep -q '^INFO: MariaDB root access: password' "$SCRATCH/run3.out" && ok "run 3 used mysqlrootpwd" || fail "run 3 did not report password access"
grep -qF "INFO: MariaDB client: $SHIM/mysql" "$SCRATCH/run3.out" && ok "run 3 fell back to the mysql client" || fail "run 3 did not use the mysql client"
grep -q '^INFO: call_center.sql loaded' "$SCRATCH/run3.out" && ok "run 3 loaded call_center.sql" || fail "run 3 did not load call_center.sql"
[ "$(schema_snapshot)" = "$SNAP1" ] && ok "schema unchanged after run 3" || fail "schema changed after run 3"
rm -rf "$SHIM"
[ -e "$SHIM" ] && fail "shim not removed" || ok "shim removed"

# 4. The root password is nowhere
PW="$(awk '{ sub(/\r$/, "") } /^[[:space:]]*mysqlrootpwd[[:space:]]*=/ { sub(/^[^=]*=[[:space:]]*/, ""); sub(/[[:space:]]+$/, ""); print; exit }' /etc/tlania.conf)"
if [ -z "$PW" ]; then
    fail "mysqlrootpwd not found in /etc/tlania.conf"
else
    grep -q 'call_center' "$SCRATCH/ps.out" && ok "process list sampled during run 3" || fail "process list sample missed run 3"
    grep -qF -- "$PW" "$SCRATCH/ps.out" && fail "root password visible in ps" || ok "root password not in ps"
    grep -qF -- "$PW" "$SCRATCH"/run*.out && fail "root password in installer output" || ok "root password not in installer output"
    if grep -rqF -- "$PW" "$REPO" /var/log/tlania-callcenter-install.log 2>/dev/null; then
        fail "root password found in the checkout or the install log"
    else
        ok "root password not in the checkout or the install log"
    fi
fi
unset PW

echo "$FAILS failure(s)"
[ "$FAILS" -eq 0 ]
