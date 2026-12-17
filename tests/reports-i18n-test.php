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
 *     events keep their detail as is;
 *   - Calls per Agent: the type column ("Inbound"/"Outbound"), the chart
 *     titles and the chart legend go through _tr(); the chart leaves room
 *     for the bar of a single agent and loads the local Chart.js of
 *     tlania-framework, not a CDN (the PBX may have no Internet);
 *   - Login Logout: es.lang translates the "ONLINE" state;
 *   - no Call Center module loads a script from cdn.jsdelivr.net;
 *   - Calls per Hour and its chart name their downloads after the report
 *     (setNameFile_Export) instead of the framework default "Report".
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

// Calls per Agent
$sCpa = file_get_contents("$sMod/calls_per_agent/index.php");
$arrLangModule = array();
include "$sMod/calls_per_agent/lang/es.lang";
check('calls_per_agent shows the type through _tr()', substr_count($sCpa, "_tr(\$cdr['type'])") == 3);
foreach (array('Inbound', 'Outbound', 'Inbound Campaigns', 'Outbound Campaigns', 'Calls answered') as $sEn) {
    check("calls_per_agent es.lang translates \"$sEn\"", isset($arrLangModule[$sEn]) && $arrLangModule[$sEn] != $sEn);
}
check('calls_per_agent chart titles go through _tr()',
    strpos($sCpa, "_tr('Inbound Campaigns')") !== FALSE && strpos($sCpa, "_tr('Outbound Campaigns')") !== FALSE
    && strpos($sCpa, '>Inbound Campaigns<') === FALSE);
check('calls_per_agent chart legend goes through _tr()', strpos($sCpa, "label: 'Calls Answered'") === FALSE
    && strpos($sCpa, "json_encode(_tr('Calls answered'))") !== FALSE);
check('calls_per_agent chart height leaves room for one bar', strpos($sCpa, '$height = 80 + count($accumulatedAnswers) * 40;') !== FALSE);
check('calls_per_agent loads the local Chart.js', strpos($sCpa, "/libs/js/chart.js/chart.umd.min.js") !== FALSE);

// Login Logout
$arrLangModule = array();
include "$sMod/login_logout/lang/es.lang";
check('login_logout es.lang translates "ONLINE"', isset($arrLangModule['ONLINE']) && $arrLangModule['ONLINE'] != 'ONLINE');

// No CDN scripts
$aCdn = array();
$it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($sMod, FilesystemIterator::SKIP_DOTS));
foreach ($it as $f) {
    if (!preg_match('/\.(php|tpl|js)$/', $f->getFilename())) continue;
    if (strpos(file_get_contents($f->getPathname()), 'cdn.jsdelivr.net') !== FALSE) $aCdn[] = substr($f->getPathname(), strlen($sMod) + 1);
}
check('no module loads a script from cdn.jsdelivr.net', count($aCdn) == 0, implode(', ', $aCdn));

// Export file names
foreach (array('calls_per_hour' => 'Calls per hour', 'graphic_calls' => 'Graphic Calls per hour') as $sM => $sEn) {
    $sSrc = file_get_contents("$sMod/$sM/index.php");
    check("$sM names its downloads with _tr('$sEn')",
        strpos($sSrc, "\$oGrid->setNameFile_Export(_tr('$sEn'));") !== FALSE);
}

echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
