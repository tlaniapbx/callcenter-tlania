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

# Tlania Call Center installer (Debian 13 / Tlania PBX).
#
# Port of build/5.0/install-issabel-callcenter.sh for Tlania: apt and dpkg only,
# no Rocky package logic. It installs dependencies, the call_center database and its callcenter
# user, the dialer under /opt/tlania/dialer, the ECCP TLS certificate, the
# tlania-dialer systemd unit, the web modules under /var/www/html/modules,
# the Call Center menu and the Apache snippet that serves the agent console
# Server-Sent Events (conf-available/tlania-callcenter-sse.conf, a2enconf),
# the web module log directory /var/log/callcenter-module and the logrotate
# rules for the dialer and web module logs.
#
# Run with --help for usage. Running it again on an installed system is the
# update path: it installs the new code and restarts the dialer, and keeps the
# database, the database user and its password, the certificate, the menu
# entries and the Asterisk configuration blocks (no duplicates).
#
# The asterisk user's login shell is not changed. The Issabel installer set it
# to /bin/bash because its init script started the dialer through
# 'su asterisk'. Here systemd starts the dialer with User=asterisk and
# runuser is only used with an explicit command, so no login shell is needed.
#
# The dashboard ProcessesStatus applet is not patched. The Issabel installer
# added the dialer to it with sed; on Tlania the applet belongs to the
# tlania-system package, keeps a fixed service list with no drop-in directory,
# and must not be edited by this module.
set -euo pipefail

PROG="$(basename "$0")"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

LOG_FILE=/var/log/tlania-callcenter-install.log
DIALER_DIR=/opt/tlania/dialer
CONF_DIR=/etc/tlania/dialer
DB_CONF="$CONF_DIR/db.conf"
ECCP_CERT="$CONF_DIR/eccp.pem"
ECCP_KEY="$CONF_DIR/eccp.key"
UNIT_NAME=tlania-dialer
UNIT_FILE="/etc/systemd/system/$UNIT_NAME.service"
# Privileged helper the callcenter_config page runs through tlania-helper to
# start/stop the dialer (tlania-service only handles platform services).
DIALER_HELPER_NAME=callcenter_dialer
DIALER_HELPER="/usr/share/tlania/privileged/$DIALER_HELPER_NAME"
# Do Not Call list command line tool (bulk upload, add, remove, check, list).
DNC_CLI_NAME=issabel-callcenter-local-dnc
DNC_CLI="/usr/bin/$DNC_CLI_NAME"
WEB_MODULES_DIR=/var/www/html/modules
# Module files for the menu. Not under /usr/share/tlania/module_installer:
# tlania-module-sync handles every directory there and fails (also with
# --check) for one whose package dpkg-query does not know, as with -l.
MODULE_STAGE_DIR=/usr/share/tlania/callcenter
MENU_MERGE=/usr/bin/tlania-menumerge
# Apache snippet for the agent console Server-Sent Events (setup/tlania-sse.conf).
SSE_CONF_NAME=tlania-callcenter-sse
SSE_CONF="/etc/apache2/conf-available/$SSE_CONF_NAME.conf"
SSE_LINK="/etc/apache2/conf-enabled/$SSE_CONF_NAME.conf"
# Web module debug log (modules/agent_console/libs/issabel2.lib.php) and the
# logrotate rules for it and for the dialer log.
MODULE_LOG_DIR=/var/log/callcenter-module
LOGROTATE_DIR=/etc/logrotate.d
LOGROTATE_DIALER="$LOGROTATE_DIR/tlania-dialer"
LOGROTATE_MODULES="$LOGROTATE_DIR/tlania-callcenter-modules"
DB_NAME=call_center
DB_USER=callcenter
SUPPORTED_ASTERISK_MAJORS="22 24"
PHP_BIN=/usr/bin/php8.4
APT_DEPS="php8.4-cli php8.4-mysql php8.4-mbstring php8.4-xml openssl"

LOCAL_INSTALL=false
DRY_RUN=false

