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
 * Credentials of the call_center database for the web modules.
 *
 * The Tlania installer creates the callcenter@localhost user with a random
 * password and stores it in /etc/tlania/dialer/db.conf (root:asterisk 0640,
 * readable by the php-fpm pool that runs as asterisk). When that file is
 * absent (Issabel install), the stock callcenter/callcenter login is used.
 */

if (!defined('CALLCENTER_DB_CONF')) define('CALLCENTER_DB_CONF', '/etc/tlania/dialer/db.conf');

if (!function_exists('callcenter_db_login')) {
/**
 * @return array    array(host, user, password) for the call_center database
 */
function callcenter_db_login()
{
    static $login = NULL;

    if (is_null($login)) {
        $login = array('localhost', 'callcenter', 'callcenter');
        if (is_readable(CALLCENTER_DB_CONF)) {
            $ini = parse_ini_file(CALLCENTER_DB_CONF, FALSE, INI_SCANNER_RAW);
            if (is_array($ini) && isset($ini['dbuser']) && isset($ini['dbpass']) &&
                $ini['dbuser'] !== '' && $ini['dbpass'] !== '') {
                $login = array(
                    (isset($ini['dbhost']) && $ini['dbhost'] !== '') ? $ini['dbhost'] : 'localhost',
                    $ini['dbuser'],
                    $ini['dbpass'],
                );
            }
        }
    }
    return $login;
}
}

if (!function_exists('callcenter_dsn')) {
/**
 * @return string   paloDB DSN of the call_center database
 */
function callcenter_dsn()
{
    list($host, $user, $pass) = callcenter_db_login();
    return 'mysql://'.rawurlencode($user).':'.rawurlencode($pass).'@'.$host.'/call_center';
}
}
?>
