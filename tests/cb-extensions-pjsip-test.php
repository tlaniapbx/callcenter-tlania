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
 * Unit tests for modules/cb_extensions/libs/Agentes.class.php::getUnusedExtensions()
 * verifying PJSIP extension discovery from asterisk.devices alongside legacy
 * sip/iax tables and active callback agent filtering.
 *
 *   php tests/cb-extensions-pjsip-test.php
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

// Create an isolated temp stub for libs/paloSantoDB.class.php on include_path
if (!class_exists('AGI_AsteriskManager', FALSE)) {
    class AGI_AsteriskManager {}
}
$tmpStubDir = sys_get_temp_dir().'/cc_cb_ext_test_'.getmypid();
@mkdir($tmpStubDir.'/libs', 0700, TRUE);
file_put_contents($tmpStubDir.'/libs/paloSantoDB.class.php', "<?php\n");
register_shutdown_function(function () use ($tmpStubDir) {
    @unlink($tmpStubDir.'/libs/paloSantoDB.class.php');
    @rmdir($tmpStubDir.'/libs');
    @rmdir($tmpStubDir);
});
set_include_path($tmpStubDir.PATH_SEPARATOR.get_include_path());

class FakeAgentDb
{
    public $connStatus = FALSE;
    public $errMsg = '';
    private $_agents;

    public function __construct(array $agents) { $this->_agents = $agents; }

    public function fetchTable($query, $arr_asoc = FALSE, $param = array())
    {
        $out = array();
        foreach ($this->_agents as $a) {
            if ($a['estatus'] === 'A' && $a['type'] !== 'Agent') {
                $out[] = $a;
            }
        }
        return $out;
    }
}

class FakeFreePbxDb
{
    public $connStatus = FALSE;
    public $errMsg = '';
    private $_hasLegacy;
    private $_devices;
    private $_sip;
    private $_iax;

    public function __construct($hasLegacy, array $devices, array $sip = array(), array $iax = array())
    {
        $this->_hasLegacy = $hasLegacy;
        $this->_devices = $devices;
        $this->_sip = $sip;
        $this->_iax = $iax;
    }

    public function fetchTable($query, $arr_asoc = FALSE, $param = array())
    {
        $q = strtolower(preg_replace('/\s+/', ' ', trim($query)));
        $rows = array();

        if (strpos($q, 'from devices') !== FALSE) {
            foreach ($this->_devices as $d) {
                $tech = strtolower($d['tech']);
                if (in_array($tech, array('pjsip', 'sip', 'iax', 'iax2'), TRUE) && $d['dial'] !== '') {
                    $rows[$d['dial']] = array('data' => $d['dial']);
                }
            }
        }
        if (strpos($q, 'from sip') !== FALSE) {
            if (!$this->_hasLegacy) {
                $this->errMsg = "Table 'asterisk.sip' doesn't exist";
                return FALSE;
            }
            foreach ($this->_sip as $s) {
                if (strtolower($s['keyword']) === 'dial') {
                    $rows[$s['data']] = array('data' => $s['data']);
                }
            }
        }
        if (strpos($q, 'from iax') !== FALSE) {
            if (!$this->_hasLegacy) {
                $this->errMsg = "Table 'asterisk.iax' doesn't exist";
                return FALSE;
            }
            foreach ($this->_iax as $i) {
                if (strtolower($i['keyword']) === 'dial') {
                    $rows[$i['data']] = array('data' => $i['data']);
                }
            }
        }
        return array_values($rows);
    }
}

chdir(dirname(__DIR__));
require_once 'modules/cb_extensions/libs/Agentes.class.php';

function check($label, $expected, $actual)
{
    if ($expected === $actual) {
        echo "  ok   $label\n";
        return;
    }
    echo "  FAIL $label: expected ".var_export($expected, TRUE).', got '.var_export($actual, TRUE)."\n";
    $GLOBALS['failures']++;
}

echo "1. PJSIP extensions in devices with empty legacy sip/iax tables\n";
$agentDb1 = new FakeAgentDb(array(
    array('id' => 1, 'type' => 'PJSIP', 'number' => '7101', 'name' => 'A7101', 'password' => '1234', 'estatus' => 'A', 'eccp_password' => 'x'),
));
$fpbx1 = new FakeFreePbxDb(TRUE, array(
    array('id' => '7101', 'tech' => 'pjsip',  'dial' => 'PJSIP/7101'),
    array('id' => '7102', 'tech' => 'pjsip',  'dial' => 'PJSIP/7102'),
    array('id' => '9000', 'tech' => 'custom', 'dial' => 'Local/9000@custom'),
));
$o1 = new Agentes($agentDb1);
$res1 = $o1->getUnusedExtensions($fpbx1);
if (is_array($res1)) ksort($res1);
check('discovers PJSIP/7102 from devices, excludes active PJSIP/7101 and custom',
    array('PJSIP/7102' => 'PJSIP/7102'),
    $res1);

echo "2. Mixed devices + sip + iax, deduplicated, filters legacy SIP/7102 collision\n";
$agentDb2 = new FakeAgentDb(array(
    array('id' => 1, 'type' => 'SIP',   'number' => '7102', 'name' => 'Legacy SIP', 'password' => '1234', 'estatus' => 'A', 'eccp_password' => 'x'),
    array('id' => 2, 'type' => 'PJSIP', 'number' => '7103', 'name' => 'Inactive',   'password' => '1234', 'estatus' => 'I', 'eccp_password' => 'x'),
));
$fpbx2 = new FakeFreePbxDb(TRUE,
    array(
        array('id' => '7101', 'tech' => 'pjsip', 'dial' => 'PJSIP/7101'),
        array('id' => '7102', 'tech' => 'pjsip', 'dial' => 'PJSIP/7102'),
        array('id' => '7103', 'tech' => 'pjsip', 'dial' => 'PJSIP/7103'),
    ),
    array(
        array('id' => '7101', 'keyword' => 'dial', 'data' => 'PJSIP/7101'),
        array('id' => '3001', 'keyword' => 'Dial', 'data' => 'SIP/3001'),
    ),
    array(
        array('id' => '2001', 'keyword' => 'Dial', 'data' => 'IAX2/2001'),
    )
);
$o2 = new Agentes($agentDb2);
$res2 = $o2->getUnusedExtensions($fpbx2);
if (is_array($res2)) ksort($res2);
check('union of devices + sip + iax, excludes active number 7102, keeps inactive 7103',
    array(
        'IAX2/2001'  => 'IAX2/2001',
        'PJSIP/7101' => 'PJSIP/7101',
        'PJSIP/7103' => 'PJSIP/7103',
        'SIP/3001'   => 'SIP/3001',
    ),
    $res2);

echo "3. Future PBX schema without legacy sip/iax tables (devices only)\n";
$agentDb3 = new FakeAgentDb(array());
$fpbx3 = new FakeFreePbxDb(FALSE, array(
    array('id' => '7101', 'tech' => 'pjsip', 'dial' => 'PJSIP/7101'),
));
$o3 = new Agentes($agentDb3);
$res3 = $o3->getUnusedExtensions($fpbx3);
if (is_array($res3)) ksort($res3);
check('works when sip/iax tables are absent',
    array('PJSIP/7101' => 'PJSIP/7101'),
    $res3);

echo ($GLOBALS['failures'] == 0 ? 'PASS' : 'FAIL').' total failures: '.$GLOBALS['failures']."\n";
exit($GLOBALS['failures'] == 0 ? 0 : 1);
