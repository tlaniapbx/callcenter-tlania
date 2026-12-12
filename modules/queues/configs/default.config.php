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

/*
$config['module_name'] = 'queues';
$config['templates_dir'] = 'themes';
$config['basePath'] = '/var/www/html';
$config['theme'] = 'default'; 
$config['defaultMenu'] = 'config';
$config['language'] = 'en';

$cadena_dsn = "mysql://callcenter:callcenter@localhost/call_center";
*/

require_once __DIR__.'/../../agent_console/libs/callcenter_db.lib.php';
$arrConfModule['module_name'] = 'queues';
$arrConfModule['templates_dir'] = 'themes';
$arrConfModule['cadena_dsn'] = callcenter_dsn();
?>