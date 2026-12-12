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
 * Live check of the dialer's default "by dial plan" trunk
 * (Local/$OUTNUM$@from-internal) against the TlaniaPBX outbound routes on
 * Asterisk 24. Run as root on the Tlania VM through
 * tests/lab/local-from-internal.sh, which prepares the temporary dialplan
 * contexts and removes them afterwards:
 *
 *   php tests/lab/local-from-internal.php <dialer-dir> <template> <number>
 *       <sink-context> <route-context> <carrier-context|->
 *
 * The call is placed with the dialer's own AMIClientConn and the same
 * Originate argument order and values Llamada::marcarLlamada() uses for a
 * campaign call: Channel = template with $OUTNUM$ replaced by the number,
 * Exten/Context = where the answered call goes (a harmless sink extension
 * here instead of the campaign queue), CallerID = the number, Variable =
 * ID_CAMPAIGN/ID_CALL/NUMBER/QUEUE/CONTEXT joined with the compat
 * separator, Async and an ActionID.
 *
 * Checks (one PASS/FAIL line each):
 *   - both legs of the Local channel are recognised by the regexp that
 *     AMIEventProcess::msg_Newchannel() uses, and the captured dial string
 *     equals the Channel the dialer sent (this is how the dialer finds the
 *     call again, so it must hold for Asterisk 24 channel names);
 *   - leg ;2 runs <number>@from-internal and executes the outbound route
 *     context <route-context> (Newexten events);
 *   - with a carrier context: the route reaches macro-dialout-trunk, which
 *     Dials the trunk, a channel appears in <carrier-context> and the
 *     Originate answers Success; without one (route with no trunk): the
 *     route ends in macro-outisbusy and the Originate answers Failure;
 *   - no PHP notice/warning and no ERR/FATAL from the dialer classes.
 *
 * The AMI user is "admin"; its secret is read at runtime from amiadminpwd in
 * /etc/tlania.conf (fallback: the [admin] secret in manager.conf) and is
 * never printed. Exit code: 0 when every check passes, 1 otherwise.
 */
error_reporting(E_ALL);
ini_set('display_errors', 'stderr');

$GLOBALS['php_errors'] = 0;
set_error_handler(function ($errno, $errstr, $errfile, $errline) {
    fwrite(STDERR, "FAIL: PHP error $errno: $errstr at $errfile:$errline\n");
    $GLOBALS['php_errors']++;
    return TRUE;
});

if ($argc < 7) {
    fwrite(STDERR, "usage: php local-from-internal.php <dialer-dir> <template> <number> ".
        "<sink-context> <route-context> <carrier-context|->\n");
    exit(2);
}
$dialerDir = rtrim($argv[1], '/');
$TEMPLATE = $argv[2];
$NUMBER = $argv[3];
$SINK = $argv[4];
$ROUTE = $argv[5];
$CARRIER = ($argv[6] === '-') ? NULL : $argv[6];

require_once $dialerDir.'/MultiplexConn.class.php';
require_once $dialerDir.'/MultiplexServer.class.php';
require_once $dialerDir.'/AMIClientConn.class.php';
require_once $dialerDir.'/AsteriskCompat.class.php';

class TestLogger
{
    public $errors = 0;
    function output($s)
    {
        if (preg_match('/^(ERR|FATAL):/', $s)) $this->errors++;
        fwrite(STDERR, '  dialer-log: '.str_replace("\n", "\n  dialer-log: ", rtrim($s))."\n");
    }
}

$FAIL = 0;
function check($label, $ok, $detail = '')
{
    global $FAIL;
    echo ($ok ? 'PASS ' : 'FAIL ').$label.($detail !== '' ? " - $detail" : '')."\n";
    if (!$ok) $FAIL = 1;
    return $ok;
}

function ami_secret()
{
    if (is_readable('/etc/tlania.conf')) {
        foreach (file('/etc/tlania.conf', FILE_IGNORE_NEW_LINES) as $line) {
            if (preg_match('/^\s*amiadminpwd\s*=\s*(.*)$/', $line, $m)) return trim($m[1], "\"' \t\r");
        }
    }
    if (is_readable('/etc/asterisk/manager.conf')) {
        $section = NULL;
        foreach (file('/etc/asterisk/manager.conf', FILE_IGNORE_NEW_LINES) as $line) {
            if (preg_match('/^\s*\[([^\]]+)\]/', $line, $m)) $section = $m[1];
            elseif ($section == 'admin' && preg_match('/^\s*secret\s*=\s*(.*)$/', $line, $m))
                return trim($m[1], "\"' \t\r");
        }
    }
    return NULL;
}

