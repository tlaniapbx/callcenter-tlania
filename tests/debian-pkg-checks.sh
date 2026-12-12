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

# Verification suite for tlania-callcenter Debian packaging:
#   1. POSIX sh syntax check on debian/prerm, debian/postinst, debian/postrm.
#   2. Isolated mktemp -d tests for debian/prerm (failing/missing/succeeding
#      remove script, upgrade/deconfigure/failed-upgrade, unknown argument).
#   3. Isolated mktemp -d tests for debian/postinst (inactive mariadb/asterisk/
#      both, both active, non-systemd environment, abort-*, unknown argument).
#   4. End-to-end dpkg-buildpackage -us -uc -b inside a debian:13 Docker
#      container against a read-only mktemp -d scratch copy of the repository,
#      plus dpkg-deb --info, dpkg-deb --contents, and control archive checks.
#
# Usage: bash tests/debian-pkg-checks.sh
# Exit code: 0 when every check passes, 1 otherwise.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

failures=0
passed=0

ok()   { echo "  ok   $*"; passed=$((passed + 1)); }
fail() { echo "  FAIL $*" >&2; failures=$((failures + 1)); }

# Prepare a sandbox with a mock systemctl and a copy of a Debian maintainer
# script whose three fixed system paths are redirected into the sandbox.
prepare_sandbox() {
    local sb="$1" script_name="$2"
    mkdir -p "$sb/bin" "$sb/pkg/build/tlania" "$sb/run-systemd" "$sb/etc-systemd"
    cat > "$sb/bin/systemctl" <<'EOF'
#!/bin/sh
echo "$*" >> "$MOCK_SYSTEMCTL_LOG"
case "$1" in
    cat)       [ "${MOCK_UNIT_EXISTS:-1}" = "1" ] && exit 0 || exit 1 ;;
    is-active) shift; [ "${1:-}" = "--quiet" ] && shift
               case " ${MOCK_ACTIVE_SERVICES:-} " in *" ${1:-} "*) exit 0 ;; *) exit 3 ;; esac ;;
    *)         exit 0 ;;
esac
EOF
    chmod 0755 "$sb/bin/systemctl"
    sed \
        -e "s|^PKGDIR=/usr/share/tlania/module_installer/tlania-callcenter\$|PKGDIR=${sb}/pkg|" \
        -e "s|/run/systemd/system|${sb}/run-systemd|g" \
        -e "s|/etc/systemd/system|${sb}/etc-systemd|g" \
        "$REPO_ROOT/debian/$script_name" > "$sb/$script_name"
    chmod 0755 "$sb/$script_name"
}

write_stub() {
    local path="$1" body="$2"
    printf '#!/usr/bin/env bash\n%s\n' "$body" > "$path"
    chmod 0755 "$path"
}

# ---------------------------------------------------------------------------
# 1. Maintainer script syntax check
# ---------------------------------------------------------------------------
echo "1. Maintainer script syntax check (sh -n)"
syntax_err="$(sh -n "$REPO_ROOT/debian/prerm" "$REPO_ROOT/debian/postinst" "$REPO_ROOT/debian/postrm" 2>&1)"
if [ $? -eq 0 ] && [ -z "$syntax_err" ]; then
    ok "sh -n debian/prerm debian/postinst debian/postrm"
else
    fail "sh -n failed: $syntax_err"
fi

# ---------------------------------------------------------------------------
# 2. debian/prerm behavior (isolated harness)
# ---------------------------------------------------------------------------
echo "2. debian/prerm behavior (isolated harness)"

# 2a. Failing remove-tlania-callcenter.sh logs warning and exits 0
sb="$WORK_DIR/prerm-fail"; prepare_sandbox "$sb" prerm
write_stub "$sb/pkg/build/tlania/remove-tlania-callcenter.sh" \
    "touch '$sb/remove.called'; echo 'simulated remove failure' >&2; exit 1"
MOCK_SYSTEMCTL_LOG="$sb/sc.log" MOCK_UNIT_EXISTS=1 PATH="$sb/bin:$PATH" \
    sh "$sb/prerm" remove >"$sb/out" 2>"$sb/err"; rc=$?
