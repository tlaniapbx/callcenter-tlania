<?php
/*
 * Tlania PBX
 * Open Source IP Telephony and Unified Communications
 * https://github.com/tlaniapbx
 * Based on Issabel 5
 *
 * Modifications Copyright (C) 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 * Modified for Tlania: first modification 2026-12-11, last modification 2026-12-11.
 *
 * SPDX-FileCopyrightText: 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 * SPDX-License-Identifier: GPL-2.0-only
 */

require_once __DIR__.'/../../agent_console/libs/callcenter_db.lib.php';


$arrConfig['basePath'] = '/var/www/html';
$arrConfig['theme'] = 'default'; //theme personal para los modulos esencialmente
$arrConfig['mainTheme'] = load_theme($arrConfig['basePath']."/"); //theme para la parte plantilla principal de Issabel (se usa para la inclusion de los css)
$arrConfig['defaultMenu'] = 'config';
$arrConfig['language'] = 'en';
$arrConfig['cadena_dsn'] = callcenter_dsn();

?>