// ---- Connection -------------------------------------------------------------
$log = new TestLogger();
$srv = new MultiplexServer(NULL, $log);
$ami = new AMIClientConn($srv, $log);
$events = array();
$ami->add_event_handler('*', function ($e, $p) use (&$events) {
    if (in_array($e, array('newchannel', 'newexten', 'originateresponse', 'hangup'))) $events[] = $p;
});
$secret = ami_secret();
if (is_null($secret) || $secret === '') {
    fwrite(STDERR, "FAIL: cannot read the AMI secret\n");
    exit(1);
}
$bConnected = $ami->connect('127.0.0.1:5038', 'admin', $secret);
$secret = NULL;
unset($secret);
if (!$bConnected) {
    fwrite(STDERR, "FAIL: cannot log in to AMI as admin\n");
    exit(1);
}
$compat = new AsteriskCompat(AsteriskCompat::versionFromCoreSettings($ami->CoreSettings())
    ?: AsteriskCompat::DEFAULT_VERSION);
echo "== Asterisk ".$compat->getVersionString()."\n";

function pump($secs)
{
    global $srv;
    $end = microtime(TRUE) + $secs;
    do {
        $srv->procesarActividad(0, 100000);
        while ($srv->procesarPaquetes());
    } while (microtime(TRUE) < $end);
}
function wait_until($cond, $timeout)
{
    $end = microtime(TRUE) + $timeout;
    while (microtime(TRUE) < $end) {
        pump(0.2);
        if ($cond()) return TRUE;
    }
    return $cond();
}
function find_events($match)
{
    global $events;
    $out = array();
    foreach ($events as $ev) {
        $ok = TRUE;
        foreach ($match as $k => $v) {
            if (!isset($ev[$k])) { $ok = FALSE; break; }
            if ($v instanceof Closure) { if (!$v($ev[$k])) { $ok = FALSE; break; } }
            elseif ($ev[$k] !== $v) { $ok = FALSE; break; }
        }
        if ($ok) $out[] = $ev;
    }
    return $out;
}

// ---- Originate exactly like Llamada::marcarLlamada() -------------------------
$sDialstring = str_replace('$OUTNUM$', $NUMBER, $TEMPLATE);
$sActionID = sprintf('%d-0-0', posix_getpid());
$sCadenaVar = implode($compat->getVariableSeparator(), array(
    'ID_CAMPAIGN=0', 'ID_CALL=0', "NUMBER=$NUMBER", "QUEUE=sink", "CONTEXT=$SINK"));
echo "== Originate Channel=$sDialstring Exten=sink Context=$SINK CallerID=$NUMBER\n";

$resp = NULL;
$ami->asyncOriginate(function ($r) use (&$resp) { $resp = $r; }, array(),
    $sDialstring, 'sink', $SINK, 1, NULL, NULL, 30000, $NUMBER, $sCadenaVar,
    NULL, TRUE, $sActionID);
wait_until(function () use (&$resp) { return !is_null($resp); }, 10);
check('Originate queued (Response Success)', is_array($resp) && $resp['Response'] === 'Success',
    is_array($resp) ? $resp['Response'] : 'no response');

$orig = NULL;
wait_until(function () use ($sActionID, &$orig) {
    $l = find_events(array('Event' => 'OriginateResponse', 'ActionID' => $sActionID));
    $orig = count($l) ? $l[0] : NULL;
    return !is_null($orig);
}, 40);
pump(1);

// Leg detection with the dialer's own regexp (AMIEventProcess::msg_Newchannel).
$legs = array();
foreach (find_events(array('Event' => 'Newchannel')) as $ev) {
    $regs = NULL;
    if (preg_match('#^(Local/.+@[[:alnum:]-]+)-[\dabcdef]+(,|;)(1|2)$#', $ev['Channel'], $regs)
        && $regs[1] === $sDialstring) {
        $legs[$regs[3]] = $ev['Channel'];
    }
}
check('leg ;1 matched by the dialer Newchannel regexp, dial string = Channel sent',
    isset($legs['1']), isset($legs['1']) ? $legs['1'] : 'not seen');
