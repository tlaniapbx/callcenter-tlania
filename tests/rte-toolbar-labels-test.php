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
 * Script editor toolbar: the rich text editor (richtext_compressed.js, a
 * packed third-party library) writes its button tooltips and the Style, Font
 * and Size lists in English. The incoming campaign, outgoing campaign and
 * queue forms now translate them after the editor is built. Run with PHP 8.4:
 *
 *   php tests/rte-toolbar-labels-test.php
 *
 * Checks, for campaign_in, campaign_out and queues:
 *   - richtext/rte_labels.php lists every English label of the toolbar;
 *   - richtext/rte_labels.js defines rteTranslateToolbar() and is the same
 *     file in the three modules, as is rte_labels.php;
 *   - index.php passes the labels, translated with _tr(), as RTE_LABELS;
 *   - the template loads rte_labels.js and calls rteTranslateToolbar()
 *     right after rte_script.build();
 *   - es.lang translates every label;
 *   - the packed library was not modified (no English label is translated
 *     inside it).
 * Exit code 0 when every check passes, 1 otherwise.
 */
error_reporting(E_ALL);
$failures = 0;
function check($sNombre, $bOk, $sDetalle = '')
{
    global $failures;
    echo ($bOk ? 'PASS: ' : 'FAIL: ').$sNombre.(!$bOk && $sDetalle !== '' ? " ($sDetalle)" : '')."\n";
    if (!$bOk) $failures++;
}

// Every English text the toolbar shows (title/alt of the buttons and the
// option texts of the Style, Font and Size lists).
$expected = array(
    'Add Image', 'Align Left', 'Align Right', 'Background Color', 'Bold',
    'Center', 'Copy', 'Cut', 'Decrease Font Size', 'Horizontal Rule',
    'Increase Font Size', 'Indent', 'Insert Link', 'Insert Special Character',
    'Insert Table', 'Italic', 'Justify Full', 'Ordered List', 'Outdent',
    'Paste', 'Redo', 'Remove Formatting', 'Remove Link', 'Spell Check',
    'Strikethrough', 'Subscript', 'Superscript', 'Text Color', 'Underline',
    'Undo', 'Unordered List',
    '[Style]', '[Font]', '[Size]', 'Paragraph', 'Heading 1', 'Heading 2',
    'Heading 3', 'Heading 4', 'Heading 5', 'Heading 6', 'Address', 'Formatted',
);

$root = dirname(__DIR__).'/modules';
$modules = array(
    'campaign_in'  => 'themes/default/new.tpl',
    'campaign_out' => 'themes/default/new.tpl',
    'queues'       => 'themes/default/form.tpl',
);
$jsCopies = array();
$phpCopies = array();
foreach ($modules as $m => $tplRel) {
    $rt = "$root/$m/themes/default/richtext";

    $labelsFile = "$rt/rte_labels.php";
    $labels = is_file($labelsFile) ? include $labelsFile : NULL;
    check("$m: rte_labels.php returns a list", is_array($labels));
    $labels = is_array($labels) ? $labels : array();
    $missing = array_diff($expected, $labels);
    check("$m: rte_labels.php lists every toolbar label", count($missing) == 0, implode(', ', $missing));
    $phpCopies[$m] = is_file($labelsFile) ? file_get_contents($labelsFile) : '';

    $js = is_file("$rt/rte_labels.js") ? file_get_contents("$rt/rte_labels.js") : '';
    check("$m: rte_labels.js defines rteTranslateToolbar()", strpos($js, 'function rteTranslateToolbar(') !== FALSE);
    $jsCopies[$m] = $js;

    $php = file_get_contents("$root/$m/index.php");
    check("$m: index.php reads richtext/rte_labels.php",
        strpos($php, "/richtext/rte_labels.php'") !== FALSE);
    check("$m: index.php translates the labels with _tr()",
        preg_match('/\$arrRteLabels\[\$sRteLabel\]\s*=\s*_tr\(\$sRteLabel\)/', $php) === 1);
    check("$m: index.php assigns RTE_LABELS as JSON",
        preg_match("/assign\\('RTE_LABELS',\\s*json_encode\\(/", $php) === 1);

    $tpl = file_get_contents("$root/$m/$tplRel");
    check("$m: template loads rte_labels.js",
        strpos($tpl, 'src="{$relative_dir_rich_text}/richtext/rte_labels.js"') !== FALSE);
    check("$m: template translates the toolbar after build()",
        preg_match('/rte_script\.build\(\);\s*rteTranslateToolbar\(\'rte_script\', \{\$RTE_LABELS\}\);/', $tpl) === 1);

    $arrLangModule = array();
    include "$root/$m/lang/es.lang";
    $untranslated = array();
    foreach ($expected as $l) {
        if (!isset($arrLangModule[$l]) || $arrLangModule[$l] == $l) $untranslated[] = $l;
    }
    check("$m: es.lang translates every toolbar label", count($untranslated) == 0, implode(', ', $untranslated));

    $packed = file_get_contents("$rt/richtext_compressed.js");
    check("$m: the packed editor still has its English labels",
        strpos($packed, '|Paragraph|') !== FALSE && strpos($packed, '|Formatting|') !== FALSE);
}
check('rte_labels.js is the same in the three modules', count(array_unique($jsCopies)) == 1);
check('rte_labels.php is the same in the three modules', count(array_unique($phpCopies)) == 1);

echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