usage() {
    cat <<EOF
Tlania Call Center installer

Usage: $PROG -l [--dry-run]
       $PROG -h

Options:
  -l, --local   Install from the checkout this script lives in
                (the lab places it in /usr/src/callcenter-tlania).
      --dry-run Run the preflight checks and print what would be done,
                without changing anything (no packages, files, database,
                services or log file).
  -h, --help    Show this help and exit.

Requires root, Debian, Asterisk (majors: ${SUPPORTED_ASTERISK_MAJORS}), MariaDB and the Tlania
framework. Missing packages among: ${APT_DEPS}
are installed with apt-get (--dry-run prints the apt-get line instead).

Update: run the same command again from the new checkout. A second run is an
update and is safe to repeat:
  - the database, its data and schema, the ${DB_USER}@localhost user and the
    password in ${DB_CONF} are kept (no credential reset);
  - the dialer files, dialerd.conf, the systemd unit, the helper, the web
    modules and the staged menu files are replaced with the new release;
  - the menu entries are updated in place, and the Asterisk include line,
    dialplan contexts and callcenter_hold parking lot are rewritten as one
    block each: no duplicate rows, include lines or parking entries;
  - the ECCP certificate, the Apache snippet and the logrotate rules are
    kept when unchanged;
  - ${UNIT_NAME} is restarted, so it runs the new code.
build/tlania/update-tlania-callcenter.sh -l wraps this path: it refuses
when the module is not installed, stops ${UNIT_NAME}, runs this installer,
waits until ${UNIT_NAME} is active and prints the version before and after
(see its --help).

The asterisk user's login shell is not changed: systemd starts the dialer
with User=asterisk, so no login shell is needed (the Issabel installer set
it to /bin/bash for its 'su asterisk' init script).

What it installs (dialer path):
  - database ${DB_NAME} (schema from setup/call_center.sql, loaded only into
    an empty database) and user ${DB_USER}@localhost with a random password
    stored in ${DB_CONF} (root:asterisk 0640);
  - the dialer in ${DIALER_DIR} (asterisk:asterisk) with a generated
    dialerd.conf (database and AMI credentials, ECCP certificate paths);
  - the ECCP TLS certificate ${ECCP_CERT} and key ${ECCP_KEY}
    (root:asterisk 0640) if none exist: eccp-cert.sh mode reuse-tlania
    copies the Tlania web certificate (SSLCertificateFile/KeyFile of the
    Apache site tlania-ssl.conf, else /etc/ssl/tlania/tlania.{crt,key})
    when it is readable, not expired and matches its key, else generates
    a self-signed ECDSA certificate with SANs for localhost and this
    host's names and IPs. An existing certificate is kept;
  - Asterisk app_agent_pool loaded: the 'noload => app_agent_pool.so' line
    of /etc/asterisk/modules.conf commented out (backup next to it as
    modules.conf.callcenter-bak.<timestamp>), 'load => app_agent_pool.so'
    in /etc/asterisk/modules_callcenter.conf, included once from
    modules_custom.conf, and the [agent-defaults] template in agents.conf
    when missing (build/tlania/remove-tlania-callcenter.sh reverts these
    changes);
  - the Call Center dialplan contexts ([llamada_agendada], [agent-login],
    [agents], [atxfer-*], [cbxfer-*]) in /etc/asterisk/extensions_custom.conf
    and the [callcenter_hold] parking lot (70000, 70001-70100) in
    /etc/asterisk/res_parking_custom_general.conf, written by
    setup/installer.php as one marker-delimited block each (other content is
    kept; a changed file is backed up as <file>.callcenter-bak.<timestamp>),
    then 'dialplan reload' and 'module reload res_parking';
  - the systemd unit ${UNIT_NAME}.service, enabled and (re)started, and
    the tlania-helper program ${DIALER_HELPER} (root:root 0755) the
    callcenter_config page uses to start and stop it;
  - the Do Not Call list tool ${DNC_CLI} (root:root 0755: bulk
    upload, --add, --remove, --check, --list);
  - the web modules in ${WEB_MODULES_DIR}/<module> (asterisk:asterisk);
    other files there are left untouched;
  - menu.xml, module.conf and VERSION in ${MODULE_STAGE_DIR}, and the
    Call Center menu merged into the framework menu with ${MENU_MERGE}
    (existing menu entries are updated, not duplicated);
  - the Apache snippet ${SSE_CONF} (from
    setup/tlania-sse.conf, copied only when its content changed), enabled
    with a2enconf, with the proxy and proxy_fcgi modules enabled when
    missing. It sends index.php?serverevents=true (agent console) to a
    php-fpm worker on /run/php/tlania-fpm.sock that flushes every event.
    apache2 is reloaded only when something changed and
    'apache2ctl configtest' passes; on a failed configtest the previous
    state is restored, an ERR line is printed and the install goes on;
  - the web module log directory ${MODULE_LOG_DIR} (asterisk:asterisk
    0750, written by the php-fpm "tlania" pool, which runs as asterisk);
  - logrotate rules ${LOGROTATE_DIALER} (from setup/tlania-dialer.logrotate,
    ${DIALER_DIR}/dialerd.log, SIGHUP to dialerd after rotation) and
    ${LOGROTATE_MODULES} (from setup/callcenter-modules.logrotate,
    ${MODULE_LOG_DIR}/debug.log), root:root 0644, copied only when their
    content changed.

Firewall (ECCP, TCP 20005): no firewall rule is added or removed, and there
is no firewall option. The dialer listens on 0.0.0.0:20005 (TLS); the
agent console and the reports reach it over loopback. The Tlania firewall
(tlania-security: unit tlania-firewall, /usr/share/tlania/privileged/fwconfig,
rules in /var/www/db/iptables.db, nftables table inet tlania) accepts
loopback and rejects every other port not defined in its rules, so by
default 20005 is reachable from this host only. The installer only reports
the firewall state at the end (a WARNING when the firewall is disabled,
since 20005 is then reachable from any host). Never open 20005 to the WAN.
To allow an external ECCP client, add the rule in the web interface:
Security > Firewall > Define Ports: name ECCP, protocol TCP, port 20005;
Security > Firewall > Firewall Rules: INPUT, source <client CIDR>,
protocol TCP, destination port ECCP, target ACCEPT, ordered above the final
REJECT rule. See docs/tlania-firewall.md.

To uninstall, run build/tlania/remove-tlania-callcenter.sh (see its --help;
the database is kept unless --purge is given).

Credentials are read at run time from /etc/tlania.conf (mysqlrootpwd,
amiadminpwd), falling back to /etc/issabel.conf. They are never printed or
logged. Output is appended to ${LOG_FILE}.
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
    echo "Error: only local installs are supported for now; use -l." >&2
    echo "Run '$PROG --help' for usage." >&2
    exit 2
fi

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
# Files are key=value lines; the value is everything after the first '='.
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

# Root access to MariaDB: unix_socket as OS root when possible, otherwise the
# mysqlrootpwd password through MYSQL_PWD (never on the command line).
DB_ROOT_MODE=""
db_root() {
    if [ "$DB_ROOT_MODE" = socket ]; then
        mariadb -uroot "$@"
    else
        MYSQL_PWD="$MYSQL_ROOT_PWD" mariadb -uroot "$@"
    fi
}
db_query() { db_root -N -B -e "$1"; }

pkg_installed() {
    [ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" = "install ok installed" ]
}

# ---------------------------------------------------------------------------
# Preflight (read-only)
# ---------------------------------------------------------------------------
[ "$(id -u)" -eq 0 ] || die "this installer must be run as root (try: sudo bash $0 -l)"

REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC_DIALER="$REPO_ROOT/setup/dialer_process/dialer"
SRC_UNIT="$REPO_ROOT/setup/dialer_process/$UNIT_NAME.service"
SRC_HELPER="$REPO_ROOT/setup/dialer_process/$DIALER_HELPER_NAME"
SRC_DNC_CLI="$REPO_ROOT/setup/usr/bin/$DNC_CLI_NAME"
SRC_SQL="$REPO_ROOT/setup/call_center.sql"
SRC_MODULES="$REPO_ROOT/modules"
SRC_MENU="$REPO_ROOT/menu.xml"
SRC_VERSION="$REPO_ROOT/VERSION"
SRC_SSE="$REPO_ROOT/setup/tlania-sse.conf"
SRC_LOGROTATE_DIALER="$REPO_ROOT/setup/tlania-dialer.logrotate"
SRC_LOGROTATE_MODULES="$REPO_ROOT/setup/callcenter-modules.logrotate"
for f in "$SRC_DIALER/dialerd" "$SRC_DIALER/eccp-cert.sh" "$SRC_DIALER/PBXConfig.class.php" "$SRC_UNIT" "$SRC_HELPER" "$SRC_DNC_CLI" "$SRC_SQL" \
         "$SRC_MODULES/agent_console/index.php" "$SRC_MENU" "$SRC_VERSION" "$SRC_SSE" \
         "$SRC_LOGROTATE_DIALER" "$SRC_LOGROTATE_MODULES"; do
    [ -e "$f" ] || die "cannot find $f - is $REPO_ROOT a callcenter-tlania checkout?"
done

# Every path below is absolute. Run from / so helpers that switch to another
# user and call find (tlania-menumerge) never inherit a cwd that user cannot
# read, which makes find print "failed to restore initial working directory".
cd /

# Log everything from here on (not in dry-run: it must not change the system).
if [ "$DRY_RUN" != true ]; then
    touch "$LOG_FILE"
    chmod 0640 "$LOG_FILE"
    exec > >(tee -a "$LOG_FILE") 2>&1
fi

info "Tlania Call Center installer starting (source: $REPO_ROOT, dry-run: $DRY_RUN)"

# Debian
if [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    OS_ID="$(. /etc/os-release && echo "${ID:-} ${ID_LIKE:-}")"
else
    OS_ID=""
fi
case " $OS_ID " in
    *" debian "*) ;;
    *) die "this installer supports Debian only (os-release ID: ${OS_ID:-unknown})" ;;
esac
[ -f /etc/debian_version ] || die "/etc/debian_version not found: not a Debian system"
info "OS: Debian $(cat /etc/debian_version)"

# Asterisk version gate
command -v asterisk >/dev/null 2>&1 || die "asterisk not found"
AST_VERSION="$(asterisk -V 2>/dev/null | awk '/^Asterisk/ {print $2; exit}')"
if [ -z "$AST_VERSION" ]; then
    AST_VERSION="$(asterisk -rx 'core show version' 2>/dev/null | awk '/^Asterisk/ {print $2; exit}')"
fi
[ -n "$AST_VERSION" ] || die "cannot detect the Asterisk version (supported majors: ${SUPPORTED_ASTERISK_MAJORS}); nothing was changed"
AST_MAJOR="${AST_VERSION%%.*}"
case " $SUPPORTED_ASTERISK_MAJORS " in
    *" $AST_MAJOR "*) info "Asterisk $AST_VERSION: supported" ;;
    *) die "Asterisk $AST_VERSION is not supported (supported majors: ${SUPPORTED_ASTERISK_MAJORS}); nothing was changed" ;;
