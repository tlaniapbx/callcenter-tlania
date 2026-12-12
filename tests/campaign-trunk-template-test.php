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
 * Unit tests for CampaignProcess::_construirPlantillaMarcado() and
 * _leerPropiedadesTrunk() covering Asterisk 24 SIP->PJSIP trunk remapping,
 * PJSIP trunks, DAHDI direct-channel fallback, and Asterisk <= 20 preservation.
 *
 *   php tests/campaign-trunk-template-test.php
 *
 * No MySQL, SQLite, or Asterisk required.
 */
error_reporting(E_ALL);
ini_set('display_errors', 'stderr');

$GLOBALS['failures'] = 0;
set_error_handler(function ($errno, $errstr, $errfile, $errline) {
    fwrite(STDERR, "FAIL: PHP error $errno: $errstr at $errfile:$errline\n");
    $GLOBALS['failures']++;
    return TRUE;
});

$dir = dirname(__DIR__).'/setup/dialer_process/dialer';
require_once $dir.'/AsteriskCompat.class.php';
require_once $dir.'/AbstractProcess.class.php';
require_once $dir.'/TuberiaProcess.class.php';
require_once $dir.'/PBXConfig.class.php';
require_once $dir.'/CampaignProcess.class.php';

class NullLog
{
    public $lines = array();
    public function output($s) { $this->lines[] = $s; }
}

class FakeTrunksStmt
{
    private $_rows;
    private $_result = FALSE;

    public function __construct(array $rows) { $this->_rows = $rows; }

    public function execute($params = array())
    {
        $this->_result = FALSE;
        $tech = isset($params[0]) ? $params[0] : '';
        $cid  = isset($params[1]) ? $params[1] : '';
        foreach ($this->_rows as $r) {
            if ($r['tech'] === $tech && $r['channelid'] === $cid) {
                $this->_result = array(
                    'CID'    => $r['outcid'],
                    'PREFIX' => $r['dialoutprefix'],
                );
                break;
            }
        }
        return TRUE;
    }

    public function fetch($mode = PDO::FETCH_ASSOC)
    {
        $r = $this->_result;
        $this->_result = FALSE;
        return $r;
    }

    public function closeCursor() { return TRUE; }
}

class FakeTrunksDb
{
    private $_rows;
    public function __construct(array $rows) { $this->_rows = $rows; }
    public function prepare($sql) { return new FakeTrunksStmt($this->_rows); }
}

class TestableCampaignProcess extends CampaignProcess
{
    public $testDb = NULL;
    public $testLog = NULL;

    public function __construct($version, $db)
    {
        $this->testDb = $db;
        $this->testLog = new NullLog();
        $ref = new ReflectionClass('CampaignProcess');
        foreach (array(
            '_log'               => $this->testLog,
            '_asteriskVersion'   => $version,
            '_compat'            => new AsteriskCompat($version),
            '_existeTrunksFPBX'  => TRUE,
            '_plantillasMarcado' => array(),
        ) as $prop => $val) {
            $p = $ref->getProperty($prop);
            if (PHP_VERSION_ID < 80100) $p->setAccessible(TRUE);
            $p->setValue($this, $val);
        }
    }

    protected function _abrirConexionFreePBX()
    {
        return $this->testDb;
    }

    public function buildTemplate($sTrunk)
    {
        $m = new ReflectionMethod('CampaignProcess', '_construirPlantillaMarcado');
        if (PHP_VERSION_ID < 80100) $m->setAccessible(TRUE);
        return $m->invoke($this, $sTrunk);
    }

    public function primeTrunkCache($sTrunk, array $props)
    {
        $p = new ReflectionProperty('CampaignProcess', '_plantillasMarcado');
        if (PHP_VERSION_ID < 80100) $p->setAccessible(TRUE);
        $cache = $p->getValue($this);
        $cache[$sTrunk] = array('TIMESTAMP' => time(), 'PROPIEDADES' => $props);
        $p->setValue($this, $cache);
    }
}

$trunksDb = new FakeTrunksDb(array(
    array('tech' => 'pjsip', 'channelid' => 'netelip',     'outcid' => '5551234', 'dialoutprefix' => '9'),
    array('tech' => 'sip',   'channelid' => 'legacy_only', 'outcid' => '',        'dialoutprefix' => '0'),
    array('tech' => 'dahdi', 'channelid' => 'g0',          'outcid' => '5559999', 'dialoutprefix' => '9'),
    array('tech' => 'iax2',  'channelid' => 'office_iax',  'outcid' => '5550001', 'dialoutprefix' => ''),
));

