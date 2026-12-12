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
 * GROUP BY / sql_mode harness, driven by tests/lab/group-by-sqlmode.sh.
 *
 * Usage: php8.4 group-by-sqlmode.php <source dir> <start date> <end date>
 *
 * Calls the real module and dialer code that holds every GROUP BY query in
 * <source dir>/modules and <source dir>/setup (repository layout), with the
 * connections opened the way the application opens them, so they inherit the
 * server sql_mode that the shell driver sets globally for the run. ECCPConn
 * request handlers are private and are reached through reflection with a PDO
 * connection built from the dialer credentials. Prints one line per GROUP BY
 * query: "PASS|FAIL <file>:<line> <case> ...", where PASS lines carry a
 * digest of the result of the case so two runs (before and after a change,
 * or under two sql_modes) can be compared. Every GROUP BY occurrence found
 * in the source must be covered by a case, otherwise it is reported as FAIL.
 * Exit status: 0 when every line is PASS.
 *
 * No credentials are stored here: the database login comes from
 * callcenter_db_login(), which reads the dialer db.conf at runtime.
 */

if ($argc < 4) {
    fwrite(STDERR, "usage: php group-by-sqlmode.php <source dir> <start date> <end date>\n");
    exit(2);
}
$SRC = rtrim($argv[1], '/');
$D0 = $argv[2];
$D1 = $argv[3];

error_reporting(E_ALL);
ini_set('display_errors', 'stderr');
chdir('/var/www/html');
set_include_path(implode(PATH_SEPARATOR, array(
    '/var/www/html',
    "$SRC/modules/agent_console/libs",
    "$SRC/setup/dialer_process/dialer",
    get_include_path(),
)));

require_once 'libs/misc.lib.php';
require_once 'libs/paloSantoDB.class.php';
require_once "$SRC/modules/agent_console/libs/callcenter_db.lib.php";

global $arrConf;
$arrConf['cadena_dsn'] = callcenter_dsn();
$dsn = callcenter_dsn();

function newPaloDB($dsn)
{
    $db = new paloDB($dsn);
    if ($db->connStatus) throw new Exception('paloDB connect: '.$db->errMsg);
    return $db;
}

function newPDO()
{
    list($host, $user, $pass) = callcenter_db_login();
    $pdo = new PDO("mysql:host=$host;dbname=call_center;charset=utf8mb4", $user, $pass);
    $pdo->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
    return $pdo;
}

// Session sql_mode a fresh application connection gets.
if (!isset($argv[4])) {
    $mode = newPDO()->query('SELECT @@session.sql_mode')->fetchColumn();
    echo "session sql_mode of a new application connection: $mode\n";
}

// Load a class from a module lib, from the source tree under test.
function lib($module, $file) { global $SRC; require_once "$SRC/modules/$module/libs/$file"; }

// Result of a lib method: NULL/FALSE means failure, error text from errMsg.
function libResult($obj, $r)
{
    if (is_null($r) || $r === FALSE)
        throw new Exception('returned '.var_export($r, TRUE).': '.$obj->errMsg);
    if (isset($obj->errMsg) && $obj->errMsg != '')
        throw new Exception('errMsg: '.$obj->errMsg);
    return $r;
}

// Call a private ECCPConn method with a dialer-like PDO connection.
function eccp($method, $args)
{
    global $SRC;
    require_once "$SRC/setup/dialer_process/dialer/ECCPConn.class.php";
    $rc = new ReflectionClass('ECCPConn');
    $o = $rc->newInstanceWithoutConstructor();
    $p = $rc->getProperty('_db');
    $p->setAccessible(TRUE);
    $p->setValue($o, newPDO());
    $m = $rc->getMethod($method);
    $m->setAccessible(TRUE);
    $r = $m->invokeArgs($o, $args);
    if ($r instanceof SimpleXMLElement) {
        if (isset($r->failure)) throw new Exception('ECCP failure: '.$r->asXML());
        return $r->asXML();
    }
    return $r;
}

// Functions defined in a module index.php (they open their own PDO).
function moduleIndex($module)
{
    global $SRC;
    require_once "$SRC/modules/$module/index.php";
}

$ids = newPDO()->query(
    "SELECT (SELECT id FROM campaign_entry WHERE name = 'zz_gb_in') AS cin, ".
    "(SELECT id FROM campaign WHERE name = 'zz_gb_out') AS cout")->fetch(PDO::FETCH_ASSOC);
$cin = (int)$ids['cin'];
$cout = (int)$ids['cout'];
if ($cin <= 0 || $cout <= 0) { fwrite(STDERR, "seeded campaigns not found\n"); exit(2); }
$dt0 = "$D0 00:00:00";
$dt1 = "$D1 23:59:59";

