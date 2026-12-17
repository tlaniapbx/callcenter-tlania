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
 * Static test of the Agent Console scripts against jQuery 3, which the web
 * interface loads (libs/js/jquery/jquery-3.7.1.min.js). Run with PHP 8.4:
 *
 *   php tests/agent-console-jquery3-test.php
 *
 * jQuery 3 removed the .selector property, $.browser, .andSelf(), .size(),
 * .live() and .die(). The console calls .layout() before it binds the
 * Hangup, Hold, Break and Logout buttons, so an exception there leaves those
 * buttons without a click handler.
 *
 * Checks, for every .js file of modules/agent_console/themes/default/js
 * (comment lines are skipped):
 *   - .selector is never read without a fallback (".selector.split(" and
 *     similar direct uses);
 *   - none of the other APIs removed in jQuery 3 is used.
 * And in javascript.js:
 *   - .layout() runs before the click handlers are bound, which is why the
 *     first check matters;
 *   - button labels are not changed through a child <span>: since jQuery UI
 *     1.12 a button has no such span (the web interface loads 1.14.2), so
 *     the Break button kept saying "Start break" during a break. Labels
 *     change with .button('option', 'label', ...).
 * Exit code 0 when every check passes, 1 otherwise.
 */
$failures = 0;
function check($sNombre, $bOk, $sDetalle = '')
{
    global $failures;
    echo ($bOk ? 'PASS: ' : 'FAIL: ').$sNombre.(!$bOk && $sDetalle !== '' ? " ($sDetalle)" : '')."\n";
    if (!$bOk) $failures++;
}

$sDir = dirname(__DIR__).'/modules/agent_console/themes/default/js';
$aArchivos = glob("$sDir/*.js");
check('agent console scripts found', count($aArchivos) > 0, $sDir);

$aRemovidos = array(
    'unguarded .selector'   => '/\$\w*\.selector\.(split|replace|indexOf|length)\b/',
    '$.browser'             => '/\$\.browser\b|jQuery\.browser\b/',
    '.andSelf()'            => '/\.andSelf\s*\(/',
    '.size()'               => '/\)\s*\.size\s*\(\s*\)/',
    '.live()'               => '/\.live\s*\(/',
    '.die()'                => '/\.die\s*\(/',
);
foreach ($aArchivos as $sArchivo) {
    $sCodigo = file_get_contents($sArchivo);
    $sNombre = basename($sArchivo);
    foreach ($aRemovidos as $sApi => $sPatron) {
        $iLineas = array();
        foreach (preg_split('/\r?\n/', $sCodigo) as $i => $sLinea) {
            // Comment lines only talk about the API
            if (preg_match('#^\s*(//|/\*|\*)#', $sLinea)) continue;
            if (preg_match($sPatron, $sLinea)) $iLineas[] = $i + 1;
        }
        check("$sNombre does not use $sApi", count($iLineas) === 0, 'line '.implode(', ', $iLineas));
    }
}

$sConsola = file_get_contents("$sDir/javascript.js");
$iLayout = strpos($sConsola, ".layout(");
$iHold = strpos($sConsola, "$('#btn_hold').click(do_hold)");
check('javascript.js calls .layout() before binding the Hold button',
    $iLayout !== FALSE && $iHold !== FALSE && $iLayout < $iHold);

$iSpan = preg_match_all("/\\.children\\(\\s*'span'\\s*\\)\\.text\\(/", $sConsola);
check("javascript.js does not set a button label through a child span", $iSpan === 0, $iSpan);
check("javascript.js sets the Break button label with .button('option', 'label')",
    substr_count($sConsola, "button('option', 'label', respuesta[i].txt_btn_break)") === 2);

echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
