<?php
/*
 * Tlania PBX
 * Open Source IP Telephony and Unified Communications
 * https://github.com/tlaniapbx
 * Based on Issabel 5
 *
 * Modifications Copyright (C) 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 * Modified for Tlania: first modification 2026-12-11, last modification 2026-12-12.
 *
 * SPDX-FileCopyrightText: Copyright (c) 2006 Palosanto Solutions S. A.
 * SPDX-FileCopyrightText: The Initial Developer of the Original Code is PaloSanto Solutions
 * SPDX-FileCopyrightText: 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 * SPDX-License-Identifier: GPL-2.0-only
 */

/* vim: set expandtab tabstop=4 softtabstop=4 shiftwidth=4:
 Codificación: UTF-8
+----------------------------------------------------------------------+
| Issabel version 0.8                                                  |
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

class paloSantoDontCall
{
    private $_db;
    private $_stmt;
    public $errMsg;

    function __construct($pDB)
    {
        $this->_stmt = array();
        if (is_object($pDB)) {
            $this->_db =& $pDB;
            $this->errMsg = $this->_db->errMsg;
        } else {
            $dsn = (string)$pDB;
            $this->_db = new paloDB($dsn);
            if (!$this->_db->connStatus) {
                $this->errMsg = $this->_db->errMsg;
            }
        }
    }

    function contarDontCall()
    {
        $tupla = $this->_db->getFirstRowQuery('SELECT COUNT(*) AS N FROM dont_call', TRUE);
        if (!is_array($tupla)) {
            $this->errMsg = $this->_db->errMsg;
            return FALSE;
        }
        return $tupla['N'];
    }

    function listarDontCall($limit = NULL, $offset = 0)
    {
        $sql = 'SELECT id, caller_id, date_income, status FROM dont_call ORDER BY caller_id';
        $param = NULL;
        if (!is_null($limit)) {
            $sql .= ' LIMIT ? OFFSET ?';
            $param[] = $limit;
            $param[] = $offset;
        }
        $recordset = $this->_db->fetchTable($sql, TRUE, $param);
        if (!is_array($recordset)) {
            $this->errMsg = $this->_db->errMsg;
            return NULL;
        }
        return $recordset;
    }

    /**
     * Entry of one number: array(id, caller_id, date_income, status), NULL
     * when the number is not on the list, FALSE on a database error.
     */
    function buscarDontCall($caller_id)
    {
        $tupla = $this->_db->getFirstRowQuery(
            'SELECT id, caller_id, date_income, status FROM dont_call WHERE caller_id = ?',
            TRUE, array($caller_id));
        if (!is_array($tupla)) {
            $this->errMsg = $this->_db->errMsg;
            return FALSE;
        }
        return (count($tupla) > 0) ? $tupla : NULL;
    }

    function borrarDontCall($arrData)
    {
        $this->_db->beginTransaction();
        foreach ($arrData as $id_dnc) {
            $sql = 'UPDATE calls SET dnc = 0 WHERE dnc = 1 AND phone IN '.
                '(SELECT caller_id FROM dont_call WHERE id = ?)';
            if (!$this->_db->genQuery($sql, array($id_dnc))) {
                $this->errMsg = $this->_db->errMsg;
                $this->_db->rollBack();
                return FALSE;
            }
            $sql = 'DELETE FROM dont_call WHERE id = ?';
            if (!$this->_db->genQuery($sql, array($id_dnc))) {
                $this->errMsg = $this->_db->errMsg;
                $this->_db->rollBack();
                return FALSE;
            }
        }
        $this->_db->commit();
        return TRUE;
    }

    private function _insertarNumero($dnc, &$loadReport)
    {
        if (count($this->_stmt) <= 0) {
            $this->_stmt['SELECT'] = $this->_db->conn->prepare(
                'SELECT id, status FROM dont_call WHERE caller_id = ?');
            $this->_stmt['UPDATE'] = $this->_db->conn->prepare(
                'UPDATE dont_call SET status = "A" WHERE id = ?');
            $this->_stmt['INSERT'] = $this->_db->conn->prepare(
                'INSERT INTO dont_call (caller_id, date_income, status) VALUES (?, NOW(), "A")');
        }

        $r = $this->_stmt['SELECT']->execute(array($dnc));
        if (!$r) {
            $this->errMsg = print_r($this->_stmt['SELECT']->errorInfo(), TRUE);
            return FALSE;
        }
        $tupla = $this->_stmt['SELECT']->fetch(PDO::FETCH_ASSOC);
        $this->_stmt['SELECT']->closeCursor();

        if (is_array($tupla) && count($tupla) > 0) {
            // Número ya ha sido insertado
            // EN: Number has already been inserted
            if ($tupla['status'] != 'A') {
                // Activar número, si estaba inactivo
                // EN: Activate number if it was inactive
                if (!$this->_stmt['UPDATE']->execute(array($tupla['id']))) {
                    $this->errMsg = print_r($this->_stmt['UPDATE']->errorInfo(), TRUE);
                    return FALSE;
                }
            }
        } else {
            // Número debe de insertarse
            // EN: Number must be inserted
            if (!$this->_stmt['INSERT']->execute(array($dnc))) {
                $this->errMsg = print_r($this->_stmt['INSERT']->errorInfo(), TRUE);
                return FALSE;
            }
            $loadReport['inserted']++;
        }
        return TRUE;
    }

    function insertarNumero($dnc)
    {
        $loadReport = array('inserted' => 0);
        return $this->_insertarNumero($dnc, $loadReport);
    }

    function cargarArchivo($sArchivo, $callback = NULL)
    {
        $hArchivo = @fopen($sArchivo, 'r');
        if (!$hArchivo) {
            $this->errMsg = _tr('Failed to open file');
            return NULL;
        }

        $loadReport = array(
            'total'     =>  0,  // Total de líneas procesadas // EN: Total processed lines
            'inserted'  =>  0,  // Total de registros nuevos (no existentes) // EN: Total new records (non-existent)
            'rejected'  =>  0,  // Total de registros rechazados // EN: Total rejected records
        );

        while (!feof($hArchivo)) {
            // fgetcsv() returns FALSE at end of file and array(NULL) for a blank line
            $t = fgetcsv($hArchivo, 0, ',', '"', '\\');
            if (is_array($t) && count($t) > 0 && trim((string)$t[0]) != '') {
                if (ctype_digit($t[0])) {
                    if (!$this->_insertarNumero($t[0], $loadReport)) {
                        $loadReport = NULL;
                        break;
                    }
                } else {
                    $loadReport['rejected']++;
                }
                $loadReport['total']++;

                if (!is_null($callback) && $loadReport['total'] % 1000 == 0) {
                    call_user_func($callback, $loadReport);
                }
            }
        }
        fclose($hArchivo);
        return $loadReport;
    }
}
?>