/* Each case: [label, [[file, ordinal of GROUP BY in file (1-based)], ...], callable]. */
$cases = array(
    array('trunks listarTraficoLlamadasHora', array(array('modules/rep_trunks_used_per_hour/libs/paloSantoReportedeTroncalesusadasporHoraeneldia.class.php', 1)),
        function () use ($dsn, $D0, $D1) {
            lib('rep_trunks_used_per_hour', 'paloSantoReportedeTroncalesusadasporHoraeneldia.class.php');
            $db = newPaloDB($dsn); $o = new paloSantoReportedeTroncalesusadasporHoraeneldia($db);
            return libResult($o, $o->listarTraficoLlamadasHora($D0, $D1));
        }),
    array('hold_time incoming', array(array('modules/hold_time/libs/paloSantoHoldTime.class.php', 1)),
        function () use ($dsn, $D0, $D1) {
            lib('hold_time', 'paloSantoHoldTime.class.php');
            $db = newPaloDB($dsn); $o = new paloSantoHoldTime($db);
            return libResult($o, $o->leerHistogramaEsperaCola('incoming', NULL, $D0, $D1));
        }),
    array('hold_time outgoing', array(array('modules/hold_time/libs/paloSantoHoldTime.class.php', 2)),
        function () use ($dsn, $D0, $D1) {
            lib('hold_time', 'paloSantoHoldTime.class.php');
            $db = newPaloDB($dsn); $o = new paloSantoHoldTime($db);
            return libResult($o, $o->leerHistogramaEsperaCola('outgoing', 'Success', $D0, $D1));
        }),
    array('campaign_in getCampaigns', array(array('modules/campaign_in/libs/paloSantoIncomingCampaign.class.php', 1)),
        function () use ($dsn) {
            lib('campaign_in', 'paloSantoIncomingCampaign.class.php');
            $db = newPaloDB($dsn); $o = new paloSantoIncomingCampaign($db);
            return libResult($o, $o->getCampaigns(NULL, 0, NULL, 'all'));
        }),
    array('graphic_calls outgoing', array(array('modules/graphic_calls/libs/paloSantoCallsHour.class.php', 1)),
        function () use ($dsn, $D0, $D1) {
            lib('graphic_calls', 'paloSantoCallsHour.class.php');
            $db = newPaloDB($dsn); $o = new paloSantoCallsHour($db);
            return libResult($o, $o->getCalls('S', 'T', $D0, $D1));
        }),
    array('graphic_calls incoming', array(array('modules/graphic_calls/libs/paloSantoCallsHour.class.php', 2)),
        function () use ($dsn, $D0, $D1) {
            lib('graphic_calls', 'paloSantoCallsHour.class.php');
            $db = newPaloDB($dsn); $o = new paloSantoCallsHour($db);
            return libResult($o, $o->getCalls('E', 'T', $D0, $D1));
        }),
    // calls_per_hour ships a copy of the same class name: run it in a child
    // process so both copies are loaded from their own module.
    array('calls_per_hour outgoing', array(array('modules/calls_per_hour/libs/paloSantoCallsHour.class.php', 1)),
        'child:calls_per_hour:S'),
    array('calls_per_hour incoming', array(array('modules/calls_per_hour/libs/paloSantoCallsHour.class.php', 2)),
        'child:calls_per_hour:E'),
    array('calls_per_agent incoming+outgoing', array(
            array('modules/calls_per_agent/libs/paloSantoCallPerAgent.class.php', 1),
            array('modules/calls_per_agent/libs/paloSantoCallPerAgent.class.php', 2)),
        function () use ($dsn, $dt0, $dt1) {
            lib('calls_per_agent', 'paloSantoCallPerAgent.class.php');
            $db = newPaloDB($dsn); $o = new paloSantoCallsAgent($db);
            return libResult($o, $o->obtenerCallsAgent($dt0, $dt1, array()));
        }),
    array('reports_break getReportesBreak', array(array('modules/reports_break/libs/paloSantoReportsBreak.class.php', 1)),
        function () use ($dsn, $D0, $D1) {
            lib('reports_break', 'paloSantoReportsBreak.class.php');
            $db = newPaloDB($dsn); $o = new paloSantoReportsBreak($db);
            return libResult($o, $o->getReportesBreak($D0, $D1));
        }),
    array('rep_agent_information reportarBreaksAgente', array(
            array('modules/rep_agent_information/libs/paloSantoTiempoConexiondeAgentes.class.php', 1),
            array('modules/rep_agent_information/libs/paloSantoTiempoConexiondeAgentes.class.php', 2),
            array('modules/rep_agent_information/libs/paloSantoTiempoConexiondeAgentes.class.php', 3)),
        function () use ($dsn, $D0, $D1) {
            lib('rep_agent_information', 'paloSantoTiempoConexiondeAgentes.class.php');
            $db = newPaloDB($dsn); $o = new paloSantoTiempoConexiondeAgentes($db);
            $r = libResult($o, $o->reportarBreaksAgente('9882', '9880', $D0, $D1));
            if (!isset($r['tiempos_llamadas']) || !isset($r['tiempos_breaks']))
                throw new Exception('incomplete result, seeded agent not found');
            return $r;
        }),
    array('ingoings_calls_success leerReporteLlamadas', array(array('modules/ingoings_calls_success/libs/paloSantoReportsCalls.class.php', 1)),
        function () use ($dsn, $D0, $D1) {
            lib('ingoings_calls_success', 'paloSantoReportsCalls.class.php');
            $db = newPaloDB($dsn); $o = new paloSantoReportsCalls($db);
            return libResult($o, $o->leerReporteLlamadas($D0, $D1));
        }),
    array('rep_agents_monitoring index.php queries', array(
            array('modules/rep_agents_monitoring/index.php', 1), array('modules/rep_agents_monitoring/index.php', 2),
            array('modules/rep_agents_monitoring/index.php', 3), array('modules/rep_agents_monitoring/index.php', 4),
            array('modules/rep_agents_monitoring/index.php', 5)),
        'child:rep_agents_monitoring'),
    array('agent_console index.php queries', array(
            array('modules/agent_console/index.php', 1), array('modules/agent_console/index.php', 2),
            array('modules/agent_console/index.php', 3)),
        'child:agent_console'),
    array('consola leerUltimasLlamadasAgentes incoming', array(array('modules/agent_console/libs/paloSantoConsola.class.php', 1)),
        function () use ($cin) {
            lib('agent_console', 'paloSantoConsola.class.php');
            $o = new PaloSantoConsola();
            return libResult($o, $o->leerUltimasLlamadasAgentes('incoming', $cin));
        }),
    array('consola leerUltimasLlamadasAgentes outgoing', array(array('modules/agent_console/libs/paloSantoConsola.class.php', 2)),
        function () use ($cout) {
            lib('agent_console', 'paloSantoConsola.class.php');
            $o = new PaloSantoConsola();
            return libResult($o, $o->leerUltimasLlamadasAgentes('outgoing', $cout));
        }),
    array('consola getIncomingCallStatsByDatetimeRange', array(array('modules/agent_console/libs/paloSantoConsola.class.php', 3)),
        function () use ($cin, $dt0, $dt1) {
            lib('agent_console', 'paloSantoConsola.class.php');
            $o = new PaloSantoConsola();
            $r = $o->getIncomingCallStatsByDatetimeRange(array($cin), $dt0, $dt1);
            if ($r['statuscount']['total'] <= 0) throw new Exception('no rows counted: '.$o->errMsg);
            return $r;
        }),
    array('consola getOutgoingCallStatsByDatetimeRange', array(array('modules/agent_console/libs/paloSantoConsola.class.php', 4)),
        function () use ($cout, $dt0, $dt1) {
            lib('agent_console', 'paloSantoConsola.class.php');
            $o = new PaloSantoConsola();
            $r = $o->getOutgoingCallStatsByDatetimeRange(array($cout), $dt0, $dt1);
            if ($r['statuscount']['total'] <= 0) throw new Exception('no rows counted: '.$o->errMsg);
            return $r;
        }),
    array('ECCP getcampaignqueuewait incoming', array(array('setup/dialer_process/dialer/ECCPConn.class.php', 1)),
        function () use ($cin) {
            return eccp('Request_eccpauth_getcampaignqueuewait', array(new SimpleXMLElement(
                "<getcampaignqueuewait><campaign_id>$cin</campaign_id><campaign_type>incoming</campaign_type></getcampaignqueuewait>")));
        }),
    array('ECCP getcampaignqueuewait outgoing', array(array('setup/dialer_process/dialer/ECCPConn.class.php', 2)),
        function () use ($cout) {
            return eccp('Request_eccpauth_getcampaignqueuewait', array(new SimpleXMLElement(
                "<getcampaignqueuewait><campaign_id>$cout</campaign_id><campaign_type>outgoing</campaign_type></getcampaignqueuewait>")));
        }),
    array('ECCP _leerResumenCampaniaSaliente', array(array('setup/dialer_process/dialer/ECCPConn.class.php', 3)),
        function () use ($cout) { return eccp('_leerResumenCampaniaSaliente', array($cout, NULL)); }),
    array('ECCP _leerResumenCampaniaEntrante', array(array('setup/dialer_process/dialer/ECCPConn.class.php', 4)),
        function () use ($cin) { return eccp('_leerResumenCampaniaEntrante', array($cin, NULL)); }),
    array('ECCP _leerResumenColaEntrante', array(array('setup/dialer_process/dialer/ECCPConn.class.php', 5)),
        function () { return eccp('_leerResumenColaEntrante', array('9880', NULL)); }),
    array('ECCP getagentactivitysummary', array(
            array('setup/dialer_process/dialer/ECCPConn.class.php', 6),
            array('setup/dialer_process/dialer/ECCPConn.class.php', 7),
            array('setup/dialer_process/dialer/ECCPConn.class.php', 8)),
        function () use ($D0, $D1) {
            return eccp('Request_eccpauth_getagentactivitysummary', array(new SimpleXMLElement(
                "<getagentactivitysummary><datetime_start>$D0</datetime_start><datetime_end>$D1</datetime_end></getagentactivitysummary>")));
        }),
);

