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
 * CLI test for the SIP/ -> PJSIP/ channel mapping of the dialer (decision D5:
 * chan_sip is gone since Asterisk 21, a SIP/<ext> agent is the chan_pjsip
 * endpoint <ext>). Runs with PHP 8.4, no Asterisk or root needed:
 *
 *   php tests/sip-pjsip-channel-map-test.php
 *
 * Checks:
 *   1. AsteriskCompat::getChannelInterface() maps SIP/<ext> to PJSIP/<ext> on
 *      21.0.0, 22.x and 24.0.0, keeps SIP/<ext> on 18.x and 20.x, and never
 *      changes PJSIP/, IAX2/, DAHDI/, Agent/ or Local/ names.
 *   2. AsteriskCompat::getSipAliasForChannel() is the inverse on 21+ and NULL
 *      before 21 or for any non-PJSIP name.
 *   3. Agente::getQueueInterface(): Local/<n>@agents for Agent type,
 *      PJSIP/<ext> for a SIP agent on 24, SIP/<ext> on 18.
 *   4. ListaAgentes::buscar(): on 24 the agentchannel and extension indexes
 *      find a SIP/<ext> agent by PJSIP/<ext>, a real PJSIP/<ext> agent wins
 *      over the alias, $bExacto = TRUE skips it, and on 18 there is no alias.
 *   Any PHP notice, warning or deprecation is a failure.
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

$dir = dirname(__DIR__).'/setup/dialer_process/dialer';
require_once $dir.'/AsteriskCompat.class.php';
require_once $dir.'/Agente.class.php';
require_once $dir.'/ListaAgentes.class.php';

function check($label, $expected, $actual)
{
    if ($expected === $actual) {
        echo "  ok   $label\n";
        return;
    }
    echo "  FAIL $label: expected ".var_export($expected, TRUE).', got '.var_export($actual, TRUE)."\n";
    $GLOBALS['failures']++;
}

$versions = array(
    '18.20.0' => array(18, 20, 0), '20.5.0' => array(20, 5, 0),
    '21.0.0'  => array(21, 0, 0),  '22.5.0' => array(22, 5, 0),
    '24.0.0'  => array(24, 0, 0),
);

echo "1-2. getChannelInterface / getSipAliasForChannel\n";
foreach ($versions as $sv => $v) {
    $c = new AsteriskCompat($v);
    $bPjsip = ($v[0] >= 21);
    check("$sv SIP/9902", $bPjsip ? 'PJSIP/9902' : 'SIP/9902', $c->getChannelInterface('SIP/9902'));
    foreach (array('PJSIP/9902', 'IAX2/9902', 'DAHDI/1', 'Agent/9001', 'Local/9001@agents', 'SIPX/1') as $s)
        check("$sv $s unchanged", $s, $c->getChannelInterface($s));
    check("$sv alias PJSIP/9902", $bPjsip ? 'SIP/9902' : NULL, $c->getSipAliasForChannel('PJSIP/9902'));
    foreach (array('SIP/9902', 'IAX2/9902', 'Agent/9001') as $s)
        check("$sv alias $s", NULL, $c->getSipAliasForChannel($s));
}

echo "3. Agente::getQueueInterface\n";
$c24 = new AsteriskCompat($versions['24.0.0']);
$c18 = new AsteriskCompat($versions['18.20.0']);
$lista = new ListaAgentes(NULL, NULL);
$aSip = $lista->nuevoAgente(1, '9902', 'sip', TRUE, 'SIP');
$aAgent = $lista->nuevoAgente(2, '9001', 'agent', TRUE, 'Agent');
$aIax = $lista->nuevoAgente(3, '9903', 'iax', TRUE, 'IAX2');
check('no compat SIP', 'SIP/9902', $aSip->getQueueInterface());
foreach (array($aSip, $aAgent, $aIax) as $a) $a->setCompat($c24);
check('24 SIP', 'PJSIP/9902', $aSip->getQueueInterface());
check('24 Agent', 'Local/9001@agents', $aAgent->getQueueInterface());
check('24 IAX2', 'IAX2/9903', $aIax->getQueueInterface());
check('24 channel keeps logical name', 'SIP/9902', $aSip->channel);
$aSip->setCompat($c18);
check('18 SIP', 'SIP/9902', $aSip->getQueueInterface());

echo "4. ListaAgentes::buscar alias\n";
$lista->agregarIndice('extension', 'SIP/9902', $aSip);
check('no compat: no alias', NULL, $lista->buscar('agentchannel', 'PJSIP/9902'));
$lista->setCompat($c24);
check('24 agentchannel PJSIP/9902 -> SIP agent', $aSip, $lista->buscar('agentchannel', 'PJSIP/9902'));
check('24 extension PJSIP/9902 -> SIP agent', $aSip, $lista->buscar('extension', 'PJSIP/9902'));
check('24 exact lookup skips alias', NULL, $lista->buscar('agentchannel', 'PJSIP/9902', TRUE));
check('24 SIP/9902 exact', $aSip, $lista->buscar('agentchannel', 'SIP/9902'));
check('24 IAX2 unknown', NULL, $lista->buscar('agentchannel', 'IAX2/9902'));
$aPj = $lista->nuevoAgente(4, '9902', 'pj', TRUE, 'PJSIP');
check('24 real PJSIP agent wins', $aPj, $lista->buscar('agentchannel', 'PJSIP/9902'));
$lista->removerIndice('agentchannel', 'PJSIP/9902');
$lista->setCompat($c18);
check('18 no alias', NULL, $lista->buscar('agentchannel', 'PJSIP/9902'));

echo ($GLOBALS['failures'] == 0 ? 'PASS' : 'FAIL').' total failures: '.$GLOBALS['failures']."\n";
exit($GLOBALS['failures'] == 0 ? 0 : 1);
