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
 * The trunk of an outgoing campaign call must reach calls.trunk. Run with
 * PHP 8.4:
 *
 *   php tests/outgoing-trunk-saved-test.php
 *
 * The dialer wrote calls.trunk only when the call joined the queue, so a
 * call scheduled for a given agent (it never joins the queue) kept a NULL
 * trunk, and a queue join seen before the channel was known wrote NULL.
 * Checks:
 *   - an answered Originate (OriginateResponse Success) writes the trunk
 *     taken from the channel, also for a call scheduled for an agent;
 *   - a queue join with an unknown trunk does not write trunk = NULL;
 *   - a queue join with a known trunk still writes it (previous behavior);
 *   - a failed Originate does not write a trunk.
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

class TrunkTestLog { public $lines = array(); function output($s) { $this->lines[] = $s; } }
class TrunkTestTuberia
{
    public $calls = array();
    function __call($m, $a) { $this->calls[] = array($m, $a); return NULL; }
    function updates()
    {
        $r = array();
        foreach ($this->calls as $c) if ($c[0] == 'msg_SQLWorkerProcess_sqlupdatecalls') $r[] = $c[1][0];
        return $r;
    }
}
class TrunkTestCampania
{
    public $id = 9; public $queue = '500';
    function agregarTiempoContestar($s) {}
}

function nueva()
{
    $tub = new TrunkTestTuberia();
    $lista = new ListaLlamadas($tub, new TrunkTestLog());
    $llamada = $lista->nuevaLlamada('outgoing');
    $llamada->id_llamada = 41;
    $llamada->phone = '5550020016';
    $llamada->status = 'Placing';
    $llamada->campania = new TrunkTestCampania();
    $llamada->timestamp_originatestart = 1797490000.0;
    return array($llamada, $tub);
}
function trunkEscrito($tub)
{
    $t = array();
    foreach ($tub->updates() as $u) if (array_key_exists('trunk', $u)) $t[] = $u['trunk'];
    return $t;
}

// Answered Originate
list($llamada, $tub) = nueva();
$llamada->llamadaFueOriginada(1797490005.0, '1797490000.44', 'PJSIP/trunk2-0000001a', 'Success');
check('answered Originate writes the trunk taken from the channel',
    trunkEscrito($tub) === array('PJSIP/trunk2'), var_export(trunkEscrito($tub), TRUE));

// Answered Originate of a call scheduled for an agent (it never joins the queue)
list($llamada, $tub) = nueva();
$agente = (object)array('channel' => 'Agent/8001', 'type' => 'Agent', 'llamada_agendada' => NULL);
$llamada->agente_agendado = $agente;
$llamada->llamadaFueOriginada(1797490005.0, '1797490000.45', 'PJSIP/cc-lab-cust-00000044', 'Success');
check('scheduled call: answered Originate writes the trunk',
    trunkEscrito($tub) === array('PJSIP/cc-lab-cust'), var_export(trunkEscrito($tub), TRUE));

// Queue join before the trunk is known
list($llamada, $tub) = nueva();
$llamada->llamadaEntraEnCola(1797490006.0, 'Local/500@from-internal-0000002b;2', '500');
$u = $tub->updates();
check('queue join with unknown trunk updates the row', count($u) == 1, count($u));
check('queue join with unknown trunk does not write trunk = NULL',
    count($u) == 1 && !array_key_exists('trunk', $u[0]), var_export($u, TRUE));

// Queue join with a known trunk (previous behavior)
list($llamada, $tub) = nueva();
$llamada->llamadaEntraEnCola(1797490006.0, 'PJSIP/trunk2-0000001b', '500');
check('queue join with known trunk still writes it',
    trunkEscrito($tub) === array('PJSIP/trunk2'), var_export(trunkEscrito($tub), TRUE));

// Failed Originate
list($llamada, $tub) = nueva();
$llamada->llamadaFueOriginada(1797490005.0, '<null>', NULL, 'Failure');
check('failed Originate does not write a trunk', trunkEscrito($tub) === array(), var_export(trunkEscrito($tub), TRUE));

echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