// Child mode: run one case in its own process (duplicate class/function names).
if (isset($argv[4])) {
    list($what, $arg) = array_pad(explode(':', $argv[4]), 2, NULL);
    try {
        if ($what == 'calls_per_hour') {
            lib('calls_per_hour', 'paloSantoCallsHour.class.php');
            $db = newPaloDB($dsn); $o = new paloSantoCallsHour($db);
            $r = libResult($o, $o->getCalls($arg, 'T', $D0, $D1));
        } else {
            // index.php functions take the shift window and open their own PDO.
            moduleIndex($what);
            $p = ($what == 'agent_console') ? 'agentConsole_' : '';
            $r = array();
            foreach (array('consultarTiempoBreakAgentes', 'consultarTiempoHoldAgentes',
                           'consultarTiempoLoginAgentes', 'consultarLlamadasAgentes') as $fn) {
                if (!function_exists($p.$fn)) continue;
                $r[$fn] = call_user_func($p.$fn, $dt0, $dt1);
                if (empty($r[$fn]) || (isset($r[$fn]['breakTimes']) && empty($r[$fn]['breakTimes'])))
                    throw new Exception("$p$fn returned no rows (query failed or no seeded data)");
            }
        }
        echo json_encode($r);
        exit(0);
    } catch (Throwable $e) {
        fwrite(STDOUT, 'ERROR '.$e->getMessage());
        exit(1);
    }
}

