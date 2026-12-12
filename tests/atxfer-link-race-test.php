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
 * Regression test for S9: attended-transfer msg_Link() race on Asterisk 24.
 *
 * When a callback PJSIP agent (PJSIP/9920) completes an attended transfer via
 * ECCP hangup (dual Redirect: colleague PJSIP/9921 -> atxfer-bridge, agent
 * PJSIP/9920 -> cbxfer-done), Asterisk 24 can emit BridgeEnter (customer <->
 * PJSIP/9921-...) BEFORE the agent's Hangup from cbxfer-done.
 *
 * msg_BridgeEnter() forwards to msg_Link(), which must NOT prematurely call
 * llamadaFinalizaSeguimiento() while the source agent is mid-consultation or
 * has a pending transfer, so the agent's Hangup (or _finalizarTransferencia)
 * remains the owner of llamadaTransferidaDesdeAgente() and emits the Transfer
 * progress row.
 *
 * Run with PHP 8.4:
 *   php tests/atxfer-link-race-test.php
 *
 * Exit code: 0 when every check passes, 1 otherwise.
 * Any PHP notice, warning or deprecation is turned into a failure.
 */
error_reporting(E_ALL);
ini_set('display_errors', 'stderr');

$GLOBALS['failures'] = 0;
set_error_handler(function ($errno, $errstr, $errfile, $errline) {
    // PHP 8.5 deprecated isset($arr[null]); untouched ListaLlamadas::remover()
    // checks isset($_indices['dialstring'][$obj->dialstring]) for incoming calls
    // where dialstring/actionid are NULL (clean on target Tlania PHP 8.4).
    if (PHP_VERSION_ID >= 80500
        && $errno === E_DEPRECATED
        && strpos($errstr, 'Using null as an array offset is deprecated') !== FALSE
        && basename($errfile) === 'ListaLlamadas.class.php') {
        return TRUE;
    }
    fwrite(STDERR, "FAIL: PHP error $errno: $errstr at $errfile:$errline\n");
    $GLOBALS['failures']++;
    return TRUE;
});

$dialerDir = dirname(__DIR__).'/setup/dialer_process/dialer';
foreach (array(
    'AbstractProcess',
    'TuberiaProcess',
    'AsteriskCompat',
    'Agente',
    'ListaAgentes',
    'Llamada',
    'ListaLlamadas',
    'AMIEventProcess',
) as $cls) {
    require_once $dialerDir.'/'.$cls.'.class.php';
}

class RaceTestLog
{
    public $lines = array();
    public function output($s) { $this->lines[] = $s; }
    public function reset() { $this->lines = array(); }
    public function hasSubstring($needle)
    {
        foreach ($this->lines as $line) {
            if (strpos($line, $needle) !== FALSE) return TRUE;
        }
        return FALSE;
    }
}

class RaceTestAMI
{
    public $calls = array();
    public function __call($method, $args)
    {
        $this->calls[] = array($method, $args);
        return array('Response' => 'Success', 'Message' => 'ok');
    }
}

class RaceTestTuberia
{
    public $calls = array();
    public function __call($method, $args)
    {
        $this->calls[] = array($method, $args);
    }
    public function reset() { $this->calls = array(); }
    public function findCalls($method)
    {
        $out = array();
        foreach ($this->calls as $c) {
            if ($c[0] === $method) $out[] = $c[1];
        }
        return $out;
    }
}

function fmt($v)
{
    if (is_object($v)) {
        return get_class($v).'('.(method_exists($v, '__toString') ? (string)$v : spl_object_id($v)).')';
    }
    return var_export($v, TRUE);
}

function check($label, $expected, $actual)
{
    if ($expected === $actual) {
        echo "  ok   $label\n";
        return;
    }
    echo "  FAIL $label: expected ".fmt($expected).', got '.fmt($actual)."\n";
    $GLOBALS['failures']++;
}

