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
 * Campaign monitoring and the two campaign panels: an error such as "the
 * dialer is stopped" (tls://localhost:20005 Connection refused) must stay on
 * screen while it lasts. mostrar_mensaje_error() faded it out after 5 s and
 * left an empty page or zero counters with no explanation. Run with PHP 8.4:
 *
 *   php tests/monitor-error-stays-visible-test.php
 *
 * Checks, for the three javascript.js files:
 *   - mostrar_mensaje_error() shows the message and never fades it out;
 *   - ocultar_mensaje_error() hides it, and is called after a good response.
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
function cuerpo($js, $fn)
{
    if (!preg_match('/function '.$fn.'\s*\([^)]*\)\s*\{/', $js, $m, PREG_OFFSET_CAPTURE)) return NULL;
    $i = $m[0][1] + strlen($m[0][0]); $n = 1; $j = $i;
    for (; $j < strlen($js) && $n > 0; $j++) { if ($js[$j] == '{') $n++; elseif ($js[$j] == '}') $n--; }
    return substr($js, $i, $j - $i);
}
$root = dirname(__DIR__);
foreach (array('campaign_monitoring', 'rep_incoming_campaigns_panel', 'rep_outgoing_campaigns_panel') as $m) {
    $js = file_get_contents("$root/modules/$m/themes/default/js/javascript.js");
    $show = cuerpo($js, 'mostrar_mensaje_error');
    check("$m: mostrar_mensaje_error() shows the message", !is_null($show) && strpos($show, '.show(') !== FALSE);
    check("$m: mostrar_mensaje_error() does not fade it out",
        !is_null($show) && strpos($show, 'fadeOut') === FALSE && strpos($show, 'setTimeout') === FALSE, (string)$show);
    $hide = cuerpo($js, 'ocultar_mensaje_error');
    check("$m: ocultar_mensaje_error() hides the message", !is_null($hide) && strpos($hide, '.hide()') !== FALSE);
    check("$m: ocultar_mensaje_error() is called after a good response",
        substr_count($js, 'ocultar_mensaje_error();') >= 1);
}
echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
