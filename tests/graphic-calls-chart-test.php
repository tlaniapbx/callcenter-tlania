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
 * Unit tests for modules/graphic_calls Chart.js port (S5 / T4):
 *   php tests/graphic-calls-chart-test.php
 * No MySQL, MariaDB, or Tlania web framework required.
 */
error_reporting(E_ALL);
ini_set('display_errors', 'stderr');

$GLOBALS['failures'] = 0;
set_error_handler(function ($errno, $errstr, $errfile, $errline) {
    fwrite(STDERR, "FAIL: PHP error $errno: $errstr at $errfile:$errline\n");
    $GLOBALS['failures']++;
    return TRUE;
});

$GLOBALS['palo_graph_unavailable_calls'] = 0;
$GLOBALS['arrLang'] = array();

$tmpStubDir = sys_get_temp_dir().'/cc_graphic_calls_test_'.getmypid().'_'.mt_rand(1000, 9999);
@mkdir($tmpStubDir.'/libs', 0700, TRUE);
$stubs = array(
    'libs/paloSantoDB.class.php' => "<?php\n",
    'libs/paloSantoConfig.class.php' => "<?php\n",
    'libs/paloSantoGraphImage.lib.php' => "<?php\nif (!function_exists('paloGraphUnavailable')) { function paloGraphUnavailable() { \$GLOBALS['palo_graph_unavailable_calls']++; } }\n",
    'libs/misc.lib.php' => <<<'PHP'
<?php
if (!function_exists('construirURL')) {
    function construirURL($arrParams = array(), $arrExclude = array()) {
        $p = array();
        foreach ($arrParams as $k => $v) {
            if (!in_array($k, $arrExclude, TRUE) && !is_null($v))
                $p[] = urlencode((string)$k).'='.urlencode((string)$v);
        }
        return '?'.implode('&', $p);
    }
}
if (!function_exists('get_language')) { function get_language($r = '') { return 'en'; } }
PHP
    ,
    'libs/paloSantoForm.class.php' => <<<'PHP'
<?php
class paloForm {
    public function __construct(&$smarty, $elements) {}
    public function fetchForm($tpl, $title, $vals) { return '<div class="stub-filter"></div>'; }
}
PHP
    ,
    'libs/paloSantoGrid.class.php' => <<<'PHP'
<?php
class paloSantoGrid {
    public static $nullOnSpreadsheet = FALSE;
    public $filterHtml = '';
    public $nameFileExport = '';
    public function __construct(&$smarty) {}
    public function showFilter($html) { $this->filterHtml = $html; }
    public function enableExport() {}
    public function setNameFile_Export($s) { $this->nameFileExport = $s; }
    public function isExportAction() {
        return (isset($_GET['exportcsv']) && $_GET['exportcsv'] == 'yes')
            || (isset($_GET['exportspreadsheet']) && $_GET['exportspreadsheet'] == 'yes')
            || (isset($_GET['exportpdf']) && $_GET['exportpdf'] == 'yes');
    }
    public function fetchGridCSV($arrGrid, $arrData) {
        $lines = array(implode(',', array_map(function ($c) { return '"'.$c['name'].'"'; }, $arrGrid['columns'])));
        foreach ($arrData as $row) $lines[] = implode(',', array_map(function ($v) { return '"'.$v.'"'; }, $row));
        return implode("\n", $lines)."\n";
    }
    public function fetchGrid($arrGrid, $arrData, $arrLang = array()) {
        if (isset($_GET['exportspreadsheet']) && $_GET['exportspreadsheet'] == 'yes')
            return self::$nullOnSpreadsheet ? NULL : 'BIFF8_SPREADSHEET_STUB_DATA';
        if (isset($_GET['exportpdf']) && $_GET['exportpdf'] == 'yes') return '%PDF-1.4 STUB_PDF_DATA';
        $html = '<div class="stub-grid">'.$this->filterHtml.'<table>';
        foreach ($arrData as $row) {
            $html .= '<tr>';
            foreach ($row as $cell) $html .= '<td>'.htmlspecialchars((string)$cell, ENT_QUOTES, 'UTF-8').'</td>';
            $html .= '</tr>';
        }
        return $html.'</table></div>';
    }
}
PHP
);
foreach ($stubs as $rel => $code) file_put_contents($tmpStubDir.'/'.$rel, $code);
register_shutdown_function(function () use ($tmpStubDir, $stubs) {
    foreach (array_keys($stubs) as $rel) @unlink($tmpStubDir.'/'.$rel);
    @rmdir($tmpStubDir.'/libs');
    @rmdir($tmpStubDir);
});
set_include_path($tmpStubDir.PATH_SEPARATOR.get_include_path());