err_txt="$(cat "$sb/err")"
if [ "$rc" -eq 0 ] && [ -f "$sb/remove.called" ] && grep -iq 'warning' <<<"$err_txt" \
    && grep -Fq 'stop tlania-dialer.service' "$sb/sc.log" \
    && grep -Fq 'disable tlania-dialer.service' "$sb/sc.log"; then
    ok "prerm remove with failing remove script stops/disables dialer, warns on stderr, exits 0"
else
    fail "prerm remove failing script: exit=$rc, called=$([ -f "$sb/remove.called" ] && echo yes || echo no), stderr='$err_txt'"
fi

# 2b. Missing remove-tlania-callcenter.sh logs warning and exits 0
sb="$WORK_DIR/prerm-missing"; prepare_sandbox "$sb" prerm
MOCK_SYSTEMCTL_LOG="$sb/sc.log" MOCK_UNIT_EXISTS=1 PATH="$sb/bin:$PATH" \
    sh "$sb/prerm" remove >"$sb/out" 2>"$sb/err"; rc=$?
err_txt="$(cat "$sb/err")"
if [ "$rc" -eq 0 ] && grep -iq 'warning' <<<"$err_txt" \
    && grep -Fq 'stop tlania-dialer.service' "$sb/sc.log" \
    && grep -Fq 'disable tlania-dialer.service' "$sb/sc.log"; then
    ok "prerm remove with missing remove script warns on stderr and exits 0"
else
    fail "prerm remove missing script: exit=$rc, stderr='$err_txt'"
fi

# 2c. PRESERVE: succeeding remove-tlania-callcenter.sh exits 0 cleanly
sb="$WORK_DIR/prerm-ok"; prepare_sandbox "$sb" prerm
write_stub "$sb/pkg/build/tlania/remove-tlania-callcenter.sh" "touch '$sb/remove.called'; exit 0"
MOCK_SYSTEMCTL_LOG="$sb/sc.log" MOCK_UNIT_EXISTS=1 PATH="$sb/bin:$PATH" \
    sh "$sb/prerm" remove >"$sb/out" 2>"$sb/err"; rc=$?
if [ "$rc" -eq 0 ] && [ -f "$sb/remove.called" ] && [ -z "$(cat "$sb/err")" ]; then
    ok "prerm remove with succeeding remove script exits 0 with clean stderr"
else
    fail "prerm remove ok script: exit=$rc, stderr='$(cat "$sb/err")'"
fi

# 2d. PRESERVE: upgrade / deconfigure / failed-upgrade stop dialer only
for action in upgrade deconfigure failed-upgrade; do
    sb="$WORK_DIR/prerm-$action"; prepare_sandbox "$sb" prerm
    write_stub "$sb/pkg/build/tlania/remove-tlania-callcenter.sh" "touch '$sb/remove.called'; exit 0"
    MOCK_SYSTEMCTL_LOG="$sb/sc.log" MOCK_UNIT_EXISTS=1 PATH="$sb/bin:$PATH" \
        sh "$sb/prerm" "$action" >/dev/null 2>"$sb/err"; rc=$?
    if [ "$rc" -eq 0 ] && [ ! -f "$sb/remove.called" ] \
        && grep -Fq 'stop tlania-dialer.service' "$sb/sc.log" \
        && ! grep -Fq 'disable tlania-dialer.service' "$sb/sc.log"; then
        ok "prerm $action stops dialer without disabling or running remove script"
    else
        fail "prerm $action: exit=$rc, called=$([ -f "$sb/remove.called" ] && echo yes || echo no)"
    fi
done

# 2e. PRESERVE: unknown argument exits 1
sb="$WORK_DIR/prerm-unknown"; prepare_sandbox "$sb" prerm
MOCK_SYSTEMCTL_LOG="$sb/sc.log" PATH="$sb/bin:$PATH" \
    sh "$sb/prerm" bogus >/dev/null 2>"$sb/err"; rc=$?
err_txt="$(cat "$sb/err")"
if [ "$rc" -eq 1 ] && grep -Fq "prerm called with unknown argument 'bogus'" <<<"$err_txt"; then
    ok "prerm unknown argument exits 1 with stderr diagnostic"
else
    fail "prerm unknown argument: exit=$rc, stderr='$err_txt'"
