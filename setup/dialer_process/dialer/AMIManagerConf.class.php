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
 * SPDX-FileCopyrightText: Copyright (c) 2019 Issabel Foundation
 * SPDX-FileCopyrightText: The Initial Developer of the Original Code is PaloSanto Solutions
 * SPDX-FileCopyrightText: 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 * SPDX-License-Identifier: GPL-2.0-only
 */

/* vim: set expandtab tabstop=4 softtabstop=4 shiftwidth=4:
  Encoding: UTF-8
  +----------------------------------------------------------------------+
  | Issabel version 4.0                                                  |
  | http://www.issabel.org                                               |
  +----------------------------------------------------------------------+
  | Copyright (c) 2019 Issabel Foundation                                |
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
 * AMIManagerConf - minimal reader for Asterisk's manager.conf, used by the
 * dialer as the last-resort source of AMI credentials.
 *
 * Supports the subset of the Asterisk config syntax that manager.conf uses:
 * - "[name]" sections, with "(!)" templates (never returned as users),
 *   "(+)" additions to an earlier section and "(tmpl1,tmpl2)" inheritance;
 * - "key = value" and "key => value" lines;
 * - ";" comments ("\;" is a literal semicolon) and ";-- ... --;" block
 *   comments;
 * - "#include" and "#tryinclude" (relative paths resolve against the
 *   directory of the main file, globs allowed, missing files skipped).
 *   "#exec" is ignored.
 *
 * It does not depend on any FreePBX/Issabel file name: whatever the main file
 * includes is read in place, in order.
 *
 * Nothing here emits PHP warnings; errors are returned as messages.
 */
class AMIManagerConf
{
    const MAX_INCLUDE_DEPTH = 10;

    /**
     * Parse a manager.conf style file.
     *
     * @param string $sArchivo  path of the main file
     * @param string $sError    set to an error message on failure
     *
     * @return array|NULL  ordered array name => array(key => value) of the
     *                     non-template sections, or NULL on error
     */
    static function parse($sArchivo, &$sError = NULL)
    {
        $sError = NULL;
        if (!is_file($sArchivo)) {
            $sError = "$sArchivo not found";
            return NULL;
        }
        if (!is_readable($sArchivo)) {
            $sError = "$sArchivo cannot be read by the dialer user";
            return NULL;
        }

        $estado = array(
            'base'          => dirname($sArchivo),
            'secciones'     => array(),
            'plantillas'    => array(),
            'actual'        => NULL,    // name of the current section
            'esPlantilla'   => FALSE,   // current section is a template
            'enBloque'      => 0,       // nesting of ;-- --; comments
        );
        self::_leerArchivo($sArchivo, $estado, 0, array());
        return $estado['secciones'];
    }

    /**
     * Find the first AMI user that the dialer can use: the first section
     * other than [general] (templates excluded) that defines a non-empty
     * secret plus read and write permissions.
     *
     * @param string $sArchivo  path of manager.conf
     * @param string $sError    set to an error message on failure
     *
     * @return array|NULL  array(user, secret) or NULL when none is usable
     */
    static function firstUser($sArchivo, &$sError = NULL)
    {
        $secciones = self::parse($sArchivo, $sError);
        if (is_null($secciones)) return NULL;
        foreach ($secciones as $sNombre => $info) {
            if (strtolower($sNombre) == 'general') continue;
            if (isset($info['secret']) && $info['secret'] !== '' &&
                isset($info['read']) && isset($info['write'])) {
                return array((string)$sNombre, $info['secret']);
            }
        }
        $sError = "no AMI user with secret, read and write found in $sArchivo or its includes";
        return NULL;
    }

