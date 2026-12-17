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
 * Unit test of the client import of Call Center > Clientes
 * (modules/client/libs/paloSantoUploadFile.class.php), with a fake database.
 * Run with PHP 8.4:
 *
 *   php tests/client-import-test.php
 *
 * The screen shows the file format as
 *   "Teléfono","Cédula/RFC","Nombre","Apellido"
 * Checks:
 *   - A file without a header line imports every row (previous behavior).
 *   - A file that starts with that header line, in Spanish or in English,
 *     imports its rows: the columns are read by position (it used to fail with
 *     "Line 2 - Invalid Cedula/RFC").
 *   - An RFC with letters, such as MAHL800101AB1, is a valid identification.
 *   - An identification with spaces or symbols, or longer than the 15
 *     characters of contact.cedula_ruc, is rejected.
 *   - A fifth column is still rejected as an unsupported attribute.
 *   - The lookup and the update by identification compare cedula_ruc as text:
 *     paloDB binds a numeric string such as "1003" as an integer, and
 *     "cedula_ruc = 1003" makes MySQL convert every row to a number, which fails
 *     ("Truncated incorrect DECIMAL value") once an RFC with letters is stored.
 *   - index.php shows the import result as a success notice ($mb_type =
 *     'success'), not with the red error style of the theme.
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
$tmpDir = sys_get_temp_dir().'/cc_client_import_test_'.getmypid();
@mkdir($tmpDir.'/libs', 0700, TRUE);
file_put_contents($tmpDir.'/libs/paloSantoDB.class.php', "<?php\n");
register_shutdown_function(function () use ($tmpDir) {
    foreach (glob("$tmpDir/{,libs/}*", GLOB_BRACE) as $f) if (is_file($f)) @unlink($f);
    @rmdir($tmpDir.'/libs');
    @rmdir($tmpDir);
});
set_include_path($tmpDir.PATH_SEPARATOR.get_include_path());

class FakeContactDb
{
    public $errMsg = '';
    public $inserted = array();
    public $queries = array();
    public $existing = FALSE;   // getFirstRowQuery() finds the identification

    public function getFirstRowQuery($query, $asoc = FALSE, $param = array())
    {
        $this->queries[] = $query;
        return $this->existing ? array('id' => 1) : array();
    }

    public function genQuery($query, $param = array())
    {
        $this->queries[] = $query;
        if (stripos($query, 'INSERT INTO contact') === 0) $this->inserted[] = $param;
        return TRUE;
    }
}

require_once dirname(__DIR__).'/modules/client/libs/paloSantoUploadFile.class.php';

function importar($sContenido, &$db, &$sError, $bExiste = FALSE)
{
    global $tmpDir;
    $sArchivo = tempnam($tmpDir, 'csv');
    file_put_contents($sArchivo, $sContenido);
    $db = new FakeContactDb();
    $db->existing = $bExiste;
    $oCarga = new paloSantoUploadFile($db);
    $sEncoding = NULL;
    $r = $oCarga->addCampaignNumbersFromFile($sArchivo, $sEncoding);
    $sError = $oCarga->errMsg;
    @unlink($sArchivo);
    return $r;
}

$r = importar("5550001001,1001,Laura,Martínez\n5550001002,1002,Jorge,Ramírez\n", $db, $sError);
check('file without header imports every row', $r === TRUE && count($db->inserted) === 2, $sError);

foreach (array(
    'Spanish' => "\"Teléfono\",\"Cédula/RFC\",\"Nombre\",\"Apellido\"\n5550001003,1003,Sofía,Hernández\n",
    'English' => "\"Phone\",\"Identification Card\",\"Name\",\"Last Name\"\n5550001003,1003,Sofía,Hernández\n",
) as $sIdioma => $sCsv) {
    $r = importar($sCsv, $db, $sError);
    check("file with the $sIdioma header line imports its rows", $r === TRUE && count($db->inserted) === 1, $sError);
    check("file with the $sIdioma header line maps the columns by position",
        isset($db->inserted[0]) && in_array('1003', $db->inserted[0], TRUE) && in_array('Sofía', $db->inserted[0], TRUE)
            && in_array('Hernández', $db->inserted[0], TRUE) && in_array('5550001003', $db->inserted[0], TRUE),
        json_encode($db->inserted));
}

$r = importar("5550001004,MAHL800101AB1,Luis,Mendoza\n", $db, $sError);
check('an RFC with letters is a valid identification', $r === TRUE && count($db->inserted) === 1, $sError);

foreach (array('10 04', '1004-A', '1004;', '1234567890123456') as $sId) {
    $r = importar("5550001005,\"$sId\",Ana,Pérez\n", $db, $sError);
    check("identification \"$sId\" is rejected", $r === FALSE && strpos($sError, 'Invalid Cedula/RUC') !== FALSE, $sError);
}

$r = importar("5550001006,1006,Ana,Pérez,extra\n", $db, $sError);
check('a fifth column is rejected', $r === FALSE && strpos($sError, 'Unsupported attribute') !== FALSE, $sError);

$r = importar("5550001003,1003,Sofía,Hernández\n", $db, $sError, TRUE);
$aPorCedula = array_values(array_filter($db->queries, function ($q) { return stripos($q, 'cedula_ruc') !== FALSE && stripos($q, 'WHERE') !== FALSE; }));
check('an existing identification is updated', $r === TRUE && count($aPorCedula) === 2, json_encode($db->queries));
foreach ($aPorCedula as $q) {
    check('query compares cedula_ruc as text: '.preg_replace('/\s+/', ' ', $q),
        preg_match('/cedula_ruc\s*=\s*CAST\(\?\s+AS\s+CHAR\)/i', $q) === 1);
}

$sIndex = file_get_contents(dirname(__DIR__).'/modules/client/index.php');
$iRes = strpos($sIndex, "_tr('Result')");
check('the import result is shown as a success notice',
    $iRes !== FALSE && preg_match('/assign\(\s*"mb_type"\s*,\s*"success"\s*\)|assign\(\s*\'mb_type\'\s*,\s*\'success\'\s*\)/',
        substr($sIndex, max(0, $iRes - 200), 400)) === 1);

exit($GLOBALS['failures'] > 0 ? 1 : 0);