fi

# ---------------------------------------------------------------------------
# 3. debian/postinst behavior (isolated harness)
# ---------------------------------------------------------------------------
echo "3. debian/postinst behavior (isolated harness)"

# 3a-3c. Inactive service pre-check cases
for spec in \
    "no-mariadb|asterisk.service|mariadb.service|asterisk.service" \
    "no-asterisk|mariadb.service|asterisk.service|mariadb.service" \
    "no-both||mariadb.service asterisk.service|"; do
    IFS='|' read -r tag active expect_present expect_absent <<<"$spec"
    sb="$WORK_DIR/postinst-$tag"; prepare_sandbox "$sb" postinst
    write_stub "$sb/pkg/build/tlania/install-tlania-callcenter.sh" "printf '%s\n' \"\$*\" > '$sb/installer.called'; exit 0"
    MOCK_SYSTEMCTL_LOG="$sb/sc.log" MOCK_ACTIVE_SERVICES="$active" PATH="$sb/bin:$PATH" \
        sh "$sb/postinst" configure >"$sb/out" 2>"$sb/err"; rc=$?
    err_txt="$(cat "$sb/err")"
    match_ok=1
    for svc in $expect_present; do grep -Fq "$svc" <<<"$err_txt" || match_ok=0; done
    for svc in $expect_absent;  do ! grep -Fq "$svc" <<<"$err_txt" || match_ok=0; done
    if [ "$rc" -ne 0 ] && [ ! -f "$sb/installer.called" ] && [ "$match_ok" -eq 1 ]; then
        ok "postinst configure ($tag) fails cleanly naming inactive service(s) without running installer"
    else
        fail "postinst configure ($tag): exit=$rc, called=$([ -f "$sb/installer.called" ] && echo yes || echo no), stderr='$err_txt'"
    fi
done

# 3d. PRESERVE: both active -> runs installer -l
sb="$WORK_DIR/postinst-ok"; prepare_sandbox "$sb" postinst
write_stub "$sb/pkg/build/tlania/install-tlania-callcenter.sh" "printf '%s\n' \"\$*\" > '$sb/installer.called'; exit 0"
MOCK_SYSTEMCTL_LOG="$sb/sc.log" MOCK_ACTIVE_SERVICES="mariadb.service asterisk.service" PATH="$sb/bin:$PATH" \
    sh "$sb/postinst" configure >"$sb/out" 2>"$sb/err"; rc=$?
if [ "$rc" -eq 0 ] && [ -f "$sb/installer.called" ] && [ "$(cat "$sb/installer.called")" = "-l" ]; then
    ok "postinst configure with active mariadb & asterisk runs installer -l and exits 0"
else
    fail "postinst active services: exit=$rc, stderr='$(cat "$sb/err")'"
fi

# 3e. Non-systemd environment (/run/systemd/system absent) -> runs installer -l
sb="$WORK_DIR/postinst-nosystemd"; prepare_sandbox "$sb" postinst
rmdir "$sb/run-systemd"
write_stub "$sb/pkg/build/tlania/install-tlania-callcenter.sh" "printf '%s\n' \"\$*\" > '$sb/installer.called'; exit 0"
MOCK_SYSTEMCTL_LOG="$sb/sc.log" MOCK_ACTIVE_SERVICES="" PATH="$sb/bin:$PATH" \
    sh "$sb/postinst" configure >"$sb/out" 2>"$sb/err"; rc=$?
if [ "$rc" -eq 0 ] && [ -f "$sb/installer.called" ] && [ "$(cat "$sb/installer.called")" = "-l" ]; then
    ok "postinst configure without /run/systemd/system skips service pre-check and runs installer -l"
else
    fail "postinst without systemd: exit=$rc, stderr='$(cat "$sb/err")'"
fi

