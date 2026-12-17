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
 * Static test of the messages shown in Call Center > Outgoing Calls.
 * Run with PHP 8.4:
 *
 *   php tests/outgoing-calls-messages-test.php
 *
 * Checks:
 *   - Do not Call List: both success results (one number, file upload) are
 *     shown as success, not with the default error style.
 *   - Outgoing campaign list: a campaign without trunk shows the translated
 *     "By Dialplan" label, not a fixed English "(Dialplan)".
 *   - "CSV Data" of incoming and outgoing campaigns: the empty result goes
 *     through _tr() and es.lang translates "No Data Found".
 *   - The CSV contact uploader writes "Número" with its accent.
 * Exit code 0 when every check passes, 1 otherwise.
 */
$failures = 0;
function check($sNombre, $bOk, $sDetalle = '')
{
    global $failures;
    echo ($bOk ? 'PASS: ' : 'FAIL: ').$sNombre.(!$bOk && $sDetalle !== '' ? " ($sDetalle)" : '')."\n";
    if (!$bOk) $failures++;
}

function lang_es($sRuta)
{
    $arrLangModule = array();
    include $sRuta;
    return $arrLangModule;
}

$sMods = dirname(__DIR__).'/modules';

// Do not Call List: every 'Result' message array also sets mb_type success.
$sDnc = file_get_contents("$sMods/dont_call_list/index.php");
$iResultados = preg_match_all("/'mb_title'\\s*=>\\s*_tr\\('Result'\\),\\s*'mb_type'\\s*=>\\s*'success',/", $sDnc);
check('dont_call_list shows both results as success', $iResultados === 2, $iResultados);
check('dont_call_list has no Result message without type',
    substr_count($sDnc, "_tr('Result')") === 2, substr_count($sDnc, "_tr('Result')"));

// Outgoing campaign list: trunk column.
$sOut = file_get_contents("$sMods/campaign_out/index.php");
check('campaign_out list has no fixed "(Dialplan)"', strpos($sOut, "'(Dialplan)'") === FALSE);
check('campaign_out list uses the translated "By Dialplan"',
    strpos($sOut, "is_null(\$campaign['trunk']) ? '('._tr('By Dialplan').')'") !== FALSE);

// CSV Data with no calls.
foreach (array('campaign_in', 'campaign_out') as $sModulo) {
    $sIndex = file_get_contents("$sMods/$sModulo/index.php");
    check("$sModulo CSV data has no fixed English text", strpos($sIndex, '"No Data Found\\r\\n"') === FALSE);
    check("$sModulo CSV data translates the empty result",
        strpos($sIndex, "_tr('No Data Found').\"\\r\\n\"") !== FALSE);
    $arrEs = lang_es("$sMods/$sModulo/lang/es.lang");
    check("$sModulo es.lang translates \"No Data Found\"",
        isset($arrEs['No Data Found']) && $arrEs['No Data Found'] === 'No se encontraron datos',
        isset($arrEs['No Data Found']) ? $arrEs['No Data Found'] : 'missing');
}

// CSV contact uploader.
$arrEs = lang_es("$sMods/campaign_out/uploaders/CSV/lang/es.lang");
check('CSV uploader es.lang "Invalid number" has its accent', $arrEs['Invalid number'] === 'Número no válido',
    $arrEs['Invalid number']);
check('CSV uploader es.lang "Invalid CSV File Line" matches the module',
    $arrEs['Invalid CSV File Line'] === 'Archivo CSV no válido, línea', $arrEs['Invalid CSV File Line']);

echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
