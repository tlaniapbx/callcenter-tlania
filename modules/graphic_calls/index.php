<?php
/*
 * Tlania PBX
 * Open Source IP Telephony and Unified Communications
 * https://github.com/tlaniapbx
 * Based on Issabel 5
 *
 * Modifications Copyright (C) 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 * Modified for Tlania: first modification 2026-12-11, last modification 2026-12-17.
 *
 * SPDX-FileCopyrightText: Copyright (c) 2006 Palosanto Solutions S. A.
 * SPDX-FileCopyrightText: The Initial Developer of the Original Code is PaloSanto Solutions
 * SPDX-FileCopyrightText: 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 * SPDX-License-Identifier: GPL-2.0-only
 */

/* vim: set expandtab tabstop=4 softtabstop=4 shiftwidth=4:
  Codificación: UTF-8
  +----------------------------------------------------------------------+
  | Issabel version 0.5                                                  |
  | http://www.issabel.org                                               |
  +----------------------------------------------------------------------+
  | Copyright (c) 2006 Palosanto Solutions S. A.                         |
  +----------------------------------------------------------------------+
  | The contents of this file are subject to the General Public License  |
  | (GPL) Version 2 (the "License"); you may not use this file except in |
  | compliance with the License. You may obtain a copy of the License at |
  | http://www.opensource.org/licenses/gpl-license.php                   |
  |                                                                      |
  | Software distributed under the License is distributed on an "AS IS"  |
  | basis, WITHOUT WARRANTY OF ANY KIND, either express or implied. See  |
  | the License for the specific language governing rights and           |
  | limitations under the License.                                       |
  +----------------------------------------------------------------------+
  | The Initial Developer of the Original Code is PaloSanto Solutions    |
  +----------------------------------------------------------------------+
  $Id: new_campaign.php $ */

require_once "libs/paloSantoForm.class.php";
require_once "libs/misc.lib.php";
require_once "libs/paloSantoConfig.class.php";
require_once "libs/paloSantoGrid.class.php";
require_once "modules/agent_console/libs/issabel2.lib.php";

if (!function_exists('_tr')) {
    function _tr($s)
    {
        global $arrLang;
        return isset($arrLang[$s]) ? $arrLang[$s] : $s;
    }
}
if (!function_exists('load_language_module')) {
    function load_language_module($module_id, $ruta_base='')
    {
        $lang = get_language($ruta_base);
        include_once $ruta_base."modules/$module_id/lang/en.lang";
        $lang_file_module = $ruta_base."modules/$module_id/lang/$lang.lang";
        if ($lang != 'en' && file_exists("$lang_file_module")) {
            $arrLangEN = $arrLangModule;
            include_once "$lang_file_module";
            $arrLangModule = array_merge($arrLangEN, $arrLangModule);
        }

        global $arrLang;
        global $arrLangModule;
        $arrLang = array_merge($arrLang,$arrLangModule);
    }
}
function _moduleContent(&$smarty, $module_name)
{
    require_once "modules/$module_name/libs/paloSantoCallsHour.class.php";

    #incluir el archivo de idioma de acuerdo al que este seleccionado
    #si el archivo de idioma no existe incluir el idioma por defecto
    $lang=get_language();
    $script_dir=dirname($_SERVER['SCRIPT_FILENAME']);

    load_language_module($module_name);

    //include module files
    include_once "modules/$module_name/configs/default.conf.php";
    global $arrConf;

    // Se fusiona la configuración del módulo con la configuración global
    $arrConf = array_merge($arrConf, $arrConfModule);

    //folder path for custom templates
    $base_dir = dirname($_SERVER['SCRIPT_FILENAME']);
    $templates_dir = (isset($arrConf['templates_dir']))?$arrConf['templates_dir']:'themes';
    $local_templates_dir = "$base_dir/modules/$module_name/".$templates_dir.'/'.$arrConf['theme'];

    // Conexión a la base de datos CallCenter
    // EN: CallCenter database connection
    $pDB = new paloDB($arrConf['cadena_dsn']);

    // Mostrar pantalla correspondiente
    // EN: Show corresponding screen
    $contenidoModulo = '';
    $sAction = 'list_campaign';
    if (isset($_GET['action']) && is_string($_GET['action'])) $sAction = $_GET['action'];
    switch ($sAction) {
    case 'graph_histogram':
        $contenidoModulo = graphHistogram($pDB, $smarty, $module_name, $local_templates_dir);
        break;
    case 'list_histogram':
    default:
        $contenidoModulo = listHistogram($pDB, $smarty, $module_name, $local_templates_dir);
        break;
    }

    return $contenidoModulo;
}