esac

# MariaDB client and server
command -v mariadb >/dev/null 2>&1 || die "mariadb client not found"
systemctl is-active --quiet mariadb.service || die "mariadb.service is not active"
id asterisk >/dev/null 2>&1 || die "user asterisk not found"

# Tlania web framework
[ -d "$WEB_MODULES_DIR" ] || die "$WEB_MODULES_DIR not found: is tlania-framework installed?"
[ -x "$MENU_MERGE" ] || die "$MENU_MERGE not found: is tlania-framework installed?"

MISSING_DEPS=""
for p in $APT_DEPS; do
    pkg_installed "$p" || MISSING_DEPS="$MISSING_DEPS $p"
done

# Credentials (D3): never printed, never logged.
MYSQL_ROOT_PWD="$(read_cred mysqlrootpwd)"
AMI_ADMIN_PWD="$(read_cred amiadminpwd)"
if mariadb -uroot -N -B -e 'SELECT 1' >/dev/null 2>&1; then
    DB_ROOT_MODE=socket
elif [ -n "$MYSQL_ROOT_PWD" ] && MYSQL_PWD="$MYSQL_ROOT_PWD" mariadb -uroot -N -B -e 'SELECT 1' >/dev/null 2>&1; then
    DB_ROOT_MODE=password
else
    die "cannot connect to MariaDB as root (unix_socket failed and mysqlrootpwd from /etc/tlania.conf or /etc/issabel.conf did not work)"
fi
info "MariaDB root access: $DB_ROOT_MODE"

if [ -z "$AMI_ADMIN_PWD" ]; then
    warn "amiadminpwd not found in /etc/tlania.conf or /etc/issabel.conf; the dialer will read the AMI user from /etc/asterisk/manager.conf"
elif LC_ALL=C grep -q '[^A-Za-z0-9._~+/@%^*()!#,:=-]' <<<"$AMI_ADMIN_PWD"; then
    # dialerd.conf is parsed with parse_ini_file(): quotes, '$', ';', '\',
    # braces and spaces would be misread, so such a password is not written.
    warn "amiadminpwd contains characters dialerd.conf cannot hold; the dialer will read the AMI user from /etc/asterisk/manager.conf"
    AMI_ADMIN_PWD=""
fi

# ---------------------------------------------------------------------------
# 1. Dependencies
# ---------------------------------------------------------------------------
if [ -n "$MISSING_DEPS" ]; then
    if [ "$DRY_RUN" = true ]; then
        plan "apt-get install:$MISSING_DEPS"
    else
        info "Installing missing packages:$MISSING_DEPS"
        export DEBIAN_FRONTEND=noninteractive
        # A stale package index makes apt-get fail to fetch: refresh it once.
        # shellcheck disable=SC2086
        if ! apt-get install -y --no-install-recommends $MISSING_DEPS; then
            info "apt-get install failed: running apt-get update and retrying"
            apt-get update
            # shellcheck disable=SC2086
            apt-get install -y --no-install-recommends $MISSING_DEPS
        fi
        for p in $MISSING_DEPS; do
            pkg_installed "$p" || die "package $p is still not installed after apt-get"
        done
    fi
else
    info "Dependencies already installed: $APT_DEPS"
fi

# PHP CLI (php8.4-cli runs the dialer and setup/installer.php)
if [ -x "$PHP_BIN" ]; then
    info "PHP: $("$PHP_BIN" -r 'echo PHP_VERSION;')"
elif [ "$DRY_RUN" = true ]; then
    info "$PHP_BIN not found yet: php8.4-cli would be installed first"
else
    die "$PHP_BIN not found"
fi

# ---------------------------------------------------------------------------
# 2. Database and database user
# ---------------------------------------------------------------------------
DB_EXISTS="$(db_query "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='$DB_NAME'")"
DB_TABLES="$(db_query "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$DB_NAME'")"
USER_EXISTS="$(db_query "SELECT COUNT(*) FROM mysql.user WHERE user='$DB_USER' AND host='localhost'")"

# The stored password, when a previous run left one.
STORED_PWD=""
if [ -r "$DB_CONF" ]; then
    STORED_PWD="$(awk -F= '$1 == "dbpass" { sub(/^[^=]*=/, ""); print; exit }' "$DB_CONF")"
fi

if [ "$DRY_RUN" = true ]; then
    if [ "$DB_EXISTS" = 0 ]; then plan "create database $DB_NAME"; else info "Database $DB_NAME exists: kept"; fi
    if [ "$DB_TABLES" = 0 ]; then plan "load $SRC_SQL into $DB_NAME"; else info "Database $DB_NAME has $DB_TABLES tables: schema not reloaded"; fi
    if [ "$USER_EXISTS" = 0 ]; then
        plan "create user $DB_USER@localhost with a random password stored in $DB_CONF"
    elif [ -z "$STORED_PWD" ]; then
        plan "set a new random password for the existing $DB_USER@localhost (no $DB_CONF) and store it in $DB_CONF"
    else
        info "User $DB_USER@localhost exists with a stored password: kept"
    fi
    plan "grant ALL on $DB_NAME.* to $DB_USER@localhost"
