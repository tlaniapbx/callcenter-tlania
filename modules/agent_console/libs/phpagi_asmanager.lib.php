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

/* vim: set expandtab tabstop=4 softtabstop=4 shiftwidth=4:
  Codificación: UTF-8
  Tlania port of the Issabel Call Center module (GPL v2, see the other module files).
*/

/**
 * Shared loader for the AGI_AsteriskManager class (phpagi-asmanager.php).
 *
 * The module does not bundle phpagi-asmanager.php: both Issabel and Tlania
 * ship it as /var/lib/asterisk/agi-bin/phpagi-asmanager.php, which is
 * preferred. The framework copy libs/phpagi-asmanager.php (relative to the
 * web root) is the fallback. When neither exists the request stops with a
 * clear message (also sent to the PHP error log) instead of a raw fatal
 * require error. Used by the agents, cb_extensions and agent_console modules.
 */
if (!function_exists('callcenter_load_phpagi_asmanager')) {
    function callcenter_load_phpagi_asmanager()
    {
        if (class_exists('AGI_AsteriskManager', FALSE)) return;
        foreach (array(
            '/var/lib/asterisk/agi-bin/phpagi-asmanager.php',
            'libs/phpagi-asmanager.php',
        ) as $path) {
            if (file_exists($path)) {
                include_once $path;
                return;
            }
        }
        $msg = 'Unable to find phpagi-asmanager.php';
        error_log('callcenter: '.$msg.' (looked in /var/lib/asterisk/agi-bin and libs)');
        die($msg);
    }
}
callcenter_load_phpagi_asmanager();