function sumar($a, $b) { return $a + $b; }

function listHistogram($pDB, $smarty, $module_name, $local_templates_dir)
{
    global $arrLang;

    // Tipo de llamada
    $comboTipos = array(
        "E" => _tr("Ingoing"),
        "S" => _tr("Outgoing")
    );
    $sTipoLlamada = 'E';
    if (isset($_GET['tipo']) && is_string($_GET['tipo'])) $sTipoLlamada = $_GET['tipo'];
    if (isset($_POST['tipo']) && is_string($_POST['tipo'])) $sTipoLlamada = $_POST['tipo'];
    if (!in_array($sTipoLlamada, array_keys($comboTipos))) $sTipoLlamada = 'E';
    $_POST['tipo'] = $sTipoLlamada; // Para llenar el formulario
    $smarty->assign('TIPO', $_POST['tipo']);

    // Estado de la llamada
    $comboEstados = array(
        'T' =>  _tr('All'),
        'E' =>  _tr('Completed'),
        'A' =>  _tr('Abandoned'),
    );
    if ($sTipoLlamada == 'S') $comboEstados['N'] = _tr('No answer/Short call');
    $sEstadoLlamada = 'T';
    if (isset($_GET['estado']) && is_string($_GET['estado'])) $sEstadoLlamada = $_GET['estado'];
    if (isset($_POST['estado']) && is_string($_POST['estado'])) $sEstadoLlamada = $_POST['estado'];
    if (!in_array($sEstadoLlamada, array_keys($comboEstados))) $sEstadoLlamada = 'E';
    $_POST['estado'] = $sEstadoLlamada; // Para llenar el formulario
    $smarty->assign('ESTADO', $_POST['estado']);

    // Rango de fechas
    $sFechaInicial = $sFechaFinal = date('Y-m-d');
    foreach (array('fecha_ini' => &$sFechaInicial, 'fecha_fin' => &$sFechaFinal) as $k => &$sTarget) {
        foreach (array($_GET, $_POST) as $src) {
            if (isset($src[$k]) && is_string($src[$k])) {
                $ts = strtotime($src[$k]);
                if ($ts !== FALSE) $sTarget = date('Y-m-d', $ts);
            }
        }
    }
    unset($sTarget);
    $_POST['fecha_ini'] = date('d M Y', strtotime($sFechaInicial));
    $_POST['fecha_fin'] = date('d M Y', strtotime($sFechaFinal));
    $smarty->assign('FECHA_INI', $sFechaInicial);
    $smarty->assign('FECHA_FIN', $sFechaFinal);

    // Recuperar la lista de llamadas
    $oCalls = new paloSantoCallsHour($pDB);
    $arrCalls = $oCalls->getCalls($sTipoLlamada, $sEstadoLlamada, $sFechaInicial, $sFechaFinal);

    if (!is_array($arrCalls)) {
        $smarty->assign("mb_title", _tr("Validation Error"));
        $smarty->assign("mb_message", $oCalls->errMsg);
        $arrCalls = array();
    }

    // Lista de colas a elegir para gráfico. Sólo se elige de las colas devueltas
    // por la lista de datos.
    $listaColas = array_keys($arrCalls);
    $comboColas = array(
        ''  =>  _tr('All'),
    );
    if (count($listaColas) > 0)
        $comboColas += array_combine($listaColas, $listaColas);
    $sColaElegida = NULL;
    if (isset($_GET['queue']) && is_string($_GET['queue'])) $sColaElegida = $_GET['queue'];
    if (isset($_POST['queue']) && is_string($_POST['queue'])) $sColaElegida = $_POST['queue'];
    if (!in_array($sColaElegida, $listaColas)) $sColaElegida = '';
    $_POST['queue'] = $sColaElegida; // Para llenar el formulario
    $smarty->assign('QUEUE', $_POST['queue']);

    $url = construirURL(array(
        'menu'      =>  $module_name,
        'tipo'      =>  $sTipoLlamada,
        'estado'    =>  $sEstadoLlamada,
        'queue'     =>  $sColaElegida,
        'fecha_ini' =>  $sFechaInicial,
        'fecha_fin' =>  $sFechaFinal,
    ), array('nav', 'start'));
    $smarty->assign('url', $url);

    // Construir el arreglo como debe mostrarse en la tabla desglose
    $arrData = array();
    for ($i = 0; $i < 24; $i++) {
        $arrData[$i] = array(sprintf('%02d:00', $i));
    }
    $arrData[24] = array(_tr('Total Calls'));
    $arrCols = array(
        0   =>  array('name' => _tr('Hour')),
    );
    $arrTodos = array_fill(0, 24, 0);
    foreach ($arrCalls as $sQueue => $hist)
    if (empty($sColaElegida) || $sColaElegida == $sQueue){
        $arrCols[] = array('name' => $sQueue);
        $iTotalCola = 0;
        foreach ($hist as $i => $iNumCalls) {
            $iNumCalls = (int)$iNumCalls;
            $arrData[$i][] = $iNumCalls;
            $arrTodos[$i] += $iNumCalls;
            $iTotalCola += $iNumCalls;
        }
        $arrData[24][] = $iTotalCola;
    }
    $arrCols[] = array('name' => _tr('All'));
    $iTotalCola = 0;
    foreach ($arrTodos as $i => $iNumCalls) {
        $arrData[$i][] = $iNumCalls;
        $iTotalCola += $iNumCalls;
    }
    $arrData[24][] = $iTotalCola;

    $smarty->assign('MODULE_NAME', $module_name);
    $smarty->assign('LABEL_FIND', _tr('Find'));
    $formFilter = getFormFilter($comboTipos, $comboEstados, $comboColas);
    $oForm = new paloForm($smarty, $formFilter);

    //Llenamos las cabeceras
    $arrGrid = array("title"    => _tr("Graphic Calls per hour"),
        "url"      => $url,
        "icon"     => "images/list.png",
        "width"    => "99%",
        "start"    => 0,
        "end"      => 0,
        "total"    => 0,
        "columns"  => $arrCols);
    $oGrid = new paloSantoGrid($smarty);
    $oGrid->showFilter(
        $oForm->fetchForm(
            "$local_templates_dir/filter-graphic-calls.tpl",
            "",
            $_POST)
    );
    $oGrid->enableExport();
    // Sin nombre, la grilla descarga «Report-<fecha>». (Tlania PBX)
    $oGrid->setNameFile_Export(_tr('Graphic Calls per hour'));
    if (isset($_GET['exportcsv']) && $_GET['exportcsv'] == 'yes') {
        $fechaActual = date("Y-m-d");
        if (!headers_sent()) {
            header("Cache-Control: private");
            header("Pragma: cache");
            header('Content-Type: text/csv; charset=UTF-8; header=present');
            $title = "\"calls-per-hour-".$fechaActual.".csv\"";
            header("Content-disposition: attachment; filename={$title}");
        }
        return $oGrid->fetchGridCSV($arrGrid, $arrData);
    } else {
        $bExportando = (
            (isset($_GET['exportcsv']) && $_GET['exportcsv'] == 'yes') ||
            (isset($_GET['exportspreadsheet']) && $_GET['exportspreadsheet'] == 'yes') ||
            (isset($_GET['exportpdf']) && $_GET['exportpdf'] == 'yes') ||
            (method_exists($oGrid, 'isExportAction') && $oGrid->isExportAction())
        );
        $sContenido = $oGrid->fetchGrid($arrGrid, $arrData, $arrLang);
        if ($bExportando) {
            return is_null($sContenido) ? '' : $sContenido;
        }
        $sContenido = (string)$sContenido;
        if (strpos($sContenido, '<form') === FALSE)
            $sContenido = "<form  method=\"POST\" style=\"margin-bottom:0;\" action=\"$url\">$sContenido</form>";
        $arrDatasets = buildGraphicCallsDatasets(
            $oCalls,
            $sTipoLlamada,
            $sEstadoLlamada,
            $sFechaInicial,
            $sFechaFinal,
            $sColaElegida,
            $arrTodos,
            $comboEstados
        );
        $sChartHtml = buildGraphicCallsChartHtml($arrDatasets, array(
            'title'       => _tr('Graphic Calls per hour'),
            'queue'       => $sColaElegida,
            'queue_label' => _tr('Cola'),
            'x_label'     => _tr('Hour'),
            'y_label'     => _tr('Calls'),
        ));
        $sContenido = $sChartHtml . $sContenido;
        return $sContenido;
    }
}