function check_true($label, $cond, $detail = '')
{
    if ($cond) {
        echo "  ok   $label\n";
        return;
    }
    echo "  FAIL $label".($detail !== '' ? ": $detail" : '')."\n";
    $GLOBALS['failures']++;
}

/* Build a fresh AMIEventProcess wired with real ListaAgentes, ListaLlamadas,
 * AsteriskCompat(24.0.0), a logged-in callback agent PJSIP/9920, and an
 * incoming call linked to PJSIP/9920. */
function make_fixture(
    $callUid = '1700000001.1',
    $custChan = 'Local/9896@cc-t8-customer-00000001;2',
    $agentUid = '1700000001.5',
    $agentRealChan = 'PJSIP/9920-00000005',
    $agentType = 'PJSIP',
    $agentNum = '9920'
) {
    $compat = new AsteriskCompat(array(24, 0, 0));
    $log = new RaceTestLog();
    $ami = new RaceTestAMI();
    $tuberia = new RaceTestTuberia();

    $listaAgentes = new ListaAgentes($tuberia, $log);
    $listaAgentes->setCompat($compat);
    $listaLlamadas = new ListaLlamadas($tuberia, $log);

    $agente = $listaAgentes->nuevoAgente(1, $agentNum, 'Test Agent '.$agentNum, TRUE, $agentType);
    $agente->setCompat($compat);
    $agente->iniciarLoginAgente('PJSIP/'.$agentNum);
    $agente->completarLoginAgente($ami);
    $agente->asignarEstadoEnColas(array('9896' => AST_DEVICE_INUSE));

    $llamada = $listaLlamadas->nuevaLlamada('incoming');
    $llamada->uniqueid = $callUid;
    $llamada->id_llamada = 101;
    $llamada->id_queue_call_entry = 1;
    $llamada->phone = '5550008';
    $llamada->llamadaEntraEnCola(1700000000.0, $custChan, '9896');
    $llamada->llamadaEnlazadaAgente(
        1700000001.0,
        $agente,
        $custChan,
        $agentUid,
        $agente->channel,
        $agentRealChan
    );
    $llamada->id_current_call = 501;

    $rc = new ReflectionClass('AMIEventProcess');
    $proc = $rc->newInstanceWithoutConstructor();
    foreach (array(
        'DEBUG'          => FALSE,
        '_log'           => $log,
        '_ami'           => $ami,
        '_tuberia'       => $tuberia,
        '_config'        => array('dialer' => array('llamada_corta' => 10)),
        '_listaAgentes'  => $listaAgentes,
        '_listaLlamadas' => $listaLlamadas,
        '_compat'        => $compat,
    ) as $prop => $val) {
        $rc->getProperty($prop)->setValue($proc, $val);
    }

    $log->reset();
    $tuberia->reset();

    return array(
        'proc'          => $proc,
        'log'           => $log,
        'ami'           => $ami,
        'tuberia'       => $tuberia,
        'listaAgentes'  => $listaAgentes,
        'listaLlamadas' => $listaLlamadas,
        'compat'        => $compat,
        'agente'        => $agente,
        'llamada'       => $llamada,
        'callUid'       => $callUid,
        'custChan'      => $custChan,
        'agentUid'      => $agentUid,
        'agentRealChan' => $agentRealChan,
    );
}

/* ============================================================================
 * Case 1A (RED before fix, GREEN after):
 * Callback agent PJSIP/9920 completes an answered attended transfer to
 * non-agent colleague PJSIP/9921-00000006. Asterisk delivers BridgeEnter/Link
 * (customer <-> PJSIP/9921-00000006) BEFORE PJSIP/9920's cbxfer-done Hangup.
 * ==========================================================================*/
