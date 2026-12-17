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
 * Static test of the notices shown by "Create new campaign" when no queue or
 * no active form is available (modules/campaign_in and modules/campaign_out).
 * Run with PHP 8.4:
 *
 *   php tests/campaign-new-messages-test.php
 *
 * Checks, for each module:
 *   - themes/default/new.tpl has no fixed English notice: the title and the
 *     text come from index.php through _tr().
 *   - index.php assigns the title and the text in each of the three cases
 *     (no queues, no free queue, no active form).
 *   - Every message index.php passes to _tr() for those notices has a Spanish
 *     translation in lang/es.lang.
 * Exit code 0 when every check passes, 1 otherwise.
 */
$failures = 0;
function check($sNombre, $bOk, $sDetalle = '')
{
    global $failures;
    echo ($bOk ? 'PASS: ' : 'FAIL: ').$sNombre.(!$bOk && $sDetalle !== '' ? " ($sDetalle)" : '')."\n";
    if (!$bOk) $failures++;
}

foreach (array('campaign_in', 'campaign_out') as $sModulo) {
    $sDir = dirname(__DIR__)."/modules/$sModulo";
    $sTpl = file_get_contents("$sDir/themes/default/new.tpl");
    $sIndex = file_get_contents("$sDir/index.php");
    $arrLangModule = array();
    include "$sDir/lang/es.lang";

    check("$sModulo new.tpl has no fixed English notice",
        !preg_match('/>here<\/a>|<b>No |it is necessary/', $sTpl));
    check("$sModulo new.tpl shows the notice title and text",
        strpos($sTpl, '{$no_campaign_title}') !== FALSE && strpos($sTpl, '{$no_campaign_text}') !== FALSE);
    check("$sModulo index.php assigns the notice in the three cases",
        substr_count($sIndex, "assign('no_campaign_title'") === 3 && substr_count($sIndex, "assign('no_campaign_text'") === 3);

    // Messages of the notices: every _tr() between the first no_campaign_title and the last no_campaign_text.
    $iIni = strpos($sIndex, "assign('no_campaign_title'");
    $iFin = strrpos($sIndex, "assign('no_campaign_text'");
    $sBloque = ($iIni !== FALSE && $iFin !== FALSE) ? substr($sIndex, $iIni, $iFin - $iIni + 400) : '';
    preg_match_all("/_tr\\('((?:[^'\\\\]|\\\\.)*)'\\)/", $sBloque, $m);
    $aMensajes = array_unique(array_map('stripslashes', $m[1]));
    check("$sModulo notices use translatable messages", count($aMensajes) >= 4, count($aMensajes));
    foreach ($aMensajes as $sMensaje) {
        check("$sModulo es.lang translates \"$sMensaje\"",
            isset($arrLangModule[$sMensaje]) && $arrLangModule[$sMensaje] !== $sMensaje);
    }
}

exit($failures > 0 ? 1 : 0);
