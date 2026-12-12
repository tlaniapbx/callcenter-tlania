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
 * Live exercise of the dialer's own AMI client (AMIClientConn) against the
 * local Asterisk. Run as root on the Tlania VM through tests/lab/ami-actions.sh,
 * which creates the temporary dialplan context, snapshots the Asterisk state
 * and restores it afterwards:
 *
 *   php tests/lab/ami-actions.php <dialer-dir> <context> <queue> <recording-dir>
 *
 * Every action goes through AMIClientConn::__call() with the same argument
 * order the dialer uses, so the $_ami_cmds parameter table, the request
 * encoding and the Response/Follows/Output parsing are all on the path.
 * For each action one line is printed:
 *   PASS|FAIL|SKIP <Action> - <Response> keys=<keys the dialer reads> <details>
 * followed by the database helper checks of Command.
 *
 * The AMI user is "admin"; its secret is read at runtime from amiadminpwd in
 * /etc/tlania.conf (fallback: the [admin] secret in manager.conf) and is
 * never printed or written anywhere.
 *
 * Only temporary objects are used: Local channels in <context>, a dynamic
 * member Local/ccactions@<context>/n on <queue>, the hint cchint@<context> on
 * Custom:ccactions, the AstDB family cc_test and a MixMonitor file under
 * <recording-dir>. This script removes what it creates; the wrapper removes
 * anything left after a crash.
 *
 * Exit code: 0 when no action FAILs, 1 otherwise. Any PHP notice, warning or
 * deprecation, and any ERR/FATAL line logged by AMIClientConn, is a failure.
 */
error_reporting(E_ALL);
ini_set('display_errors', 'stderr');

$GLOBALS['php_errors'] = 0;
set_error_handler(function ($errno, $errstr, $errfile, $errline) {
    fwrite(STDERR, "FAIL: PHP error $errno: $errstr at $errfile:$errline\n");
    $GLOBALS['php_errors']++;
    return TRUE;
});

if ($argc < 5) {
    fwrite(STDERR, "usage: php ami-actions.php <dialer-dir> <context> <queue> <recording-dir>\n");
    exit(2);
}
$dialerDir = rtrim($argv[1], '/');
$CTX = $argv[2];
$QUEUE = $argv[3];
$RECDIR = rtrim($argv[4], '/');
$FAMILY = 'cc_test';
$MEMBER = "Local/ccactions@$CTX/n";
$HINT_DEV = 'Custom:ccactions';

require_once $dialerDir.'/MultiplexConn.class.php';
require_once $dialerDir.'/MultiplexServer.class.php';
require_once $dialerDir.'/AMIClientConn.class.php';
require_once $dialerDir.'/AsteriskCompat.class.php';

// Logger with the AppLogger interface the dialer classes use.
class TestLogger
{
    public $errors = 0;
    function output($s)
    {
        if (preg_match('/^(ERR|FATAL):/', $s)) $this->errors++;
        fwrite(STDERR, '  dialer-log: '.str_replace("\n", "\n  dialer-log: ", rtrim($s))."\n");
    }
}

$results = array();     // action => array(status, line)
$order = array('Originate', 'Redirect', 'Hangup', 'SetVar', 'GetVar', 'QueueAdd',
    'QueueRemove', 'QueuePause', 'QueueStatus', 'Park', 'Atxfer', 'MixMonitorMute',
    'ExtensionState', 'Command');
$checks = array();      // action => list of failed check descriptions
$notes = array();       // action => list of informational notes

function check($action, $label, $ok)
{
    global $checks;
    if (!isset($checks[$action])) $checks[$action] = array();
    if (!$ok) $checks[$action][] = $label;
    return $ok;
}
function note($action, $s) { global $notes; $notes[$action][] = $s; }
function resp($r) { return is_array($r) && isset($r['Response']) ? $r['Response'] : '(none)'; }
function keys_of($r, $keys)
{
    $out = array();
    foreach ($keys as $k) $out[] = $k.(is_array($r) && isset($r[$k]) ? '=' . trim(strtok($r[$k], "\n")) : ':missing');
    return implode(',', $out);
}
function record($action, $r, $keys)
{
    global $results;
    $results[$action] = array(resp($r), keys_of($r, $keys));
}

