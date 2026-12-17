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
 * Login of a callback extension (PJSIP/103, SIP/103...) in the dialer.
 * Run with PHP 8.4:
 *
 *   php tests/callback-login-no-queue-test.php
 *
 * A callback extension can only log in if it is a dynamic member of at least
 * one queue. When it is not, ECCPConn::_loginAgente() used to log a warning
 * and still return TRUE, so the console said "Logging agent in..." and then
 * waited forever. Checks:
 *   - with no dynamic queue: _loginAgente() returns FALSE, adds the extension
 *     to no queue, starts no login attempt, and leaves the reason (code 412,
 *     "Extension is not a dynamic member of any queue") for the response;
 *   - with one dynamic queue: it still adds the extension to that queue and
 *     returns TRUE (previous behavior);
 *   - the agent console translates that reason and the wrong callback
 *     password message.
 * Exit code 0 when every check passes, 1 otherwise.
 */
error_reporting(E_ALL);
$failures = 0;
function check($sNombre, $bOk, $sDetalle = '')
{
    global $failures;
    echo ($bOk ? 'PASS: ' : 'FAIL: ').$sNombre.(!$bOk && $sDetalle !== '' ? " ($sDetalle)" : '')."\n";
    if (!$bOk) $failures++;
}

require_once dirname(__DIR__).'/setup/dialer_process/dialer/ECCPConn.class.php';

class FakeLog { public $lines = array(); function output($s) { $this->lines[] = $s; } }
class FakeTuberia
{
    public $calls = array();
    public $colas;
    function __construct($colas) { $this->colas = $colas; }
    function AMIEventProcess_listarTotalColasTrabajoAgente($l) { $this->calls[] = 'listar'; return $this->colas; }
    function __call($m, $a) { $this->calls[] = $m; return NULL; }
}
class FakeAMI
{
    public $calls = array();
    function __call($m, $a) { $this->calls[] = $m; return array('Response' => 'Success'); }
}

function loginCallback($colas)
{
    $log = new FakeLog();
    $tub = new FakeTuberia($colas);
    $ami = new FakeAMI();
    $c = new ECCPConn($log, $tub);
    $p = new ReflectionProperty('ECCPConn', '_ami');
    $p->setAccessible(TRUE);
    $p->setValue($c, $ami);
    $m = new ReflectionMethod('ECCPConn', '_loginAgente');
    $m->setAccessible(TRUE);
    $r = $m->invoke($c, 'PJSIP/103', 'PJSIP/103', 'Ventas', 900);
    $fallo = 'property _loginAgenteFallo missing';
    if (property_exists('ECCPConn', '_loginAgenteFallo')) {
        $f = new ReflectionProperty('ECCPConn', '_loginAgenteFallo');
        $f->setAccessible(TRUE);
        $fallo = $f->getValue($c);
    }
    return array($r, $tub->calls, $ami->calls, $fallo);
}

// No dynamic queue: [current queues, dynamic queues, dynamic queues => penalty]
list($r, $tub, $ami, $fallo) = loginCallback(array('PJSIP/103' => array(array(), array(), array())));
check('no dynamic queue: login fails', $r === FALSE, var_export($r, TRUE));
check('no dynamic queue: no QueueAdd', !in_array('QueueAdd', $ami), implode(',', $ami));
check('no dynamic queue: no login attempt is started', !in_array('AMIEventProcess_agregarIntentoLoginAgente', $tub), implode(',', $tub));
check('no dynamic queue: reason is 412 "Extension is not a dynamic member of any queue"',
    $fallo === array(412, 'Extension is not a dynamic member of any queue'), var_export($fallo, TRUE));

// One dynamic queue: previous behavior
list($r, $tub, $ami, $fallo) = loginCallback(array('PJSIP/103' => array(array(), array('500'), array('500' => 0))));
check('dynamic queue 500: login starts', $r === TRUE, var_export($r, TRUE));
check('dynamic queue 500: QueueAdd is sent', in_array('QueueAdd', $ami), implode(',', $ami));
check('dynamic queue 500: login attempt is tracked', in_array('AMIEventProcess_agregarIntentoLoginAgente', $tub));
check('dynamic queue 500: no failure reason', is_null($fallo), var_export($fallo, TRUE));

// The caller turns the reason into the loginagent response
$sSrc = file_get_contents(dirname(__DIR__).'/setup/dialer_process/dialer/ECCPConn.class.php');
check('loginagent answers with the saved reason', strpos($sSrc, '$this->_loginAgenteFallo[0], $this->_loginAgenteFallo[1]') !== FALSE);

// Agent console messages
$sDir = dirname(__DIR__).'/modules/agent_console';
$sConsola = file_get_contents("$sDir/libs/paloSantoConsola.class.php");
$arrLangModule = array();
include "$sDir/lang/es.lang";
check('console maps failure 412 to a translated message',
    strpos($sConsola, "_tr('Extension is not a dynamic member of any queue')") !== FALSE);
check('es.lang translates "Extension is not a dynamic member of any queue"',
    isset($arrLangModule['Extension is not a dynamic member of any queue']));
check('wrong callback password uses the translated "Invalid agent password"',
    strpos($sConsola, '"Wrong password."') === FALSE && strpos($sConsola, "_tr('Invalid agent password')") !== FALSE);

echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