# 3f. PRESERVE: abort-upgrade / abort-remove / abort-deconfigure start dialer
for action in abort-upgrade abort-remove abort-deconfigure; do
    sb="$WORK_DIR/postinst-$action"; prepare_sandbox "$sb" postinst
    touch "$sb/etc-systemd/tlania-dialer.service"
    write_stub "$sb/pkg/build/tlania/install-tlania-callcenter.sh" "touch '$sb/installer.called'; exit 0"
    MOCK_SYSTEMCTL_LOG="$sb/sc.log" PATH="$sb/bin:$PATH" \
        sh "$sb/postinst" "$action" >/dev/null 2>"$sb/err"; rc=$?
    if [ "$rc" -eq 0 ] && [ ! -f "$sb/installer.called" ] \
        && grep -Fq 'start tlania-dialer.service' "$sb/sc.log"; then
        ok "postinst $action starts dialer unit without running installer"
    else
        fail "postinst $action: exit=$rc, called=$([ -f "$sb/installer.called" ] && echo yes || echo no)"
    fi
done

# 3g. PRESERVE: unknown argument exits 1
sb="$WORK_DIR/postinst-unknown"; prepare_sandbox "$sb" postinst
MOCK_SYSTEMCTL_LOG="$sb/sc.log" PATH="$sb/bin:$PATH" \
    sh "$sb/postinst" bogus >/dev/null 2>"$sb/err"; rc=$?
err_txt="$(cat "$sb/err")"
if [ "$rc" -eq 1 ] && grep -Fq "postinst called with unknown argument 'bogus'" <<<"$err_txt"; then
    ok "postinst unknown argument exits 1 with stderr diagnostic"
else
    fail "postinst unknown argument: exit=$rc, stderr='$err_txt'"
fi

# ---------------------------------------------------------------------------
# 4. dpkg-buildpackage -us -uc -b in debian:13 Docker container
# ---------------------------------------------------------------------------
echo "4. dpkg-buildpackage -us -uc -b in debian:13 container (scratch copy)"

PARENT_DIR="$(dirname "$REPO_ROOT")"
artifact_snapshot() {
    find "$REPO_ROOT" "$PARENT_DIR" -maxdepth 1 \
        \( -name '*.deb' -o -name '*.changes' -o -name '*.buildinfo' \) 2>/dev/null | LC_ALL=C sort
}
artifacts_before="$(artifact_snapshot)"

if ! command -v docker >/dev/null 2>&1; then
    fail "docker command not found; cannot verify dpkg-buildpackage in debian:13"
else
    SCRATCH_SRC="$WORK_DIR/src"
    mkdir -p "$SCRATCH_SRC"
    cp -a "$REPO_ROOT/VERSION" "$REPO_ROOT/menu.xml" "$REPO_ROOT/modules" \
        "$REPO_ROOT/setup" "$REPO_ROOT/build" "$REPO_ROOT/debian" "$SCRATCH_SRC/"
    rm -rf "$SCRATCH_SRC/debian/tlania-callcenter" "$SCRATCH_SRC/debian/tmp" \
        "$SCRATCH_SRC/debian/files" "$SCRATCH_SRC/debian/"*.substvars

    DOCKER_LOG="$WORK_DIR/docker-build.log"
    docker run --rm -v "$SCRATCH_SRC:/src:ro" debian:13 sh -eu -c '
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends build-essential dpkg-dev make >/dev/null

mkdir -p /tmp/pkgbuild
cp -a /src /tmp/pkgbuild/src
cd /tmp/pkgbuild/src
dpkg-buildpackage -us -uc -b

ver="$(cat VERSION)"
deb="/tmp/pkgbuild/tlania-callcenter_${ver}_all.deb"
test -f "$deb"
test -f "$(ls /tmp/pkgbuild/tlania-callcenter_${ver}_*.changes 2>/dev/null | head -n1)"
test -f "$(ls /tmp/pkgbuild/tlania-callcenter_${ver}_*.buildinfo 2>/dev/null | head -n1)"

echo "=== DEB_INFO_START ===";     dpkg-deb --info "$deb";     echo "=== DEB_INFO_END ==="
echo "=== DEB_CONTENTS_START ==="; dpkg-deb --contents "$deb"; echo "=== DEB_CONTENTS_END ==="

mkdir -p /tmp/deb-ctrl
dpkg-deb --control "$deb" /tmp/deb-ctrl
echo "=== DEB_CTRL_START ==="
ls -1 /tmp/deb-ctrl | LC_ALL=C sort
for s in postinst prerm postrm; do
    test -x "/tmp/deb-ctrl/$s"
    sh -n "/tmp/deb-ctrl/$s"