// ---- AMI secret (never printed) ---------------------------------------------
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
    // Only events that can matter to the checks are kept.
    if (in_array($e, array('newexten', 'varset', 'newstate', 'rtcpsent', 'rtcpreceived'))) return;
    $events[] = $p;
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

// Processes socket activity and queued packets (events and async responses).
function pump($secs)
{
    global $srv;
    $end = microtime(TRUE) + $secs;
    do {
        $srv->procesarActividad(0, 100000);
        while ($srv->procesarPaquetes());
    } while (microtime(TRUE) < $end);
}
// Pumps until $cond() is TRUE or the timeout expires.
function wait_until($cond, $timeout = 10)
{
    $end = microtime(TRUE) + $timeout;
    while (microtime(TRUE) < $end) {
        pump(0.2);
        if ($cond()) return TRUE;
    }
    return $cond();
}
// First collected event matching every field in $match.
function find_event($match)
{
    global $events;
    foreach ($events as $ev) {
        $ok = TRUE;
        foreach ($match as $k => $v) {
            if (!isset($ev[$k]) || $ev[$k] !== $v) { $ok = FALSE; break; }
        }
        if ($ok) return $ev;
    }
    return NULL;
}
function wait_event($match, $timeout = 10)
{
    $ev = NULL;
    wait_until(function () use ($match, &$ev) { $ev = find_event($match); return !is_null($ev); }, $timeout);
    return $ev;
}
// Channels of the temporary context, from "core show channels concise".
function channels()
{
    global $ami, $CTX;
    $r = $ami->Command('core show channels concise');
    $list = array();
    if (!is_array($r) || !isset($r['data'])) return $list;
    foreach (explode("\n", $r['data']) as $line) {
        $f = explode('!', trim($line));
        if (count($f) < 6) continue;
        if (strpos($f[0], "@$CTX-") === FALSE && $f[1] !== $CTX) continue;
        $list[$f[0]] = array('context' => $f[1], 'exten' => $f[2], 'app' => $f[5]);
    }
    return $list;
}
function find_channel($prefix, $timeout = 10)
{
    $found = NULL;
    wait_until(function () use ($prefix, &$found) {
        foreach (channels() as $name => $info) {
            if (strpos($name, $prefix) === 0) { $found = $name; return TRUE; }
        }
        return FALSE;
    }, $timeout);
    return $found;
}
function hangup_all()
{
    global $ami;
    foreach (array_keys(channels()) as $ch) $ami->Hangup($ch);
    wait_until(function () { return count(channels()) == 0; }, 15);
}

// ======================================================================
// Command and the AstDB helpers (database put/show/showkey/get/del)
// ======================================================================
$r = $ami->Command('core show version');
record('Command', $r, array('Response', 'data'));
check('Command', 'core show version: Response Success|Follows',
    in_array(resp($r), array('Success', 'Follows'), TRUE));
check('Command', 'core show version: data has "Asterisk 24"',
    isset($r['data']) && strpos($r['data'], 'Asterisk 24') !== FALSE);

// Start from an empty family (a leftover of an aborted run is not an error).
$ami->Command("database deltree $FAMILY");

$puts = array(
    'key1'                 => 'value with spaces',
    'PAUSECUSTOM/AGENT/9931' => 'Break name:1765000000',
    '9931/agents/P1001'   => '2',
    '9931/agents/A9931'   => '0',
    '9932/agents/X2001'   => '5',
);
foreach ($puts as $k => $v) {
    check('Command', "database_put $FAMILY $k", $ami->database_put($FAMILY, $k, $v) === TRUE);
}
check('Command', 'database_get key1 = "value with spaces"',
    $ami->database_get($FAMILY, 'key1') === 'value with spaces');
check('Command', 'database_get PAUSECUSTOM value keeps the colon',
    $ami->database_get($FAMILY, 'PAUSECUSTOM/AGENT/9931') === 'Break name:1765000000');
check('Command', 'database_get of a missing key is FALSE',
    $ami->database_get($FAMILY, 'nosuchkey') === FALSE);