class FakeSmarty {
    public $vars = array();
    public function assign($k, $v = NULL) {
        if (is_array($k)) { foreach ($k as $a => $b) $this->vars[$a] = $b; } else { $this->vars[$k] = $v; }
    }
}

class FakeCallsDb {
    public $connStatus = TRUE;
    public $errMsg = '';
    public $queriesRun = 0;
    private $_in;
    private $_out;
    public function __construct(array $in = array(), array $out = array()) { $this->_in = $in; $this->_out = $out; }
    public function fetchTable($query, $arr_asoc = FALSE, $param = array()) {
        $this->queriesRun++;
        $q = preg_replace('/\s+/', ' ', trim($query));
        $src = (stripos($q, 'FROM calls c') !== FALSE) ? $this->_out : $this->_in;
        $f = 'T';
        if (stripos($q, "AND status = 'terminada'") !== FALSE || stripos($q, "AND status = 'Success'") !== FALSE) $f = 'E';
        elseif (stripos($q, "AND status = 'abandonada'") !== FALSE || stripos($q, "AND status = 'Abandoned'") !== FALSE) $f = 'A';
        elseif (stripos($q, "AND (status = 'NoAnswer'") !== FALSE) $f = 'N';
        return isset($src[$f]) ? $src[$f] : array();
    }
}

chdir(dirname(__DIR__));
require_once 'modules/graphic_calls/lang/en.lang';
$GLOBALS['arrLang'] = $arrLangModule;
require_once 'modules/graphic_calls/libs/paloSantoCallsHour.class.php';
require_once 'modules/graphic_calls/index.php';

function check($label, $expected, $actual) {
    if ($expected === $actual) { echo "  ok   $label\n"; return; }
    echo "  FAIL $label: expected ".var_export($expected, TRUE).', got '.var_export($actual, TRUE)."\n";
    $GLOBALS['failures']++;
}
function checkTrue($label, $cond) {
    if ($cond) { echo "  ok   $label\n"; return; }
    echo "  FAIL $label\n";
    $GLOBALS['failures']++;
}
function extractChartConfig($html) {
    return preg_match('/var\s+cfg\s*=\s*(\{.*?\});/s', $html, $m) ? json_decode($m[1], TRUE) : NULL;
}

echo "1. buildGraphicCallsChartHtml() structure, labels, numeric JSON & XSS safety\n";
checkTrue('buildGraphicCallsChartHtml helper exists', function_exists('buildGraphicCallsChartHtml'));
$expectedLabels = array();
for ($h = 0; $h < 24; $h++) $expectedLabels[] = sprintf('%02d:00', $h);

$html = buildGraphicCallsChartHtml(
    array(
        array('label' => 'All', 'role' => 'all', 'data' => array(0 => '2', 9 => '15', 23 => 4)),
        array('label' => 'Completed', 'role' => 'completed', 'data' => array(9 => '10', 23 => '3')),
        array('label' => 'Abandoned', 'role' => 'abandoned', 'data' => array(0 => '2', 9 => '5', 23 => '1')),
    ),
    array('title' => 'Graphic Calls per hour', 'queue' => 9812)
);
checkTrue('wraps canvas in <div class="chart-container">', strpos($html, '<div class="chart-container">') !== FALSE);
checkTrue('renders <canvas element', strpos($html, '<canvas') !== FALSE);
checkTrue('includes the local Chart.js of tlania-framework', strpos($html, '/libs/js/chart.js/chart.umd.min.js') !== FALSE);
checkTrue('does not load Chart.js from a CDN', strpos($html, 'cdn.jsdelivr.net') === FALSE);
checkTrue("guards Chart init with typeof Chart !== 'undefined'", strpos($html, "typeof Chart !== 'undefined'") !== FALSE);
checkTrue('uses Tlania --tl-* CSS tokens with fallbacks',
    strpos($html, '--tl-surface') !== FALSE && strpos($html, '--tl-outline') !== FALSE && strpos($html, '--tl-radius-lg') !== FALSE);

