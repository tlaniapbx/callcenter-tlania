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
 * Static test of the Agent Console shift bar and call panels.
 * Run with PHP 8.4:
 *
 *   php tests/agent-console-shift-labels-test.php
 *
 * Checks:
 *   - the three shift counters (login, break and hold time) take their
 *     tooltip from index.php through _tr(), not from fixed English text in
 *     agent_console.tpl, and es.lang translates them;
 *   - the call information panel is at least 360 px wide, so the contact
 *     list and the "Confirm contact" button are not cut.
 * Exit code 0 when every check passes, 1 otherwise.
 */
$failures = 0;
function check($sNombre, $bOk, $sDetalle = '')
{
    global $failures;
    echo ($bOk ? 'PASS: ' : 'FAIL: ').$sNombre.(!$bOk && $sDetalle !== '' ? " ($sDetalle)" : '')."\n";
    if (!$bOk) $failures++;
}

$sDir = dirname(__DIR__).'/modules/agent_console';
$sTpl = file_get_contents("$sDir/themes/default/agent_console.tpl");
$sIndex = file_get_contents("$sDir/index.php");
$sJs = file_get_contents("$sDir/themes/default/js/javascript.js");
$arrLangModule = array();
include "$sDir/lang/es.lang";

$aContadores = array(
    'login' => array('LBL_SHIFT_STAT_LOGIN', 'Total Login Time', 'Tiempo total en sesión'),
    'break' => array('LBL_SHIFT_STAT_BREAK', 'Total Break Time', 'Tiempo total en pausa'),
    'hold'  => array('LBL_SHIFT_STAT_HOLD', 'Total Hold Time', 'Tiempo total en espera'),
);
foreach ($aContadores as $sId => $t) {
    list($sVar, $sEn, $sEs) = $t;
    check("tpl shift-stat-$sId has no fixed English title", strpos($sTpl, "title=\"$sEn\"") === FALSE);
    check("tpl shift-stat-$sId takes its title from {\$$sVar}",
        preg_match('/id="shift-stat-'.$sId.'"[^>]*title="\{\$'.$sVar.'\}"/', $sTpl) === 1);
    check("index.php assigns $sVar with _tr('$sEn')", strpos($sIndex, "'$sVar'") !== FALSE
        && preg_match("/'$sVar'\\s*=>\\s*_tr\\('$sEn'\\)/", $sIndex) === 1);
    check("es.lang translates \"$sEn\"", isset($arrLangModule[$sEn]) && $arrLangModule[$sEn] === $sEs,
        isset($arrLangModule[$sEn]) ? $arrLangModule[$sEn] : 'missing');
}

preg_match("/\\('#issabel-callcenter-llamada-paneles'\\)\\.layout\\(\\{[^}]*west:\\s*\\{\\s*size:\\s*(\\d+)/", $sJs, $m);
check('call information panel is at least 360 px wide', isset($m[1]) && (int)$m[1] >= 360,
    isset($m[1]) ? $m[1] : 'not found');

echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
