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
 * CLI test for AsteriskCompat version parsing and version-dependent command
 * names. Run with PHP 8.4:
 *
 *   php tests/asterisk-compat-test.php          # offline checks only
 *   php tests/asterisk-compat-test.php --live   # also query CoreSettings on
 *                                               # the local AMI (127.0.0.1:5038)
 *
 * --live logs in as AMI user "admin" with amiadminpwd read at runtime from
 * /etc/tlania.conf. The password is never printed.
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

require_once dirname(__DIR__).'/setup/dialer_process/dialer/AsteriskCompat.class.php';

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

// 1. Version string parsing
echo "Version string parsing\n";
$parseCases = array(
    '24.0.0'               => array(24, 0, 0),
    '24.0.0-rc1'           => array(24, 0, 0),
    '24.1.2 (tlania)'      => array(24, 1, 2),
    '22.5.2'               => array(22, 5, 2),
    '22.5'                 => array(22, 5, 0),
    '18.20.0-cert1'        => array(18, 20, 0),
    'certified/18.9-cert5' => array(18, 9, 0),
    '1.8.32.3'             => array(1, 8, 32),
    'GIT-master-abc123'    => NULL,
    ''                     => NULL,
    'unknown'              => NULL,
);
foreach ($parseCases as $s => $expected) {
    check("parseVersion('$s')", $expected, AsteriskCompat::parseVersion((string)$s));
}
check('parseVersion(NULL)', NULL, AsteriskCompat::parseVersion(NULL));
check('versionFromCoreSettings(Error)', NULL,
    AsteriskCompat::versionFromCoreSettings(array('Response' => 'Error', 'Message' => 'x')));
check('versionFromCoreSettings(no AsteriskVersion)', NULL,
    AsteriskCompat::versionFromCoreSettings(array('Response' => 'Success')));
check('versionFromCoreSettings(FALSE)', NULL, AsteriskCompat::versionFromCoreSettings(FALSE));
check('versionFromCoreSettings(24.0.0)', array(24, 0, 0),
    AsteriskCompat::versionFromCoreSettings(array('Response' => 'Success', 'AsteriskVersion' => '24.0.0')));
check('DEFAULT_VERSION is modern', TRUE, AsteriskCompat::DEFAULT_VERSION[0] >= 22);

// 2. Command and interface names: Asterisk 12+ (app_agent_pool) is the baseline
//    for all versions (pre-12 chan_agent and pre-1.6 '|' branches are removed);
//    Asterisk 21+ drops chan_sip in favor of chan_pjsip.
$versions = array(
    '24.0.0'  => array(24, 0, 0),
    '22.x'    => array(22, 5, 2),
    '21.0.0'  => array(21, 0, 0),
    '20.x'    => array(20, 10, 0),
    '18.x'    => array(18, 20, 0),
    'default' => AsteriskCompat::DEFAULT_VERSION,
    '11.x (pre-12 input)' => array(11, 25, 3),
    '1.4.x (pre-1.6 input)' => array(1, 4, 44),
);
foreach ($versions as $label => $v) {
    $before = $GLOBALS['failures'];
    $hasChanSip = ($v[0] < 21);
    echo "AsteriskCompat for $label (".implode('.', $v).")\n";
    $c = new AsteriskCompat($v);
    check('hasAppAgentPool', TRUE, $c->hasAppAgentPool());
    check('hasChanAgent (Agentlogoff/AgentCallbackLogin unused)', FALSE, $c->hasChanAgent());
    check('hasChanSip', $hasChanSip, $c->hasChanSip());
    check('getChannelInterface(SIP/1001)', $hasChanSip ? 'SIP/1001' : 'PJSIP/1001', $c->getChannelInterface('SIP/1001'));
    check('getChannelInterface(PJSIP/1001)', 'PJSIP/1001', $c->getChannelInterface('PJSIP/1001'));
    check('getSipAliasForChannel(PJSIP/1001)', $hasChanSip ? NULL : 'SIP/1001', $c->getSipAliasForChannel('PJSIP/1001'));
    check('getSipAliasForChannel(SIP/1001)', NULL, $c->getSipAliasForChannel('SIP/1001'));
    check('getAgentModuleName', 'app_agent_pool.so', $c->getAgentModuleName());
    check('getAgentQueueInterface', 'Local/1001@agents', $c->getAgentQueueInterface('1001'));
    check('getAgentStateInterface', 'Agent:1001', $c->getAgentStateInterface('1001'));
    check('normalizeAgentFromInterface(Local)', 'Agent/1001', $c->normalizeAgentFromInterface('Local/1001@agents'));
    check('normalizeAgentFromInterface(Agent/ canonical)', 'Agent/1001', $c->normalizeAgentFromInterface('Agent/1001'));
    check('normalizeAgentFromInterface(PJSIP/ non-agent)', NULL, $c->normalizeAgentFromInterface('PJSIP/1001'));
    check('extractAgentNumberFromInterface(Local)', '1001', $c->extractAgentNumberFromInterface('Local/1001@agents'));
    check('extractAgentNumberFromInterface(Agent/ not used)', NULL, $c->extractAgentNumberFromInterface('Agent/1001'));
    check('getVariableSeparator', ',', $c->getVariableSeparator());
    check('getVersionString', implode('.', $v), $c->getVersionString());
    echo ($GLOBALS['failures'] == $before ? 'PASS' : 'FAIL')." $label\n";
}

