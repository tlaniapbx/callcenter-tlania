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
 * Unit test of the form list of an incoming campaign
 * (modules/campaign_in/libs/paloSantoIncomingCampaign.class.php), with a fake
 * database. Run with PHP 8.4:
 *
 *   php tests/incoming-campaign-forms-test.php
 *
 * The campaign form sends the chosen forms as a comma list; with no form chosen
 * it sends "", which explode() turns into array(""). Checks:
 *   - addCampaignForm() with no form ("" or array("")) fails with "No forms
 *     selected" and runs no INSERT (it used to insert id_form = '' and show a
 *     raw SQLSTATE error).
 *   - updateCampaignForm() with no form fails the same way, before deleting
 *     the forms the campaign already has.
 *   - Empty entries are ignored: array("2", "") inserts only form 2.
 * Exit code 0 when every check passes, 1 otherwise.
 */
$GLOBALS['failures'] = 0;
function check($sNombre, $bOk, $sDetalle = '')
{
    echo ($bOk ? 'PASS: ' : 'FAIL: ').$sNombre.(!$bOk && $sDetalle !== '' ? " ($sDetalle)" : '')."\n";
    if (!$bOk) $GLOBALS['failures']++;
}
function _tr($s) { return $s; }

// Isolated stub for libs/paloSantoDB.class.php on include_path
$tmpStubDir = sys_get_temp_dir().'/cc_in_forms_test_'.getmypid();
@mkdir($tmpStubDir.'/libs', 0700, TRUE);
file_put_contents($tmpStubDir.'/libs/paloSantoDB.class.php', "<?php\n");
register_shutdown_function(function () use ($tmpStubDir) {
    @unlink($tmpStubDir.'/libs/paloSantoDB.class.php');
    @rmdir($tmpStubDir.'/libs');
    @rmdir($tmpStubDir);
});
set_include_path($tmpStubDir.PATH_SEPARATOR.get_include_path());

class FakeFormDb
{
    public $errMsg = '';
    public $queries = array();

    public function genQuery($query, $param = array())
    {
        $this->queries[] = array(trim(strtok($query, ' ')), $param);
        return TRUE;
    }
}

require_once dirname(__DIR__).'/modules/campaign_in/libs/paloSantoIncomingCampaign.class.php';

foreach (array('""' => array(''), 'empty array' => array()) as $sCaso => $aForms) {
    $db = new FakeFormDb();
    $oCamp = new paloSantoIncomingCampaign($db);
    $r = $oCamp->addCampaignForm(7, $aForms);
    check("addCampaignForm with no form ($sCaso) fails", $r === FALSE);
    check("addCampaignForm with no form ($sCaso) says No forms selected", $oCamp->errMsg === 'No forms selected', $oCamp->errMsg);
    check("addCampaignForm with no form ($sCaso) runs no query", count($db->queries) === 0, json_encode($db->queries));
}

$db = new FakeFormDb();
$oCamp = new paloSantoIncomingCampaign($db);
$r = $oCamp->updateCampaignForm(7, array(''));
check('updateCampaignForm with no form fails', $r === FALSE);
check('updateCampaignForm with no form keeps the current forms (no DELETE)', count($db->queries) === 0, json_encode($db->queries));

$db = new FakeFormDb();
$oCamp = new paloSantoIncomingCampaign($db);
$r = $oCamp->addCampaignForm(7, array('2', ''));
check('addCampaignForm ignores empty entries', $r === TRUE && count($db->queries) === 1 && $db->queries[0][1] === array(7, '2'),
    json_encode($db->queries));

exit($GLOBALS['failures'] > 0 ? 1 : 0);