$cfg = extractChartConfig($html);
checkTrue('embeds valid JSON config payload', is_array($cfg));
check('24-hour labels 00:00..23:00', $expectedLabels, $cfg['labels']);
check('3 datasets present', 3, count($cfg['datasets']));
checkTrue('integer queue option formatted in title', strpos($cfg['title'], '9812') !== FALSE);

$expAll = array_fill(0, 24, 0); $expAll[0] = 2; $expAll[9] = 15; $expAll[23] = 4;
$expComp = array_fill(0, 24, 0); $expComp[9] = 10; $expComp[23] = 3;
$expAband = array_fill(0, 24, 0); $expAband[0] = 2; $expAband[9] = 5; $expAband[23] = 1;
check('All dataset exact integer values', $expAll, $cfg['datasets'][0]['data']);
check('Completed dataset exact integer values', $expComp, $cfg['datasets'][1]['data']);
check('Abandoned dataset exact integer values', $expAband, $cfg['datasets'][2]['data']);
$allInts = TRUE;
foreach ($cfg['datasets'] as $ds) foreach ($ds['data'] as $v) if (!is_int($v)) $allInts = FALSE;
checkTrue('every dataset value is strictly JSON integer', $allInts);

$xssQueue = '</script><script>alert("q")</script>&\'<>';
$xssTitle = '<img src=x onerror=alert(1)> & "Calls" </script>';
$xssLabel = '</script><svg onload=alert(2)>';
$xssHtml = buildGraphicCallsChartHtml(
    array(array('label' => $xssLabel, 'role' => 'all', 'data' => array(1 => 7))),
    array('title' => $xssTitle, 'queue' => $xssQueue)
);
checkTrue('no raw </script><script> injection in HTML', stripos($xssHtml, '</script><script>') === FALSE);
checkTrue('no raw <img onerror injection in HTML', stripos($xssHtml, '<img src=x') === FALSE);
checkTrue('no raw <svg onload injection in HTML', stripos($xssHtml, '<svg onload') === FALSE);
$xssCfg = extractChartConfig($xssHtml);
check('XSS dataset label round-trips via JSON', $xssLabel, $xssCfg['datasets'][0]['label']);
checkTrue('XSS queue preserved inside parsed JSON title', strpos($xssCfg['title'], $xssQueue) !== FALSE);

echo "2. filter-graphic-calls.tpl removes legacy JpGraph <img> and keeps filter inputs\n";
$tpl = file_get_contents('modules/graphic_calls/themes/default/filter-graphic-calls.tpl');
checkTrue('template has no legacy <img tag', stripos($tpl, '<img') === FALSE);
checkTrue('template has no action=graph_histogram reference', strpos($tpl, 'action=graph_histogram') === FALSE);
checkTrue('template preserves all filter inputs',
    strpos($tpl, '{$fecha_ini.INPUT}') !== FALSE && strpos($tpl, '{$fecha_fin.INPUT}') !== FALSE &&
    strpos($tpl, '{$tipo.INPUT}') !== FALSE && strpos($tpl, '{$estado.INPUT}') !== FALSE &&
    strpos($tpl, '{$queue.INPUT}') !== FALSE && strpos($tpl, 'submit_fecha') !== FALSE);

