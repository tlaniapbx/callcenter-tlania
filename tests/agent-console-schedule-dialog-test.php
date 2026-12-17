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

/*
 * The "Agendar llamada" dialog of the agent console must grow with its
 * content: with a fixed height (350 px) the "Agendar por fecha" fields
 * pushed the Phone and Name fields out of view. Run with PHP 8.4:
 *
 *   php tests/agent-console-schedule-dialog-test.php
 */
$failures = 0;
function check($sNombre, $bOk)
{
    global $failures;
    echo ($bOk ? 'PASS: ' : 'FAIL: ').$sNombre."\n";
    if (!$bOk) $failures++;
}
$js = file_get_contents(dirname(__DIR__).'/modules/agent_console/themes/default/js/javascript.js');
$bOk = preg_match("/\\\$\\('#issabel-callcenter-agendar-llamada'\\)\\.dialog\\(\\{(.*?)buttons:/s", $js, $m) === 1;
check('the schedule dialog is created', $bOk);
$sOpts = $bOk ? $m[1] : '';
check("the schedule dialog uses height: 'auto'", preg_match("/height:\\s*'auto'/", $sOpts) === 1);
check('the schedule dialog has no fixed pixel height', preg_match('/height:\s*\d+/', $sOpts) === 0);
check('the schedule dialog keeps its width of 700', preg_match('/width:\s*700/', $sOpts) === 1);
$tpl = file_get_contents(dirname(__DIR__).'/modules/agent_console/themes/default/agent_console.tpl');
check('the dialog still has the Phone and Name fields',
    strpos($tpl, 'id="schedule_new_phone"') !== FALSE && strpos($tpl, 'id="schedule_new_name"') !== FALSE);
echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
