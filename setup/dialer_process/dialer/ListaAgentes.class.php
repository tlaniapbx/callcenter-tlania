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
  $Id: Llamada.class.php,v 1.48 2009/03/26 13:46:58 alex Exp $ */

class ListaAgentes implements IteratorAggregate
{
    private $_tuberia;
    private $_log;
    private $_compat = NULL; // AsteriskCompat, for the SIP/ -> PJSIP/ alias (D5)

    private $_agentes = array();
    private $_indices = array(
        'agentchannel'  =>  array(),    // agent->channel agent channel (Agent/9000)
                                        // agent->channel canal de agente (Agent/9000)
        'uniqueidlogin' =>  array(),    // agent->Uniqueid uniqueid of call used for agent login
                                        // agent->Uniqueid uniqueid de llamada usada para login de agente
        'uniqueidlink'  =>  array(),    // agent->UniqueidAgente uniqueid of leg linked with attended call
                                        // agent->UniqueidAgente uniqueid de pata enlazada con llamada atendida
        'extension'     =>  array(),    // agent->extension extension (SIP/1064) that initiated the login call
                                        // agent->extension extensión (SIP/1064) que inició la llamada de login
    );

    function __construct($tuberia, $log)
    {
    	$this->_tuberia = $tuberia;
        $this->_log = $log;
    }

    function numLlamadas() { return count($this->_agentes); }

    function setCompat($compat) { $this->_compat = $compat; }

    function nuevoAgente($idAgente, $iNumero, $sNombre, $bEstatus, $sType)
    {
        $o = new Agente($this, $idAgente, $iNumero, $sNombre, $bEstatus, $sType,
            $this->_tuberia, $this->_log);
        $this->_agentes[] = $o;
        return $o;
    }

    function getIterator(): Traversable {
        return new ArrayIterator($this->_agentes);
    }

    function agregarIndice($sIndice, $key, Agente $obj)
    {
        if (!isset($this->_indices[$sIndice]))
            die(__METHOD__.' - índice no implementado: '.$sIndice);
        $this->_indices[$sIndice][$key] = $obj;
    }

    function removerIndice($sIndice, $key)
    {
        if (!isset($this->_indices[$sIndice]))
            die(__METHOD__.' - índice no implementado: '.$sIndice);
        unset($this->_indices[$sIndice][$key]);
    }

    function buscar($sIndice, $key, $bExacto = FALSE)
    {
        if (!isset($this->_indices[$sIndice]))
            die(__METHOD__.' - índice no implementado: '.$sIndice);
        if (isset($this->_indices[$sIndice][$key]))
            return $this->_indices[$sIndice][$key];

        /* Sin chan_sip (Asterisk 21+) un agente SIP/<ext> se agrega a las
         * colas como PJSIP/<ext> (decisión D5), así que los eventos AMI lo
         * reportan con ese nombre. Si no existe un agente con el nombre
         * PJSIP/<ext> exacto, se prueba el nombre lógico SIP/<ext>.
         * EN: Without chan_sip (Asterisk 21+) a SIP/<ext> agent is added to
         * queues as PJSIP/<ext> (decision D5), so AMI events report it under
         * that name. When no agent has the exact PJSIP/<ext> name, the
         * logical SIP/<ext> name is tried. $bExacto skips this alias. */
        if (!$bExacto && !is_null($this->_compat)
            && ($sIndice == 'agentchannel' || $sIndice == 'extension')) {
            $sAlias = $this->_compat->getSipAliasForChannel($key);
            if (!is_null($sAlias) && isset($this->_indices[$sIndice][$sAlias]))
                return $this->_indices[$sIndice][$sAlias];
        }
        return NULL;
    }

    function remover(Agente $obj)
    {
        foreach (array_keys($this->_agentes) as $k) {
            if ($this->_agentes[$k] === $obj) {
                unset($this->_agentes[$k]);
                if (isset($this->_indices['agentchannel'][$obj->channel]))
                    unset($this->_indices['agentchannel'][$obj->channel]);
                if (isset($this->_indices['uniqueidlogin'][$obj->Uniqueid]))
                    unset($this->_indices['uniqueidlogin'][$obj->Uniqueid]);
                if (isset($this->_indices['uniqueidlink'][$obj->UniqueidAgente]))
                    unset($this->_indices['uniqueidlink'][$obj->UniqueidAgente]);
                if (isset($this->_indices['extension'][$obj->extension]))
                    unset($this->_indices['extension'][$obj->extension]);
            }
        }
    }

    function dump($log)
    {
        foreach ($this->_agentes as &$agente) $agente->dump($log);
    }
}
?>