else
    if [ "$DB_EXISTS" = 0 ]; then
        info "Creating database $DB_NAME"
        db_query "CREATE DATABASE IF NOT EXISTS \`$DB_NAME\` DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci"
    else
        info "Database $DB_NAME exists: kept"
    fi
    if [ "$DB_TABLES" = 0 ]; then
        info "Loading schema $SRC_SQL"
        db_root "$DB_NAME" < "$SRC_SQL"
        info "Schema loaded: $(db_query "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$DB_NAME'") tables"
    else
        info "Database $DB_NAME has $DB_TABLES tables: schema not reloaded"
    fi

    install -d -m 0750 -o root -g asterisk "$CONF_DIR"

    DB_PWD="$STORED_PWD"
    if [ "$USER_EXISTS" = 0 ]; then
        DB_PWD="$(openssl rand -hex 24)"
        info "Creating database user $DB_USER@localhost with a random password"
    elif [ -z "$DB_PWD" ]; then
        DB_PWD="$(openssl rand -hex 24)"
        info "Database user $DB_USER@localhost exists but $DB_CONF has no password: setting a new random one"
    else
        info "Database user $DB_USER@localhost exists with a stored password: kept"
    fi
    # Safe to re-run: CREATE USER IF NOT EXISTS, then ALTER USER pins the
    # password to the one stored in $DB_CONF (same hash when unchanged), then
    # a GRANT without IDENTIFIED BY. The password goes through stdin only.
    db_root <<<"CREATE USER IF NOT EXISTS '$DB_USER'@'localhost' IDENTIFIED BY '$DB_PWD';
ALTER USER '$DB_USER'@'localhost' IDENTIFIED BY '$DB_PWD';
GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO '$DB_USER'@'localhost';"

    if [ "$DB_PWD" != "$STORED_PWD" ]; then
        tmp="$(mktemp "$CONF_DIR/.db.conf.XXXXXX")"
        printf '; Generated by %s. Database credentials of the dialer.\ndbhost=localhost\ndbuser=%s\ndbpass=%s\n' \
            "$PROG" "$DB_USER" "$DB_PWD" > "$tmp"
        chown root:asterisk "$tmp"
        chmod 0640 "$tmp"
        mv -f "$tmp" "$DB_CONF"
        info "Stored the database password in $DB_CONF"
    fi
    chown root:asterisk "$DB_CONF"
    chmod 0640 "$DB_CONF"

    # Prove the stored credentials work before handing them to the dialer.
    MYSQL_PWD="$DB_PWD" mariadb -u"$DB_USER" -N -B -e 'SELECT 1' "$DB_NAME" >/dev/null \
        || die "login as $DB_USER@localhost with the stored password failed"
    info "Database login as $DB_USER@localhost verified"
fi

# ---------------------------------------------------------------------------
# 3. Dialer files and dialerd.conf
# ---------------------------------------------------------------------------
if [ "$DRY_RUN" = true ]; then
    plan "copy $SRC_DIALER to $DIALER_DIR (asterisk:asterisk), keeping runtime files"
    plan "generate $DIALER_DIR/dialerd.conf (database, AMI and ECCP settings)"
else
    info "Installing the dialer into $DIALER_DIR"
    install -d -m 0755 /opt/tlania
    install -d -m 0755 -o asterisk -g asterisk "$DIALER_DIR"
    # The repository dialerd.conf carries the stock defaults; the deployed one
    # is generated below.
    tar -C "$SRC_DIALER" --exclude=./dialerd.conf -cf - . | tar -C "$DIALER_DIR" --no-same-owner -xf -
    chown -R asterisk:asterisk "$DIALER_DIR"
    chmod 0755 "$DIALER_DIR/dialerd" "$DIALER_DIR/eccp-cert.sh"

    tmp="$(mktemp "$DIALER_DIR/.dialerd.conf.XXXXXX")"
    {
        echo "; Generated by $PROG - changes are overwritten on the next install."
        echo "[database]"
        echo "dbhost=localhost"
        echo "dbuser=$DB_USER"
        echo "dbpass=$DB_PWD"
        echo
        if [ -n "$AMI_ADMIN_PWD" ]; then
            echo "; AMI login used when the call_center database defines none."
            echo "[asterisk]"
            echo "astuser=admin"
            echo "astpass=\"$AMI_ADMIN_PWD\""
            echo
        fi
        echo "; TLS certificate of the ECCP listener (port 20005)."
        echo "[eccp]"
        echo "tls_cert=$ECCP_CERT"
        echo "tls_key=$ECCP_KEY"
    } > "$tmp"
    chown root:asterisk "$tmp"
    chmod 0640 "$tmp"
    mv -f "$tmp" "$DIALER_DIR/dialerd.conf"
    info "Generated $DIALER_DIR/dialerd.conf"
fi

# ---------------------------------------------------------------------------
# 4. ECCP TLS certificate
# ---------------------------------------------------------------------------
if [ -f "$ECCP_CERT" ] && [ -f "$ECCP_KEY" ]; then
    info "ECCP certificate $ECCP_CERT exists: kept"
elif [ "$DRY_RUN" = true ]; then
    plan "reuse the Tlania web certificate (else a self-signed one with SAN) as $ECCP_CERT"
else
    info "Installing the ECCP TLS certificate"
    ECCP_CERT_DIR="$CONF_DIR" ECCP_CERT_MODE=reuse-tlania bash "$DIALER_DIR/eccp-cert.sh" install \
        || die "could not install the ECCP TLS certificate"
fi
if [ "$DRY_RUN" != true ]; then
    # The directory also holds db.conf; keep it root:asterisk (older
    # eccp-cert.sh versions handed it to asterisk).
    chown root:asterisk "$CONF_DIR"
    chmod 0750 "$CONF_DIR"
    runuser -u asterisk -- test -r "$ECCP_KEY" || die "$ECCP_KEY is not readable by asterisk"
    runuser -u asterisk -- test -r "$DIALER_DIR/dialerd.conf" || die "$DIALER_DIR/dialerd.conf is not readable by asterisk"
fi

# ---------------------------------------------------------------------------
# 5. Asterisk app_agent_pool (D1)
# ---------------------------------------------------------------------------
# Agent-type agents (AgentLogin, Agent/NNNN) need app_agent_pool, which Tlania
# ships as "noload => app_agent_pool.so" in modules.conf. A noload always wins
# over a load, also one from modules_custom.conf (checked on Asterisk 24.0.0),
# so that one line is commented out (timestamped backup first; Tlania keeps a
# modified modules.conf on upgrade). The load itself lives in a module-owned
# file included from modules_custom.conf. app_agent_pool declines to load
# without agents.conf, so the [agent-defaults] template of setup/installer.php
# is created when missing. The dialer is started after this step, so it sees
# the module loaded.
AST_ETC=/etc/asterisk
AST_MODULES_CONF="$AST_ETC/modules.conf"
AST_MODULES_CUSTOM="$AST_ETC/modules_custom.conf"
AST_MODULES_OWN="$AST_ETC/modules_callcenter.conf"
AST_MODULES_INCLUDE="#include modules_callcenter.conf"
AST_AGENTS_CONF="$AST_ETC/agents.conf"
NOLOAD_RE='^[[:space:]]*noload[[:space:]]*=>?[[:space:]]*app_agent_pool(\.so)?[[:space:]]*(;.*)?$'

