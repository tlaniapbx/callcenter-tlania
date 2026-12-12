<?php
/*
 * Tlania PBX
 * Open Source IP Telephony and Unified Communications
 * https://github.com/tlaniapbx
 * Based on Issabel 5
 *
 * Copyright (C) 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 *
 * SPDX-FileCopyrightText: 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * CLI test of the dialer start/stop/status commands of the callcenter_config
 * page (modules/callcenter_config/libs/paloSantoConfiguration.class.php).
 * Run with PHP 8.4:
 *
 *   php tests/callcenter-config-dialer-test.php
 *
 * No command is run: runCommand() is stubbed to record the command line and
 * return a chosen exit code. The Tlania detection file is pointed at a
 * temporary file (present) or a missing path (Issabel). Checks:
 *   - Tlania: start/stop go through sudo -n tlania-helper callcenter_dialer;
 *     status asks systemctl is-active for tlania-dialer.service.
 *   - Issabel: the original "service issabeldialer start|stop" lines.
 *   - A non-zero exit code makes setStatusDialer() return FALSE with an
 *     errMsg naming the exit code and output, and it is logged.
 * Any PHP notice, warning or deprecation is a failure. Exit code 0 when every
 * check passes, 1 otherwise.
 */
error_reporting(E_ALL);
ini_set('display_errors', 'stderr');

$GLOBALS['failures'] = 0;
set_error_handler(function ($errno, $errstr, $errfile, $errline) {
    fwrite(STDERR, "FAIL: PHP error $errno: $errstr at $errfile:$errline\n");
    $GLOBALS['failures']++;
    return TRUE;
});

require_once dirname(__DIR__).'/modules/callcenter_config/libs/paloSantoConfiguration.class.php';

function check($sNombre, $bOk, $sDetalle = '')
{
    if ($bOk) {
        echo "PASS: $sNombre\n";
    } else {
        echo "FAIL: $sNombre".($sDetalle !== '' ? " ($sDetalle)" : '')."\n";
        $GLOBALS['failures']++;
    }
}

class StubDB { public $errMsg = ''; }

class StubConfiguration extends paloSantoConfiguration
{
    public $commands = array();
    public $retval = 0;
    public $output = array();

    function runCommand($sCmd, &$output)
    {
        $this->commands[] = $sCmd;
        $output = $this->output;
        return $this->retval;
    }
}

$sTmp = sys_get_temp_dir().'/cc-config-dialer-test-'.getmypid().'-'.bin2hex(random_bytes(4));
if (!mkdir($sTmp, 0700)) {
    fwrite(STDERR, "cannot create $sTmp\n");
    exit(1);
}
$sTlaniaConf = "$sTmp/tlania.conf";
file_put_contents($sTlaniaConf, "# fixture\n");
$sLog = "$sTmp/error.log";
ini_set('error_log', $sLog);

function nuevo($sConf)
{
    $o = new StubConfiguration(new StubDB());
    $o->sTlaniaConf = $sConf;
    return $o;
}

// Tlania
$o = nuevo($sTlaniaConf);
check('Tlania detected', $o->isTlania());
check('Tlania start succeeds', $o->setStatusDialer(TRUE) === TRUE);
check('Tlania stop succeeds', $o->setStatusDialer(FALSE) === TRUE);
check('Tlania start/stop command lines', $o->commands === array(
    'sudo -n -u root /usr/sbin/tlania-helper callcenter_dialer start 2>&1',
    'sudo -n -u root /usr/sbin/tlania-helper callcenter_dialer stop 2>&1',
), implode(' | ', $o->commands));

if (is_executable('/usr/bin/systemctl')) {
    $o = nuevo($sTlaniaConf);
    $o->retval = 0;
    check('Tlania status active', $o->getStatusDialer('/nonexistent/dialerd.pid') === TRUE);
    $o->retval = 3;
    check('Tlania status inactive', $o->getStatusDialer('/nonexistent/dialerd.pid') === FALSE);
    check('Tlania status command', $o->commands === array(
        '/usr/bin/systemctl is-active --quiet tlania-dialer.service',
        '/usr/bin/systemctl is-active --quiet tlania-dialer.service',
    ), implode(' | ', $o->commands));
} else {
    echo "SKIP: Tlania status (no /usr/bin/systemctl)\n";
}

// Failure is reported, not ignored
$o = nuevo($sTlaniaConf);
$o->retval = 2;
$o->output = array('tlania-helper: denied');
check('failed start returns FALSE', $o->setStatusDialer(TRUE) === FALSE);
check('failed start errMsg', $o->errMsg === 'Dialer start failed (exit code 2): tlania-helper: denied', $o->errMsg);
check('failed start logged', is_readable($sLog) &&
    strpos(file_get_contents($sLog), 'callcenter_config: Dialer start failed (exit code 2)') !== FALSE);
$o->retval = 5;
$o->output = array();
check('failed stop returns FALSE', $o->setStatusDialer(FALSE) === FALSE);
check('failed stop errMsg', $o->errMsg === 'Dialer stop failed (exit code 5)', $o->errMsg);

// Issabel: no /etc/tlania.conf
$o = nuevo("$sTmp/missing-tlania.conf");
check('Issabel detected', !$o->isTlania());
$o->setStatusDialer(TRUE);
$o->setStatusDialer(FALSE);
$sStart = file_exists('/etc/init.d/generic-cloexec')
    ? 'sudo -u root service generic-cloexec issabeldialer start 1>/dev/null 2>/dev/null'
    : 'sudo -u root service issabeldialer start 1>/dev/null 2>/dev/null';
check('Issabel start/stop command lines', $o->commands === array(
    $sStart,
    'sudo -u root service issabeldialer stop',
), implode(' | ', $o->commands));

// Issabel status keeps reading the pid file
$sPid = "$sTmp/dialerd.pid";
file_put_contents($sPid, getmypid()."\n");
$o = nuevo("$sTmp/missing-tlania.conf");
check('Issabel status from live pid', $o->getStatusDialer($sPid) === TRUE);
check('Issabel status runs no command', $o->commands === array());
check('Issabel status missing pid file', $o->getStatusDialer("$sTmp/none.pid") === FALSE);

foreach (array($sTlaniaConf, $sLog, $sPid) as $f) @unlink($f);
rmdir($sTmp);

echo ($GLOBALS['failures'] == 0) ? "All checks passed\n" : "{$GLOBALS['failures']} check(s) failed\n";
exit($GLOBALS['failures'] == 0 ? 0 : 1);