$show = $ami->database_show($FAMILY);
check('Command', 'database_show returns an array', is_array($show));
check('Command', 'database_show lists 5 keys', is_array($show) && count($show) == 5);
check('Command', 'database_show key1 parsed',
    is_array($show) && isset($show["/$FAMILY/key1"]) && $show["/$FAMILY/key1"] === 'value with spaces');

$showkey = $ami->database_showkey('key1');
check('Command', 'database_showkey key1 has /cc_test/key1',
    is_array($showkey) && isset($showkey["/$FAMILY/key1"]) && $showkey["/$FAMILY/key1"] === 'value with spaces');
$showkey = $ami->database_showkey('cc_test_nosuchkey');
check('Command', 'database_showkey of a missing key is an empty array',
    is_array($showkey) && count($showkey) == 0);
$show = $ami->database_show('cc_test_nosuchfamily');
check('Command', 'database_show of a missing family is an empty array',
    is_array($show) && count($show) == 0);

/* QPENALTY-style listing through the async path AMIEventProcess uses
 * (asyncCommand + parse_database_data + the same key regex, family
 * cc_test instead of QPENALTY). */
$asyncShow = NULL;
$ami->asyncCommand(function ($r) use (&$asyncShow) { $asyncShow = $r; }, array(), "database show $FAMILY");
wait_until(function () use (&$asyncShow) { return !is_null($asyncShow); }, 10);
check('Command', 'async database show: has data', is_array($asyncShow) && isset($asyncShow['data']));
$dyn = array();
if (is_array($asyncShow) && isset($asyncShow['data'])) {
    foreach ($ami->parse_database_data($asyncShow['data']) as $k => $v) {
        if (preg_match('|^/'.$FAMILY.'/(\d+)/agents/(\S+)$|', $k, $regs)) $dyn[$regs[2]][$regs[1]] = (int)$v;
    }
}
ksort($dyn);
check('Command', 'QPENALTY-style parse = A9931:9931=0, P1001:9931=2, X2001:9932=5',
    $dyn === array('A9931' => array('9931' => 0), 'P1001' => array('9931' => 2), 'X2001' => array('9932' => 5)));

// Async put/del as Agente does for PAUSECUSTOM (accepts Success or Follows).
$asyncW = array();
$cb = function ($r, $what) use (&$asyncW) { $asyncW[$what] = resp($r); };
$ami->database_put_async($cb, array('put'), $FAMILY, 'asynckey', 'x y:1');
$ami->database_del_async($cb, array('del'), $FAMILY, 'asynckey');
wait_until(function () use (&$asyncW) { return count($asyncW) == 2; }, 10);
foreach (array('put', 'del') as $w) {
    check('Command', "async database $w: Response Success|Follows",
        isset($asyncW[$w]) && in_array($asyncW[$w], array('Success', 'Follows'), TRUE));
}

foreach (array_keys($puts) as $k) {
    check('Command', "database_del $k", $ami->database_del($FAMILY, $k) === TRUE);
}

/* database_del of a missing key. Asterisk 24.0.0 answers it with
 * "Response: Success" and the single line "Output: Database entry could not
 * be removed." (and logs a db.c WARNING, which is why it is not sent live):
 * the same parsed packet is fed through database_del() by a client whose
 * Command() returns it. Before the fix database_del() matched "removed" and
 * reported this as TRUE. */
class AMICannedCommand extends AMIClientConn
{
    public $canned = NULL;
    public $lastCommand = NULL;
    function Command($c) { $this->lastCommand = $c; return $this->canned; }
}
$canned = new AMICannedCommand($srv, $log);
$canned->canned = array('Response' => 'Success', 'Message' => 'Command output follows',
    'data' => "Database entry could not be removed.\n", 'Output' => 'Database entry could not be removed.');
check('Command', 'database_del of a missing key (Asterisk 24 output) is FALSE',
    $canned->database_del($FAMILY, 'key1') === FALSE);
check('Command', 'database_del sends "database del cc_test key1"',
    $canned->lastCommand === "database del $FAMILY key1");
