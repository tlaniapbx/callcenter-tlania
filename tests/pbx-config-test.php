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
 * CLI test of the dialer's shared PBX config reader
 * (setup/dialer_process/dialer/PBXConfig.class.php). Run with PHP 8.4:
 *
 *   php tests/pbx-config-test.php
 *
 * Writes fixture files with fake values into a temporary directory and
 * checks: per-key precedence between candidate files, comment/blank/quote
 * handling, missing and unreadable files, and that ECCPConn and
 * CampaignProcess no longer open /etc/amportal.conf themselves. No real
 * configuration file is read. Any PHP notice, warning or deprecation is a
 * failure. Exit code 0 when every check passes, 1 otherwise.
 */
error_reporting(E_ALL);
ini_set('display_errors', 'stderr');

$GLOBALS['failures'] = 0;
set_error_handler(function ($errno, $errstr, $errfile, $errline) {
    fwrite(STDERR, "FAIL: PHP error $errno: $errstr at $errfile:$errline\n");
    $GLOBALS['failures']++;
    return TRUE;
});

$sDialerDir = dirname(__DIR__).'/setup/dialer_process/dialer';
require_once $sDialerDir.'/PBXConfig.class.php';

function check($sNombre, $bOk, $sDetalle = '')
{
    if ($bOk) {
        echo "PASS: $sNombre\n";
    } else {
        echo "FAIL: $sNombre".($sDetalle !== '' ? " ($sDetalle)" : '')."\n";
        $GLOBALS['failures']++;
    }
}

$sTmp = sys_get_temp_dir().'/pbxconfig-test-'.getmypid().'-'.bin2hex(random_bytes(4));
if (!mkdir($sTmp, 0700)) {
    fwrite(STDERR, "cannot create $sTmp\n");
    exit(1);
}

$sTlania = "$sTmp/tlania.conf";
$sAmportal = "$sTmp/amportal.conf";
$sIssabel = "$sTmp/issabel.conf";
$sMissing = "$sTmp/does-not-exist.conf";

file_put_contents($sTlania, <<<'EOT'
mysqlrootpwd=tlania-root
amiadminpwd=tlania-ami
EOT
);
file_put_contents($sAmportal, <<<'EOT'
#; Header comment AMPDBUSER=commented
# AMPDBHOST=commented-host
; AMPDBNAME=commented-ini-style

AMPDBHOST=localhost
  AMPDBUSER = "asteriskuser"
AMPDBPASS='p#ss;word=1'
AMPDBENGINE=mysql
AMPDBNAME="unterminated
EMPTYVAL=
mysqlrootpwd=amportal-root
not a key value line
EOT
);
file_put_contents($sIssabel, "mysqlrootpwd=issabel-root\namiadminpwd=issabel-ami\nAMPDBHOST=issabel-host\n");

// 1. Parsing of a single file
$c = PBXConfig::parseFile($sAmportal);
check('parse: file read', is_array($c));
check('parse: unquoted value', ($c['AMPDBHOST'] ?? NULL) === 'localhost');
check('parse: leading spaces and spaces around =, double quotes stripped', ($c['AMPDBUSER'] ?? NULL) === 'asteriskuser');
check('parse: single quotes stripped, # ; = kept inside value', ($c['AMPDBPASS'] ?? NULL) === 'p#ss;word=1');
check('parse: unmatched quote kept', ($c['AMPDBNAME'] ?? NULL) === '"unterminated');
check('parse: empty value', array_key_exists('EMPTYVAL', $c) && $c['EMPTYVAL'] === '');
check('parse: comment lines ignored', count(array_filter($c, function ($v) { return strpos($v, 'commented') !== FALSE; })) == 0);
check('parse: key count', count($c) == 7, 'got '.count($c).': '.implode(',', array_keys($c)));