function check($label, $expected, $actual)
{
    if ($expected === $actual) {
        echo "  ok   $label\n";
        return;
    }
    echo "  FAIL $label: expected ".var_export($expected, TRUE).', got '.var_export($actual, TRUE)."\n";
    $GLOBALS['failures']++;
}

echo "1. Asterisk 24 (no chan_sip)\n";
$cp24 = new TestableCampaignProcess(array(24, 0, 0), $trunksDb);
check('NULL trunk -> Local/from-internal',
    array('TRUNK' => 'Local/$OUTNUM$@from-internal'),
    $cp24->buildTemplate(NULL));
check('Custom $OUTNUM$ PJSIP trunk -> verbatim',
    array('TRUNK' => 'PJSIP/$OUTNUM$@netelip-prueba'),
    $cp24->buildTemplate('PJSIP/$OUTNUM$@netelip-prueba'));
check('PJSIP/netelip -> PJSIP/9$OUTNUM$@netelip + CID',
    array('TRUNK' => 'PJSIP/9$OUTNUM$@netelip', 'CID' => '5551234'),
    $cp24->buildTemplate('PJSIP/netelip'));
check('Legacy SIP/netelip (migrated pjsip row) -> PJSIP/9$OUTNUM$@netelip + CID',
    array('TRUNK' => 'PJSIP/9$OUTNUM$@netelip', 'CID' => '5551234'),
    $cp24->buildTemplate('SIP/netelip'));
check('Legacy SIP/legacy_only (sip row fallback) -> PJSIP/0$OUTNUM$@legacy_only',
    array('TRUNK' => 'PJSIP/0$OUTNUM$@legacy_only'),
    $cp24->buildTemplate('SIP/legacy_only'));
check('DAHDI/g0 (in trunks) -> DAHDI/g0/9$OUTNUM$ + CID',
    array('TRUNK' => 'DAHDI/g0/9$OUTNUM$', 'CID' => '5559999'),
    $cp24->buildTemplate('DAHDI/g0'));
check('DAHDI/3 (direct channel not in trunks) -> DAHDI/3/$OUTNUM$',
    array('TRUNK' => 'DAHDI/3/$OUTNUM$'),
    $cp24->buildTemplate('DAHDI/3'));
check('IAX2/office_iax -> IAX2/office_iax/$OUTNUM$ + CID',
    array('TRUNK' => 'IAX2/office_iax/$OUTNUM$', 'CID' => '5550001'),
    $cp24->buildTemplate('IAX2/office_iax'));
check('Unknown PJSIP/nonexistent -> NULL',
    NULL,
    $cp24->buildTemplate('PJSIP/nonexistent'));
check('Unknown FOO/bar -> NULL',
    NULL,
    $cp24->buildTemplate('FOO/bar'));

echo "2. Asterisk 20 (chan_sip present)\n";
$cp20 = new TestableCampaignProcess(array(20, 5, 0), $trunksDb);
check('Ast20 SIP/legacy_only stays SIP/legacy_only/0$OUTNUM$',
    array('TRUNK' => 'SIP/legacy_only/0$OUTNUM$'),
    $cp20->buildTemplate('SIP/legacy_only'));
check('Ast20 PJSIP/netelip -> PJSIP/9$OUTNUM$@netelip + CID',
    array('TRUNK' => 'PJSIP/9$OUTNUM$@netelip', 'CID' => '5551234'),
    $cp20->buildTemplate('PJSIP/netelip'));

echo "3. Cached trunk remap check (direct _construirPlantillaMarcado)\n";
$cp24c = new TestableCampaignProcess(array(24, 0, 0), $trunksDb);
$cp24c->primeTrunkCache('SIP/cached_ep', array('PREFIX' => '8', 'CID' => '1234'));
check('Ast24 cached SIP/cached_ep -> PJSIP/8$OUTNUM$@cached_ep + CID',
    array('TRUNK' => 'PJSIP/8$OUTNUM$@cached_ep', 'CID' => '1234'),
    $cp24c->buildTemplate('SIP/cached_ep'));
$cp24c->buildTemplate('SIP/cached_ep');
$remapLogs = array_filter($cp24c->testLog->lines, function ($l) {
    return strpos($l, 'mapped to PJSIP on Asterisk 21+') !== FALSE;
});
check('Ast24 SIP->PJSIP remap INFO logged once per trunk', 1, count($remapLogs));

echo ($GLOBALS['failures'] == 0 ? 'PASS' : 'FAIL').' total failures: '.$GLOBALS['failures']."\n";
exit($GLOBALS['failures'] == 0 ? 0 : 1);
