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
 * English text left in two Call Center reports. Run with PHP 8.4:
 *
 *   php tests/reports-i18n-test.php
 *
 * Checks:
 *   - Campaign Monitoring: the six section headers of
 *     informacion_campania.tpl ("Campaign Configuration", "Dates and Times",
 *     "Campaign Counters", "Call Duration Statistics", "Outgoing Call Details",
 *     "Incoming Call Details") come from index.php through _tr() and es.lang
 *     translates them;
 *   - Agent Journey: the call status shown after an outgoing number
 *     ("5550007001 (Success)") and the "Unknown" caller of an incoming call
 *     are translated by paloSantoAgentJourney::traducirDetalle(); other
 *     events keep their detail as is.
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
$sMod = dirname(__DIR__).'/modules';

// Campaign Monitoring headers
$sTpl = file_get_contents("$sMod/campaign_monitoring/themes/default/informacion_campania.tpl");
$sIdx = file_get_contents("$sMod/campaign_monitoring/index.php");
$arrLangModule = array();
include "$sMod/campaign_monitoring/lang/es.lang";
$aCm = array(
    'ETIQUETA_SECCION_CONFIGURACION' => 'Campaign Configuration',
    'ETIQUETA_SECCION_FECHAS'        => 'Dates and Times',
    'ETIQUETA_SECCION_CONTADORES'    => 'Campaign Counters',
    'ETIQUETA_SECCION_DURACION'      => 'Call Duration Statistics',
    'ETIQUETA_SECCION_SALIENTES'     => 'Outgoing Call Details',
    'ETIQUETA_SECCION_ENTRANTES'     => 'Incoming Call Details',
);
foreach ($aCm as $sVar => $sEn) {
    check("monitoring tpl has no fixed \"$sEn\"", strpos($sTpl, ">$sEn<") === FALSE);
    check("monitoring tpl uses {\$$sVar}", strpos($sTpl, '{$'.$sVar.'}') !== FALSE);
    check("monitoring index.php assigns $sVar with _tr('$sEn')",
        preg_match("/'$sVar'\\s*=>\\s*_tr\\('$sEn'\\)/", $sIdx) === 1);
    check("monitoring es.lang translates \"$sEn\"", isset($arrLangModule[$sEn]) && $arrLangModule[$sEn] != $sEn);
}

// Agent Journey details
$GLOBALS['arrLangModule'] = array();
include "$sMod/agent_journey/lang/es.lang";
$GLOBALS['tr'] = $arrLangModule;
function _tr($s) { return isset($GLOBALS['tr'][$s]) ? $GLOBALS['tr'][$s] : $s; }
$sStub = sys_get_temp_dir().'/tlania-aj-'.getmypid();
@mkdir("$sStub/libs", 0700, TRUE);
file_put_contents("$sStub/libs/paloSantoDB.class.php", "<?php class paloDB {}\n");
set_include_path($sStub.PATH_SEPARATOR.get_include_path());
require_once "$sMod/agent_journey/libs/paloSantoAgentJourney.class.php";
unlink("$sStub/libs/paloSantoDB.class.php"); rmdir("$sStub/libs"); rmdir($sStub);

$bMetodo = method_exists('paloSantoAgentJourney', 'traducirDetalle');
check('paloSantoAgentJourney::traducirDetalle() exists', $bMetodo);
if ($bMetodo) {
    foreach (array('Success' => 'Exitosa', 'Failure' => 'Fallida', 'NoAnswer' => 'Sin respuesta',
        'ShortCall' => 'Llamada corta', 'Abandoned' => 'Abandonada', 'Unknown' => 'Desconocido') as $sEn => $sEs) {
        $r = paloSantoAgentJourney::traducirDetalle('OUTGOING_CALL', "5550007001 ($sEn)");
        check("outgoing \"($sEn)\" becomes \"($sEs)\"", $r === "5550007001 ($sEs)", $r);
    }
    $r = paloSantoAgentJourney::traducirDetalle('INCOMING_CALL', '500 <- Unknown');
    check('incoming unknown caller is translated', $r === '500 <- Desconocido', $r);
    $r = paloSantoAgentJourney::traducirDetalle('INCOMING_CALL', '500 <- 5550001001');
    check('incoming caller number is kept', $r === '500 <- 5550001001', $r);
    $r = paloSantoAgentJourney::traducirDetalle('BREAK', 'Comida (Success)');
    check('break detail is kept as is', $r === 'Comida (Success)', $r);
    $r = paloSantoAgentJourney::traducirDetalle('LOGIN', NULL);
    check('login row without detail gives an empty string', $r === '', var_export($r, TRUE));
}
$sAj = file_get_contents("$sMod/agent_journey/index.php");
check('agent_journey index.php shows the translated detail',
    strpos($sAj, "paloSantoAgentJourney::traducirDetalle(\$tupla['event_type'], \$tupla['event_detail'])") !== FALSE);

echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