echo "3. listHistogram() normal HTML view, breakdown datasets & invalid param safety\n";
$fakeDb = new FakeCallsDb(
    array(
        'T' => array(
            array('queue' => '9812', 'hora' => '8', 'N' => '5'),
            array('queue' => '9812', 'hora' => '14', 'N' => '3'),
            array('queue' => '9813', 'hora' => '8', 'N' => '2'),
        ),
        'E' => array(
            array('queue' => '9812', 'hora' => '8', 'N' => '3'),
            array('queue' => '9812', 'hora' => '14', 'N' => '3'),
            array('queue' => '9813', 'hora' => '8', 'N' => '2'),
        ),
        'A' => array(array('queue' => '9812', 'hora' => '8', 'N' => '2')),
    ),
    array(
        'T' => array(array('queue' => '9900', 'hora' => '10', 'N' => '9')),
        'E' => array(array('queue' => '9900', 'hora' => '10', 'N' => '4')),
        'A' => array(array('queue' => '9900', 'hora' => '10', 'N' => '2')),
        'N' => array(array('queue' => '9900', 'hora' => '10', 'N' => '3')),
    )
);

$_GET = array();
$_POST = array('tipo' => 'E', 'estado' => 'T', 'queue' => '', 'fecha_ini' => '2026-12-12', 'fecha_fin' => '2026-12-12');
$outNormal = listHistogram($fakeDb, new FakeSmarty(), 'graphic_calls', 'modules/graphic_calls/themes/default');
checkTrue('normal view includes <div class="chart-container">', strpos($outNormal, '<div class="chart-container">') !== FALSE);
checkTrue('normal view includes <canvas and Chart.js guard',
    strpos($outNormal, '<canvas') !== FALSE && strpos($outNormal, "typeof Chart !== 'undefined'") !== FALSE);
checkTrue('normal view preserves histogram table data (08:00 row)', strpos($outNormal, '08:00') !== FALSE);
$posChart = strpos($outNormal, '<div class="chart-container">');
$posCanvas = strpos($outNormal, '<canvas');
$posTable = strpos($outNormal, '<table>');
$posRow08 = strpos($outNormal, '<td>08:00</td>');
checkTrue('normal view renders chart-container BEFORE histogram <table>',
    $posChart !== FALSE && $posTable !== FALSE && $posChart < $posTable);
checkTrue('normal view renders <canvas BEFORE hourly data row <td>08:00</td>',
    $posCanvas !== FALSE && $posRow08 !== FALSE && $posCanvas < $posRow08);
$cfgNormal = extractChartConfig($outNormal);
check('incoming All view has 3 datasets', 3, count($cfgNormal['datasets']));
check('incoming All hour 08 sum across queues = 7', 7, $cfgNormal['datasets'][0]['data'][8]);
check('incoming All hour 14 sum = 3', 3, $cfgNormal['datasets'][0]['data'][14]);
check('incoming Completed hour 08 sum = 5', 5, $cfgNormal['datasets'][1]['data'][8]);
check('incoming Abandoned hour 08 sum = 2', 2, $cfgNormal['datasets'][2]['data'][8]);

$_POST = array('tipo' => 'E', 'estado' => 'T', 'queue' => '9812', 'fecha_ini' => '2026-12-12', 'fecha_fin' => '2026-12-12');
$cfgQAll = extractChartConfig(listHistogram($fakeDb, new FakeSmarty(), 'graphic_calls', 'modules/graphic_calls/themes/default'));
check('queue 9812 All hour 08 = 5 (excludes 9813)', 5, $cfgQAll['datasets'][0]['data'][8]);
check('queue 9812 Completed hour 08 = 3 (excludes 9813)', 3, $cfgQAll['datasets'][1]['data'][8]);
check('queue 9812 Abandoned hour 08 = 2', 2, $cfgQAll['datasets'][2]['data'][8]);

$_POST = array('tipo' => 'E', 'estado' => 'A', 'queue' => '9812', 'fecha_ini' => '2026-12-12', 'fecha_fin' => '2026-12-12');
$cfgQ = extractChartConfig(listHistogram($fakeDb, new FakeSmarty(), 'graphic_calls', 'modules/graphic_calls/themes/default'));
check('single-status Abandoned view has 1 dataset', 1, count($cfgQ['datasets']));
check('Abandoned queue 9812 hour 08 = 2', 2, $cfgQ['datasets'][0]['data'][8]);
checkTrue('chart title includes selected queue 9812', strpos($cfgQ['title'], '9812') !== FALSE);