agent_pool_running() {
    local line
    line="$(asterisk -rx 'module show like app_agent_pool' 2>/dev/null | grep 'app_agent_pool\.so' || true)"
    [[ "$line" == *" Running "* && "$line" != *"Not Running"* ]]
}

[ -f "$AST_MODULES_CONF" ] || die "$AST_MODULES_CONF not found"
NOLOAD_ACTIVE=false
grep -Eq "$NOLOAD_RE" "$AST_MODULES_CONF" && NOLOAD_ACTIVE=true
INCLUDE_PRESENT=false
[ -f "$AST_MODULES_CUSTOM" ] && grep -Fxq "$AST_MODULES_INCLUDE" "$AST_MODULES_CUSTOM" && INCLUDE_PRESENT=true
TEMPLATE_PRESENT=false
[ -f "$AST_AGENTS_CONF" ] && grep -Fq '[agent-defaults](!)' "$AST_AGENTS_CONF" && TEMPLATE_PRESENT=true

if [ "$DRY_RUN" = true ]; then
    if [ "$NOLOAD_ACTIVE" = true ]; then
        plan "back up $AST_MODULES_CONF and comment out its 'noload => app_agent_pool.so' line"
    else
        info "$AST_MODULES_CONF has no active noload for app_agent_pool.so: kept"
    fi
    plan "write $AST_MODULES_OWN with 'load => app_agent_pool.so'"
    if [ "$INCLUDE_PRESENT" = true ]; then
        info "$AST_MODULES_CUSTOM already includes modules_callcenter.conf: kept"
    else
        plan "append '$AST_MODULES_INCLUDE' to $AST_MODULES_CUSTOM"
    fi
    if [ "$TEMPLATE_PRESENT" = true ]; then
        info "$AST_AGENTS_CONF already has the [agent-defaults] template: kept"
    else
        plan "add the [agent-defaults] template to $AST_AGENTS_CONF"
    fi
    plan "load app_agent_pool.so in Asterisk and check that it is Running"
else
    if [ "$NOLOAD_ACTIVE" = true ]; then
        bak="$AST_MODULES_CONF.callcenter-bak.$(date '+%Y%m%d%H%M%S')"
        cp -a "$AST_MODULES_CONF" "$bak"
        sed -E -i "s/$NOLOAD_RE/; & ; disabled by $PROG: the Call Center needs app_agent_pool/" "$AST_MODULES_CONF"
        info "Commented out 'noload => app_agent_pool.so' in $AST_MODULES_CONF (backup: $bak)"
    else
        info "$AST_MODULES_CONF has no active noload for app_agent_pool.so: kept"
    fi
    grep -Eq "$NOLOAD_RE" "$AST_MODULES_CONF" && die "could not disable 'noload => app_agent_pool.so' in $AST_MODULES_CONF"

    tmp="$(mktemp "$AST_ETC/.modules_callcenter.conf.XXXXXX")"
    {
        echo "; Generated by $PROG - changes are overwritten on the next install."
        echo "; Included from modules_custom.conf. The Call Center needs app_agent_pool."
        echo "load => app_agent_pool.so"
    } > "$tmp"
    chown asterisk:asterisk "$tmp"
    chmod 0660 "$tmp"
    mv -f "$tmp" "$AST_MODULES_OWN"
    info "Wrote $AST_MODULES_OWN"

    if [ "$INCLUDE_PRESENT" = true ]; then
        info "$AST_MODULES_CUSTOM already includes modules_callcenter.conf: kept"
    else
        if [ ! -f "$AST_MODULES_CUSTOM" ]; then
            install -m 0660 -o asterisk -g asterisk /dev/null "$AST_MODULES_CUSTOM"
        elif [ -s "$AST_MODULES_CUSTOM" ] && [ -n "$(tail -c1 "$AST_MODULES_CUSTOM")" ]; then
            echo >> "$AST_MODULES_CUSTOM"
        fi
        echo "$AST_MODULES_INCLUDE" >> "$AST_MODULES_CUSTOM"
        info "Added '$AST_MODULES_INCLUDE' to $AST_MODULES_CUSTOM"
    fi

    if [ "$TEMPLATE_PRESENT" = true ]; then
        info "$AST_AGENTS_CONF already has the [agent-defaults] template: kept"
    else
        [ -f "$AST_AGENTS_CONF" ] || install -m 0660 -o asterisk -g asterisk /dev/null "$AST_AGENTS_CONF"
        if [ -s "$AST_AGENTS_CONF" ] && [ -n "$(tail -c1 "$AST_AGENTS_CONF")" ]; then
            echo >> "$AST_AGENTS_CONF"
        fi
        printf '[agent-defaults](!)\nmusiconhold=default\nackcall=no\nautologoff=0\nwrapuptime=0\n\n' >> "$AST_AGENTS_CONF"
        info "Added the [agent-defaults] template to $AST_AGENTS_CONF"
    fi

    systemctl is-active --quiet asterisk.service || die "asterisk.service is not active: cannot load app_agent_pool.so"
    if agent_pool_running; then
        info "app_agent_pool.so already running: reloading it"
        asterisk -rx 'module reload app_agent_pool.so' >/dev/null 2>&1 || true
    else
        # A module that declined to load stays listed as "Not Running".
        asterisk -rx 'module unload app_agent_pool.so' >/dev/null 2>&1 || true
        info "Loading app_agent_pool.so"
        asterisk -rx 'module load app_agent_pool.so' || true
    fi
    agent_pool_running || die "app_agent_pool.so is not running after 'module load'; see /var/log/asterisk/full"
    info "app_agent_pool.so is running"
fi

# ---------------------------------------------------------------------------
# 6. Dialplan contexts and the callcenter_hold parking lot
# ---------------------------------------------------------------------------
# setup/installer.php owns this configuration: its config part (the contexts
# [llamada_agendada], [agent-login], [agents], [atxfer-*], [cbxfer-*] in
# extensions_custom.conf, the [callcenter_hold] lot in
# res_parking_custom_general.conf and the agents.conf checks) runs without
# the staged Issabel package, so it is run as is. It replaces its own
# marker-delimited block and keeps every other line, so a second run leaves
# one copy. Each file is backed up first; the backup is kept only when the
# file changed.
AST_EXT_CUSTOM="$AST_ETC/extensions_custom.conf"
AST_PARK_CUSTOM="$AST_ETC/res_parking_custom_general.conf"
SRC_INSTALLER_PHP="$REPO_ROOT/setup/installer.php"
# installer.php loads the database schema when this file exists.
ISSABEL_STAGED_SQL=/tmp/new_module/callcenter/setup/call_center.sql
EXT_MARKER_BEGIN='; BEGIN ISSABEL CALL-CENTER CONTEXTS DO NOT REMOVE THIS LINE'
EXT_MARKER_END='; END ISSABEL CALL-CENTER CONTEXTS DO NOT REMOVE THIS LINE'
PARK_MARKER_BEGIN='; BEGIN ISSABEL CALL-CENTER PARKING LOT DO NOT REMOVE THIS LINE'
PARK_MARKER_END='; END ISSABEL CALL-CENTER PARKING LOT DO NOT REMOVE THIS LINE'

