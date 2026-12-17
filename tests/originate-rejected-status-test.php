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
 * Outgoing call whose AMI Originate is rejected (for example "Extension does
 * not exist" when the campaign context is missing). Run with PHP 8.4:
 *
 *   php tests/originate-rejected-status-test.php
 *
 * Llamada::_cb_Originate() used to log the error and write only
 * call_progress_log: the calls row stayed in "Placing" until the 5-minute
 * orphan cleanup, and meanwhile it counted as an active call, so the campaign
 * dialled nobody else. Checks:
 *   - a rejected Originate updates the calls row: status "Failure" and
 *     failure_cause_txt with Asterisk's message, cut to the 32 characters of
 *     that column ("Originate rejected" when there is no message);
 *   - it still writes the progress log and removes the call from the list;
 *   - an accepted Originate does not write any Failure (previous behavior).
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

$dialerDir = dirname(__DIR__).'/setup/dialer_process/dialer';
foreach (array('AbstractProcess', 'TuberiaProcess', 'AsteriskCompat', 'Agente',
    'ListaAgentes', 'Llamada', 'ListaLlamadas') as $cls) {
    require_once $dialerDir.'/'.$cls.'.class.php';
}

class OrigTestLog { public $lines = array(); function output($s) { $this->lines[] = $s; } }
class OrigTestTuberia
{
    public $calls = array();
    function __call($m, $a) { $this->calls[] = array($m, $a); return NULL; }
    function find($m)
    {
        $r = array();
        foreach ($this->calls as $c) if ($c[0] == $m) $r[] = $c[1];
        return $r;
    }
}

function originate($r)
{
    $log = new OrigTestLog();
    $tub = new OrigTestTuberia();
    $lista = new ListaLlamadas($tub, $log);
    $llamada = $lista->nuevaLlamada('outgoing');
    $llamada->id_llamada = 22;
    $llamada->phone = '5550007001';
    $llamada->status = 'Placing';
    $llamada->campania = (object)array('id' => 9, 'queue' => '500');
    $llamada->_cb_Originate($r, 'CampaignProcess', 1797487198.0, 1, 'PJSIP/cc-lab-cust');
    return array($llamada, $tub, $lista);
}

// Rejected Originate
list($llamada, $tub, $lista) = originate(array('Response' => 'Error', 'Message' => 'Extension does not exist.'));
$upd = $tub->find('msg_SQLWorkerProcess_sqlupdatecalls');
$p = count($upd) ? $upd[0][0] : array();
check('rejected: calls row is updated once', count($upd) == 1, count($upd));
check('rejected: update targets campaign 9, call 22, outgoing',
    isset($p['tipo_llamada'], $p['id_campaign'], $p['id']) && $p['tipo_llamada'] == 'outgoing'
    && $p['id_campaign'] == 9 && $p['id'] == 22, var_export($p, TRUE));
check('rejected: status is Failure', isset($p['status']) && $p['status'] == 'Failure', var_export($p, TRUE));
check('rejected: failure_cause_txt is the Asterisk message',
    isset($p['failure_cause_txt']) && $p['failure_cause_txt'] === 'Extension does not exist.',
    var_export($p, TRUE));
check('rejected: progress log still written with Failure',
    count($tub->find('msg_SQLWorkerProcess_notificarProgresoLlamada')) == 1
    && $tub->find('msg_SQLWorkerProcess_notificarProgresoLlamada')[0][0]['new_status'] == 'Failure');
check('rejected: call removed from the list', iterator_count($lista->getIterator()) == 0);

// A long message is cut to the 32 characters of calls.failure_cause_txt
list($llamada, $tub, $lista) = originate(array('Response' => 'Error',
    'Message' => 'Channel technology PJSIP is not available right now'));
$upd = $tub->find('msg_SQLWorkerProcess_sqlupdatecalls');
$p = count($upd) ? $upd[0][0] : array();
check('rejected, long message: failure_cause_txt fits varchar(32)',
    isset($p['failure_cause_txt']) && $p['failure_cause_txt'] === 'Channel technology PJSIP is not ',
    var_export($p, TRUE));

// Rejected without a message
list($llamada, $tub, $lista) = originate(array('Response' => 'Error'));
$upd = $tub->find('msg_SQLWorkerProcess_sqlupdatecalls');
$p = count($upd) ? $upd[0][0] : array();
check('rejected, no message: failure_cause_txt is "Originate rejected"',
    isset($p['failure_cause_txt']) && $p['failure_cause_txt'] === 'Originate rejected', var_export($p, TRUE));

// Accepted Originate: previous behavior
list($llamada, $tub, $lista) = originate(array('Response' => 'Success', 'Message' => 'Originate successfully queued'));
$bFailure = FALSE;
foreach ($tub->find('msg_SQLWorkerProcess_sqlupdatecalls') as $a)
    if (isset($a[0]['status']) && $a[0]['status'] == 'Failure') $bFailure = TRUE;
check('accepted: no Failure is written', !$bFailure);
check('accepted: call stays in the list', iterator_count($lista->getIterator()) == 1);

echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
