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
  $Id: AbstractProcess.class.php,v 1.2 2008/09/08 18:29:36 alex Exp $ */

class AbstractProcess
{
    function inicioPostDemonio($infoConfig, &$oMainLog)
    {
        throw new Exception("AbstractProcess::inicioPostDemonio() llamado sin sobrecarga");
                                // called without overload
    }

    function procedimientoDemonio()
    {
        throw new Exception("AbstractProcess::procedimientoDemonio() llamado sin sobrecarga");
                                    // called without overload
    }

    function limpiezaDemonio($signum)
    {
        throw new Exception("AbstractProcess::limpiezaDemonio() llamado sin sobrecarga");
                                // called without overload
    }

    function demonioSoportaReconfig()
    {
        return FALSE;
    }

    function reinicioDemonio($param)
    {
        throw new Exception("AbstractProcess::reinicioDemonio() llamado sin sobrecarga");
                                // called without overload
    }
}
?>