echo "Case 1A: callback attended-transfer answered consultation race (msg_Link before cbxfer-done Hangup)\n";
{
    $f = make_fixture();
    $proc = $f['proc'];
    $llamada = $f['llamada'];
    $agente = $f['agente'];
    $tuberia = $f['tuberia'];
    $log = $f['log'];

    // Start consultation and mark colleague answered through public handlers
    $proc->msg_marcarConsultationIniciada('ECCPWorkerProcess', 'AMIEventProcess',
        'marcarConsultationIniciada', 1700000002,
        array('PJSIP/9920', 1700000002.0, $f['custChan']));
    $proc->msg_UserEvent('userevent', array(
        'Event'                    => 'UserEvent',
        'UserEvent'                => 'ConsultationAnswered',
        'Agent'                    => 'PJSIP/9920',
        'Channel'                  => 'PJSIP/9921-00000006',
        'local_timestamp_received' => 1700000003.0,
    ), 'test', 5038);

    $log->reset();
    $tuberia->reset();

    // Race step 1: msg_Link arrives with customer + non-agent colleague 9921 BEFORE agent Hangup
    $proc->msg_Link('bridge', array(
        'Event'                    => 'Bridge',
        'Channel1'                 => 'PJSIP/9921-00000006',
        'Uniqueid1'                => '1700000001.6',
        'Channel2'                 => $f['custChan'],
        'Uniqueid2'                => $f['callUid'],
        'local_timestamp_received' => 1700000004.0,
    ), 'test', 5038);

    check('no AgentUnlinked emitted by early msg_Link', 0, count($tuberia->findCalls('msg_SQLWorkerProcess_AgentUnlinked')));
    check('no sqlupdatecalls emitted by early msg_Link', 0, count($tuberia->findCalls('msg_SQLWorkerProcess_sqlupdatecalls')));
    check('no sqldeletecurrentcalls emitted by early msg_Link', 0, count($tuberia->findCalls('msg_SQLWorkerProcess_sqldeletecurrentcalls')));
    check('no requerir_nuevaListaAgentes emitted', 0, count($tuberia->findCalls('msg_SQLWorkerProcess_requerir_nuevaListaAgentes')));
    check('no ERR agent-not-loaded logged', FALSE, $log->hasSubstring('no se ha cargado información de agente 9921'));
    check('llamada->agente remains PJSIP/9920', $agente, $llamada->agente);
    check('agente->llamada remains active', $llamada, $agente->llamada);
    check('agente->UniqueidAgente preserved for Hangup lookup', $f['agentUid'], $agente->UniqueidAgente);
    check('llamada->timestamp_hangup remains NULL', NULL, $llamada->timestamp_hangup);
    check('llamada remains tracked in ListaLlamadas', $llamada, $f['listaLlamadas']->buscar('uniqueid', $f['callUid']));

    // Race step 2: cbxfer-done Hangup for PJSIP/9920 arrives right after
    $tuberia->reset();
    $proc->msg_Hangup('hangup', array(
        'Event'                    => 'Hangup',
        'Channel'                  => $f['agentRealChan'],
        'Uniqueid'                 => $f['agentUid'],
        'Cause'                    => '16',
        'Cause-txt'                => 'Normal Clearing',
        'local_timestamp_received' => 1700000004.1,
    ), 'test', 5038);

    $unlinked = $tuberia->findCalls('msg_SQLWorkerProcess_AgentUnlinked');
    check('agent Hangup emits exactly one AgentUnlinked', 1, count($unlinked));
    check('AgentUnlinked is for PJSIP/9920', 'PJSIP/9920', isset($unlinked[0][0]) ? $unlinked[0][0] : NULL);
    $progreso = isset($unlinked[0][8]) ? $unlinked[0][8] : array();
    check('AgentUnlinked progress new_status is Transfer', 'Transfer', isset($progreso['new_status']) ? $progreso['new_status'] : NULL);
    check('current_call_entry deleted on transfer release', 1, count($tuberia->findCalls('msg_SQLWorkerProcess_sqldeletecurrentcalls')));
    check('llamada->agente cleared after transfer release', NULL, $llamada->agente);
    check('agente->llamada cleared after transfer release', NULL, $agente->llamada);
    check('llamada stays in ListaLlamadas until customer hangs up', $llamada, $f['listaLlamadas']->buscar('uniqueid', $f['callUid']));

    $eccpEvents = $tuberia->findCalls('msg_ECCPProcess_emitirEventos');
    $hasConsultEnd = FALSE;
    foreach ($eccpEvents as $args) {
        foreach ($args[0] as $ev) {
            if ($ev[0] === 'ConsultationEnd' && $ev[1][0] === 'PJSIP/9920') $hasConsultEnd = TRUE;
        }
    }
    check_true('ConsultationEnd emitted for PJSIP/9920', $hasConsultEnd);

    // Race step 3: Customer hangs up after talking to colleague 9921
    $tuberia->reset();
    $proc->msg_Hangup('hangup', array(
        'Event'                    => 'Hangup',
        'Channel'                  => $f['custChan'],
        'Uniqueid'                 => $f['callUid'],
        'Cause'                    => '16',
        'Cause-txt'                => 'Normal Clearing',
        'local_timestamp_received' => 1700000008.1,
    ), 'test', 5038);

    $updates = $tuberia->findCalls('msg_SQLWorkerProcess_sqlupdatecalls');
    check('customer Hangup updates call_entry', 1, count($updates));
    check('customer Hangup marks call_entry terminada', 'terminada', isset($updates[0][0]['status']) ? $updates[0][0]['status'] : NULL);
    $progCalls = $tuberia->findCalls('msg_SQLWorkerProcess_notificarProgresoLlamada');
    check('customer Hangup emits Hangup progress row', 'Hangup', isset($progCalls[0][0]['new_status']) ? $progCalls[0][0]['new_status'] : NULL);
    check('llamada removed from ListaLlamadas after customer Hangup', NULL, $f['listaLlamadas']->buscar('uniqueid', $f['callUid']));
}

