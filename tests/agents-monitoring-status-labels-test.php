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
 * Agents Monitoring: the live status of an agent is redrawn by javascript.js
 * when it changes. The JavaScript wrote a fixed English "LOGOUT" (and English
 * alt texts) while the first page load shows the translated "DESCONECTADO".
 * Run with PHP 8.4:
 *
 *   php tests/agents-monitoring-status-labels-test.php
 *
 * Checks:
 *   - index.php passes the six labels, translated with _tr(), to the page
 *     as the JavaScript object agent_status_labels;
 *   - javascript.js uses agent_status_labels for each status and keeps no
 *     fixed English label;
 *   - es.lang translates the six labels.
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
$dir = dirname(__DIR__).'/modules/rep_agents_monitoring';
$php = file_get_contents("$dir/index.php");
$js = file_get_contents("$dir/themes/default/js/javascript.js");
$arrLangModule = array();
include "$dir/lang/es.lang";
$labels = array('LOGOUT', 'READY', 'RINGING', 'CALL', 'HOLD', 'BREAK');
check('index.php defines agent_status_labels for the page', strpos($php, 'var agent_status_labels = ') !== FALSE);
foreach ($labels as $l) {
    check("index.php translates $l for the JavaScript", preg_match("/'$l'\\s*=>\\s*_tr\\('$l'\\)/", $php) === 1);
    check("javascript.js uses agent_status_labels.$l", strpos($js, "agent_status_labels.$l") !== FALSE);
    check("javascript.js has no fixed '$l' text", strpos($js, "'$l'") === FALSE);
    check("es.lang translates $l", isset($arrLangModule[$l]) && $arrLangModule[$l] != $l);
}
echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
