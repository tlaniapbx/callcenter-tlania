<?php
/*
 * Field audit of the dialer AMI event handlers against real Asterisk 24
 * captures. Run with PHP 8.4:
 *
 *   php tests/ami-fixture-fields-test.php              # default fixtures
 *   php tests/ami-fixture-fields-test.php <fixture-dir> # another copy
 *
 * The fixture files (tests/fixtures/ami/asterisk24/*.txt) are parsed into
 * event arrays the same way AMIClientConn does it ("Key: Value" lines, a
 * blank line ends a packet). For every event the dialer consumes, the test
 * checks that each $params['Field'] the matching msg_* handler in
 * AMIEventProcess.class.php (and the helpers or QueueShadow methods it
 * calls) reads on its main path exists in every captured event of that
 * type. "A|B" means the handler reads A and falls back to B (or the other
 * way round): at least one must be present.
 *
 * A rule may name a guard field: the handler returns early without reading
 * anything else when the guard is missing (for example msg_Dial ignores a
 * DialBegin with no caller Channel, which is what an AMI Originate emits).
 * Such events are counted as guarded and skipped; at least one capture of
 * each audited event must pass the guard.
 *
 * The test also checks, from the handler registration code, that each
 * audited event is routed to the handler the field list was derived from.
 * A rule with a NULL handler is an event the dialer deliberately does not
 * consume: the test checks that it stays unregistered, and its fields are
 * the ones a handler would key on.
 *
 * For PJSIP PeerStatus captures, the test also replays each packet through
 * the real AMIEventProcess::msg_PeerStatus() with a logged-in callback agent
 * (type PJSIP) and an Agent-type agent whose login extension is the Tlania
 * devices.dial string "PJSIP/<endpoint>" (the key Agente::iniciarLoginAgente()
 * stores in the ListaAgentes 'extension' index). Unreachable/Unregistered
 * must log the agent off (QueueRemove / Hangup through a recording AMI stub);
 * any other status must not.
 *
 * Exit code: 0 when every check passes, 1 otherwise. One PASS/FAIL line is
 * printed per audited event type. Any PHP notice, warning or deprecation is
 * turned into a failure.
 */
error_reporting(E_ALL);
ini_set('display_errors', 'stderr');

$GLOBALS['failures'] = 0;
set_error_handler(function ($errno, $errstr, $errfile, $errline) {
    fwrite(STDERR, "FAIL: PHP error $errno: $errstr at $errfile:$errline\n");
    $GLOBALS['failures']++;
    return TRUE;
});

$repoRoot = dirname(__DIR__);
$fixtureDir = isset($argv[1]) ? rtrim($argv[1], '/') : $repoRoot.'/tests/fixtures/ami/asterisk24';
$handlerSource = $repoRoot.'/setup/dialer_process/dialer/AMIEventProcess.class.php';

/* Required fields per AMI event, derived from the handler code.
 * Keys are the event names Asterisk 24 sends. */
