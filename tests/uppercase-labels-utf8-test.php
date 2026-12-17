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
 * Upper-case report labels: Agent Information showed "DATOS DE CONEXIóN"
 * because strtoupper() leaves accented letters as they are. Run with PHP 8.4:
 *
 *   php tests/uppercase-labels-utf8-test.php
 *
 * Checks:
 *   - no module upper-cases a translated text with strtoupper(_tr(...));
 *   - rep_agent_information and rep_incoming_calls_monitoring use
 *     mb_strtoupper(_tr(...), 'UTF-8');
 *   - mb_strtoupper() turns the Spanish labels of Agent Information into
 *     full upper case ("DATOS DE CONEXIÓN").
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

$root = dirname(__DIR__).'/modules';
$found = array();
foreach (glob("$root/*/{index.php,libs/*.php}", GLOB_BRACE) as $f) {
    if (preg_match('/(?<!mb_)strtoupper\(\s*_tr\(/', file_get_contents($f))) $found[] = substr($f, strlen($root) + 1);
}
check('no strtoupper(_tr(...)) in the modules', count($found) == 0, implode(', ', $found));

foreach (array('rep_agent_information', 'rep_incoming_calls_monitoring') as $m) {
    $php = file_get_contents("$root/$m/index.php");
    check("$m upper-cases labels with mb_strtoupper(..., 'UTF-8')",
        preg_match("/mb_strtoupper\\(_tr\\('[^']+'\\), 'UTF-8'\\)/", $php) === 1);
}

$arrLangModule = array();
include "$root/rep_agent_information/lang/es.lang";
foreach (array('Conecction Data' => 'DATOS DE CONEXIÓN', 'Agent name' => 'NOMBRE DEL AGENTE') as $k => $want) {
    $got = mb_strtoupper($arrLangModule[$k] ?? $k, 'UTF-8');
    check("'$k' upper-cased is \"$want\"", $got === $want, $got);
}

echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
