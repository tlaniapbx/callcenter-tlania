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
 * Static test of the Call Center > Configuración form
 * (modules/callcenter_config/index.php and themes/default/form.tpl).
 * Run with PHP 8.4:
 *
 *   php tests/callcenter-config-form-test.php
 *
 * Checks:
 *   - The two settings the dialer never reads ("AMI Session Duration",
 *     asterisk_duracion_sesion, and "Force more calls per agent",
 *     dialer_forzar_sobrecolocar) are not offered: no form field, no
 *     database mapping, no template row.
 *   - Every field the template shows is still defined in index.php, and
 *     every defined field is shown by the template.
 * Exit code 0 when every check passes, 1 otherwise.
 */
$failures = 0;
function check($sNombre, $bOk, $sDetalle = '')
{
    global $failures;
    echo ($bOk ? 'PASS: ' : 'FAIL: ').$sNombre.(!$bOk && $sDetalle !== '' ? " ($sDetalle)" : '')."\n";
    if (!$bOk) $failures++;
}

$sDir = dirname(__DIR__).'/modules/callcenter_config';
$sIndex = file_get_contents("$sDir/index.php");
$sTpl = file_get_contents("$sDir/themes/default/form.tpl");

foreach (array('asterisk_duracion_sesion', 'dialer_forzar_sobrecolocar') as $sCampo) {
    check("index.php does not offer $sCampo", strpos($sIndex, $sCampo) === FALSE);
    check("form.tpl does not show $sCampo", strpos($sTpl, $sCampo) === FALSE);
}

// Fields defined in the form array: "'name' => array(" with a LABEL.
preg_match_all("/'([a-z0-9_]+)'\s*=>\s*array\(\s*'LABEL'/", $sIndex, $m);
$definidos = array_unique($m[1]);
preg_match_all('/\{\$([a-z0-9_]+)\.(?:LABEL|INPUT)\}/', $sTpl, $m);
$mostrados = array_unique($m[1]);
sort($definidos);
sort($mostrados);
check('form defines the expected fields', count($definidos) >= 13, implode(',', $definidos));
check('template shows exactly the defined fields', $definidos === $mostrados,
    'defined-not-shown: '.implode(',', array_diff($definidos, $mostrados)).
    ' shown-not-defined: '.implode(',', array_diff($mostrados, $definidos)));

exit($failures > 0 ? 1 : 0);
