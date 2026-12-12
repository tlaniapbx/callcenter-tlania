#!/usr/bin/env bash
# Tlania PBX
# Open Source IP Telephony and Unified Communications
# https://github.com/tlaniapbx
# Based on Issabel 5
#
# Copyright (C) 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
#
# SPDX-FileCopyrightText: 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
# SPDX-License-Identifier: GPL-2.0-or-later

# chan_sip availability test for AsteriskCompat::hasChanSip() and the ECCP
# getextensionstatus registration check (decision D5: SIP maps to PJSIP on
# Asterisk 21+, where chan_sip no longer exists). Runs anywhere PHP 8.4 is
# installed, no Asterisk or root needed:
#
#   cd /usr/src/callcenter-tlania && bash tests/asterisk-chan-sip-test.sh
#
# Checks:
#   1. hasChanSip() is TRUE for 18.20.0 and 20.x, FALSE for 21.0.0, 22.x and
#      24.0.0.
#   2. getextensionstatus for SIP/<ext>, run through the real ECCPConn method
#      with a fake AMI that records every Command():
#      - Asterisk 18.20.0, 20.x and an unknown version (no AsteriskCompat,
#        setAstConn() without a version array) issue the original
#        "sip show peer <ext>" query and never a pjsip one;
#      - Asterisk 21.0.0, 22.x and 24.0.0 issue "pjsip show endpoint <ext>"
#        and never "sip show"; a contact in Avail (or Reachable) answers
#        registered=yes, Unavail, NonQual, no contact and "Unable to find
#        object" answer registered=no. The canned outputs are the ones
#        Asterisk 24.0.0 printed on VM 211.
#      - IAX2/<ext> still issues "iax2 show peer <ext>" on Asterisk 24.
#   Any PHP notice, warning or deprecation is a failure.
# Exit code: 0 when every check passes, 1 otherwise.
set -uo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PHP=${PHP:-$(command -v php8.4 || command -v php)}
[ -n "$PHP" ] || { echo "php not found" >&2; exit 1; }

# shellcheck disable=SC2016  # PHP code, expanded by PHP
"$PHP" -d error_reporting=E_ALL -d display_errors=stderr -r '
$GLOBALS["failures"] = 0;
set_error_handler(function ($errno, $errstr, $errfile, $errline) {
    echo "  FAIL PHP error $errno: $errstr at $errfile:$errline\n";
    $GLOBALS["failures"]++;
    return TRUE;
});
$dir = $argv[1]."/setup/dialer_process/dialer";
set_include_path($dir.PATH_SEPARATOR.get_include_path());
require_once $dir."/AsteriskCompat.class.php";
require_once $dir."/ECCPConn.class.php";

function check($label, $expected, $actual)
{
    if ($expected === $actual) { echo "  ok   $label\n"; return; }
    echo "  FAIL $label: expected ".var_export($expected, TRUE).", got ".var_export($actual, TRUE)."\n";
    $GLOBALS["failures"]++;
}

// Fake AMI: records Command() strings, answers with canned CLI output.
class FakeAmi
{
    public $commands = array();
    public $outputs = array();
    function Command($s)
    {
        $this->commands[] = $s;
        if (isset($this->outputs[$s])) return array("Response" => "Success", "data" => $this->outputs[$s]);
        return array("Response" => "Error", "Message" => "Command output follows",
            "data" => "No such command \x27$s\x27 (type \x27core show help $s\x27 for other possible commands)\n");
    }
}

$hdr = " Endpoint:  <Endpoint/CID.....................................>  <State.....>  <Channels.>\n".
       "      Contact:  <Aor/ContactUri..........................> <Hash....> <Status> <RTT(ms)..>\n".
       "==========================================================================================\n\n";