$rules = array(
    // msg_Newchannel: Channel (Local leg detection, isset-guarded), Uniqueid
    // (leg 1/2 bookkeeping)
    'Newchannel'         => array('msg_Newchannel', array('Channel', 'Uniqueid'), 'Channel'),
    // msg_Dial (registered for DialBegin): source uniqueid, destination
    // uniqueid and destination channel, with pre-12 names first. It returns
    // early when Channel is not set (DialBegin of an AMI Originate).
    'DialBegin'          => array('msg_Dial', array('Channel',
        'SrcUniqueID|UniqueID|Uniqueid', 'DestUniqueID|DestUniqueid',
        'Destination|DestChannel'), 'Channel'),
    // msg_Hangup, _manejarHangupAgentLoginFallido, _procesarLlamadaColgada,
    // auxiliary-channel failure path (actualizarCausaFallo)
    'Hangup'             => array('msg_Hangup', array('Channel', 'Uniqueid',
        'Cause', 'Cause-txt')),
    // msg_OriginateResponse -> Llamada::llamadaFueOriginada(), CALLERID(num)
    // fix-up; _manejarLlamadaEspecialECCP -> respuestaLoginAgente(). Every
    // dialer Originate carries an ActionID; without one it returns early.
    'OriginateResponse'  => array('msg_OriginateResponse', array('ActionID',
        'Response', 'Uniqueid', 'Channel', 'CallerIDNum'), 'ActionID'),
    // msg_Join (registered for QueueCallerJoin) + QueueShadow::msg_Join
    'QueueCallerJoin'    => array('msg_Join', array('Queue', 'Uniqueid',
        'Channel', 'CallerIDNum|CallerID')),
    // msg_Leave (registered for QueueCallerLeave) -> QueueShadow::msg_Leave
    'QueueCallerLeave'   => array('msg_Leave', array('Queue')),
    // msg_QueueCallerAbandon: call lookup by Uniqueid
    'QueueCallerAbandon' => array('msg_QueueCallerAbandon', array('Uniqueid')),
    // msg_AgentCalled -> QueueShadow::msg_AgentCalled
    'AgentCalled'        => array('msg_AgentCalled', array('Queue')),
    // msg_AgentConnect -> QueueShadow::msg_AgentConnect (Member, else Interface)
    'AgentConnect'       => array('msg_AgentConnect', array('Queue', 'Member|Interface')),
    // msg_AgentComplete -> QueueShadow::msg_AgentComplete (Member, else Interface)
    'AgentComplete'      => array('msg_AgentComplete', array('Queue', 'Member|Interface')),
    // msg_Agentlogin: 'Agent/'.$params['Agent'], login channel from Channel
    'AgentLogin'         => array('msg_Agentlogin', array('Agent', 'Channel')),
    // msg_Agentlogoff: 'Agent/'.$params['Agent'], Event passed to the logoff
    'AgentLogoff'        => array('msg_Agentlogoff', array('Agent', 'Event')),
    // msg_QueueMemberStatus + QueueShadow::msg_QueueMemberStatus
    'QueueMemberStatus'  => array('msg_QueueMemberStatus', array('Queue',
        'Location|Interface', 'Status', 'Paused')),
    // msg_QueueMemberPaused (registered for QueueMemberPause) -> QueueShadow
    'QueueMemberPause'   => array('msg_QueueMemberPaused', array('Queue',
        'Location|Interface', 'Paused')),
    // msg_QueueMemberAdded + QueueShadow::msg_QueueMemberAdded
    'QueueMemberAdded'   => array('msg_QueueMemberAdded', array('Queue',
        'Location|Interface', 'Status', 'Paused')),
    // msg_QueueMemberRemoved + QueueShadow; Event passed to the logoff
    'QueueMemberRemoved' => array('msg_QueueMemberRemoved', array('Queue',
        'Location|Interface', 'Event')),
    // msg_BridgeEnter (builds the Channel1/Channel2/Uniqueid1/Uniqueid2
    // params that msg_Link and _identificarCanalAgenteLink read)
    'BridgeEnter'        => array('msg_BridgeEnter', array('BridgeTechnology',
        'BridgeUniqueid', 'BridgeNumChannels', 'Channel', 'Uniqueid')),
    // msg_VarSet: Variable always; Channel, Uniqueid and Value on the
    // MIXMONITOR_FILENAME path (generic VarSet fields)
    'VarSet'             => array('msg_VarSet', array('Variable', 'Channel',
        'Uniqueid', 'Value')),
    // msg_AgentDump -> QueueShadow::msg_AgentDump (queue lookup only)
    'AgentDump'          => array('msg_AgentDump', array('Queue')),
    // msg_ParkedCall: parked channel (call lookup by actualchannel), then
    // parking space and parked uniqueid for llamadaEnviadaHold(); 12+ names
    // first, pre-12 names as fallbacks
    'ParkedCall'         => array('msg_ParkedCall', array('ParkeeChannel|Channel',
        'ParkingSpace|Exten', 'ParkeeUniqueid|Uniqueid')),
    // msg_ParkedCallGiveUp: call lookup by the parked uniqueid
    'ParkedCallGiveUp'   => array('msg_ParkedCallGiveUp', array('ParkeeUniqueid|UniqueID')),
    // Not consumed. msg_Dial is registered for Dial and DialBegin only. Its
    // "SubEvent: End" skip is for the pre-12 Dial event; a 12+ DialEnd has
    // no SubEvent and the same Channel/Uniqueid/DestUniqueid/DestChannel as
    // its DialBegin, so routing it to msg_Dial would rerun the DialBegin
    // bookkeeping. DialStatus is what a DialEnd handler would read. Guard as
    // for DialBegin: an AMI Originate's DialEnd has no caller Channel.
    'DialEnd'            => array(NULL, array('Channel', 'Uniqueid',
        'DestUniqueid', 'DestChannel', 'DialStatus'), 'Channel'),
    // Not consumed: the ParkedCallTimeOut registration and handler are
    // commented out in AMIEventProcess. The timed-out parkee leaves through
    // the lot's comeback context and the dialer follows it by uniqueid.
    'ParkedCallTimeOut'  => array(NULL, array('ParkeeChannel', 'ParkeeUniqueid')),
    // msg_PeerStatus: Peer is the 'extension' index key, PeerStatus selects
    // Unregistered/Unreachable. PJSIP sends Peer "PJSIP/<endpoint>".
    'PeerStatus'         => array('msg_PeerStatus', array('Peer', 'PeerStatus')),
    // Not consumed: PJSIP per-contact status. A removed or unreachable last
    // contact is followed by PeerStatus Unreachable for the endpoint, which
    // msg_PeerStatus handles; EndpointName is what a handler would key on.
    'ContactStatus'      => array(NULL, array('URI', 'ContactStatus', 'AOR', 'EndpointName')),
    // Not consumed: device state (Device "PJSIP/<endpoint>", State UNAVAILABLE
    // after unregistration). The dialer follows queue member status instead.
    'DeviceStateChange'  => array(NULL, array('Device', 'State')),
);