$canned->canned['data'] = "Database entry removed.\n";
check('Command', 'database_del of an existing key (Asterisk 24 output) is TRUE',
    $canned->database_del($FAMILY, 'key1') === TRUE);
$show = $ami->database_show($FAMILY);
check('Command', "database_show $FAMILY is empty at the end", is_array($show) && count($show) == 0);

// ======================================================================
// Originate (dialer argument order) + GetVar + SetVar
// ======================================================================
$sep = $compat->getVariableSeparator();
$r = $ami->Originate("Local/hold@$CTX/n", 'idle', $CTX, 1, NULL, NULL, 15000,
    '"AMI Actions" <5550200>', implode($sep, array('CC_V1=one', 'CC_V2=two words')),
    NULL, TRUE, 'cc-ami-actions-orig');
record('Originate', $r, array('Response', 'Message'));
check('Originate', 'Response Success', resp($r) === 'Success');
$ev = wait_event(array('Event' => 'OriginateResponse', 'ActionID' => 'cc-ami-actions-orig'), 15);
check('Originate', 'OriginateResponse event with Response Success',
    !is_null($ev) && isset($ev['Response']) && $ev['Response'] === 'Success');
check('Originate', 'OriginateResponse has Channel and Uniqueid',
    !is_null($ev) && isset($ev['Channel']) && isset($ev['Uniqueid']));
$chan1 = (!is_null($ev) && isset($ev['Channel'])) ? $ev['Channel'] : NULL;
$chan2 = is_null($chan1) ? NULL : preg_replace('/;1$/', ';2', $chan1);

// Failed originate: queued, then OriginateResponse Failure.
$r = $ami->Originate("Local/nosuchexten@$CTX/n", NULL, NULL, NULL, 'Wait', '1', 5000,
    NULL, NULL, NULL, TRUE, 'cc-ami-actions-orig-fail');
check('Originate', 'failed originate is queued (Response Success)', resp($r) === 'Success');
$ev = wait_event(array('Event' => 'OriginateResponse', 'ActionID' => 'cc-ami-actions-orig-fail'), 15);
check('Originate', 'failed originate: OriginateResponse Failure',
    !is_null($ev) && isset($ev['Response']) && $ev['Response'] === 'Failure');

if (is_null($chan1)) {
    check('GetVar', 'originated channel available', FALSE);
    check('SetVar', 'originated channel available', FALSE);
} else {
    // GetVar: the dialer reads Response and Value.
    $r = $ami->GetVar($chan1, 'CC_V1');
    record('GetVar', $r, array('Response', 'Variable', 'Value'));
    check('GetVar', 'Response Success', resp($r) === 'Success');
    check('GetVar', 'CC_V1 = one (Originate Variable, separator "'.$sep.'")',
        isset($r['Value']) && $r['Value'] === 'one');
    $r = $ami->GetVar($chan1, 'CC_V2');
    check('GetVar', 'CC_V2 = "two words"', isset($r['Value']) && $r['Value'] === 'two words');
    $r = $ami->GetVar($chan1, 'CALLERID(num)');
    check('GetVar', 'CALLERID(num) = 5550200', isset($r['Value']) && trim($r['Value']) === '5550200');
    $r = $ami->GetVar($chan1, 'CC_UNSET_VAR');
    check('GetVar', 'unset variable: Success with empty Value',
        resp($r) === 'Success' && isset($r['Value'])
        && in_array(trim($r['Value']), array('', '<null>', '(null)'), TRUE));
    $r = $ami->GetVar("Local/nosuch@$CTX-00000000;1", 'CC_V1');
    check('GetVar', 'missing channel: Response Error', resp($r) === 'Error');

    // SetVar: the dialer reads Response (and Message on failure).
    $r = $ami->SetVar($chan1, 'CC_SET', 'abc def');
    record('SetVar', $r, array('Response', 'Message'));
    check('SetVar', 'Response Success', resp($r) === 'Success');
    $r = $ami->GetVar($chan1, 'CC_SET');
    check('SetVar', 'value read back', isset($r['Value']) && $r['Value'] === 'abc def');
    $r = $ami->SetVar($chan1, 'CALLERID(num)', '5550299');
    check('SetVar', 'CALLERID(num) set', resp($r) === 'Success');
    $r = $ami->GetVar($chan1, 'CALLERID(num)');
    check('SetVar', 'CALLERID(num) read back', isset($r['Value']) && trim($r['Value']) === '5550299');
    $r = $ami->SetVar("Local/nosuch@$CTX-00000000;1", 'CC_SET', 'x');
    check('SetVar', 'missing channel: Response Error', resp($r) === 'Error');
}

