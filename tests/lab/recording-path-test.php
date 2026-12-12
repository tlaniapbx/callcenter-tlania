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
 * PHP side of tests/lab/recording-path-test.sh: runs the Call Center's own
 * recording path code on the Tlania VM. Every mode prints "key=value" lines
 * for the wrapper and exits 1 on a failed check or any PHP notice, warning or
 * deprecation.
 *
 *   php recording-path-test.php dirs   <dialer-dir> <web-root>
 *       AsteriskCompat::monitorDir() (dialer) and
 *       paloSantoCallsDetail::monitorDir() (calls_detail).
 *   php recording-path-test.php format <dialer-dir> <queue>
 *       CampaignProcess::_formatoGrabacionCola(<queue>), the value the dialer
 *       passes as QUEUE_MONITOR_FORMAT to the llamada_agendada context.
 *   php recording-path-test.php store  <dialer-dir> <id-call> <uniqueid> <channel> <file>
 *       SQLWorkerProcess::_agregarArchivoGrabacion('outgoing', ...), the
 *       insert the dialer does when MIXMONITOR_FILENAME is set on a call.
 *       Root only: it connects to call_center through the MariaDB socket.
 *   php recording-path-test.php web    <web-root> <id-recording>
 *       paloSantoCallsDetail::getRecordingFilePath(), the path the
 *       calls_detail download/play actions open. Run as the web user.
 *
 * Private methods are reached through reflection on instances built without
 * their constructors, so no dialer process, AMI or ECCP connection is needed.
 */
error_reporting(E_ALL);
ini_set('display_errors', 'stderr');

$GLOBALS['php_errors'] = 0;
set_error_handler(function ($errno, $errstr, $errfile, $errline) {
    fwrite(STDERR, "FAIL: PHP error $errno: $errstr at $errfile:$errline\n");
    $GLOBALS['php_errors']++;
    return TRUE;
});

class TestLogger
{
    public $errors = 0;
    function output($s)
    {
        if (preg_match('/^(ERR|FATAL):/', $s)) $this->errors++;
        fwrite(STDERR, '  dialer-log: '.rtrim($s)."\n");
    }
}

function dialer_autoload($dir)
{
    ini_set('include_path', $dir.':'.ini_get('include_path'));
    spl_autoload_register(function ($sClase) use ($dir) {
        if (file_exists($dir.'/'.$sClase.'.class.php'))
            require_once $dir.'/'.$sClase.'.class.php';
    });
}

function call_private($obj, $class, $method, array $args)
{
    $m = new ReflectionMethod($class, $method);
    $m->setAccessible(TRUE);
    return $m->invokeArgs($obj, $args);
}

function set_private($obj, $class, $prop, $value)
{
    $p = new ReflectionProperty($class, $prop);
    $p->setAccessible(TRUE);
    $p->setValue($obj, $value);
}

function finish($ok)
{
    exit(($ok && $GLOBALS['php_errors'] == 0) ? 0 : 1);
}

$mode = isset($argv[1]) ? $argv[1] : '';
switch ($mode) {
case 'dirs':
    if ($argc < 4) break;
    dialer_autoload(rtrim($argv[2], '/'));
    require_once rtrim($argv[3], '/').'/modules/calls_detail/libs/paloSantoCallsDetail.class.php';
    echo 'dialer='.AsteriskCompat::monitorDir()."\n";
    echo 'web='.paloSantoCallsDetail::monitorDir()."\n";
    finish(TRUE);

case 'format':
    if ($argc < 4) break;
    dialer_autoload(rtrim($argv[2], '/'));
    $log = new TestLogger();
    $rc = new ReflectionClass('CampaignProcess');
    $cp = $rc->newInstanceWithoutConstructor();
    set_private($cp, 'CampaignProcess', '_log', $log);
    $fmt = call_private($cp, 'CampaignProcess', '_formatoGrabacionCola', array($argv[3]));
    echo 'format='.(is_null($fmt) ? '' : $fmt)."\n";
    finish($log->errors == 0);

case 'store':
    if ($argc < 7) break;
    dialer_autoload(rtrim($argv[2], '/'));
    $db = new PDO('mysql:unix_socket=/run/mysqld/mysqld.sock;dbname=call_center;charset=utf8mb4', 'root', '');
    $db->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
    $rc = new ReflectionClass('SQLWorkerProcess');
    $sw = $rc->newInstanceWithoutConstructor();
    set_private($sw, 'SQLWorkerProcess', '_db', $db);
    // Twice: the second call must not add a duplicate row.
    for ($i = 0; $i < 2; $i++) {
        call_private($sw, 'SQLWorkerProcess', '_agregarArchivoGrabacion',
            array('outgoing', (int)$argv[3], $argv[4], $argv[5], $argv[6]));
    }
    $sth = $db->prepare('SELECT id, recordingfile FROM call_recording WHERE id_call_outgoing = ?');
    $sth->execute(array((int)$argv[3]));
    $rows = $sth->fetchAll(PDO::FETCH_ASSOC);
    echo 'rows='.count($rows)."\n";
    foreach ($rows as $r) echo 'id='.$r['id']."\nrecordingfile=".$r['recordingfile']."\n";
    finish(count($rows) == 1);

case 'web':
    if ($argc < 4) break;
    chdir(rtrim($argv[2], '/'));
    require_once 'libs/misc.lib.php';
    require_once 'libs/paloSantoDB.class.php';
    include 'modules/calls_detail/configs/default.conf.php';
    require_once 'modules/calls_detail/libs/paloSantoCallsDetail.class.php';
    $o = new paloSantoCallsDetail($cadena_dsn);
    $path = $o->getRecordingFilePath($argv[3]);
    if (!is_array($path)) {
        fwrite(STDERR, "FAIL: getRecordingFilePath: {$o->errMsg}\n");
        finish(FALSE);
    }
    echo 'path='.$path[0]."\nname=".$path[1]."\n";
    echo 'readable='.(is_readable($path[0]) ? 1 : 0)."\n";
    finish(TRUE);
}

fwrite(STDERR, "usage: see the header of ".basename(__FILE__)."\n");
exit(2);