/**
 * Sum a queue-keyed 24-hour histogram returned by paloSantoCallsHour::getCalls()
 * into a flat 24-element integer array (0..23), optionally restricted to one queue.
 */
function aggregateHourlySeries($arrCallsByQueue, $sSelectedQueue = '')
{
    $totals = array_fill(0, 24, 0);
    if (!is_array($arrCallsByQueue)) {
        return $totals;
    }
    $sSelectedQueue = (string)$sSelectedQueue;
    foreach ($arrCallsByQueue as $sQueue => $hist) {
        if ($sSelectedQueue !== '' && (string)$sQueue !== $sSelectedQueue) {
            continue;
        }
        if (!is_array($hist)) {
            continue;
        }
        for ($i = 0; $i < 24; $i++) {
            $totals[$i] += isset($hist[$i]) ? (int)$hist[$i] : 0;
        }
    }
    return $totals;
}

/**
 * Assemble the Chart.js dataset list for the current histogram filter state.
 * When viewing All statuses ('T'), also includes Completed/Abandoned (and
 * No answer/Short call for outgoing) series if cleanly available.
 */
function buildGraphicCallsDatasets(
    $oCalls,
    $sTipoLlamada,
    $sEstadoLlamada,
    $sFechaInicial,
    $sFechaFinal,
    $sColaElegida,
    $arrTodos,
    $comboEstados
) {
    $roleMap = array(
        'T' => 'all',
        'E' => 'completed',
        'A' => 'abandoned',
        'N' => 'no_answer',
    );
    $statusLabel = isset($comboEstados[$sEstadoLlamada])
        ? (string)$comboEstados[$sEstadoLlamada]
        : _tr('All');
    $primaryRole = isset($roleMap[$sEstadoLlamada]) ? $roleMap[$sEstadoLlamada] : 'all';

    $datasets = array(
        array(
            'label' => $statusLabel,
            'role'  => $primaryRole,
            'data'  => array_map('intval', array_values($arrTodos)),
        ),
    );

    if ($sEstadoLlamada === 'T' && is_object($oCalls) && method_exists($oCalls, 'getCalls')) {
        $breakdownStates = array(
            'E' => array('label' => _tr('Completed'), 'role' => 'completed'),
            'A' => array('label' => _tr('Abandoned'), 'role' => 'abandoned'),
        );
        if ($sTipoLlamada === 'S') {
            $breakdownStates['N'] = array(
                'label' => _tr('No answer/Short call'),
                'role'  => 'no_answer',
            );
        }
        foreach ($breakdownStates as $code => $meta) {
            $arrSub = $oCalls->getCalls($sTipoLlamada, $code, $sFechaInicial, $sFechaFinal);
            if (is_array($arrSub)) {
                $datasets[] = array(
                    'label' => $meta['label'],
                    'role'  => $meta['role'],
                    'data'  => aggregateHourlySeries($arrSub, $sColaElegida),
                );
            }
        }
    }

    return $datasets;
}

