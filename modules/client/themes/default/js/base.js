/*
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
 */

function validarFile(archivo)
{
    if(!archivo) {
        alert("Debe seleccionar un archivo");
        return false;
    }else {
        return confirm('¿Está seguro de subir la información escogida?');
    }
}