// 2. Missing / unreadable files: NULL, no warning
check('missing file: NULL', PBXConfig::parseFile($sMissing) === NULL);
check('directory: NULL', PBXConfig::parseFile($sTmp) === NULL);
if (function_exists('posix_geteuid') && posix_geteuid() != 0) {
    $sNoRead = "$sTmp/noread.conf";
    file_put_contents($sNoRead, "AMPDBHOST=x\n");
    chmod($sNoRead, 0000);
    check('unreadable file: NULL', PBXConfig::parseFile($sNoRead) === NULL);
    chmod($sNoRead, 0600);
}

// 3. Precedence: per key, first file defining it wins
$src = NULL;
$r = PBXConfig::readKeys(array('mysqlrootpwd', 'amiadminpwd', 'AMPDBHOST', 'AMPDBUSER'),
    array($sMissing, $sTlania, $sAmportal, $sIssabel), $src);
check('precedence: tlania.conf before amportal.conf/issabel.conf', ($r['mysqlrootpwd'] ?? NULL) === 'tlania-root' && $src['mysqlrootpwd'] === $sTlania);
check('precedence: tlania.conf before issabel.conf', ($r['amiadminpwd'] ?? NULL) === 'tlania-ami');
check('precedence: key absent from tlania.conf taken from amportal.conf', ($r['AMPDBHOST'] ?? NULL) === 'localhost' && $src['AMPDBHOST'] === $sAmportal);
check('precedence: amportal.conf before issabel.conf', ($r['AMPDBUSER'] ?? NULL) === 'asteriskuser');

$r = PBXConfig::readKeys(array('mysqlrootpwd', 'AMPDBHOST'), array($sMissing, $sIssabel, $sTlania));
check('precedence: order is the list order (issabel first)', ($r['mysqlrootpwd'] ?? NULL) === 'issabel-root' && ($r['AMPDBHOST'] ?? NULL) === 'issabel-host');

// 4. FreePBX DB params: Tlania layout (tlania.conf without AMPDB keys) and Issabel layout
$r = PBXConfig::freePBXDBParams(array($sTlania, $sAmportal, $sIssabel));
check('freePBXDBParams: 4 keys from amportal.conf',
    $r === array('AMPDBHOST' => 'localhost', 'AMPDBUSER' => 'asteriskuser', 'AMPDBENGINE' => 'mysql', 'AMPDBPASS' => 'p#ss;word=1'),
    json_encode(array_keys($r)));
$r = PBXConfig::freePBXDBParams(array($sMissing, $sAmportal));
check('freePBXDBParams: Issabel layout (only amportal.conf)', count($r) == 4 && $r['AMPDBENGINE'] === 'mysql');

// 5. Missing-file case: nothing found, empty array, no warning
$src = NULL;
$r = PBXConfig::freePBXDBParams(array($sMissing, "$sTmp/also-missing.conf"));
check('all files missing: empty result', $r === array());
$r = PBXConfig::readKeys(array('AMPDBHOST'), array($sMissing), $src);
check('all files missing: empty sources', $r === array() && $src === array());

// 6. Defaults and log description
check('default files order', PBXConfig::$DEFAULT_FILES === array('/etc/tlania.conf', '/etc/amportal.conf', '/etc/issabel.conf'));
check('describeFiles', PBXConfig::describeFiles(array('/a', '/b')) === '/a, /b');

// 7. Both dialer classes go through the helper
foreach (array('ECCPConn.class.php', 'CampaignProcess.class.php') as $sClase) {
    $sCodigo = file_get_contents("$sDialerDir/$sClase");
    check("$sClase: no direct read of amportal.conf",
        !preg_match('/(fopen|file|file_get_contents|parse_ini_file)\s*\([^)]*(amportal|\$sNombreConfig)/', $sCodigo)
        && strpos($sCodigo, "'/etc/amportal.conf'") === FALSE);
    check("$sClase: uses PBXConfig::freePBXDBParams()", strpos($sCodigo, 'PBXConfig::freePBXDBParams()') !== FALSE);
}

// Cleanup
foreach (glob("$sTmp/*") as $f) unlink($f);
rmdir($sTmp);

echo ($GLOBALS['failures'] == 0 ? "RESULT: PASS" : "RESULT: FAIL ({$GLOBALS['failures']})")."\n";
exit($GLOBALS['failures'] == 0 ? 0 : 1);