/**
 * Render an interactive Chart.js 24-hour bar chart inside Tlania's
 * `.chart-container` wrapper using `--tl-*` CSS custom properties with safe
 * light/dark fallbacks. Must only be rendered in normal HTML view (never on
 * CSV, spreadsheet, or PDF exports).
 */
function buildGraphicCallsChartHtml($datasets, $options = array())
{
    $labels = array();
    for ($h = 0; $h < 24; $h++) {
        $labels[] = sprintf('%02d:00', $h);
    }

    $normalizedDatasets = array();
    if (is_array($datasets)) {
        foreach ($datasets as $ds) {
            if (!is_array($ds)) {
                continue;
            }
            $label = isset($ds['label']) ? (string)$ds['label'] : '';
            $role = isset($ds['role']) ? (string)$ds['role'] : 'all';
            $raw = (isset($ds['data']) && is_array($ds['data'])) ? $ds['data'] : array();
            $series = array();
            for ($h = 0; $h < 24; $h++) {
                $series[] = isset($raw[$h]) ? (int)$raw[$h] : 0;
            }
            $normalizedDatasets[] = array(
                'label' => $label,
                'role'  => $role,
                'data'  => $series,
            );
        }
    }

    $sTitle = (isset($options['title']) && is_scalar($options['title'])) ? (string)$options['title'] : _tr('Graphic Calls per hour');
    $sQueue = (isset($options['queue']) && is_scalar($options['queue'])) ? (string)$options['queue'] : '';
    $sQueueLabel = (isset($options['queue_label']) && is_scalar($options['queue_label'])) ? (string)$options['queue_label'] : _tr('Cola');
    $sXLabel = (isset($options['x_label']) && is_scalar($options['x_label'])) ? (string)$options['x_label'] : _tr('Hour');
    $sYLabel = (isset($options['y_label']) && is_scalar($options['y_label'])) ? (string)$options['y_label'] : _tr('Calls');
    $sCanvasId = (isset($options['canvas_id']) && is_string($options['canvas_id']))
        ? preg_replace('/[^A-Za-z0-9_-]/', '', $options['canvas_id'])
        : 'graphic-calls-chart';
    if ($sCanvasId === '' || $sCanvasId === NULL) $sCanvasId = 'graphic-calls-chart';
    $bIncludeCdn = !isset($options['include_cdn']) || (bool)$options['include_cdn'];

    $sHeading = ($sQueue !== '') ? ($sTitle.' — '.$sQueueLabel.': '.$sQueue) : $sTitle;
    $sHeadingEsc = htmlspecialchars($sHeading, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');

    $payload = array(
        'canvasId' => $sCanvasId,
        'title'    => $sHeading,
        'xLabel'   => $sXLabel,
        'yLabel'   => $sYLabel,
        'labels'   => $labels,
        'datasets' => $normalizedDatasets,
    );
    $jsonFlags = JSON_HEX_TAG | JSON_HEX_AMP | JSON_HEX_APOS | JSON_HEX_QUOT
        | (defined('JSON_INVALID_UTF8_SUBSTITUTE') ? JSON_INVALID_UTF8_SUBSTITUTE : 0);
    $sPayloadJson = json_encode($payload, $jsonFlags);
    if ($sPayloadJson === FALSE) $sPayloadJson = '{}';

    $sCdnTag = $bIncludeCdn
        ? "<script src=\"/libs/js/chart.js/chart.umd.min.js\"></script>\n"
        : '';

    return "\n"
        ."<style>:where(.chart-container){margin:0 0 16px 0;padding:16px;background:var(--tl-surface,#ffffff);border:1px solid var(--tl-outline,#d0d7de);border-radius:var(--tl-radius-lg,8px);color:var(--tl-text,#1f2328);}</style>\n"
        ."<div class=\"chart-container\">\n"
        ."  <div class=\"graphic-calls-chart-title\" style=\"margin:0 0 12px 0;font-size:1rem;font-weight:600;color:var(--tl-text,var(--tl-on-surface,#1f2328));\">{$sHeadingEsc}</div>\n"
        ."  <div style=\"position:relative;height:340px;width:100%;\">\n"
        ."    <canvas id=\"{$sCanvasId}\" role=\"img\" aria-label=\"{$sHeadingEsc}\"></canvas>\n"
        ."  </div>\n"
        ."</div>\n"
        .$sCdnTag
        ."<script>\n"
        ."(function () {\n"
        ."    var cfg = {$sPayloadJson};\n"
        ."    var canvas = document.getElementById(cfg.canvasId);\n"
        ."    if (typeof Chart !== 'undefined' && canvas && canvas.getContext) {\n"
        ."        var rs = window.getComputedStyle ? window.getComputedStyle(document.documentElement) : null;\n"
        ."        var tok = function (names, fb) {\n"
        ."            if (!rs) return fb;\n"
        ."            for (var i = 0; i < names.length; i++) {\n"
        ."                var v = rs.getPropertyValue(names[i]);\n"
        ."                if (v && v.trim() !== '') return v.trim();\n"
        ."            }\n"
        ."            return fb;\n"
        ."        };\n"
        ."        var textCol = tok(['--tl-text', '--tl-on-surface', '--tl-text-primary'], '#1f2328');\n"
        ."        var mutedCol = tok(['--tl-text-muted', '--tl-on-surface-variant', '--tl-muted'], '#57606a');\n"
        ."        var gridCol = tok(['--tl-outline', '--tl-border', '--tl-divider'], 'rgba(128, 128, 128, 0.25)');\n"
        ."        var palette = {\n"
        ."            all: tok(['--tl-primary', '--tl-accent'], '#2563eb'),\n"
        ."            completed: tok(['--tl-success', '--tl-positive'], '#16a34a'),\n"
        ."            abandoned: tok(['--tl-warning', '--tl-danger'], '#ea580c'),\n"
        ."            no_answer: tok(['--tl-info', '--tl-secondary'], '#7c3aed')\n"
        ."        };\n"
        ."        var datasets = [];\n"
        ."        for (var j = 0; j < cfg.datasets.length; j++) {\n"
        ."            var ds = cfg.datasets[j], col = palette[ds.role] || palette.all;\n"
        ."            datasets.push({ label: ds.label, data: ds.data, backgroundColor: col, borderColor: col, borderWidth: 1, borderRadius: 3, maxBarThickness: 28 });\n"
        ."        }\n"
        ."        new Chart(canvas.getContext('2d'), {\n"
        ."            type: 'bar',\n"
        ."            data: { labels: cfg.labels, datasets: datasets },\n"
        ."            options: {\n"
        ."                responsive: true, maintainAspectRatio: false,\n"
        ."                interaction: { mode: 'index', intersect: false },\n"
        ."                plugins: { legend: { display: datasets.length > 0, labels: { color: textCol } }, tooltip: { enabled: true } },\n"
        ."                scales: {\n"
        ."                    x: { title: { display: !!cfg.xLabel, text: cfg.xLabel, color: mutedCol }, ticks: { color: mutedCol }, grid: { color: gridCol } },\n"
        ."                    y: { beginAtZero: true, title: { display: !!cfg.yLabel, text: cfg.yLabel, color: mutedCol }, ticks: { color: mutedCol, precision: 0 }, grid: { color: gridCol } }\n"
        ."                }\n"
        ."            }\n"
        ."        });\n"
        ."    } else if (canvas && canvas.parentNode && canvas.parentNode.parentNode) {\n"
        ."        canvas.parentNode.parentNode.style.display = 'none';\n"
        ."    }\n"
        ."})();\n"
        ."</script>\n";
}

function getFormFilter($arrDataTipo, $arrDataEstado, $arrDataQueues)
{
    $formCampos = array(
        "fecha_ini"       => array(
            "LABEL"                  => _tr("Date Init"),
            "REQUIRED"               => "yes",
            "INPUT_TYPE"             => "DATE",
            "INPUT_EXTRA_PARAM"      => array("TIME" => false, "FORMAT" => "%d %b %Y"),
            "VALIDATION_TYPE"        => 'ereg',
            "VALIDATION_EXTRA_PARAM" => '^[[:digit:]]{2}[[:space:]]+[[:alpha:]]{3}[[:space:]]+[[:digit:]]{4}$'
        ),
        "fecha_fin"       => array(
            "LABEL"                  => _tr("Date End"),
            "REQUIRED"               => "yes",
            "INPUT_TYPE"             => "DATE",
            "INPUT_EXTRA_PARAM"      => array("TIME" => false, "FORMAT" => "%d %b %Y"),
            "VALIDATION_TYPE"        => 'ereg',
            "VALIDATION_EXTRA_PARAM" => '^[[:digit:]]{2}[[:space:]]+[[:alpha:]]{3}[[:space:]]+[[:digit:]]{4}$'
        ),
        "tipo" => array(
            "LABEL"                  => _tr("Tipo"),
            "REQUIRED"               => "yes",
            "INPUT_TYPE"             => "SELECT",
            "INPUT_EXTRA_PARAM"      => $arrDataTipo,
            "VALIDATION_TYPE"        => "text",
            "VALIDATION_EXTRA_PARAM" => ""
        ),
        "estado" => array(
            "LABEL"                  => _tr("Estado"),
            "REQUIRED"               => "yes",
            "INPUT_TYPE"             => "SELECT",
            "INPUT_EXTRA_PARAM"      => $arrDataEstado,
            "VALIDATION_TYPE"        => "text",
            "VALIDATION_EXTRA_PARAM" => ""
        ),
        "queue" => array(
            "LABEL"                  => _tr("Cola"),
            "REQUIRED"               => "yes",
            "INPUT_TYPE"             => "SELECT",
            "INPUT_EXTRA_PARAM"      => $arrDataQueues,
            "VALIDATION_TYPE"        => "numeric",
            "VALIDATION_EXTRA_PARAM" => ""
        ),
    );

    return $formCampos;
}

function graphHistogram($pDB, $smarty, $module_name, $local_templates_dir)
{
    require_once 'libs/paloSantoGraphImage.lib.php';

    // Tlania ships no JpGraph (libs/paloSantoGraphImage.lib.php is a stub):
    // answer the <img> request with its placeholder instead of a fatal error.
    if (!class_exists('Graph')) {
        if (function_exists('paloGraphUnavailable')) paloGraphUnavailable();
        return '';
    }

    // Tipo de llamada Entrante o Saliente
    if (!isset($_GET['tipo']) || !is_string($_GET['tipo'])) return '';
    $sTipoLlamada = $_GET['tipo'];
    if (!in_array($sTipoLlamada, array('E', 'S'))) return '';

    // Fechas inicial y final del rango
    if (!isset($_GET['fecha_ini']) || !is_string($_GET['fecha_ini'])) return '';
    if (!isset($_GET['fecha_fin']) || !is_string($_GET['fecha_fin'])) return '';
    $sFechaInicial = $_GET['fecha_ini']; $sFechaFinal = $_GET['fecha_fin'];
    $sFormatoFecha = '^[[:digit:]]{4}-[[:digit:]]{2}-[[:digit:]]{2}$';
    if (!preg_match("/".$sFormatoFecha."/", $sFechaInicial)) return '';
    if (!preg_match("/".$sFormatoFecha."/", $sFechaFinal)) return '';

    // Recuperar la lista de llamadas
    $arrCalls = array();
    $oCalls = new paloSantoCallsHour($pDB);
    $arrCalls['todas'] = $oCalls->getCalls($sTipoLlamada, 'T', $sFechaInicial, $sFechaFinal);
    if (!is_array($arrCalls['todas'])) return $oCalls->errMsg;
    $arrCalls['exitosas'] = $oCalls->getCalls($sTipoLlamada, 'E', $sFechaInicial, $sFechaFinal);
    if (!is_array($arrCalls['exitosas'])) return $oCalls->errMsg;
    $arrCalls['abandonadas'] = $oCalls->getCalls($sTipoLlamada, 'A', $sFechaInicial, $sFechaFinal);
    if (!is_array($arrCalls['abandonadas'])) return $oCalls->errMsg;

    // Validación de la cola graficada
    $sQueue = '';
    if (isset($_GET['queue']) && is_string($_GET['queue'])) $sQueue = $_GET['queue'];
    if (!in_array($sQueue, array_keys($arrCalls['todas']))) $sQueue = '';

    $listaVacia = array_fill(0, 24, 0);
    $graphdata = array();
    if ($sQueue != '') {
        $graphdata['todas'] = $arrCalls['todas'][$sQueue];  // Por definición, siempre existe
        $graphdata['exitosas'] = isset($arrCalls['exitosas'][$sQueue])
            ? $arrCalls['exitosas'][$sQueue]
            : $listaVacia;
        $graphdata['abandonadas'] = isset($arrCalls['abandonadas'][$sQueue])
            ? $arrCalls['abandonadas'][$sQueue]
            : $listaVacia;
    } else {
        $graphdata['todas'] = $listaVacia;
        $graphdata['exitosas'] = $listaVacia;
        $graphdata['abandonadas'] = $listaVacia;

        foreach (array('todas', 'exitosas', 'abandonadas') as $k) {
            foreach ($arrCalls[$k] as $sQueue => $hist)
                $graphdata[$k] = array_map('sumar', $graphdata[$k], $hist);
        }
    }

    // Labels
    $datahours = array();
    for ($i = 0; $i < 24; $i++) {
        $datahours[] = sprintf('%02d', $i);
    }

    // Setup the graph
    $graph = new Graph(800,500);
    $graph->SetMarginColor('white');
    $graph->SetScale("textlin");
    $graph->SetFrame(true);
    $graph->SetMargin(60,50,30,30);

    $graph->title->Set(_tr('Calls'));

    $graph->yaxis->HideZeroLabel();
    $graph->ygrid->SetFill(true,'#EFEFEF@0.5','#BBCCFF@0.5');
    $graph->xgrid->Show();

    $graph->xaxis->SetTickLabels($datahours);

    // Create the first line
    $p1 = new LinePlot($graphdata['todas']);
    $p1->SetColor("navy");
    $p1->SetLegend(_tr('All'));
    $p1->SetWeight(7);
    $graph->Add($p1);

    // Create the second line
    $p2 = new LinePlot($graphdata['exitosas']);
    $p2->SetColor("red");
    $p2->SetLegend(_tr('Completed'));
    $p2->SetWeight(3);
    $graph->Add($p2);

    // Create the third line
    $p3 = new LinePlot($graphdata['abandonadas']);
    $p3->SetColor("orange");
    $p3->SetLegend(_tr('Abandoned'));
    $p3->SetWeight(3);
    $graph->Add($p3);

    $graph->legend->SetShadow('gray@0.4',5);
    $graph->legend->SetPos(0.1,0.1,'right','top');
    // Output line
    $graph->Stroke();
}

?>