/* Consumed events with no capture in the fixtures. Listed, not audited.
 * Empty since tests/lab/ami-capture.sh captures AgentDump (agent-dump),
 * ParkedCall, ParkedCallGiveUp, ParkedCallTimeOut (park-*) and DialEnd. */
$notCaptured = array();

/* Parse AMI packets as AMIClientConn::parseResponse() does: a line is a
 * field only when it contains ': '; a blank line ends the packet. Returns
 * a list of array(file, line, packet). */
function parse_fixture_file($path)
{
    $packets = array();
    $packet = array();
    $start = NULL;
    $n = 0;
    foreach (file($path, FILE_IGNORE_NEW_LINES) as $line) {
        $n++;
        $line = rtrim($line, "\r");
        if ($line === '') {
            if (count($packet) > 0) $packets[] = array(basename($path), $start, $packet);
            $packet = array();
            $start = NULL;
            continue;
        }
        $a = strpos($line, ': ');
        if ($a) {
            if (is_null($start)) $start = $n;
            $packet[substr($line, 0, $a)] = substr($line, $a + 2);
        }
    }
    if (count($packet) > 0) $packets[] = array(basename($path), $start, $packet);
    return $packets;
}

/* Event name (lowercase) -> handler method, read from the registration code
 * of AMIEventProcess (the foreach list of msg_<Event> handlers plus the
 * explicit add_event_handler() aliases such as DialBegin -> msg_Dial). */
function registered_handlers($source)
{
    $map = array();
    $regs = NULL;
    if (preg_match('/foreach\s*\(\s*array\(\s*(\'Newchannel\'.*?)\)\s*as\s*\$k\s*\)\s*\$astman->add_event_handler/s', $source, $regs)) {
        $list = preg_replace('#/\*.*?\*/#s', '', $regs[1]);
        preg_match_all("/'(\w+)'/", $list, $names);
        foreach ($names[1] as $ev) $map[strtolower($ev)] = 'msg_'.$ev;
    }
    preg_match_all('/add_event_handler\(\s*\'(\w+)\'\s*,\s*array\(\s*\$this\s*,\s*["\'](msg_\w+)["\']\s*\)\s*\)/', $source, $m, PREG_SET_ORDER);
    foreach ($m as $r) $map[strtolower($r[1])] = $r[2];
    return $map;
}

if (!is_dir($fixtureDir)) {
    echo "FAIL fixture directory not found: $fixtureDir\n";
    exit(1);
}
$files = glob($fixtureDir.'/*.txt');
sort($files);
$events = array();
foreach ($files as $f) {
    foreach (parse_fixture_file($f) as $p) {
        if (!isset($p[2]['Event'])) continue;
        $events[strtolower($p[2]['Event'])][] = $p;
    }
}
echo 'Fixtures: '.count($files).' files in '.$fixtureDir.', '.
    array_sum(array_map('count', $events))." events\n";

