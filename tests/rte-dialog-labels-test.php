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
 * Script editor dialogs: the Insert Link, Insert Table and Special Characters
 * windows, the image and link prompts, the blocked pop-up alert and the Spell
 * Check button of the rich text editor were in English (and Spell Check only
 * showed an ieSpell error outside Internet Explorer). Run with PHP 8.4:
 *
 *   php tests/rte-dialog-labels-test.php
 *
 * Checks, for campaign_in, campaign_out and queues:
 *   - richtext/rte_labels.php lists every English text of the dialogs;
 *   - es.lang translates each of them;
 *   - rte_labels.js keeps the labels for the dialogs (window.rteLabels) and
 *     replaces addImage, dlgInsertLink, dlgInsertTable, dlgInsertSpecialChar
 *     and checkspell with translated versions; checkspell no longer loads
 *     ieSpell;
 *   - rte_dialog_labels.js exists, is the same in the three modules and reads
 *     the labels from the editor window;
 *   - insert_link.htm, insert_table.htm and insert_special_char.htm load
 *     rte_dialog_labels.js, and every English text they show is in the list.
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

$expected = array(
    // insert_link.htm
    'Insert Link', 'Tip:', 'To insert an email link, start your URL with "mailto:"',
    'URL:', 'Text:', 'Target:', '_blank', '_parent', '_self', '_top', 'Cancel',
    'Please enter a url.', 'Please enter link text.',
    // insert_table.htm
    'Insert Table', 'Rows:', 'Columns:', 'Table width:', 'pixels', 'percent',
    'Border thickness:', 'Cell padding:', 'Cell spacing:',
    // insert_special_char.htm
    'RTE Special Characters',
    // editor window
    'Enter Image URL:', 'Enter URL',
    'Your browser blocked the editor window. Allow pop-up windows for this site and try again.',
    'Your browser checks the spelling while you type: misspelled words are underlined.',
);

// Visible English texts of a dialog: title, text nodes, button values and
// option texts.
function dialogTexts($html)
{
    $texts = array();
    if (preg_match('/<title>([^<]*)<\/title>/', $html, $m)) $texts[] = trim($m[1]);
    $body = preg_replace('/^.*<body[^>]*>/s', '', $html);
    $body = preg_replace('/<script.*?<\/script>/s', '', $body);
    $body = preg_replace('/<style.*?<\/style>/s', '', $body);
    if (preg_match_all('/value="([^"]*)"[^>]*type="(?:submit|button)"|type="(?:submit|button)"[^>]*value="([^"]*)"/', $body, $m, PREG_SET_ORDER)) {
        foreach ($m as $v) $texts[] = $v[1] !== '' ? $v[1] : $v[2];
    }
    foreach (preg_split('/<[^>]*>/', $body) as $t) {
        $t = trim(html_entity_decode($t, ENT_QUOTES, 'UTF-8'));
        // Special characters (one char) and plain numbers are not words.
        if ($t !== '' && preg_match('/[A-Za-z_]{2,}/', $t)) $texts[] = $t;
    }
    return array_values(array_unique($texts));
}

$root = dirname(__DIR__).'/modules';
$dialogCopies = array();
foreach (array('campaign_in', 'campaign_out', 'queues') as $m) {
    $rt = "$root/$m/themes/default/richtext";

    $labels = is_file("$rt/rte_labels.php") ? include "$rt/rte_labels.php" : array();
    $missing = array_diff($expected, is_array($labels) ? $labels : array());
    check("$m: rte_labels.php lists every dialog text", count($missing) == 0, implode(' | ', $missing));

    $arrLangModule = array();
    include "$root/$m/lang/es.lang";
    $untranslated = array();
    foreach ($expected as $l) {
        if (!isset($arrLangModule[$l]) || $arrLangModule[$l] == $l) $untranslated[] = $l;
    }
    check("$m: es.lang translates every dialog text", count($untranslated) == 0, implode(' | ', $untranslated));

    $js = is_file("$rt/rte_labels.js") ? file_get_contents("$rt/rte_labels.js") : '';
    check("$m: rte_labels.js keeps the labels for the dialogs", strpos($js, 'window.rteLabels') !== FALSE);
    foreach (array('addImage', 'dlgInsertLink', 'dlgInsertTable', 'dlgInsertSpecialChar', 'checkspell') as $f) {
        check("$m: rte_labels.js replaces $f()", preg_match('/window\.'.$f.'\s*=\s*function/', $js) === 1);
    }
    check("$m: rte_labels.js does not load ieSpell",
        strpos($js, 'ActiveXObject') === FALSE && stripos($js, 'iespell.com') === FALSE);
    check("$m: checkspell() turns on the browser spell check", strpos($js, '.spellcheck = true') !== FALSE);
    foreach (array('Enter Image URL:', 'Enter URL') as $l) {
        check("$m: rte_labels.js translates the prompt '$l'", strpos($js, "tr('$l')") !== FALSE);
    }

    $dlg = is_file("$rt/rte_dialog_labels.js") ? file_get_contents("$rt/rte_dialog_labels.js") : '';
    check("$m: rte_dialog_labels.js reads the labels of the editor window",
        strpos($dlg, 'rteLabels') !== FALSE && strpos($dlg, 'opener') !== FALSE);
    $dialogCopies[$m] = $dlg;

    foreach (array('insert_link.htm', 'insert_table.htm', 'insert_special_char.htm') as $f) {
        $html = file_get_contents("$rt/$f");
        check("$m: $f loads rte_dialog_labels.js",
            strpos($html, '<script type="text/javascript" src="rte_dialog_labels.js"></script>') !== FALSE);
        $notListed = array_diff(dialogTexts($html), $expected);
        check("$m: every text of $f is in the list", count($notListed) == 0, implode(' | ', $notListed));
    }
}
check('rte_dialog_labels.js is the same in the three modules',
    count(array_unique($dialogCopies)) == 1 && reset($dialogCopies) !== '');

echo $failures === 0 ? "OK\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);