// 3. Optional live CoreSettings from the local Asterisk
if (in_array('--live', $argv, TRUE)) {
    echo "Live CoreSettings\n";
    $before = $GLOBALS['failures'];
    $secret = NULL;
    $lines = is_readable('/etc/tlania.conf') ? file('/etc/tlania.conf', FILE_IGNORE_NEW_LINES) : array();
    foreach ($lines as $line) {
        if (preg_match('/^\s*amiadminpwd\s*=\s*(.*)$/', $line, $regs))
            $secret = trim($regs[1], "\"' \t");
    }
    unset($lines);
    if (is_null($secret) || $secret === '') {
        echo "  FAIL cannot read amiadminpwd from /etc/tlania.conf\n";
        $GLOBALS['failures']++;
    } else {
        $r = ami_core_settings('127.0.0.1', 5038, 'admin', $secret);
        unset($secret);
        if (!is_array($r)) {
            echo "  FAIL AMI login or CoreSettings request failed\n";
            $GLOBALS['failures']++;
        } else {
            $raw = isset($r['AsteriskVersion']) ? $r['AsteriskVersion'] : '(missing)';
            $parsed = AsteriskCompat::versionFromCoreSettings($r);
            echo "  CoreSettings AsteriskVersion = '$raw'\n";
            echo '  parsed = '.(is_null($parsed) ? 'NULL' : '['.implode(',', $parsed).']')."\n";
            check('live version parsed', TRUE, is_array($parsed) && count($parsed) == 3);
            if (is_array($parsed)) {
                $c = new AsteriskCompat($parsed);
                check('live hasAppAgentPool', TRUE, $c->hasAppAgentPool());
                check('live getAgentQueueInterface', 'Local/1001@agents', $c->getAgentQueueInterface('1001'));
            }
        }
    }
    echo ($GLOBALS['failures'] == $before ? 'PASS' : 'FAIL')." live\n";
}

/* Minimal AMI client: Login, CoreSettings, Logoff. Returns the CoreSettings
 * response as an associative array, or NULL on failure. */
function ami_core_settings($host, $port, $user, $secret)
{
    $fp = @fsockopen($host, $port, $errno, $errstr, 5);
    if (!$fp) return NULL;
    stream_set_timeout($fp, 5);
    fgets($fp); // banner
    $send = function ($lines) use ($fp) {
        fwrite($fp, implode("\r\n", $lines)."\r\n\r\n");
    };
    $read = function () use ($fp) {
        $resp = array();
        while (($line = fgets($fp)) !== FALSE) {
            $line = rtrim($line, "\r\n");
            if ($line === '') {
                if (count($resp) > 0) break;
                continue;
            }
            $pos = strpos($line, ':');
            if ($pos !== FALSE) $resp[substr($line, 0, $pos)] = trim(substr($line, $pos + 1));
        }
        return $resp;
    };
    // Read packets until the one tagged with our ActionID (skips events)
    $readAction = function ($id) use ($read) {
        for ($i = 0; $i < 50; $i++) {
            $resp = $read();
            if (count($resp) == 0) return NULL;
            if (isset($resp['ActionID']) && $resp['ActionID'] == $id) return $resp;
        }
        return NULL;
    };
    $send(array('Action: Login', 'ActionID: t-login', 'Username: '.$user, 'Secret: '.$secret, 'Events: off'));
    $login = $readAction('t-login');
    if (!is_array($login) || !isset($login['Response']) || $login['Response'] != 'Success') {
        fclose($fp);
        return NULL;
    }
    $send(array('Action: CoreSettings', 'ActionID: t-cs'));
    $r = $readAction('t-cs');
    $send(array('Action: Logoff', 'ActionID: t-logoff'));
    fclose($fp);
    return $r;
}

echo ($GLOBALS['failures'] == 0 ? 'PASS' : 'FAIL').' total failures: '.$GLOBALS['failures']."\n";
exit($GLOBALS['failures'] == 0 ? 0 : 1);