// ======================================================================
// MixMonitorMute (on a MixMonitor started on the ;2 leg)
// ======================================================================
if (is_null($chan2) || is_null(find_channel($chan2, 5))) {
    check('MixMonitorMute', 'answered Local ;2 channel available', FALSE);
} else {
    $r = $ami->MixMonitorMute($chan2, TRUE);
    check('MixMonitorMute', 'mute without MixMonitor: Response Error', resp($r) === 'Error');
    note('MixMonitorMute', 'no-MixMonitor Message='.(isset($r['Message']) ? $r['Message'] : ''));
    $file = "$RECDIR/cc-ami-actions-".getmypid().'.wav';
    $r = $ami->MixMonitor($chan2, $file, NULL, NULL);
    check('MixMonitorMute', 'MixMonitor started', resp($r) === 'Success');
    // asyncGetVar(MIXMONITOR_FILENAME) as msg_QueueCallerJoin does.
    $fn = NULL;
    $ami->asyncGetVar(function ($r) use (&$fn) { $fn = $r; }, array(), $chan2, 'MIXMONITOR_FILENAME');
    wait_until(function () use (&$fn) { return !is_null($fn); }, 10);
    check('MixMonitorMute', 'async GetVar MIXMONITOR_FILENAME = recording file',
        is_array($fn) && resp($fn) === 'Success' && isset($fn['Value']) && trim($fn['Value']) === $file);

    $r = $ami->MixMonitorMute($chan2, TRUE);
    record('MixMonitorMute', $r, array('Response', 'Message'));
    check('MixMonitorMute', 'mute: Response Success', resp($r) === 'Success');
    $muted = NULL;
    $ami->asyncMixMonitorMute(function ($r) use (&$muted) { $muted = $r; }, NULL, $chan2, FALSE);
    wait_until(function () use (&$muted) { return !is_null($muted); }, 10);
    check('MixMonitorMute', 'async unmute: Response Success', resp($muted) === 'Success');
    $r = $ami->StopMixMonitor($chan2);
    check('MixMonitorMute', 'StopMixMonitor', resp($r) === 'Success');
    @unlink($file);
}

// ======================================================================
// Redirect (single, ExtraChannel '' as the dialer sends it, and dual)
// ======================================================================
if (is_null($chan1) || is_null($chan2)) {
    check('Redirect', 'originated channels available', FALSE);
} else {
    $r = $ami->Redirect($chan2, '', 'redir', $CTX, 1);
    record('Redirect', $r, array('Response', 'Message'));
    check('Redirect', "Response Success (ExtraChannel '')", resp($r) === 'Success');
    check('Redirect', 'channel now runs redir',
        wait_until(function () use ($chan2) {
            $c = channels();
            return isset($c[$chan2]) && $c[$chan2]['exten'] === 'redir';
        }, 10));
    $r = $ami->Redirect($chan1, $chan2, 'redir2', $CTX, 1, 'redir2', $CTX, 1);
    check('Redirect', 'dual redirect (ExtraChannel): Response Success', resp($r) === 'Success');
    check('Redirect', 'both legs now run redir2',
        wait_until(function () use ($chan1, $chan2) {
            $c = channels();
            return isset($c[$chan1]) && $c[$chan1]['exten'] === 'redir2'
                && isset($c[$chan2]) && $c[$chan2]['exten'] === 'redir2';
        }, 10));
    $r = $ami->Redirect("Local/nosuch@$CTX-00000000;1", NULL, 'redir', $CTX, 1);
    check('Redirect', 'missing channel: Response Error', resp($r) === 'Error');
}