/* ============================================================================
 * Case 1B (RED before fix, GREEN after):
 * Same race driven through msg_BridgeEnter() (2 channels entering simple_bridge)
 * ==========================================================================*/
echo "Case 1B: same race via msg_BridgeEnter() (Asterisk 24 entry point)\n";
{
    $f = make_fixture();
    $proc = $f['proc'];
    $llamada = $f['llamada'];
    $agente = $f['agente'];
    $tuberia = $f['tuberia'];

    $proc->msg_marcarConsultationIniciada('ECCPWorkerProcess', 'AMIEventProcess',
        'marcarConsultationIniciada', 1700000002,
        array('PJSIP/9920', 1700000002.0, $f['custChan']));
    $proc->msg_UserEvent('userevent', array(
        'Event'                    => 'UserEvent',
        'UserEvent'                => 'ConsultationAnswered',
        'Agent'                    => 'PJSIP/9920',
        'Channel'                  => 'PJSIP/9921-00000006',
        'local_timestamp_received' => 1700000003.0,
    ), 'test', 5038);
    $tuberia->reset();

    $proc->msg_BridgeEnter('bridgeenter', array(
        'Event'                    => 'BridgeEnter',
        'BridgeTechnology'         => 'simple_bridge',
        'BridgeUniqueid'           => 'br-atxfer-1',
        'BridgeNumChannels'        => '1',
        'Channel'                  => $f['custChan'],
        'Uniqueid'                 => $f['callUid'],
        'local_timestamp_received' => 1700000004.0,
    ), 'test', 5038);
    $proc->msg_BridgeEnter('bridgeenter', array(
        'Event'                    => 'BridgeEnter',
        'BridgeTechnology'         => 'simple_bridge',
        'BridgeUniqueid'           => 'br-atxfer-1',
        'BridgeNumChannels'        => '2',
        'Channel'                  => 'PJSIP/9921-00000006',
        'Uniqueid'                 => '1700000001.6',
        'local_timestamp_received' => 1700000004.01,
    ), 'test', 5038);

    check('BridgeEnter race does not emit AgentUnlinked', 0, count($tuberia->findCalls('msg_SQLWorkerProcess_AgentUnlinked')));
    check('BridgeEnter race preserves llamada->agente', $agente, $llamada->agente);
    check('BridgeEnter race keeps llamada tracked', $llamada, $f['listaLlamadas']->buscar('uniqueid', $f['callUid']));
}

