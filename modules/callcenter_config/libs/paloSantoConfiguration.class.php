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
  $Id: default.conf.php,v 1.1 2008-09-03 01:09:56 Alex Villacís Lasso Exp $ */

class paloSantoConfiguration {
    public $_DB;
    public $errMsg;

    public function __construct($pDB)
    {
        // Se recibe como parámetro una referencia a una conexión paloDB
        if (is_object($pDB)) {
            $this->_DB =& $pDB;
            $this->errMsg = $this->_DB->errMsg;
        } else {
            $dsn = (string)$pDB;
            $this->_DB = new paloDB($dsn);

            if ($this->_DB->connStatus) {
                // paloDB pone connStatus en TRUE cuando falla la conexión
                // EN: paloDB sets connStatus to TRUE when the connection fails
                $this->errMsg = $this->_DB->errMsg;
            }
        }
    }

    function ObtainConfiguration()
    {
        $listaConf = $this->_DB->fetchTable('SELECT config_key, config_value FROM valor_config');
        if (is_array($listaConf)) {
            $t = array(
                'asterisk.asthost' => '127.0.0.1',
                'asterisk.astuser' => '',
                'asterisk.astpass' => '',
                'asterisk.duracion_sesion' => '0',
                'dialer.llamada_corta' => '10',
                'dialer.tiempo_contestar' => '8',
                'dialer.debug' => '0',
                'dialer.allevents' => '0',
                'dialer.relatedevents' => '0',
                'dialer.overcommit' => '0',
                'dialer.qos' => '0.97',
                'dialer.predictivo' => '1',
                'dialer.timeout_originate' => '0',
            );
            foreach ($listaConf as $tupla) $t[$tupla[0]] = $tupla[1];
            $listaConf = $t;
            $listaConf['dialer.qos'] *= 100.0;
        } else {
            // No se pudo leer valor_config: se informa el error en vez de
            // devolver una configuración vacía
            // EN: valor_config could not be read: report the error instead
            // of returning an empty configuration
            $this->errMsg = $this->_DB->errMsg;
            return FALSE;
        }
        return $listaConf;
    }

    function SaveConfiguration($config)
    {
        $bContinuar = TRUE;
        foreach ($config as $dbfield => $valor) {
            if ($dbfield == 'dialer.qos') $valor /= 100.0;
            $bContinuar = $this->_DB->genQuery('DELETE FROM valor_config WHERE config_key = ?', array($dbfield));
            if (!$bContinuar) {
                $this->errMsg = $this->_DB->errMsg;
                break;
            }
            if ($dbfield == 'dialer.debug' || $dbfield == 'dialer.allevents' || $dbfield == 'dialer.relatedevents') {
                if ($valor) {
                    $bContinuar = $this->_DB->genQuery(
                        'INSERT INTO valor_config (config_key, config_value) VALUES (?, ?)', 
                        array($dbfield, 1));
                }
            } else {
                $bContinuar = $this->_DB->genQuery(
                    'INSERT INTO valor_config (config_key, config_value) VALUES (?, ?)', 
                    array($dbfield, $valor));
            }
            if (!$bContinuar) {
                $this->errMsg = $this->_DB->errMsg;
                break;
            }
        }
        return $bContinuar;
    }

    /* EN: Tlania PBX is detected by /etc/tlania.conf, as elsewhere in the
     * module. There the dialer is the tlania-dialer systemd unit; start and
     * stop go through the root-owned tlania-helper program callcenter_dialer
     * (installed by build/tlania/install-tlania-callcenter.sh), because
     * /usr/sbin/tlania-service only starts/stops a fixed list of platform
     * services. sudoers already allows the web user to run tlania-helper. */
    public $sTlaniaConf = '/etc/tlania.conf';
    const TLANIA_DIALER_UNIT = 'tlania-dialer.service';
    const TLANIA_DIALER_HELPER = 'callcenter_dialer';

    function isTlania()
    {
        return file_exists($this->sTlaniaConf);
    }

    /* EN: Runs one fixed shell command. Separate method so a test can record
     * the command lines without running them. Returns the exit code. */
    function runCommand($sCmd, &$output)
    {
        $output = array();
        $retval = 1;
        exec($sCmd, $output, $retval);
        return $retval;
    }

    function getStatusDialer($pd)
    {
        /* EN: On Tlania the unit is Type=simple, so ask systemd for its state
         * (a read-only query, no sudo needed). Fall back to dialerd.pid when
         * systemctl is not usable. */
        if ($this->isTlania() && is_executable('/usr/bin/systemctl')) {
            $output = NULL;
            return ($this->runCommand(
                '/usr/bin/systemctl is-active --quiet '.self::TLANIA_DIALER_UNIT,
                $output) == 0);
        }

         // Determinar el status del dialer, verificando el archivo dialerd.pid
        $bDialerActivo = FALSE;
        if (file_exists($pd)) {
            $pid = file_get_contents($pd);
            $regs = NULL;
            if (preg_match('/^([[:digit:]]+)/', $pid, $regs)) {
                if (file_exists("/proc/$regs[1]")) {
                    $bDialerActivo = TRUE;
                }
            } else {
                $bDialerActivo = TRUE;
            }
        }
        return $bDialerActivo;
    }

    /* EN: Command line that starts ($bNuevoEstado TRUE) or stops the dialer. */
    function dialerCommand($bNuevoEstado)
    {
        if ($this->isTlania()) {
            return 'sudo -n -u root /usr/sbin/tlania-helper '.self::TLANIA_DIALER_HELPER.' '.
                ($bNuevoEstado ? 'start' : 'stop').' 2>&1';
        }
        if ($bNuevoEstado) {
            if (file_exists('/etc/init.d/generic-cloexec')) {
                return 'sudo -u root service generic-cloexec issabeldialer start 1>/dev/null 2>/dev/null';
            } else {
                return 'sudo -u root service issabeldialer start 1>/dev/null 2>/dev/null';
            }
        } else {
            return 'sudo -u root service issabeldialer stop';
        }
    }

    /* EN: Starts or stops the dialer. Returns TRUE on success; on failure
     * returns FALSE, sets errMsg and logs the exit code and output. */
    function setStatusDialer($bNuevoEstado)
    {
        $output = NULL;
        $sCmd = $this->dialerCommand($bNuevoEstado);
        $retval = $this->runCommand($sCmd, $output);
        if ($retval != 0) {
            $this->errMsg = 'Dialer '.($bNuevoEstado ? 'start' : 'stop').
                " failed (exit code $retval)".
                (empty($output) ? '' : ': '.implode(' ', $output));
            error_log('callcenter_config: '.$this->errMsg);
            return FALSE;
        }
        return TRUE;
    }
}
?>