$source = file_get_contents($handlerSource);
$handlers = registered_handlers($source);
if (count($handlers) == 0) {
    echo "FAIL cannot read the handler registration list from $handlerSource\n";
    $GLOBALS['failures']++;
}

foreach ($rules as $evName => $rule) {
    $handler = $rule[0];
    $fields = $rule[1];
    $guard = isset($rule[2]) ? $rule[2] : NULL;
    $errors = array();
    $deadAlternatives = array();
    $key = strtolower($evName);

    $registered = isset($handlers[$key]) ? $handlers[$key] : NULL;
    if ($registered !== $handler) {
        $errors[] = "registered handler is ".var_export($registered, TRUE).
            ", expected ".(is_null($handler) ? 'none' : $handler);
    }
    if (!is_null($handler) && !preg_match('/function\s+'.preg_quote($handler, '/').'\s*\(/', $source)) {
        $errors[] = "handler $handler not found in AMIEventProcess.class.php";
    }

    $all = isset($events[$key]) ? $events[$key] : array();
    $captures = array();
    foreach ($all as $c) {
        if (is_null($guard) || array_key_exists($guard, $c[2])) $captures[] = $c;
    }
    $guarded = count($all) - count($captures);
    if (count($all) == 0) {
        $errors[] = 'no fixture capture';
    } elseif (count($captures) == 0) {
        $errors[] = "no fixture capture with guard field $guard";
    }
    foreach ($fields as $spec) {
        $alts = explode('|', $spec);
        $seen = array_fill_keys($alts, FALSE);
        foreach ($captures as $c) {
            list($file, $line, $packet) = $c;
            $found = FALSE;
            foreach ($alts as $alt) {
                if (array_key_exists($alt, $packet)) {
                    $found = TRUE;
                    $seen[$alt] = TRUE;
                }
            }
            if (!$found) $errors[] = "missing $spec in $file:$line";
        }
        if (count($alts) > 1 && count($captures) > 0) {
            foreach ($seen as $alt => $b) if (!$b) $deadAlternatives[] = $alt;
        }
    }

    $label = "$evName -> ".(is_null($handler) ? '(not consumed)' : $handler)." (".count($captures).' captures'.
        ($guarded > 0 ? ", $guarded without $guard skipped" : '').
        '; fields: '.implode(', ', $fields).')';
    if (count($errors) == 0) {
        echo "PASS $label\n";
        if (count($deadAlternatives) > 0)
            echo '  info: legacy names never sent by Asterisk 24: '.implode(', ', $deadAlternatives)."\n";
    } else {
        echo "FAIL $label\n";
        // Repeated misses of one field: report the first few only
        $shown = array_slice(array_values(array_unique($errors)), 0, 5);
        foreach ($shown as $e) echo "  $e\n";
        if (count($errors) > count($shown))
            echo '  ... '.(count($errors) - count($shown))." more\n";
        $GLOBALS['failures']++;
    }
}

/* PJSIP peer key: replay every PJSIP PeerStatus capture through the real
 * msg_PeerStatus() handler. */
class FixtureTestLog
{
    public $lines = array();
    function output($s) { $this->lines[] = $s; }
}
class FixtureTestAMI
{
    public $calls = array();
    // async<Action>($callback, $callbackParams, ...actionArgs)
    function __call($method, $args) { $this->calls[] = array($method, array_slice($args, 2)); }
}

