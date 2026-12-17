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
 * Live monitors (SSE): a stream must not outlive SSE_MAX_LIFETIME seconds.
 * Run with PHP 8.4:
 *
 *   php tests/sse-max-lifetime-test.php
 *
 * Behind NAT or a VPN, a closed browser tab may never reach Apache, so the
 * PHP-FPM worker kept the SSE loop running for about 20 minutes; a few
 * monitors opened and closed took all the workers and the whole web UI
 * stopped answering. Checks:
 *   - issabel2.lib.php defines SSE_MAX_LIFETIME (300 s) and
 *     sseTiempoAgotado(), which is TRUE only for SSE once the time is up;
 *   - sseCerrarParaReconectar() sends {"sse_reconnect":true} only for SSE;
 *   - the four SSE modules start the clock after initSSE(), end their loop
 *     with sseTiempoAgotado() and send the reconnect notice;
 *   - their javascript.js reopens the stream on sse_reconnect.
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
$root = dirname(__DIR__);
class Services_JSON { function encode($v) { return json_encode($v); } }
$printed = '';
function printflush($s) { global $printed; $printed .= $s; }
function getParameter($s) { return NULL; }
require_once "$root/modules/agent_console/libs/issabel2.lib.php";

check('SSE_MAX_LIFETIME is 300 s', defined('SSE_MAX_LIFETIME') && SSE_MAX_LIFETIME === 300);
check('sseTiempoAgotado() exists', function_exists('sseTiempoAgotado'));
if (function_exists('sseTiempoAgotado')) {
    check('SSE stream before the limit goes on', sseTiempoAgotado(TRUE, 1000, 1299) === FALSE);
    check('SSE stream at the limit ends', sseTiempoAgotado(TRUE, 1000, 1300) === TRUE);
    check('long polling is not limited', sseTiempoAgotado(FALSE, 1000, 99999) === FALSE);
}
check('sseCerrarParaReconectar() exists', function_exists('sseCerrarParaReconectar'));
if (function_exists('sseCerrarParaReconectar')) {
    $printed = '';
    sseCerrarParaReconectar(TRUE);
    check('SSE gets the reconnect notice', $printed === "data: {\"sse_reconnect\":true}\n\n", var_export($printed, TRUE));
    $printed = '';
    sseCerrarParaReconectar(FALSE);
    check('long polling gets no notice', $printed === '', var_export($printed, TRUE));
}

$modulos = array(
    'rep_agents_monitoring'         => 'do_checkstatus',
    'rep_incoming_calls_monitoring' => 'do_checkstatus',
    'rep_incoming_campaigns_panel'  => 'startStatusMonitoring',
    'rep_outgoing_campaigns_panel'  => 'startStatusMonitoring',
);
foreach ($modulos as $m => $fn) {
    $php = file_get_contents("$root/modules/$m/index.php");
    $js = file_get_contents("$root/modules/$m/themes/default/js/javascript.js");
    check("$m starts the clock after initSSE()",
        preg_match('/initSSE\(\$bSSE\);\s*\$iInicioSSE = time\(\);/', $php) === 1);
    check("$m ends the SSE loop with sseTiempoAgotado()",
        preg_match('/\} while \(\$bSSE && connection_status\(\) == CONNECTION_NORMAL\s*&& !sseTiempoAgotado\(\$bSSE, \$iInicioSSE\)\);/', $php) === 1);
    check("$m sends the reconnect notice", strpos($php, 'sseCerrarParaReconectar($bSSE);') !== FALSE);
    check("$m javascript reopens the stream on sse_reconnect",
        preg_match('/if \(r\.sse_reconnect\) \{\s*event\.target\.close\(\);\s*setTimeout\('.$fn.', 100\);\s*return;\s*\}/', $js) === 1);
}
echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