/* ============================================================================
 * Case 1C (RED before fix, GREEN after):
 * Ringing-only consultation (_agentesEnConsultation set, not yet answered)
 * with both Local customer channel and PJSIP trunk customer channel ($sChannel NULL)
 * ==========================================================================*/
echo "Case 1C: consultation in progress (_agentesEnConsultation only, before answer)\n";
{
    $f = make_fixture('1700000010.1', 'PJSIP/5550008-00000001', '1700000010.5', 'PJSIP/9920-00000005');
    $proc = $f['proc'];
    $llamada = $f['llamada'];
    $agente = $f['agente'];
    $tuberia = $f['tuberia'];

    $proc->msg_marcarConsultationIniciada('ECCPWorkerProcess', 'AMIEventProcess',
        'marcarConsultationIniciada', 1700000012,
        array('PJSIP/9920', 1700000012.0, $f['custChan']));
    $tuberia->reset();

    // Both channels match TECH/digits and neither is a known agent -> $sChannel is NULL
    $proc->msg_Link('bridge', array(
        'Event'                    => 'Bridge',
        'Channel1'                 => 'PJSIP/9921-00000006',
        'Uniqueid1'                => '1700000010.6',
        'Channel2'                 => $f['custChan'],
        'Uniqueid2'                => $f['callUid'],
        'local_timestamp_received' => 1700000013.0,
    ), 'test', 5038);

    check('consultation-only does not finalize call (NULL sChannel)', 0, count($tuberia->findCalls('msg_SQLWorkerProcess_AgentUnlinked')));
    check('llamada->agente preserved during consultation reshuffle', $agente, $llamada->agente);
    check('llamada stays in ListaLlamadas', $llamada, $f['listaLlamadas']->buscar('uniqueid', $f['callUid']));
}

/* ============================================================================
 * Case 1D (RED before fix, GREEN after):
 * Pending transfer ($llamada->transfer_pending = TRUE) before source agent release
 * ==========================================================================*/
echo "Case 1D: transfer_pending set on call before source agent release\n";
{
    $f = make_fixture('1700000020.1', 'Local/9896@cc-t8-customer-00000002;2', '1700000020.5', 'PJSIP/9920-00000005');
    $proc = $f['proc'];
    $llamada = $f['llamada'];
    $agente = $f['agente'];
    $tuberia = $f['tuberia'];

    $llamada->transfer_pending = TRUE;

    $proc->msg_Link('bridge', array(
        'Event'                    => 'Bridge',
        'Channel1'                 => 'PJSIP/9921-00000006',
        'Uniqueid1'                => '1700000020.6',
        'Channel2'                 => $f['custChan'],
        'Uniqueid2'                => $f['callUid'],
        'local_timestamp_received' => 1700000023.0,
    ), 'test', 5038);

    check('transfer_pending prevents premature finalization in msg_Link', 0, count($tuberia->findCalls('msg_SQLWorkerProcess_AgentUnlinked')));
    check('llamada->agente remains PJSIP/9920', $agente, $llamada->agente);
    check('llamada stays in ListaLlamadas', $llamada, $f['listaLlamadas']->buscar('uniqueid', $f['callUid']));

    // Subsequent finalizarTransferencia cleanly emits Transfer
    $proc->msg_finalizarTransferencia('ECCPWorkerProcess', 'AMIEventProcess',
        'finalizarTransferencia', 1700000024, array('PJSIP/9920'));
    $unlinked = $tuberia->findCalls('msg_SQLWorkerProcess_AgentUnlinked');
    check('finalizarTransferencia emits AgentUnlinked Transfer', 'Transfer',
        isset($unlinked[0][8]['new_status']) ? $unlinked[0][8]['new_status'] : NULL);
}