// ======================================================================
// Park (dialer form: no AnnounceChannel, no Timeout, lot callcenter_hold)
// ======================================================================
if (is_null($chan2) || is_null(find_channel($chan2, 5))) {
    check('Park', 'channel available', FALSE);
} else {
    $r = $ami->Park($chan2, NULL, NULL, 'callcenter_hold');
    record('Park', $r, array('Response', 'Message'));
    check('Park', 'Response Success', resp($r) === 'Success');
    $ev = wait_event(array('Event' => 'ParkedCall', 'ParkeeChannel' => $chan2), 10);
    check('Park', 'ParkedCall event in callcenter_hold',
        !is_null($ev) && isset($ev['Parkinglot']) && $ev['Parkinglot'] === 'callcenter_hold');
    note('Park', 'ParkingSpace='.(isset($ev['ParkingSpace']) ? $ev['ParkingSpace'] : '?'));
    $r = $ami->Park("Local/nosuch@$CTX-00000000;1", NULL, NULL, 'callcenter_hold');
    check('Park', 'missing channel: Response Error', resp($r) === 'Error');
}

// ======================================================================
// Hangup (the parked leg and the other leg), dialer reads Response
// ======================================================================
if (is_null($chan1)) {
    check('Hangup', 'channels available', FALSE);
} else {
    $events = array();
    $r = $ami->Hangup($chan2);
    record('Hangup', $r, array('Response', 'Message'));
    check('Hangup', 'Response Success', resp($r) === 'Success');
    check('Hangup', 'Hangup event for the parked channel',
        !is_null(wait_event(array('Event' => 'Hangup', 'Channel' => $chan2), 10)));
    $ev = find_event(array('Event' => 'ParkedCallGiveUp', 'ParkeeChannel' => $chan2));
    note('Hangup', 'ParkedCallGiveUp '.(is_null($ev) ? 'not seen' : 'seen'));
    if (find_channel($chan1, 1)) $ami->Hangup($chan1);
    $r = $ami->Hangup("Local/nosuch@$CTX-00000000;1");
    check('Hangup', 'missing channel: Response Error', resp($r) === 'Error');
    check('Hangup', 'no channel left in the context',
        wait_until(function () { return count(channels()) == 0; }, 15));
}

// ======================================================================
// Atxfer (bridged call: caller Dial()s callee with the T option)
// ======================================================================
hangup_all();
$r = $ami->Originate("Local/caller@$CTX/n", NULL, NULL, NULL, 'Wait', '60', 15000,
    NULL, NULL, NULL, TRUE, 'cc-ami-actions-bridge');
$ev = wait_event(array('Event' => 'OriginateResponse', 'ActionID' => 'cc-ami-actions-bridge'), 15);
$caller = (!is_null($ev) && isset($ev['Channel'])) ? preg_replace('/;1$/', ';2', $ev['Channel']) : NULL;
$callee = find_channel("Local/callee@$CTX-", 10);
$bridged = !is_null($caller) && !is_null($callee)
    && !is_null(wait_event(array('Event' => 'BridgeEnter', 'Channel' => $caller), 10));
if (!$bridged) {
    check('Atxfer', 'bridged call caller/callee set up', FALSE);
} else {
    /* Dialer form (ECCPConn): Channel, Exten with a trailing '#' that ends
     * the digit collection, Context, Priority (ignored by 12+). The
     * extension is sent as DTMF after the atxfer feature code, so it must
     * be numeric. */
    $r = $ami->Atxfer($caller, '9932#', $CTX, 1);
    record('Atxfer', $r, array('Response', 'Message'));
    check('Atxfer', 'Response Success', resp($r) === 'Success');
    check('Atxfer', 'transfer target 9932@'.$CTX.' is dialed',
        !is_null(find_channel("Local/9932@$CTX-", 10)));
    $r = $ami->Atxfer("Local/nosuch@$CTX-00000000;1", '9932#', $CTX, 1);
    check('Atxfer', 'missing channel: Response Error', resp($r) === 'Error');
}
hangup_all();