$_POST = array('tipo' => 'S', 'estado' => 'T', 'queue' => '', 'fecha_ini' => '2026-12-12', 'fecha_fin' => '2026-12-12');
$cfgOut = extractChartConfig(listHistogram($fakeDb, new FakeSmarty(), 'graphic_calls', 'modules/graphic_calls/themes/default'));
check('outgoing All view has 4 datasets', 4, count($cfgOut['datasets']));
check('outgoing All/Completed/Abandoned/NoAnswer hour 10', array(9, 4, 2, 3), array(
    $cfgOut['datasets'][0]['data'][10], $cfgOut['datasets'][1]['data'][10],
    $cfgOut['datasets'][2]['data'][10], $cfgOut['datasets'][3]['data'][10],
));

$_POST = array('tipo' => 'E', 'estado' => 'T', 'fecha_ini' => '2026-12-12', 'fecha_fin' => '2026-12-12');
$cfgEmpty = extractChartConfig(listHistogram(new FakeCallsDb(), new FakeSmarty(), 'graphic_calls', 'modules/graphic_calls/themes/default'));
check('empty DB All dataset is 24 zeros', array_fill(0, 24, 0), $cfgEmpty['datasets'][0]['data']);

$_GET = array('tipo' => array('E'), 'estado' => array('T'), 'queue' => array('9812'), 'fecha_ini' => array('bad'), 'fecha_fin' => 'not-a-valid-date');
$_POST = array();
$outBad = listHistogram($fakeDb, new FakeSmarty(), 'graphic_calls', 'modules/graphic_calls/themes/default');
checkTrue('malformed/array params render cleanly without PHP errors', strpos($outBad, '<div class="chart-container">') !== FALSE);

echo "4. T12 export safety: CSV, spreadsheet, and PDF exclude <canvas and <script\n";
foreach (array('exportcsv' => 'CSV', 'exportspreadsheet' => 'spreadsheet', 'exportpdf' => 'PDF') as $param => $label) {
    $_GET = array($param => 'yes', 'tipo' => 'E', 'estado' => 'T', 'fecha_ini' => '2026-12-12', 'fecha_fin' => '2026-12-12');
    $_POST = array();
    $qBefore = $fakeDb->queriesRun;
    $outExp = listHistogram($fakeDb, new FakeSmarty(), 'graphic_calls', 'modules/graphic_calls/themes/default');
    checkTrue("$label export non-empty and free of chart HTML/script/canvas/style",
        is_string($outExp) && strlen($outExp) > 0 &&
        stripos($outExp, '<canvas') === FALSE && stripos($outExp, '<script') === FALSE &&
        stripos($outExp, '<style') === FALSE && stripos($outExp, 'chart-container') === FALSE);
    check("$label export runs only 1 primary query", 1, $fakeDb->queriesRun - $qBefore);
}
paloSantoGrid::$nullOnSpreadsheet = TRUE;
$_GET = array('exportspreadsheet' => 'yes', 'tipo' => 'E', 'estado' => 'T', 'fecha_ini' => '2026-12-12', 'fecha_fin' => '2026-12-12');
$_POST = array();
$outNullXls = listHistogram($fakeDb, new FakeSmarty(), 'graphic_calls', 'modules/graphic_calls/themes/default');
paloSantoGrid::$nullOnSpreadsheet = FALSE;
check('spreadsheet export returning NULL yields empty string without chart HTML', '', $outNullXls);

echo "5. PRESERVE: graphHistogram() fallback when JpGraph Graph class is absent\n";
$_GET = array('action' => 'graph_histogram', 'tipo' => 'E', 'fecha_ini' => '2026-12-12', 'fecha_fin' => '2026-12-12', 'queue' => '');
$_POST = array();
$GLOBALS['palo_graph_unavailable_calls'] = 0;
check('graphHistogram() returns empty string when Graph missing', '', graphHistogram($fakeDb, new FakeSmarty(), 'graphic_calls', 'modules/graphic_calls/themes/default'));
check('graphHistogram() invokes paloGraphUnavailable() once', 1, $GLOBALS['palo_graph_unavailable_calls']);

echo ($GLOBALS['failures'] == 0 ? 'PASS' : 'FAIL').' total failures: '.$GLOBALS['failures']."\n";
exit($GLOBALS['failures'] == 0 ? 0 : 1);