    private static function _leerArchivo($sArchivo, &$estado, $iProfundidad, $visitados)
    {
        $sReal = realpath($sArchivo);
        if ($sReal === FALSE || !is_file($sReal) || !is_readable($sReal)) return;
        if (in_array($sReal, $visitados, TRUE)) return;    // include loop
        $visitados[] = $sReal;

        $sContenido = file_get_contents($sReal);
        if ($sContenido === FALSE) return;

        foreach (preg_split('/\r\n|\r|\n/', $sContenido) as $sLinea) {
            $sLinea = trim(self::_quitarComentarios($sLinea, $estado));
            if ($sLinea === '') continue;

            if ($sLinea[0] == '#') {
                if (preg_match('/^#\s*(try)?include\s+(.+)$/i', $sLinea, $regs)) {
                    if ($iProfundidad >= self::MAX_INCLUDE_DEPTH) continue;
                    $sRuta = trim($regs[2], " \t\"<>");
                    if ($sRuta === '') continue;
                    if ($sRuta[0] != '/') $sRuta = $estado['base'].'/'.$sRuta;
                    $lista = glob($sRuta);
                    if (!is_array($lista)) continue;
                    sort($lista);
                    foreach ($lista as $sIncluido) {
                        self::_leerArchivo($sIncluido, $estado, $iProfundidad + 1, $visitados);
                    }
                }
                // #exec and any other directive are ignored
                continue;
            }

            if ($sLinea[0] == '[') {
                self::_abrirSeccion($sLinea, $estado);
                continue;
            }

            if (is_null($estado['actual'])) continue;   // key outside any section
            if (!preg_match('/^([^=]+?)\s*=>?\s*(.*)$/', $sLinea, $regs)) continue;
            $sClave = strtolower(trim($regs[1]));
            if ($estado['esPlantilla'])
                $estado['plantillas'][$estado['actual']][$sClave] = $regs[2];
            else
                $estado['secciones'][$estado['actual']][$sClave] = $regs[2];
        }
    }

    private static function _abrirSeccion($sLinea, &$estado)
    {
        if (!preg_match('/^\[([^\]]+)\]\s*(?:\(([^)]*)\))?/', $sLinea, $regs)) {
            $estado['actual'] = NULL;
            return;
        }
        $sNombre = trim($regs[1]);
        $opciones = isset($regs[2]) ? array_map('trim', explode(',', $regs[2])) : array();

        $bPlantilla = in_array('!', $opciones, TRUE);
        $bAgregar = in_array('+', $opciones, TRUE);
        $herencia = array();
        foreach ($opciones as $sOpcion) {
            if ($sOpcion === '' || $sOpcion === '!' || $sOpcion === '+') continue;
            if (isset($estado['plantillas'][$sOpcion]))
                $herencia = array_merge($herencia, $estado['plantillas'][$sOpcion]);
            elseif (isset($estado['secciones'][$sOpcion]))
                $herencia = array_merge($herencia, $estado['secciones'][$sOpcion]);
        }

        $estado['actual'] = $sNombre;
        $estado['esPlantilla'] = $bPlantilla;
        $sDestino = $bPlantilla ? 'plantillas' : 'secciones';
        if (!isset($estado[$sDestino][$sNombre])) {
            $estado[$sDestino][$sNombre] = $herencia;
        } elseif (!$bAgregar) {
            // A repeated section updates the same AMI user, as manager.c does
            $estado[$sDestino][$sNombre] = array_merge($estado[$sDestino][$sNombre], $herencia);
        }
    }

    // Remove ";" comments and ";-- --;" block comments; "\;" is a literal ";"
    private static function _quitarComentarios($sLinea, &$estado)
    {
        $sSalida = '';
        $n = strlen($sLinea);
        for ($i = 0; $i < $n; $i++) {
            $c = $sLinea[$i];
            if ($estado['enBloque'] > 0) {
                if (substr($sLinea, $i, 3) == '--;') {
                    $estado['enBloque']--;
                    $i += 2;
                } elseif (substr($sLinea, $i, 3) == ';--' && substr($sLinea, $i + 3, 1) != '-') {
                    $estado['enBloque']++;
                    $i += 2;
                }
                continue;
            }
            if ($c == '\\' && $i + 1 < $n && $sLinea[$i + 1] == ';') {
                $sSalida .= ';';
                $i++;
                continue;
            }
            if ($c == ';') {
                if (substr($sLinea, $i, 3) == ';--' && substr($sLinea, $i + 3, 1) != '-') {
                    $estado['enBloque']++;
                    $i += 2;
                    continue;
                }
                break;  // rest of the line is a comment
            }
            $sSalida .= $c;
        }
        return $sSalida;
    }
}