// ======================================================================
// QueueAdd / QueuePause / QueueStatus / QueueRemove on a dynamic member
// ======================================================================
$events = array();
// Dialer argument order: Queue, Interface, Penalty, MemberName, Paused, StateInterface.
$r = $ami->QueueAdd($QUEUE, $MEMBER, 3, 'AMI Actions', FALSE, $HINT_DEV);
record('QueueAdd', $r, array('Response', 'Message'));
check('QueueAdd', 'Response Success', resp($r) === 'Success');
$ev = wait_event(array('Event' => 'QueueMemberAdded', 'Queue' => $QUEUE, 'Interface' => $MEMBER), 10);
check('QueueAdd', 'QueueMemberAdded with StateInterface, Penalty 3, Paused 0',
    !is_null($ev) && isset($ev['StateInterface']) && $ev['StateInterface'] === $HINT_DEV
    && isset($ev['Penalty']) && $ev['Penalty'] === '3' && isset($ev['Paused']) && $ev['Paused'] === '0');
$r = $ami->QueueAdd($QUEUE, $MEMBER, 3, 'AMI Actions', FALSE, $HINT_DEV);
check('QueueAdd', 'duplicate member: Response Error', resp($r) === 'Error');

// QueuePause as Agente::asyncQueuePause (queue given, then NULL = every queue).
$r = $ami->QueuePause($QUEUE, $MEMBER, TRUE, 'cc test reason');
record('QueuePause', $r, array('Response', 'Message'));
check('QueuePause', 'pause: Response Success', resp($r) === 'Success');
$ev = wait_event(array('Event' => 'QueueMemberPause', 'Interface' => $MEMBER, 'Paused' => '1'), 10);
check('QueuePause', 'QueueMemberPause Paused 1 with PausedReason',
    !is_null($ev) && isset($ev['Queue']) && $ev['Queue'] === $QUEUE
    && isset($ev['PausedReason']) && $ev['PausedReason'] === 'cc test reason');

// QueueStatus while paused: the dialer reads Queue from QueueParams and
// Queue, Location (Interface fallback), Status, Paused from QueueMember.
$aid = 'QueueStatus-cc-ami-actions-'.getmypid();
$asyncQS = NULL;
$ami->asyncQueueStatus(function ($r) use (&$asyncQS) { $asyncQS = $r; }, array(), $QUEUE, $aid);
$complete = wait_event(array('Event' => 'QueueStatusComplete', 'ActionID' => $aid), 10);
record('QueueStatus', $asyncQS, array('Response', 'Message'));
check('QueueStatus', 'Response Success', resp($asyncQS) === 'Success');
check('QueueStatus', 'QueueStatusComplete with the ActionID', !is_null($complete));
$params = find_event(array('Event' => 'QueueParams', 'ActionID' => $aid, 'Queue' => $QUEUE));
check('QueueStatus', 'QueueParams for the queue', !is_null($params));
$member = NULL;
foreach ($events as $ev) {
    if (isset($ev['Event']) && $ev['Event'] === 'QueueMember' && isset($ev['ActionID']) && $ev['ActionID'] === $aid
        && (isset($ev['Location']) ? $ev['Location'] : (isset($ev['Interface']) ? $ev['Interface'] : '')) === $MEMBER)
        $member = $ev;
}
check('QueueStatus', 'QueueMember for the member', !is_null($member));
if (!is_null($member)) {
    foreach (array('Queue', 'Location', 'StateInterface', 'Status', 'Paused') as $k)
        check('QueueStatus', "QueueMember has $k", isset($member[$k]));
    check('QueueStatus', 'QueueMember Paused 1', isset($member['Paused']) && $member['Paused'] === '1');
    check('QueueStatus', 'QueueMember Status is numeric', isset($member['Status']) && ctype_digit($member['Status']));
    note('QueueStatus', 'QueueMember keys: '.implode(',', array_diff(array_keys($member), array('local_timestamp_received'))));
}
// Sync form used by Predictor (Queue, ActionID).
$aid2 = $aid.'-sync';
$r = $ami->QueueStatus($QUEUE, $aid2);
check('QueueStatus', 'sync QueueStatus: Response Success', resp($r) === 'Success');
check('QueueStatus', 'sync QueueStatusComplete',
    !is_null(wait_event(array('Event' => 'QueueStatusComplete', 'ActionID' => $aid2), 10)));