# Number of lines of file $1 equal to $2 (0 when the file is missing).
count_lines() {
    if [ -f "$1" ]; then
        grep -Fxc -- "$2" "$1" || true
    else
        echo 0
    fi
}

# A file must hold no marker pair or exactly one: installer.php cannot tell
# which of two blocks to replace.
check_markers() {
    local f="$1" b="$2" e="$3" nb ne
    nb="$(count_lines "$f" "$b")"
    ne="$(count_lines "$f" "$e")"
    [ "$nb" = "$ne" ] && [ "$nb" -le 1 ] \
        || die "$f has $nb begin and $ne end Call Center marker lines; fix it by hand (one pair at most)"
}

[ -f "$SRC_INSTALLER_PHP" ] || die "cannot find $SRC_INSTALLER_PHP"
check_markers "$AST_EXT_CUSTOM" "$EXT_MARKER_BEGIN" "$EXT_MARKER_END"
check_markers "$AST_PARK_CUSTOM" "$PARK_MARKER_BEGIN" "$PARK_MARKER_END"
[ -e "$ISSABEL_STAGED_SQL" ] \
    && die "$ISSABEL_STAGED_SQL exists: setup/installer.php would load it into the database; remove /tmp/new_module/callcenter first"

if [ "$DRY_RUN" = true ]; then
    plan "back up $AST_EXT_CUSTOM, $AST_PARK_CUSTOM and $AST_AGENTS_CONF and run setup/installer.php (config part only)"
    plan "write the Call Center contexts block in $AST_EXT_CUSTOM and the [callcenter_hold] lot block in $AST_PARK_CUSTOM"
    plan "run 'dialplan reload' and 'module reload res_parking' and check the contexts and the lot"
else
    systemctl is-active --quiet asterisk.service || die "asterisk.service is not active: cannot install the Call Center dialplan"
    for f in "$AST_EXT_CUSTOM" "$AST_PARK_CUSTOM"; do
        [ -f "$f" ] || install -m 0660 -o asterisk -g asterisk /dev/null "$f"
    done

    ts="$(date '+%Y%m%d%H%M%S')"
    declare -A cfg_bak=()
    for f in "$AST_EXT_CUSTOM" "$AST_PARK_CUSTOM" "$AST_AGENTS_CONF"; do
        [ -f "$f" ] || continue
        cfg_bak["$f"]="$f.callcenter-bak.$ts"
        cp -a "$f" "${cfg_bak[$f]}"
    done

    info "Installing the Call Center dialplan contexts and parking lot (setup/installer.php)"
    php_rc=0
    php_out="$(cd "$REPO_ROOT/setup" && "$PHP_BIN" "$SRC_INSTALLER_PHP" 2>&1)" || php_rc=$?
    [ -n "$php_out" ] && printf '%s\n' "$php_out" | sed 's/^/  installer.php: /'
    if [ "$php_rc" -ne 0 ] || grep -Eq '^(ERR|(PHP )?(Fatal error|Parse error|Warning|Deprecated))' <<<"$php_out"; then
        die "setup/installer.php failed (exit $php_rc); backups: ${cfg_bak[*]}"
    fi

    for f in "${!cfg_bak[@]}"; do
        if cmp -s "$f" "${cfg_bak[$f]}"; then
            rm -f "${cfg_bak[$f]}"
            info "$f unchanged"
        else
            info "$f updated (backup: ${cfg_bak[$f]})"
        fi
    done
    unset cfg_bak

    [ "$(count_lines "$AST_EXT_CUSTOM" "$EXT_MARKER_BEGIN")" = 1 ] && [ "$(count_lines "$AST_EXT_CUSTOM" "$EXT_MARKER_END")" = 1 ] \
        || die "$AST_EXT_CUSTOM does not hold exactly one Call Center contexts block"
    [ "$(count_lines "$AST_PARK_CUSTOM" "$PARK_MARKER_BEGIN")" = 1 ] && [ "$(count_lines "$AST_PARK_CUSTOM" "$PARK_MARKER_END")" = 1 ] \
        || die "$AST_PARK_CUSTOM does not hold exactly one Call Center parking lot block"

    asterisk -rx 'dialplan reload' >/dev/null || die "'dialplan reload' failed"
    asterisk -rx 'module reload res_parking' >/dev/null || die "'module reload res_parking' failed"

    # Output is captured before grep: with pipefail, 'grep -q' quitting early
    # would make the asterisk side of a pipe fail with SIGPIPE. A reload may
    # still be finishing, so each check is retried for a few seconds.
    # Usage: ast_check <fixed|regex> <pattern> <CLI command>
    ast_check() {
        local mode="$1" pattern="$2" cmd="$3" out i
        for i in 1 2 3 4 5; do
            out="$(asterisk -rx "$cmd" 2>/dev/null || true)"
            if [ "$mode" = fixed ]; then
                grep -Fq -- "$pattern" <<<"$out" && return 0
            else
                grep -Eq -- "$pattern" <<<"$out" && return 0
            fi
            sleep 1
        done
        return 1
    }
    for ctx in llamada_agendada agent-login agents atxfer-complete atxfer-hold atxfer-rebridge \
               atxfer-consult atxfer-consult-answered atxfer-unhold atxfer-cancel-consult atxfer-bridge \
               cbxfer-consult cbxfer-consult-answered cbxfer-cancel-consult cbxfer-done; do
        ast_check fixed "Context '$ctx' created by 'pbx_config'" "dialplan show $ctx" \
            || die "context [$ctx] is not loaded after 'dialplan reload'; see /var/log/asterisk/full"
    done
    info "Call Center dialplan contexts loaded"
    ast_check regex '^Parking Spaces[[:space:]]*:[[:space:]]*70001-70100$' 'parking show callcenter_hold' \
        || die "parking lot callcenter_hold is not loaded after 'module reload res_parking'; see /var/log/asterisk/full"
    info "Parking lot callcenter_hold loaded (spaces 70001-70100)"
fi

# ---------------------------------------------------------------------------
# 7. systemd unit
# ---------------------------------------------------------------------------
if [ "$DRY_RUN" = true ]; then
    plan "install $UNIT_FILE, daemon-reload, enable and (re)start $UNIT_NAME"
    plan "install $DIALER_HELPER (root:root 0755)"
    plan "install $DNC_CLI (root:root 0755)"