/* ============================================================================
 * Case 1E (RED before fix, GREEN after):
 * _agentesConsultaContestada set alone (e.g. ConsultationAnswered arrived even
 * if _agentesEnConsultation is absent) still prevents premature finalization.
 * ==========================================================================*/
echo "Case 1E: _agentesConsultaContestada set independently prevents premature finalization\n";
{
    $f = make_fixture('1700000025.1', 'Local/9896@cc-t8-customer-00000002b;2', '1700000025.5', 'PJSIP/9920-00000005');
    $proc = $f['proc'];
    $llamada = $f['llamada'];
    $agente = $f['agente'];
    $tuberia = $f['tuberia'];

    // Only ConsultationAnswered UserEvent (no msg_marcarConsultationIniciada)
    $proc->msg_UserEvent('userevent', array(
        'Event'                    => 'UserEvent',
        'UserEvent'                => 'ConsultationAnswered',
        'Agent'                    => 'PJSIP/9920',
        'Channel'                  => 'PJSIP/9921-00000006',
        'local_timestamp_received' => 1700000026.0,
    ), 'test', 5038);
    $tuberia->reset();

    $proc->msg_Link('bridge', array(
        'Event'                    => 'Bridge',
        'Channel1'                 => 'PJSIP/9921-00000006',
        'Uniqueid1'                => '1700000025.6',
        'Channel2'                 => $f['custChan'],
        'Uniqueid2'                => $f['callUid'],
        'local_timestamp_received' => 1700000027.0,
    ), 'test', 5038);

    check('answered-consultation-only does not emit AgentUnlinked', 0, count($tuberia->findCalls('msg_SQLWorkerProcess_AgentUnlinked')));
    check('llamada->agente remains PJSIP/9920', $agente, $llamada->agente);
    check('llamada remains tracked in ListaLlamadas', $llamada, $f['listaLlamadas']->buscar('uniqueid', $f['callUid']));
}

/* ============================================================================
 * Case 2 (PRESERVE):
 * Normal (non-transfer, non-consultation) bridge to an unknown non-agent
 * channel still finalizes the call identically to before.
 * ==========================================================================*/
echo "Case 2 (PRESERVE): normal bridge to unknown non-agent channel still finalizes call\n";
{
    $f = make_fixture('1700000030.1', 'Local/9896@cc-t8-customer-00000003;2', '1700000030.5', 'PJSIP/9920-00000005');
    $proc = $f['proc'];
    $llamada = $f['llamada'];
    $agente = $f['agente'];
    $tuberia = $f['tuberia'];
    $log = $f['log'];

    $proc->msg_Link('bridge', array(
        'Event'                    => 'Bridge',
        'Channel1'                 => 'PJSIP/9921-00000006',
        'Uniqueid1'                => '1700000030.6',
        'Channel2'                 => $f['custChan'],
        'Uniqueid2'                => $f['callUid'],
        'local_timestamp_received' => 1700000034.0,
    ), 'test', 5038);

    check('ERR agent-not-loaded logged as before', TRUE, $log->hasSubstring('no se ha cargado información de agente 9921'));
    check('requerir_nuevaListaAgentes emitted as before', 1, count($tuberia->findCalls('msg_SQLWorkerProcess_requerir_nuevaListaAgentes')));
    $unlinked = $tuberia->findCalls('msg_SQLWorkerProcess_AgentUnlinked');
    check('AgentUnlinked emitted as before', 1, count($unlinked));
    check('AgentUnlinked progress new_status is Hangup', 'Hangup',
        isset($unlinked[0][8]['new_status']) ? $unlinked[0][8]['new_status'] : NULL);
    $updates = $tuberia->findCalls('msg_SQLWorkerProcess_sqlupdatecalls');
    check('call_entry updated to terminada', 'terminada',
        isset($updates[0][0]['status']) ? $updates[0][0]['status'] : NULL);
    check('llamada->agente cleared', NULL, $llamada->agente);
    check('agente->llamada cleared', NULL, $agente->llamada);
    check('llamada removed from ListaLlamadas', NULL, $f['listaLlamadas']->buscar('uniqueid', $f['callUid']));
}

