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
 * CLI test for AMIManagerConf, the manager.conf reader behind the dialer's
 * AMI credential fallback (ConfigDB::_leerConfigManager()). Run with PHP 8.4:
 *
 *   php tests/ami-manager-conf-test.php
 *
 * Uses the fixtures in tests/fixtures/manager-conf/ (fake credentials only):
 *   tlania/        layout of Tlania's /etc/asterisk/manager.conf: [general]
 *                  with an #include, [admin], then #include of
 *                  manager_additional.conf, manager_custom.conf (empty),
 *                  a manager.d/*.conf glob and a missing file
 *   include-user/  the only usable user lives in an included file
 *   no-user/       no usable user (no secret, no write, empty secret,
 *                  template only) and an include loop
 *
 * Any PHP notice, warning or deprecation is turned into a failure.
 * Exit code: 0 when every check passes, 1 otherwise.
 */
error_reporting(E_ALL);
ini_set('display_errors', 'stderr');

$GLOBALS['failures'] = 0;
set_error_handler(function ($errno, $errstr, $errfile, $errline) {
    fwrite(STDERR, "FAIL: PHP error $errno: $errstr at $errfile:$errline\n");
    $GLOBALS['failures']++;
    return TRUE;
});

require_once dirname(__DIR__).'/setup/dialer_process/dialer/AMIManagerConf.class.php';

function check($label, $expected, $actual)
{
    if ($expected === $actual) {
        echo "  ok   $label\n";
        return TRUE;
    }
    echo "  FAIL $label: expected ".var_export($expected, TRUE).', got '.var_export($actual, TRUE)."\n";
    $GLOBALS['failures']++;
    return FALSE;
}

$dir = __DIR__.'/fixtures/manager-conf';

echo "Tlania layout\n";
$sError = 'unset';
$secciones = AMIManagerConf::parse("$dir/tlania/manager.conf", $sError);
check('parse() returns sections', TRUE, is_array($secciones));
check('parse() clears error', NULL, $sError);
check('section order (block comment, template skipped)',
    array('general', 'admin', 'readonly', 'extra-user'),
    is_array($secciones) ? array_keys($secciones) : NULL);
check('[general] keys from #include', 'no',
    isset($secciones['general']['displayconnects']) ? $secciones['general']['displayconnects'] : NULL);
check('trailing comment stripped', 'fake-admin-secret',
    isset($secciones['admin']['secret']) ? $secciones['admin']['secret'] : NULL);
check('template inherited through manager.d glob', 'all',
    isset($secciones['extra-user']['write']) ? $secciones['extra-user']['write'] : NULL);
check('"=>" separator', 'fake-extra',
    isset($secciones['extra-user']['secret']) ? $secciones['extra-user']['secret'] : NULL);
$sError = 'unset';
check('firstUser() skips [general], selects [admin]',
    array('admin', 'fake-admin-secret'),
    AMIManagerConf::firstUser("$dir/tlania/manager.conf", $sError));
check('firstUser() clears error', NULL, $sError);

echo "Escaped semicolon\n";
$tmp = tempnam(sys_get_temp_dir(), 'amimgr');
file_put_contents($tmp, "[general]\nenabled = yes\n[u1]\nsecret = a\\;b ; comment\nread = all\nwrite = all\n");
check('firstUser() unescapes \;', array('u1', 'a;b'), AMIManagerConf::firstUser($tmp));
unlink($tmp);

echo "User only in an included file\n";
check('firstUser() selects first complete user from includes',
    array('dialer', 'fake-dialer'),
    AMIManagerConf::firstUser("$dir/include-user/manager.conf"));

echo "No usable user\n";
$sError = NULL;
check('firstUser() returns NULL', NULL, AMIManagerConf::firstUser("$dir/no-user/manager.conf", $sError));
check('error message set', TRUE, is_string($sError) && strpos($sError, 'no AMI user') !== FALSE);
check('include loop ends, sections read',
    array('general', 'emptysecret', 'nosecret', 'nowrite'),
    array_keys((array)AMIManagerConf::parse("$dir/no-user/manager.conf")));

echo "Missing file\n";
$sError = NULL;
check('firstUser() returns NULL', NULL, AMIManagerConf::firstUser("$dir/missing/manager.conf", $sError));
check('error message set', TRUE, is_string($sError) && strpos($sError, 'not found') !== FALSE);

echo ($GLOBALS['failures'] == 0) ? "PASS\n" : "FAILED: {$GLOBALS['failures']}\n";
exit($GLOBALS['failures'] == 0 ? 0 : 1);
