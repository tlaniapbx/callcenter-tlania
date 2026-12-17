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
 * Static test of the Spanish catalogs (modules/<module>/lang/es.lang).
 * Run with PHP 8.4:
 *
 *   php tests/lang-es-status-singular-test.php
 *
 * Checks:
 *   - "Active" and "Inactive" label the status of one row (one form, one
 *     queue, one campaign), so every module translates them in singular
 *     ("Activo", "Activa", "Inactivo", "Inactiva"), never "Activos".
 * Exit code 0 when every check passes, 1 otherwise.
 */
$failures = 0;
function check($sNombre, $bOk, $sDetalle = '')
{
    global $failures;
    echo ($bOk ? 'PASS: ' : 'FAIL: ').$sNombre.(!$bOk && $sDetalle !== '' ? " ($sDetalle)" : '')."\n";
    if (!$bOk) $failures++;
}

$aPermitidos = array(
    'Active'   => array('Activo', 'Activa'),
    'Inactive' => array('Inactivo', 'Inactiva'),
);
foreach (glob(dirname(__DIR__).'/modules/*/lang/es.lang') as $sArchivo) {
    $arrLangModule = array();
    include $sArchivo;
    $sModulo = basename(dirname(dirname($sArchivo)));
    foreach ($aPermitidos as $sClave => $aValores) {
        if (!isset($arrLangModule[$sClave])) continue;
        check("$sModulo translates \"$sClave\" in singular",
            in_array($arrLangModule[$sClave], $aValores, TRUE), $arrLangModule[$sClave]);
    }
}

exit($failures > 0 ? 1 : 0);