/* ============================================================================
 * Case 3A (PRESERVE):
 * Transfer to another known Call Center agent (PJSIP/9922) after source agent
 * release (transfer_pending still TRUE, llamada->agente is NULL) still re-links
 * cleanly to the target agent and clears transfer_pending.
 * ==========================================================================*/
echo "Case 3A (PRESERVE): transfer to another known Call Center agent re-links cleanly\n";
{
    $f = make_fixture('1700000040.1', 'Local/9896@cc-t8-customer-00000004;2', '1700000040.5', 'PJSIP/9920-00000005');
    $proc = $f['proc'];
    $llamada = $f['llamada'];
    $agente9920 = $f['agente'];
    $tuberia = $f['tuberia'];

    // Add second logged-in Call Center agent PJSIP/9922
    $agente9922 = $f['listaAgentes']->nuevoAgente(2, '9922', 'Target Agent 9922', TRUE, 'PJSIP');
    $agente9922->setCompat($f['compat']);
    $agente9922->iniciarLoginAgente('PJSIP/9922');
    $agente9922->completarLoginAgente($f['ami']);
    $agente9922->asignarEstadoEnColas(array('9896' => AST_DEVICE_NOT_INUSE));

    // Reserve transfer + release source agent via finalizarTransferencia
    // (mirrors Request_agentauth_transfercallagent: transfer_pending stays TRUE after release)
    $llamada->transfer_pending = TRUE;
    $proc->msg_finalizarTransferencia('ECCPWorkerProcess', 'AMIEventProcess',
        'finalizarTransferencia', 1700000042, array('PJSIP/9920'));

    check('source agent released', NULL, $llamada->agente);
    check('source agent has no call', NULL, $agente9920->llamada);
    check('transfer_pending remains TRUE awaiting target Link', TRUE, $llamada->transfer_pending);

    $tuberia->reset();

    // Target agent PJSIP/9922 bridges with customer
    $proc->msg_Link('bridge', array(
        'Event'                    => 'Bridge',
        'Channel1'                 => 'PJSIP/9922-00000009',
        'Uniqueid1'                => '1700000040.9',
        'Channel2'                 => $f['custChan'],
        'Uniqueid2'                => $f['callUid'],
        'local_timestamp_received' => 1700000043.0,
    ), 'test', 5038);

    check('llamada re-linked to target agent PJSIP/9922', $agente9922, $llamada->agente);
    check('target agent holds llamada', $llamada, $agente9922->llamada);
    check('transfer_pending cleared after target re-link', FALSE, $llamada->transfer_pending);
    $linked = $tuberia->findCalls('msg_SQLWorkerProcess_AgentLinked');
    check('AgentLinked emitted for PJSIP/9922', 1, count($linked));
    check('AgentLinked channel is PJSIP/9922', 'PJSIP/9922', isset($linked[0][3]) ? $linked[0][3] : NULL);
    check('llamada remains tracked in ListaLlamadas', $llamada, $f['listaLlamadas']->buscar('uniqueid', $f['callUid']));
}

/* ============================================================================
 * Case 3B (PRESERVE):
 * Non-ECCP bridge from PJSIP/9920 to another known agent PJSIP/9922 (no
 * consultation, transfer_pending FALSE) still logs WARN and finalizes as before.
 * ==========================================================================*/