// Inventory of GROUP BY occurrences in the source tree.
$inventory = array();
$it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($SRC.'/modules', FilesystemIterator::SKIP_DOTS));
$files = iterator_to_array($it);
$it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($SRC.'/setup', FilesystemIterator::SKIP_DOTS));
$files = array_merge(array_values($files), array_values(iterator_to_array($it)));
foreach ($files as $f) {
    if (!$f->isFile()) continue;
    $n = 0;
    foreach (file($f->getPathname()) as $i => $line) {
        if (strpos($line, 'GROUP BY') !== FALSE) {
            $n++;
            $rel = substr($f->getPathname(), strlen($SRC) + 1);
            $inventory["$rel#$n"] = $i + 1;
        }
    }
}
ksort($inventory);
echo 'GROUP BY occurrences in modules/ and setup/: '.count($inventory)."\n";

$rc = 0; $covered = array();
foreach ($cases as $case) {
    list($label, $queries, $fn) = $case;
    $err = NULL; $result = NULL;
    try {
        if (is_string($fn) && strpos($fn, 'child:') === 0) {
            $cmd = escapeshellarg(PHP_BINARY).' '.escapeshellarg(__FILE__).' '.escapeshellarg($SRC).' '.
                escapeshellarg($D0).' '.escapeshellarg($D1).' '.escapeshellarg(substr($fn, 6)).' 2>&1';
            $out = shell_exec($cmd);
            if (!is_string($out) || strpos($out, 'ERROR ') === 0 || ($result = json_decode($out, TRUE)) === NULL)
                throw new Exception(trim((string)$out));
        } else {
            $result = $fn();
        }
        if (empty($result)) throw new Exception('empty result on seeded data');
    } catch (Throwable $e) {
        $err = preg_replace('/\s+/', ' ', $e->getMessage());
    }
    foreach ($queries as $q) {
        $key = "{$q[0]}#{$q[1]}";
        $covered[$key] = TRUE;
        $where = isset($inventory[$key]) ? "{$q[0]}:{$inventory[$key]}" : "{$q[0]} (GROUP BY #{$q[1]} missing)";
        if (is_null($err) && isset($inventory[$key])) {
            printf("PASS %s [%s] digest=%s\n", $where, $label, substr(md5(json_encode($result)), 0, 12));
        } else {
            printf("FAIL %s [%s] %s\n", $where, $label, is_null($err) ? 'query not found in source' : $err);
            $rc = 1;
        }
    }
}
foreach ($inventory as $key => $line) {
    if (!isset($covered[$key])) {
        printf("FAIL %s:%d not exercised by any case\n", substr($key, 0, strrpos($key, '#')), $line);
        $rc = 1;
    }
}
printf("GROUP BY queries exercised: %d\n", count($covered));
exit($rc);
