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
 * CLI test of the agent audit timestamp sinks of the dialer on PHP 8.4:
 * SQLWorkerProcess::_marcarInicioSesionAgente (agent login) and
 * marcarFinalBreakAgente in ECCPHelper.lib.php (logout, break and hold end).
 * Run with PHP 8.4:
 *
 *   php tests/audit-timestamp-test.php
 *
 * Both receive the microtime(TRUE) float that Agente and AMIEventProcess
 * send through the pipe. The test feeds them a float epoch with a
 * fractional part through a stub PDO and checks that the SQL parameters
 * hold the whole-second datetime and that no "Implicit conversion from
 * float" deprecation (or any other PHP notice, warning or deprecation) is
 * raised. No database is used. Exit code 0 when every check passes, 1
 * otherwise.
 */
error_reporting(E_ALL);
ini_set('display_errors', 'stderr');
date_default_timezone_set('UTC');

$GLOBALS['failures'] = 0;
set_error_handler(function ($errno, $errstr, $errfile, $errline) {
    fwrite(STDERR, "FAIL: PHP error $errno: $errstr at $errfile:$errline\n");
    $GLOBALS['failures']++;
    return TRUE;
});

function check($sNombre, $bOk, $sDetalle = '')
{
    if ($bOk) {
        echo "PASS: $sNombre\n";
    } else {
        echo "FAIL: $sNombre".($sDetalle !== '' ? " ($sDetalle)" : '')."\n";
        $GLOBALS['failures']++;
    }
}

// Minimal stand-ins: the process base class and a PDO that records SQL.
class TuberiaProcess {}

class StubStatement
{
    public $sql;
    public $params = NULL;
    private $_row;
    function __construct($sql, $row) { $this->sql = $sql; $this->_row = $row; }
    function execute($params = NULL) { $this->params = $params; return TRUE; }
    function fetch($mode = NULL) { return $this->_row; }
    function closeCursor() { return TRUE; }
}

class StubDB
{
    public $statements = array();
    public $existingRow = FALSE;
    function prepare($sql)
    {
        $st = new StubStatement($sql, (stripos($sql, 'SELECT') === 0) ? $this->existingRow : FALSE);
        $this->statements[] = $st;
        return $st;
    }
    function lastInsertId() { return '42'; }
}

class StubLog
{
    public $lines = array();
    function output($s) { $this->lines[] = $s; }
}

$sDialerDir = dirname(__DIR__).'/setup/dialer_process/dialer';
set_include_path($sDialerDir.PATH_SEPARATOR.get_include_path());
require_once $sDialerDir.'/SQLWorkerProcess.class.php';

$fLogin = 1797010801.074615;           // value seen in the VM 206 dialer log
$sEsperado = '2026-12-11 17:40:01';    // date('Y-m-d H:i:s', 1797010801) in UTC
$fMicro = microtime(TRUE);
$sAhora = date('Y-m-d H:i:s', (int)floor($fMicro));

function nuevoWorker($db, $log)
{
    $rc = new ReflectionClass('SQLWorkerProcess');
    $w = $rc->newInstanceWithoutConstructor();
    foreach (array('_db' => $db, '_log' => $log, '_iTimestampInicioProceso' => time() - 60) as $k => $v) {
        $p = $rc->getProperty($k);
        $p->setValue($w, $v);
    }
    $m = $rc->getMethod('_marcarInicioSesionAgente');
    return array($w, $m);
}

// 1. Login, no open session: INSERT INTO audit with whole-second datetime.
$db = new StubDB(); $log = new StubLog();
list($w, $m) = nuevoWorker($db, $log);
$n = $GLOBALS['failures'];
$id = $m->invoke($w, 7, $fLogin, '9902');
$ins = end($db->statements);
check('login INSERT returns new audit id', $id === '42', var_export($id, TRUE));
check('login INSERT targets audit',
    stripos($ins->sql, 'INSERT INTO audit') === 0, $ins->sql);
check('login datetime_init is whole seconds of the float epoch',
    $ins->params === array(7, $sEsperado, '9902'), var_export($ins->params, TRUE));
check('login with float timestamp raises no PHP error', $GLOBALS['failures'] == $n);

// 2. Login with a live microtime(TRUE) value: datetime_init is the current second.
$db = new StubDB(); $log = new StubLog();
list($w, $m) = nuevoWorker($db, $log);
$m->invoke($w, 7, $fMicro, NULL);
$ins = end($db->statements);
check('login with microtime(TRUE) stores current second',
    $ins->params[1] === $sAhora, var_export($ins->params, TRUE));

// 3. Login with an open session: reuse path logs the date, no error.
$db = new StubDB(); $db->existingRow = array('id' => '5'); $log = new StubLog();
list($w, $m) = nuevoWorker($db, $log);
$n = $GLOBALS['failures'];
$id = $m->invoke($w, 7, $fLogin, '9902');
check('login reuse returns open audit id', $id === '5', var_export($id, TRUE));
check('login reuse WARN carries whole-second date',
    count($log->lines) == 1 && strpos($log->lines[0], $sEsperado) !== FALSE,
    implode(' / ', $log->lines));
check('login reuse with float timestamp raises no PHP error', $GLOBALS['failures'] == $n);

// 4. Logout / break end / hold end: marcarFinalBreakAgente with a float.
$db = new StubDB();
$n = $GLOBALS['failures'];
marcarFinalBreakAgente($db, 42, $fLogin);
$upd = end($db->statements);
check('logout UPDATE targets audit', stripos($upd->sql, 'UPDATE audit') === 0, $upd->sql);
check('logout datetime_end is whole seconds of the float epoch',
    $upd->params === array($sEsperado, $sEsperado, 42), var_export($upd->params, TRUE));
check('logout with float timestamp raises no PHP error', $GLOBALS['failures'] == $n);

// 5. Integer callers (ECCPConn unpauseagent uses time()) keep working.
$db = new StubDB();
marcarFinalBreakAgente($db, 43, 1797010801);
$upd = end($db->statements);
check('integer timestamp unchanged',
    $upd->params === array($sEsperado, $sEsperado, 43), var_export($upd->params, TRUE));

echo ($GLOBALS['failures'] == 0) ? "ALL PASS\n" : "{$GLOBALS['failures']} FAILURE(S)\n";
exit($GLOBALS['failures'] == 0 ? 0 : 1);