$r = $ami->QueuePause(NULL, $MEMBER, FALSE, '');
check('QueuePause', 'unpause without Queue (every queue): Response Success', resp($r) === 'Success');
check('QueuePause', 'QueueMemberPause Paused 0',
    !is_null(wait_event(array('Event' => 'QueueMemberPause', 'Interface' => $MEMBER, 'Paused' => '0'), 10)));
$r = $ami->QueuePause($QUEUE, 'Local/nosuchmember@'.$CTX.'/n', TRUE, '');
check('QueuePause', 'missing member: Response Error', resp($r) === 'Error');

$r = $ami->QueueRemove($QUEUE, $MEMBER);
record('QueueRemove', $r, array('Response', 'Message'));
check('QueueRemove', 'Response Success', resp($r) === 'Success');
check('QueueRemove', 'QueueMemberRemoved',
    !is_null(wait_event(array('Event' => 'QueueMemberRemoved', 'Queue' => $QUEUE, 'Interface' => $MEMBER), 10)));
$r = $ami->QueueRemove($QUEUE, $MEMBER);
check('QueueRemove', 'member no longer there: Response Error', resp($r) === 'Error');

// ======================================================================
// ExtensionState (hint cchint@<ctx> on Custom:ccactions)
// ======================================================================
$states = array('INUSE' => 1, 'NOT_INUSE' => 0, 'RINGING' => 8, 'ONHOLD' => 16);
foreach ($states as $devstate => $expected) {
    $ami->Command("devstate change $HINT_DEV $devstate");
    $r = NULL;
    wait_until(function () use (&$r, $expected, $CTX) {
        global $ami;
        $r = $ami->ExtensionState('cchint', $CTX);
        return isset($r['Status']) && (int)$r['Status'] === $expected;
    }, 5);
    if ($devstate == 'INUSE') record('ExtensionState', $r, array('Response', 'Status', 'StatusText'));
    check('ExtensionState', "$devstate: Response Success, Status $expected",
        resp($r) === 'Success' && isset($r['Status']) && (int)$r['Status'] === $expected);
}
$r = $ami->ExtensionState('nosuchexten', $CTX);
note('ExtensionState', 'missing extension Response='.resp($r).' Status='.(isset($r['Status']) ? $r['Status'] : '?'));
check('ExtensionState', 'missing extension: Status -1 or Error (dialer fails open)',
    resp($r) === 'Error' || (isset($r['Status']) && (int)$r['Status'] === -1));
$ami->Command("devstate change $HINT_DEV NOT_INUSE");
$cds = $ami->database_show('CustomDevstate');
if (is_array($cds) && isset($cds['/CustomDevstate/ccactions'])) $ami->database_del('CustomDevstate', 'ccactions');

// ---- End --------------------------------------------------------------------
hangup_all();
$ami->disconnect();
pump(0.5);

$failed = 0;
echo "== results\n";
foreach ($order as $a) {
    $bad = isset($checks[$a]) ? $checks[$a] : array('not exercised');
    $status = (count($bad) == 0) ? 'PASS' : 'FAIL';
    if ($status == 'FAIL') $failed++;
    $info = isset($results[$a]) ? 'Response='.$results[$a][0].' keys='.$results[$a][1] : 'Response=(none)';
    echo sprintf("%s %-15s %s", $status, $a, $info);
    if (isset($notes[$a])) echo ' ['.implode('; ', $notes[$a]).']';
    echo "\n";
    foreach ($bad as $b) echo "     failed: $b\n";
}
if ($log->errors > 0) {
    echo "FAIL dialer-log: $log->errors ERR/FATAL line(s) from AMIClientConn\n";
    $failed++;
}
if ($GLOBALS['php_errors'] > 0) {
    echo "FAIL php: {$GLOBALS['php_errors']} PHP notice/warning/deprecation(s)\n";
    $failed++;
}
exit($failed > 0 ? 1 : 0);
