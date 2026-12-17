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
 * Call Center > Incoming calls > Queues: the list showed only the queue
 * number ("500") under "Name Queue", while the form shows "500 Atención".
 * Run with PHP 8.4:
 *
 *   php tests/queues-list-name-test.php
 *
 * Checks:
 *   - paloSantoColaEntrante::etiquetasColas() maps each queue number to the
 *     "number description" text that paloQueue::getQueue() returns;
 *   - a queue that getQueue() does not return keeps its bare number;
 *   - listarColas() reads the queues with getQueue(), shows the label from
 *     etiquetasColas() and escapes it;
 *   - listarColas() passes paloQueue a variable (its constructor takes the
 *     connection by reference).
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
$dir = dirname(__DIR__).'/modules/queues';
require_once "$dir/libs/paloSantoColaEntrante.class.php";

$bExiste = method_exists('paloSantoColaEntrante', 'etiquetasColas');
check('etiquetasColas() exists', $bExiste);
if ($bExiste) {
    $getQueue = array(array('500', '500 Atención'), array('501', '501 Cobranza'));
    $m = paloSantoColaEntrante::etiquetasColas($getQueue);
    check('queue 500 is labeled with its name', ($m['500'] ?? NULL) === '500 Atención', var_export($m, TRUE));
    check('queue 501 is labeled with its name', ($m['501'] ?? NULL) === '501 Cobranza');
    check('an unknown queue is not in the map', !isset($m['502']));
    check('no queues gives an empty map', paloSantoColaEntrante::etiquetasColas(array()) === array());
    check('a getQueue() failure gives an empty map', paloSantoColaEntrante::etiquetasColas(FALSE) === array());
}

$php = file_get_contents("$dir/index.php");
$i = strpos($php, 'function listarColas(');
$j = strpos($php, 'function crearCola(');
$body = ($i !== FALSE && $j !== FALSE) ? substr($php, $i, $j - $i) : '';
check('listarColas() reads the queues with getQueue()', strpos($body, '->getQueue()') !== FALSE);
check('listarColas() labels each queue with etiquetasColas()', strpos($body, 'paloSantoColaEntrante::etiquetasColas(') !== FALSE);
check('listarColas() falls back to the bare number',
    preg_match('/\$arrEtiquetas\[\$tuplaQueue\[\'queue\'\]\]\s*\?\?\s*\$tuplaQueue\[\'queue\'\]/', $body) === 1);
check('listarColas() escapes the label', strpos($body, "htmlentities(\$arrEtiquetas[") !== FALSE);
// paloQueue::__construct(&$pDB) takes the connection by reference: passing
// "new paloDB(...)" directly logs "Only variables should be passed by
// reference" on every visit to the queue list.
check('listarColas() passes a variable to paloQueue, not a temporary object',
    strpos($body, 'new paloQueue(') !== FALSE && preg_match('/new paloQueue\(\s*new\s/', $body) === 0);

echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
