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
 * Agent status "offline": the Campaign Monitor and the incoming and outgoing
 * campaign panels showed it as "No logon" (English) in Spanish. Run with
 * PHP 8.4:
 *
 *   php tests/agent-offline-label-test.php
 *
 * Checks, in the es.lang of campaign_monitoring, rep_incoming_campaigns_panel
 * and rep_outgoing_campaigns_panel:
 *   - 'offline' is "Sin sesión";
 *   - the other agent states keep their translation (online, oncall, paused).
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
foreach (array('campaign_monitoring', 'rep_incoming_campaigns_panel', 'rep_outgoing_campaigns_panel') as $m) {
    $arrLangModule = array();
    include "$root/$m/lang/es.lang";
    $v = $arrLangModule['offline'] ?? '';
    check("$m: 'offline' is \"Sin sesión\"", $v === 'Sin sesión', $v);
    check("$m: other agent states unchanged",
        ($arrLangModule['online'] ?? '') === 'Libre' && ($arrLangModule['oncall'] ?? '') === 'Ocupado'
        && ($arrLangModule['paused'] ?? '') === 'En descanso');
}

echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
