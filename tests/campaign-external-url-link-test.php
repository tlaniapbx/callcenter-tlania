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
 * Static test of the "Manage External URLs" link of the campaign form
 * (modules/campaign_in and modules/campaign_out, themes/default/new.tpl).
 * Run with PHP 8.4:
 *
 *   php tests/campaign-external-url-link-test.php
 *
 * Checks, for each module:
 *   - Every link of the template opens a menu that menu.xml defines (the
 *     form linked to ?menu=external_url2 and ?menu=external_url3, which do not
 *     exist, so the framework showed the dashboard instead).
 *   - Every <a> of the template is closed.
 *   - The form keeps one "Manage External URLs" link to ?menu=external_url.
 * Exit code 0 when every check passes, 1 otherwise.
 */
$failures = 0;
function check($sNombre, $bOk, $sDetalle = '')
{
    global $failures;
    echo ($bOk ? 'PASS: ' : 'FAIL: ').$sNombre.(!$bOk && $sDetalle !== '' ? " ($sDetalle)" : '')."\n";
    if (!$bOk) $failures++;
}

$sRaiz = dirname(__DIR__);
preg_match_all('/menuid="([^"]+)"/', file_get_contents("$sRaiz/menu.xml"), $m);
$aMenus = $m[1];
$aMenus[] = 'pbxconfig';    // menú de la central (tlania-pbx), fuera de este paquete

foreach (array('campaign_in', 'campaign_out') as $sModulo) {
    $sTpl = file_get_contents("$sRaiz/modules/$sModulo/themes/default/new.tpl");
    preg_match_all('/href="\?menu=([a-z0-9_]+)/', $sTpl, $m);
    foreach (array_unique($m[1]) as $sMenu) {
        check("$sModulo new.tpl links to an existing menu: $sMenu", in_array($sMenu, $aMenus, TRUE));
    }
    check("$sModulo new.tpl closes every link",
        preg_match_all('/<a\b/i', $sTpl) === preg_match_all('/<\/a>/i', $sTpl),
        preg_match_all('/<a\b/i', $sTpl).' <a, '.preg_match_all('/<\/a>/i', $sTpl).' </a>');
    check("$sModulo new.tpl has one Manage External URLs link to external_url",
        preg_match_all('/<a href="\?menu=external_url">\s*<b>\{\$label_manage_external_url\}<\/b><\/a>/', $sTpl) === 1);
}

exit($failures > 0 ? 1 : 0);
