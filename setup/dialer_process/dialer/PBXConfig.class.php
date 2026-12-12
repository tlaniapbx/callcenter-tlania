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
 * SPDX-FileCopyrightText: Copyright (c) 2006 Palosanto Solutions S. A.
 * SPDX-FileCopyrightText: The Initial Developer of the Original Code is PaloSanto Solutions
 * SPDX-FileCopyrightText: 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 * SPDX-License-Identifier: GPL-2.0-only
 */

/* vim: set expandtab tabstop=4 softtabstop=4 shiftwidth=4:
  Codificación: UTF-8
  Encoding: UTF-8
  +----------------------------------------------------------------------+
  | Issabel version 1.2-2                                               |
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
*/

/**
 * Shared reader for the PBX "key=value" configuration files the dialer needs
 * (FreePBX database credentials and similar). It replaces the hand-parsing of
 * /etc/amportal.conf that ECCPConn and CampaignProcess used to do on their own.
 *
 * Candidate files are read in order and, for each requested key, the first
 * file that defines it wins:
 *
 *   /etc/tlania.conf    Tlania PBX credentials (mysqlrootpwd, amiadminpwd)
 *   /etc/amportal.conf  FreePBX settings (AMPDBHOST, AMPDBUSER, ...); kept by
 *                       Tlania and Issabel
 *   /etc/issabel.conf   Issabel credentials (mysqlrootpwd, amiadminpwd)
 *
 * A missing or unreadable file is skipped without a PHP warning. The files
 * cannot be read with parse_ini_file() (amportal.conf has values it rejects),
 * so they are parsed here: blank lines and lines starting with '#' or ';' are
 * ignored, "KEY = value" is split on the first '=', and a value fully
 * enclosed in matching single or double quotes loses those quotes. Nothing
 * else in the value is touched (passwords may hold '#' or ';').
 *
 * Values are secrets: callers must never log them.
 */
class PBXConfig
{
    public static $DEFAULT_FILES = array(
        '/etc/tlania.conf',
        '/etc/amportal.conf',
        '/etc/issabel.conf',
    );

    /**
     * Parse one key=value file.
     *
     * @param   string  $sPath  File to read
     *
     * @return  mixed   NULL when the file is missing or unreadable, else
     *                  an array key => value (a repeated key keeps its last value)
     */
    public static function parseFile($sPath)
    {
        if (!is_file($sPath) || !is_readable($sPath)) return NULL;
        $lineas = @file($sPath, FILE_IGNORE_NEW_LINES);
        if ($lineas === FALSE) return NULL;

        $config = array();
        foreach ($lineas as $sLinea) {
            $sLinea = trim($sLinea);
            if ($sLinea === '' || $sLinea[0] == '#' || $sLinea[0] == ';') continue;

            $regs = NULL;
            if (!preg_match('/^([A-Za-z0-9_.]+)[[:space:]]*=[[:space:]]*(.*)$/', $sLinea, $regs))
                continue;
            $sValor = $regs[2];
            $n = strlen($sValor);
            if ($n >= 2 && ($sValor[0] == '"' || $sValor[0] == "'") && $sValor[$n - 1] == $sValor[0])
                $sValor = substr($sValor, 1, $n - 2);
            $config[$regs[1]] = $sValor;
        }
        return $config;
    }

    /**
     * Read the requested keys from the candidate files.
     *
     * @param   array   $keys       Keys to look up
     * @param   mixed   $files      Candidate files in precedence order, or
     *                              NULL for PBXConfig::$DEFAULT_FILES
     * @param   array   $sources    (out) key => file the value came from
     *
     * @return  array   key => value for every key found (missing keys absent)
     */
    public static function readKeys(array $keys, $files = NULL, &$sources = NULL)
    {
        if (is_null($files)) $files = self::$DEFAULT_FILES;
        $resultado = array();
        $sources = array();
        foreach ($files as $sPath) {
            if (count($resultado) >= count($keys)) break;
            $config = self::parseFile($sPath);
            if (is_null($config)) continue;
            foreach ($keys as $k) {
                if (!isset($resultado[$k]) && isset($config[$k])) {
                    $resultado[$k] = $config[$k];
                    $sources[$k] = $sPath;
                }
            }
        }
        return $resultado;
    }

    /**
     * Read the FreePBX database parameters (AMPDBHOST, AMPDBUSER, AMPDBENGINE,
     * AMPDBPASS), the same keys the dialer used to read from /etc/amportal.conf.
     *
     * @param   mixed   $files  Candidate files, NULL for the defaults
     *
     * @return  array   key => value for every key found
     */
    public static function freePBXDBParams($files = NULL)
    {
        return self::readKeys(array('AMPDBHOST', 'AMPDBUSER', 'AMPDBENGINE', 'AMPDBPASS'), $files);
    }

    /**
     * Description of the candidate files for log messages.
     */
    public static function describeFiles($files = NULL)
    {
        if (is_null($files)) $files = self::$DEFAULT_FILES;
        return implode(', ', $files);
    }
}