$ep = function ($id, $state, $status) use ($hdr) {
    $s = $hdr." Endpoint:  $id                                                 $state    0 of inf\n".
         "        Aor:  $id                                               1\n";
    if (!is_null($status))
        $s .= "      Contact:  $id/sip:$id@127.0.0.1:5060               ed2c108abb $status         2.709\n";
    return $s." rewrite_contact                    : no\n";
};
$pjsipOut = array(
    "pjsip show endpoint 9902" => $ep("9902", "Not in use", "Avail"),
    "pjsip show endpoint 9905" => $ep("9905", "Not in use", "Reachable"),
    "pjsip show endpoint 9903" => $ep("9903", "Unavailable", "Unavail"),
    "pjsip show endpoint 9904" => $ep("9904", "Not in use", "NonQual"),
    "pjsip show endpoint 7101" => $ep("7101/7101", "Unavailable", NULL),
    "pjsip show endpoint 1234" => "Unable to find object 1234.\n\n",
    "sip show peer 9902"       => "\n  * Name       : 9902\n  Status       : OK (3 ms)\n",
    "sip show peer 9903"       => "\n  * Name       : 9903\n  Status       : UNREACHABLE\n",
    "iax2 show peer 9902"      => "\n  * Name       : 9902\n  Status       : OK (3 ms)\n",
);

$rc = new ReflectionClass("ECCPConn");
$m = $rc->getMethod("Request_eccpauth_getextensionstatus");
function extStatus($conn, $m, $ext)
{
    $r = $m->invoke($conn, new SimpleXMLElement("<getextensionstatus><extension>$ext</extension></getextensionstatus>"));
    return (string)$r->getextensionstatus_response->registered;
}
function newConn($rc, $outputs, $version)
{
    $ami = new FakeAmi();
    $ami->outputs = $outputs;
    $conn = $rc->newInstanceWithoutConstructor();
    $conn->setAstConn($ami, $version);
    return array($conn, $ami);
}

echo "1. AsteriskCompat::hasChanSip()\n";
foreach (array(
    "18.20.0" => array(array(18, 20, 0), TRUE),
    "20.10.0" => array(array(20, 10, 0), TRUE),
    "21.0.0"  => array(array(21, 0, 0), FALSE),
    "22.5.2"  => array(array(22, 5, 2), FALSE),
    "24.0.0"  => array(array(24, 0, 0), FALSE),
) as $label => $c) {
    $compat = new AsteriskCompat($c[0]);
    check("hasChanSip() on $label", $c[1], $compat->hasChanSip());
}

echo "2a. SIP/<ext> with chan_sip (Asterisk < 21) or unknown version: original query\n";
foreach (array("18.20.0" => array(18, 20, 0), "20.10.0" => array(20, 10, 0), "unknown (no compat)" => NULL) as $label => $v) {
    list($conn, $ami) = newConn($rc, $pjsipOut, $v);
    check("$label SIP/9902 registered", "yes", extStatus($conn, $m, "SIP/9902"));
    check("$label SIP/9903 registered", "no", extStatus($conn, $m, "SIP/9903"));
    check("$label commands issued", array("sip show peer 9902", "sip show peer 9903"), $ami->commands);
}

echo "2b. SIP/<ext> without chan_sip (Asterisk 21+): PJSIP endpoint query\n";
foreach (array("21.0.0" => array(21, 0, 0), "22.5.2" => array(22, 5, 2), "24.0.0" => array(24, 0, 0)) as $label => $v) {
    list($conn, $ami) = newConn($rc, $pjsipOut, $v);
    foreach (array("9902" => "yes", "9905" => "yes", "9903" => "no", "9904" => "no", "7101" => "no", "1234" => "no") as $ext => $want) {
        check("$label SIP/$ext registered", $want, extStatus($conn, $m, "SIP/$ext"));
    }
    check("$label PJSIP/9902 registered", "yes", extStatus($conn, $m, "PJSIP/9902"));
    $sip = array_filter($ami->commands, function ($s) { return strpos($s, "sip show") === 0; });
    check("$label no \"sip show\" command issued", array(), array_values($sip));
    check("$label first command", "pjsip show endpoint 9902", $ami->commands[0]);
    check("$label IAX2/9902 registered", "yes", extStatus($conn, $m, "IAX2/9902"));
    check("$label IAX2 command unchanged", "iax2 show peer 9902", end($ami->commands));
}

echo $GLOBALS["failures"] == 0 ? "PASS\n" : "FAIL: ".$GLOBALS["failures"]." failure(s)\n";
exit($GLOBALS["failures"] == 0 ? 0 : 1);
' "$REPO_ROOT"