done
echo "=== DEB_CTRL_END ==="

debian/rules clean
test ! -e debian/tlania-callcenter && test ! -e debian/files
echo "0.0.0-mismatch" > VERSION
if debian/rules check-version >/dev/null 2>&1; then
    echo "ERROR: check-version unexpectedly succeeded on version mismatch" >&2
    exit 1
fi
echo "=== RULES_CHECKS_OK ==="
' >"$DOCKER_LOG" 2>&1
    docker_rc=$?

    if [ "$docker_rc" -ne 0 ]; then
        fail "debian:13 docker dpkg-buildpackage failed (exit $docker_rc):"
        cat "$DOCKER_LOG" >&2
    else
        ok "dpkg-buildpackage -us -uc -b succeeded inside debian:13 container"

        pkg_ver="$(cat "$REPO_ROOT/VERSION")"
        deb_info="$(awk '/^=== DEB_INFO_START ===$/{f=1;next}/^=== DEB_INFO_END ===$/{f=0}f' "$DOCKER_LOG")"
        deb_contents="$(awk '/^=== DEB_CONTENTS_START ===$/{f=1;next}/^=== DEB_CONTENTS_END ===$/{f=0}f' "$DOCKER_LOG")"
        deb_ctrl="$(awk '/^=== DEB_CTRL_START ===$/{f=1;next}/^=== DEB_CTRL_END ===$/{f=0}f' "$DOCKER_LOG")"

        if grep -Fq "Package: tlania-callcenter" <<<"$deb_info" \
            && grep -Fq "Version: $pkg_ver" <<<"$deb_info" \
            && grep -Fq "Architecture: all" <<<"$deb_info" \
            && grep -Fq "tlania-framework" <<<"$deb_info"; then
            ok "dpkg-deb --info verified (Package: tlania-callcenter, Version: $pkg_ver, Architecture: all)"
        else
            fail "dpkg-deb --info missing expected metadata: $deb_info"
        fi

        missing_files=""
        for f in \
            "./usr/share/tlania/module_installer/tlania-callcenter/module.conf" \
            "./usr/share/tlania/module_installer/tlania-callcenter/menu.xml" \
            "./usr/share/tlania/module_installer/tlania-callcenter/VERSION" \
            "./usr/share/tlania/module_installer/tlania-callcenter/build/tlania/install-tlania-callcenter.sh" \
            "./usr/share/tlania/module_installer/tlania-callcenter/build/tlania/remove-tlania-callcenter.sh" \
            "./usr/share/doc/tlania-callcenter/copyright" \
            "./usr/share/doc/tlania-callcenter/changelog.gz"; do
            grep -Fq "$f" <<<"$deb_contents" || missing_files="${missing_files:+$missing_files, }$f"
        done
        if [ -z "$missing_files" ]; then
            ok "dpkg-deb --contents verified all expected files ($(wc -l <<<"$deb_contents" | tr -d ' ') archive entries)"
        else
            fail "dpkg-deb --contents missing: $missing_files"
        fi

        missing_ctrl=""
        for c in control postinst prerm postrm md5sums; do
            grep -Fxq "$c" <<<"$deb_ctrl" || missing_ctrl="${missing_ctrl:+$missing_ctrl, }$c"
        done
        if [ -z "$missing_ctrl" ]; then
            ok "DEBIAN control archive verified (control, postinst, prerm, postrm, md5sums; scripts executable & sh -n clean)"
        else
            fail "DEBIAN control archive missing: $missing_ctrl"
        fi

        if grep -Fxq "=== RULES_CHECKS_OK ===" "$DOCKER_LOG"; then
            ok "debian/rules clean and check-version mismatch guard verified"
        else
            fail "debian/rules clean/check-version check did not complete"
        fi
    fi
fi

artifacts_after="$(artifact_snapshot)"
if [ "$artifacts_before" = "$artifacts_after" ]; then
    ok "workspace and parent directory untouched (no .deb/.changes/.buildinfo written outside scratch)"
else
    fail "unexpected package artifacts created outside scratch: before=[$artifacts_before] after=[$artifacts_after]"
fi

echo "Summary: $passed passed, $failures failed"
[ "$failures" -eq 0 ]