function check_pjsip_peerstatus($repoRoot, $events)
{
    $dir = $repoRoot.'/setup/dialer_process/dialer/';
    foreach (array('AbstractProcess', 'TuberiaProcess', 'AMIEventProcess', 'ListaAgentes', 'Agente') as $c)
        require_once $dir.$c.'.class.php';

    $endpoints = array();
    foreach (isset($events['contactstatus']) ? $events['contactstatus'] : array() as $c) {
        if (isset($c[2]['EndpointName'])) $endpoints[$c[2]['EndpointName']] = TRUE;
    }
    $devices = array();
    foreach (isset($events['devicestatechange']) ? $events['devicestatechange'] : array() as $c) {
        if (isset($c[2]['Device'])) $devices[$c[2]['Device']] = TRUE;
    }

    $errors = array();
    $n = 0;
    $nLogoff = 0;
    foreach (isset($events['peerstatus']) ? $events['peerstatus'] : array() as $c) {
        list($file, $line, $packet) = $c;
        if (!isset($packet['ChannelType']) || $packet['ChannelType'] !== 'PJSIP') continue;
        $n++;
        $where = "$file:$line";
        if (!isset($packet['Peer'], $packet['PeerStatus'])) {
            $errors[] = "Peer/PeerStatus missing in $where";
            continue;
        }
        $peer = $packet['Peer'];
        if (!preg_match('#^PJSIP/([^/;@]+)$#', $peer, $m)) {
            $errors[] = "Peer '$peer' is not PJSIP/<endpoint> in $where";
            continue;
        }
        $endpoint = $m[1];
        if (!isset($endpoints[$endpoint]))
            $errors[] = "no ContactStatus with EndpointName $endpoint for $where";
        if (!isset($devices[$peer]))
            $errors[] = "no DeviceStateChange with Device $peer for $where";

        // The login extension the dialer stores: devices.dial = PJSIP/<user>
        $sExtension = 'PJSIP/'.$endpoint;
        $bLogoff = in_array($packet['PeerStatus'], array('Unregistered', 'Unreachable'), TRUE);
        if ($bLogoff) $nLogoff++;

        foreach (array('PJSIP', 'Agent') as $sType) {
            $log = new FixtureTestLog();
            $ami = new FixtureTestAMI();
            $lista = new ListaAgentes(NULL, $log);
            $a = $lista->nuevoAgente(1, ($sType == 'Agent') ? '9001' : $endpoint, 'Fixture', TRUE, $sType);
            $a->iniciarLoginAgente($sExtension);
            $a->asignarEstadoEnColas(array('default' => 1));

            $r = new ReflectionClass('AMIEventProcess');
            $proc = $r->newInstanceWithoutConstructor();
            foreach (array('_log' => $log, '_ami' => $ami, '_listaAgentes' => $lista) as $k => $v)
                $r->getProperty($k)->setValue($proc, $v);

            $params = $packet;
            $params['local_timestamp_received'] = microtime(TRUE);
            $proc->msg_PeerStatus('peerstatus', $params, 'fixture', 5038);

            $expected = ($sType == 'Agent')
                ? array('asyncHangup', array($sExtension))
                : array('asyncQueueRemove', array('default', $a->channel));
            $label = "$sType agent ".$a->channel." on $sExtension, PeerStatus ".$packet['PeerStatus']." ($where)";
            if ($bLogoff) {
                if ($ami->calls !== array($expected))
                    $errors[] = "$label: expected ".$expected[0].'('.implode(', ', $expected[1]).
                        '), got '.json_encode($ami->calls);
                if (count($log->lines) != 1 || strpos($log->lines[0], ' | EN: ') === FALSE)
                    $errors[] = "$label: expected one bilingual INFO line, got ".json_encode($log->lines);
            } elseif (count($ami->calls) > 0 || count($log->lines) > 0) {
                $errors[] = "$label: expected no logoff, got ".json_encode(array($ami->calls, $log->lines));
            }
        }
    }
    if ($n == 0) $errors[] = 'no PJSIP PeerStatus capture';
    if ($nLogoff == 0) $errors[] = 'no PJSIP PeerStatus Unreachable/Unregistered capture';

    $label = "PJSIP PeerStatus replay through msg_PeerStatus ($n captures, $nLogoff logoff; ".
        "Peer PJSIP/<endpoint> == agent extension key)";
    if (count($errors) == 0) {
        echo "PASS $label\n";
    } else {
        echo "FAIL $label\n";
        foreach (array_slice(array_values(array_unique($errors)), 0, 5) as $e) echo "  $e\n";
        $GLOBALS['failures']++;
    }
}
check_pjsip_peerstatus($repoRoot, $events);

foreach ($notCaptured as $evName => $why) {
    $n = isset($events[strtolower($evName)]) ? count($events[strtolower($evName)]) : 0;
    echo "SKIP $evName: not audited, $n captures - $why\n";
}

echo ($GLOBALS['failures'] == 0 ? 'PASS' : 'FAIL').' total failures: '.$GLOBALS['failures']."\n";
exit($GLOBALS['failures'] == 0 ? 0 : 1);