echo "Case 3B (PRESERVE): unmonitored bridge to another known agent without transfer state\n";
{
    $f = make_fixture('1700000050.1', 'Local/9896@cc-t8-customer-00000005;2', '1700000050.5', 'PJSIP/9920-00000005');
    $proc = $f['proc'];
    $llamada = $f['llamada'];
    $tuberia = $f['tuberia'];
    $log = $f['log'];

    $agente9922 = $f['listaAgentes']->nuevoAgente(2, '9922', 'Target Agent 9922', TRUE, 'PJSIP');
    $agente9922->setCompat($f['compat']);
    $agente9922->iniciarLoginAgente('PJSIP/9922');
    $agente9922->completarLoginAgente($f['ami']);

    $proc->msg_Link('bridge', array(
        'Event'                    => 'Bridge',
        'Channel1'                 => 'PJSIP/9922-00000009',
        'Uniqueid1'                => '1700000050.9',
        'Channel2'                 => $f['custChan'],
        'Uniqueid2'                => $f['callUid'],
        'local_timestamp_received' => 1700000053.0,
    ), 'test', 5038);

    check('WARN multiple-agents logged as before', TRUE, $log->hasSubstring('transferencia a otro agente'));
    $unlinked = $tuberia->findCalls('msg_SQLWorkerProcess_AgentUnlinked');
    check('AgentUnlinked Hangup emitted as before', 'Hangup',
        isset($unlinked[0][8]['new_status']) ? $unlinked[0][8]['new_status'] : NULL);
    check('llamada removed from ListaLlamadas as before', NULL, $f['listaLlamadas']->buscar('uniqueid', $f['callUid']));
}

/* ============================================================================
 * Case 3C (PRESERVE):
 * Agent-type (app_agent_pool) hold recovery via physical extension bridge swap
 * still runs llamadaRegresaHold() even when consultation state is present.
 * ==========================================================================*/
echo "Case 3C (PRESERVE): Agent-type app_agent_pool hold recovery via extension bridge swap\n";
{
    $f = make_fixture(
        '1700000060.1',
        'Local/9896@cc-t8-customer-00000006;2',
        '1700000060.5',
        'Local/1001@agents-00000005;1',
        'Agent',
        '1001'
    );
    $proc = $f['proc'];
    $llamada = $f['llamada'];
    $agente = $f['agente'];
    $tuberia = $f['tuberia'];

    // Put call OnHold and simulate active consultation flag
    $llamada->status = 'OnHold';
    $proc->msg_marcarConsultationIniciada('ECCPWorkerProcess', 'AMIEventProcess',
        'marcarConsultationIniciada', 1700000061,
        array('Agent/1001', 1700000061.0, $f['custChan']));
    $tuberia->reset();

    // Bridge swap with agent's physical login extension PJSIP/1001
    $proc->msg_Link('bridge', array(
        'Event'                    => 'Bridge',
        'Channel1'                 => 'PJSIP/1001-00000007',
        'Uniqueid1'                => '1700000060.7',
        'Channel2'                 => $f['custChan'],
        'Uniqueid2'                => $f['callUid'],
        'local_timestamp_received' => 1700000062.0,
    ), 'test', 5038);

    check('Agent-type hold recovery restores status to Success', 'Success', $llamada->status);
    check('Agent-type hold recovery preserves Agent/1001', $agente, $llamada->agente);
    check('Agent-type hold recovery emits OffHold progress', 'OffHold',
        isset($tuberia->findCalls('msg_SQLWorkerProcess_notificarProgresoLlamada')[0][0]['new_status'])
            ? $tuberia->findCalls('msg_SQLWorkerProcess_notificarProgresoLlamada')[0][0]['new_status'] : NULL);
}

echo ($GLOBALS['failures'] == 0 ? 'PASS' : 'FAIL').' total failures: '.$GLOBALS['failures']."\n";
exit($GLOBALS['failures'] == 0 ? 0 : 1);