else
    info "Installing $DIALER_HELPER"
    install -o root -g root -m 0755 "$SRC_HELPER" "$DIALER_HELPER"
    info "Installing $DNC_CLI"
    install -o root -g root -m 0755 "$SRC_DNC_CLI" "$DNC_CLI"
    info "Installing $UNIT_FILE"
    install -m 0644 "$SRC_UNIT" "$UNIT_FILE"
    systemctl daemon-reload
    systemctl enable "$UNIT_NAME.service"
    if systemctl is-active --quiet "$UNIT_NAME.service"; then
        info "Restarting $UNIT_NAME"
        systemctl restart "$UNIT_NAME.service"
    else
        info "Starting $UNIT_NAME"
        systemctl start "$UNIT_NAME.service"
    fi
    sleep 5
    systemctl is-active --quiet "$UNIT_NAME.service" || die "$UNIT_NAME did not stay active; see journalctl -u $UNIT_NAME and $DIALER_DIR/dialerd.log"
    info "$UNIT_NAME is active"
fi

# ---------------------------------------------------------------------------
# 8. Web modules
# ---------------------------------------------------------------------------
# Every module directory is copied over the installed one: files of the
# release are replaced, other files in /var/www/html/modules are kept.
# The modules read the database password from $DB_CONF at run time
# (modules/agent_console/libs/callcenter_db.lib.php), so no credential is
# written under the web root.
if [ "$DRY_RUN" = true ]; then
    plan "copy $SRC_MODULES/* to $WEB_MODULES_DIR (asterisk:asterisk)"