check('leg ;2 matched by the dialer Newchannel regexp, dial string = Channel sent',
    isset($legs['2']), isset($legs['2']) ? $legs['2'] : 'not seen');

$leg2 = isset($legs['2']) ? $legs['2'] : '';
$ex = find_events(array('Event' => 'Newexten', 'Channel' => $leg2));
$first = count($ex) ? $ex[0] : NULL;
check('leg ;2 starts at '.$NUMBER.'@from-internal',
    !is_null($first) && $first['Exten'] === $NUMBER,
    is_null($first) ? 'no Newexten' : "{$first['Exten']}@{$first['Context']} {$first['Application']}");
$inRoute = find_events(array('Event' => 'Newexten', 'Channel' => $leg2, 'Exten' => $NUMBER,
    'Context' => function ($c) use ($ROUTE) { return $c === $ROUTE || $c === 'from-internal'; }));
$routeApps = array();
foreach ($inRoute as $ev) $routeApps[] = $ev['Application'].'('.$ev['AppData'].')';
/* Newexten reports the context the channel is in (from-internal); the route
 * context is proven by its priorities being executed: Gosub to
 * macro-user-callerid (LIMIT,EXTERNAL) and sub-record-check (out,...) are
 * what TlaniaPBX writes into every outrt-N extension. */
$sRoute = implode(' ', $routeApps);
check("outbound route $ROUTE priorities executed (macro-user-callerid LIMIT,EXTERNAL + sub-record-check out)",
    strpos($sRoute, 'macro-user-callerid,s,1(LIMIT,EXTERNAL)') !== FALSE
        && strpos($sRoute, 'sub-record-check,s,1(out,'.$NUMBER) !== FALSE, $sRoute);
foreach (find_events(array('Event' => 'Newexten', 'Context' => 'bad-number', 'Channel' => $leg2)) as $ev) {
    check('route did not fall into bad-number', FALSE, $ev['Application']);
}

if (!is_null($CARRIER)) {
    $dial = find_events(array('Event' => 'Newexten', 'Channel' => $leg2,
        'Context' => 'macro-dialout-trunk', 'Application' => 'Dial'));
    check('macro-dialout-trunk Dial executed on leg ;2', count($dial) > 0,
        count($dial) ? $dial[0]['AppData'] : 'no Dial');
    $carrier = find_events(array('Event' => 'Newchannel',
        'Channel' => function ($c) use ($CARRIER) { return strpos($c, "@$CARRIER-") !== FALSE; }));
    check("trunk channel created in $CARRIER", count($carrier) > 0,
        count($carrier) ? $carrier[0]['Channel'].' exten '.$carrier[0]['Exten'] : 'none');
    check('OriginateResponse Success (trunk answered)',
        !is_null($orig) && $orig['Response'] === 'Success',
        is_null($orig) ? 'no OriginateResponse' : $orig['Response'].' Reason='.$orig['Reason']);
} else {
    $busy = find_events(array('Event' => 'Newexten', 'Channel' => $leg2, 'Context' => 'macro-outisbusy'));
    check('route without trunks ends in macro-outisbusy', count($busy) > 0,
        count($busy) ? $busy[0]['Application'] : 'not reached');
    check('OriginateResponse Failure (no trunk on the route)',
        !is_null($orig) && $orig['Response'] === 'Failure',
        is_null($orig) ? 'no OriginateResponse' : $orig['Response'].' Reason='.$orig['Reason']);
}
if (!is_null($orig) && isset($orig['Channel'])) {
    echo "INFO OriginateResponse Channel={$orig['Channel']} Uniqueid=".
        (isset($orig['Uniqueid']) ? $orig['Uniqueid'] : '?')."\n";
}

check('no ERR/FATAL from the dialer AMI client', $log->errors == 0, $log->errors.' line(s)');
check('no PHP notice/warning/deprecation', $GLOBALS['php_errors'] == 0, $GLOBALS['php_errors'].' error(s)');

$ami->Logoff();
exit($FAIL);
