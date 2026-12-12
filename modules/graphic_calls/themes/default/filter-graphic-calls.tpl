{*
 * Tlania PBX
 * Open Source IP Telephony and Unified Communications
 * https://github.com/tlaniapbx
 * Based on Issabel 5
 *
 * Modifications Copyright (C) 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 * Modified for Tlania: first modification 2026-12-12, last modification 2026-12-12.
 *
 * SPDX-FileCopyrightText: 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 * SPDX-License-Identifier: GPL-2.0-only
 *}

    <table width='100%' border='0'>
        <tr>
            <td align='left'>
                <table>
                <tr>
                    <td class='letra12'>{$fecha_ini.LABEL}<span  class='required'>*</span></td>
                    <td>{$fecha_ini.INPUT}</td>
                    <td class='letra12'>{$fecha_fin.LABEL}<span  class='required'>*</span></td>
                    <td>{$fecha_fin.INPUT}</td>
                    <td class='letra12' colspan="2">&nbsp;</td>
                    <td><input type='submit' name='submit_fecha' value='{$LABEL_FIND}' class='button' /></td>
                </tr>
                <tr>
                    <td class='letra12' align='left'>{$tipo.LABEL}</td>
                    <td>{$tipo.INPUT}</td>
                    <td class='letra12' align='left'>{$estado.LABEL}</td>
                    <td>{$estado.INPUT}</td>
                    <td class='letra12' align='left'>{$queue.LABEL}</td>
                    <td>{$queue.INPUT}</td>
                    <td class='letra12'>&nbsp;</td>
                </tr>
                </table>
            </td>
        </tr>
    </table>