else
    info "Installing the web modules into $WEB_MODULES_DIR"
    n=0
    for d in "$SRC_MODULES"/*/; do
        m="$(basename "$d")"
        install -d -m 0755 -o asterisk -g asterisk "$WEB_MODULES_DIR/$m"
        tar -C "$d" -cf - . | tar -C "$WEB_MODULES_DIR/$m" --no-same-owner -xf -
        chown -R asterisk:asterisk "$WEB_MODULES_DIR/$m"
        n=$((n + 1))
    done
    # Files dropped from the release. agent_console/libs/paloSantoDB.class.php
    # was an unused copy of the framework paloDB; Tlania puts the module libs/
    # first on include_path, so a bare require of it would shadow the system one.
    rm -f "$WEB_MODULES_DIR/agent_console/libs/paloSantoDB.class.php"
    info "Installed $n web modules"
    # Clear PHP-FPM OPcache so upgraded PHP and .lang files take effect immediately.
    if [ -d /run/systemd/system ] && systemctl is-active -q php8.4-fpm.service 2>/dev/null; then
        systemctl reload php8.4-fpm.service
        info "Reloaded php8.4-fpm (OPcache refreshed)"
    fi
fi

# ---------------------------------------------------------------------------
# 9. Menu
# ---------------------------------------------------------------------------
# tlania-module-sync takes the module version from dpkg-query, so a checkout
# install cannot use it: stage the module files outside its directory and
# merge the menu directly, as tlania-module-sync does. tlania-menumerge
# updates menu entries that already exist, so a second run adds no rows.
if [ "$DRY_RUN" = true ]; then
    plan "stage menu.xml, module.conf and VERSION in $MODULE_STAGE_DIR"
    plan "merge the Call Center menu with $MENU_MERGE"
else
    info "Staging the module files in $MODULE_STAGE_DIR"
    install -d -m 0755 "$MODULE_STAGE_DIR"
    install -m 0644 "$SRC_MENU" "$MODULE_STAGE_DIR/menu.xml"
    install -m 0644 "$SRC_VERSION" "$MODULE_STAGE_DIR/VERSION"
    tmp="$(mktemp "$MODULE_STAGE_DIR/.module.conf.XXXXXX")"
    {
        echo "# Generated by $PROG. Same format as /usr/share/tlania/module_installer/<pkg>/module.conf."
        echo "menu_remove=call_center"
        echo "installer=none"
    } > "$tmp"
    chmod 0644 "$tmp"
    mv -f "$tmp" "$MODULE_STAGE_DIR/module.conf"

    info "Merging the Call Center menu"
    "$MENU_MERGE" "$MODULE_STAGE_DIR/menu.xml" || die "$MENU_MERGE $MODULE_STAGE_DIR/menu.xml failed"
fi

# ---------------------------------------------------------------------------
# 10. Apache snippet for the agent console Server-Sent Events
# ---------------------------------------------------------------------------
# Tlania sends *.php to the "tlania" php-fpm pool (conf-available/tlania.conf).
# The snippet adds a named worker on the same socket with flushpackets=on and
# a one-hour timeout, used only for index.php?serverevents=true, so the agent
# console events are not buffered or cut by the default handler. A failure
# here is reported with an ERR line and does not stop the install: the rest of
# the module works without it.
SSE_MODS_MISSING=""
for mod in proxy proxy_fcgi; do
    [ -e "/etc/apache2/mods-enabled/$mod.load" ] || SSE_MODS_MISSING="$SSE_MODS_MISSING $mod"
done
SSE_CONF_STATE=unchanged
if [ ! -f "$SSE_CONF" ]; then
    SSE_CONF_STATE=new
elif ! cmp -s "$SRC_SSE" "$SSE_CONF"; then
    SSE_CONF_STATE=changed
fi
SSE_ENABLED=false
[ -e "$SSE_LINK" ] && SSE_ENABLED=true

if ! command -v a2enconf >/dev/null 2>&1 || ! command -v apache2ctl >/dev/null 2>&1; then
    err "a2enconf or apache2ctl not found: $SSE_CONF not installed (agent console events will be buffered)"
elif [ "$DRY_RUN" = true ]; then
    if [ -n "$SSE_MODS_MISSING" ]; then plan "a2enmod$SSE_MODS_MISSING"; else info "Apache modules proxy and proxy_fcgi already enabled"; fi
    if [ "$SSE_CONF_STATE" = unchanged ]; then
        info "SSE conf $SSE_CONF unchanged"
    else
        plan "install $SRC_SSE as $SSE_CONF ($SSE_CONF_STATE)"
    fi
    if [ "$SSE_ENABLED" = true ]; then info "SSE conf $SSE_CONF_NAME already enabled"; else plan "a2enconf $SSE_CONF_NAME"; fi
    if [ -n "$SSE_MODS_MISSING" ] || [ "$SSE_CONF_STATE" != unchanged ] || [ "$SSE_ENABLED" != true ]; then
        plan "run 'apache2ctl configtest' and 'systemctl reload apache2' (restore the previous state if configtest fails)"
    else
        info "SSE step: nothing to change, apache2 would not be reloaded"
    fi
else
    info "Installing the agent console SSE Apache snippet ($SSE_CONF)"
    sse_bak=""
    sse_mods_enabled=""
    sse_enabled_now=false
    sse_ok=true
    if [ "$SSE_CONF_STATE" = changed ]; then
        sse_bak="$(mktemp /etc/apache2/conf-available/.$SSE_CONF_NAME.conf.bak.XXXXXX)"
        cp -a "$SSE_CONF" "$sse_bak"
    fi
    if [ "$SSE_CONF_STATE" != unchanged ]; then
        tmp="$(mktemp /etc/apache2/conf-available/.$SSE_CONF_NAME.conf.XXXXXX)"
        cp "$SRC_SSE" "$tmp"
        chmod 0644 "$tmp"
        mv -f "$tmp" "$SSE_CONF"
        info "SSE conf $SSE_CONF $SSE_CONF_STATE: installed"
    else
        info "SSE conf $SSE_CONF unchanged"
    fi
    for mod in $SSE_MODS_MISSING; do
        if a2enmod -q "$mod" >/dev/null; then
            sse_mods_enabled="$sse_mods_enabled $mod"
            info "Enabled Apache module $mod"
        else
            err "a2enmod $mod failed"
            sse_ok=false
        fi
    done
    if [ "$SSE_ENABLED" = true ]; then
        info "SSE conf $SSE_CONF_NAME already enabled"
    elif a2enconf -q "$SSE_CONF_NAME" >/dev/null; then
        sse_enabled_now=true
        info "Enabled $SSE_CONF_NAME (a2enconf)"
    else
        err "a2enconf $SSE_CONF_NAME failed"
        sse_ok=false
    fi

    if [ "$SSE_CONF_STATE" = unchanged ] && [ -z "$sse_mods_enabled" ] && [ "$sse_enabled_now" = false ] && [ "$sse_ok" = true ]; then
        info "SSE step: nothing changed, apache2 not reloaded"
    else
        sse_test_rc=0
        if [ "$sse_ok" = true ]; then
            sse_test="$(apache2ctl configtest 2>&1)" || sse_test_rc=$?
        else
            sse_test_rc=1
            sse_test="(skipped: a2enmod or a2enconf failed)"
        fi
        if [ "$sse_test_rc" -eq 0 ]; then
            info "apache2ctl configtest: $(tail -n1 <<<"$sse_test")"
            if systemctl is-active --quiet apache2.service; then
                if systemctl reload apache2.service; then
                    info "apache2 reloaded"
                else
                    err "systemctl reload apache2 failed; see journalctl -u apache2"
                fi
            else
                warn "apache2 is not active: not reloaded (the snippet applies at its next start)"
            fi
        else
            printf '%s\n' "$sse_test" | sed 's/^/  apache2ctl: /' >&2
            if [ "$sse_enabled_now" = true ]; then a2disconf -q "$SSE_CONF_NAME" >/dev/null || true; fi
            for mod in $sse_mods_enabled; do a2dismod -q -f "$mod" >/dev/null || true; done
            if [ -n "$sse_bak" ]; then
                mv -f "$sse_bak" "$SSE_CONF"
                sse_bak=""
            elif [ "$SSE_CONF_STATE" = new ]; then
                rm -f "$SSE_CONF"
            fi
            err "apache2ctl configtest failed with the SSE snippet: previous Apache state restored, apache2 not reloaded; agent console events may be buffered"
        fi
    fi
    if [ -n "$sse_bak" ]; then rm -f "$sse_bak"; fi
fi

# ---------------------------------------------------------------------------
# 11. Log directory and logrotate rules
# ---------------------------------------------------------------------------
# The web modules write $MODULE_LOG_DIR/debug.log from the php-fpm "tlania"
# pool, which runs as asterisk. dialerd reopens dialerd.log on SIGHUP and
# keeps running, so the dialer rule only signals it (see
# setup/tlania-dialer.logrotate). The Issabel rule setup/issabeldialer.logrotate
# points at /opt/issabel and is not used here.
if [ "$DRY_RUN" = true ]; then
    plan "create $MODULE_LOG_DIR (asterisk:asterisk 0750)"
else
    info "Creating $MODULE_LOG_DIR (asterisk:asterisk 0750)"
    install -d -o asterisk -g asterisk -m 0750 "$MODULE_LOG_DIR"
fi
# Usage: install_logrotate <source> <target>
install_logrotate() {
    local src="$1" dst="$2" tmp
    if [ -f "$dst" ] && cmp -s "$src" "$dst"; then
        if [ "$DRY_RUN" != true ]; then
            chown root:root "$dst"
            chmod 0644 "$dst"
        fi
        info "logrotate rule $dst unchanged"
        return 0
    fi
    if [ "$DRY_RUN" = true ]; then
        plan "install $src as $dst (root:root 0644)"
        return 0
    fi
    install -d -m 0755 "$LOGROTATE_DIR"
    tmp="$(mktemp "$LOGROTATE_DIR/.$(basename "$dst").XXXXXX")"
    cp "$src" "$tmp"
    chown root:root "$tmp"
    chmod 0644 "$tmp"
    mv -f "$tmp" "$dst"
    info "Installed logrotate rule $dst"
}
install_logrotate "$SRC_LOGROTATE_DIALER" "$LOGROTATE_DIALER"
install_logrotate "$SRC_LOGROTATE_MODULES" "$LOGROTATE_MODULES"

# ---------------------------------------------------------------------------
# 12. Firewall report (ECCP, TCP 20005)
# ---------------------------------------------------------------------------
# Read-only: tlania-security owns the firewall (rules in
# /var/www/db/iptables.db, loaded by fwconfig into the nftables table
# inet tlania). Its tlania_input chain accepts loopback and ends with a
# reject, so 20005 is local-only unless an administrator adds a rule (see
# docs/tlania-firewall.md). Nothing is added here, so there is nothing for
# the remover to delete.
FWCONFIG=/usr/share/tlania/privileged/fwconfig
if [ ! -x "$FWCONFIG" ] || ! command -v nft >/dev/null 2>&1; then
    warn "Tlania firewall (fwconfig/nft) not found: check that TCP 20005 (ECCP) is not reachable from untrusted networks"
elif ! "$FWCONFIG" --isactive >/dev/null 2>&1; then
    warn "Tlania firewall is disabled: TCP 20005 (ECCP) is reachable from any host; enable it in Security > Firewall (see docs/tlania-firewall.md)"
else
    FW_ECCP_RULES="$(nft list chain inet tlania tlania_input 2>/dev/null | grep -E 'dport ([^ ]*[{ ,])?20005([-, }]|$)' | sed 's/^[[:space:]]*//' || true)"
    if [ -n "$FW_ECCP_RULES" ]; then
        info "Tlania firewall enabled; existing rules for TCP 20005 (ECCP), not managed by this installer:"
        printf '%s\n' "$FW_ECCP_RULES" | while IFS= read -r line; do info "  $line"; done
    else
        info "Tlania firewall enabled; TCP 20005 (ECCP) is reachable from this host only (no rule added)"
    fi
fi

unset MYSQL_ROOT_PWD AMI_ADMIN_PWD DB_PWD STORED_PWD
if [ "$DRY_RUN" = true ]; then
    info "Dry run finished: nothing was changed"
else
    info "Tlania Call Center installation finished"
fi
