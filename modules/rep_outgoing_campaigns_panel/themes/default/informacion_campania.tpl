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

{* Error message DIV *}
<div
    id="issabel-callcenter-error-message"
    class="ui-state-error ui-corner-all">
    <p>
        <span class="ui-icon ui-icon-alert" style="float: left; margin-right: .3em;"></span>
        <span id="issabel-callcenter-error-message-text"></span>
    </p>
</div>
<div id="outgoingCampaignsPanelApp">

{* Shift filter panel *}
<div id="outgoingShiftFilterPanel" style="margin-bottom: 12px; padding: 10px 12px; background: var(--tl-subtle, #F0F4F2); color: var(--tl-text, #17212B); border: 1px solid var(--tl-outline, #D7DFDC); border-radius: var(--tl-radius, 8px); display: flex; flex-wrap: wrap; align-items: center; gap: 8px 12px;">
    <label for="outgoingShiftFromHour" style="font-weight: bold;">{$LABEL_SHIFT_FROM}:</label>
    <select id="outgoingShiftFromHour" style="margin-right: 12px;">
        {foreach from=$HOURS_ARRAY item=hour}
        <option value="{$hour}">{$hour}:00</option>
        {/foreach}
    </select>
    <label for="outgoingShiftToHour" style="font-weight: bold;">{$LABEL_SHIFT_TO}:</label>
    <select id="outgoingShiftToHour" style="margin-right: 12px;">
        {foreach from=$HOURS_ARRAY item=hour}
        <option value="{$hour}">{$hour}:00</option>
        {/foreach}
    </select>
    <button id="applyOutgoingShiftFilter" type="button" class="ui-button ui-widget ui-state-default ui-corner-all" style="padding: 4px 12px;">{$LABEL_APPLY}</button>
    <span id="outgoingShiftRangeIndicator" style="margin-left: 8px; font-style: italic; color: var(--tl-text-muted, #52616B); font-family: var(--tl-mono, 'IBM Plex Mono', ui-monospace, 'SFMono-Regular', Menlo, Consolas, monospace);"></span>
</div>

{* Stats counters - outgoing campaigns only *}
<table width="100%" id="outgoingStatsTable">
    <tr>
        <td><b>{$ETIQUETA_TOTAL_LLAMADAS}:</b></td>
        <td id="outgoing_stat_total">0</td>
        <td><b>{$ETIQUETA_LLAMADAS_COLA}:</b></td>
        <td id="outgoing_stat_onqueue">0</td>
        <td><b>{$ETIQUETA_LLAMADAS_EXITO}:</b></td>
        <td id="outgoing_stat_success">0</td>
    </tr>
    <tr>
        <td><b>{$ETIQUETA_LLAMADAS_SINRASTRO}:</b></td>
        <td id="outgoing_stat_losttrack">0</td>
        <td><b>{$ETIQUETA_LLAMADAS_ABANDONADAS}:</b></td>
        <td id="outgoing_stat_abandoned">0</td>
        <td><b>{$ETIQUETA_LLAMADAS_TERMINADAS}:</b></td>
        <td id="outgoing_stat_finished">0</td>
    </tr>
    <tr>
        <td><b>{$ETIQUETA_PROMEDIO_DURAC_LLAM}:</b></td>
        <td id="outgoing_stat_avgduration">00:00:00</td>
        <td><b>{$ETIQUETA_MAX_DURAC_LLAM}:</b></td>
        <td id="outgoing_stat_maxduration">00:00:00</td>
        <td></td>
        <td></td>
    </tr>
</table>
<br><br>
{* Active calls and Agents tables *}
<table width="100%" class="panel-tables-layout"><tr>
    <td width="50%" style="vertical-align: top;">
        <div style="text-align: center;"><b>{$ETIQUETA_LLAMADAS_MARCANDO}:</b></div>
        <br>
        <table class="titulo">
            <tr>
                <td width="20%" nowrap="nowrap">{$ETIQUETA_CAMPANIA}</td>
                <td width="15%" nowrap="nowrap">{$ETIQUETA_ESTADO}</td>
                <td width="25%" nowrap="nowrap">{$ETIQUETA_NUMERO_TELEFONO}</td>
                <td width="25%" nowrap="nowrap">{$ETIQUETA_TRONCAL}</td>
                <td width="15%" nowrap="nowrap">{$ETIQUETA_DESDE}</td>
            </tr>
        </table>
        <div class="llamadas" id="outgoingActiveCallsContainer" style="min-height: 240px; max-height: clamp(280px, 48vh, 520px);">
            <table>
                <tbody id="outgoingActiveCallsBody">
                </tbody>
            </table>
        </div>
    </td>
    <td width="50%" style="vertical-align: top;">
        <div style="text-align: center;"><b>{$ETIQUETA_AGENTES}:</b></div>
        <br>
        <table class="titulo">
            <tr>
                <td width="18%" nowrap="nowrap">{$ETIQUETA_CAMPANIA}</td>
                <td width="15%" nowrap="nowrap">{$ETIQUETA_AGENTE}</td>
                <td width="12%" nowrap="nowrap">{$ETIQUETA_ESTADO}</td>
                <td width="20%" nowrap="nowrap">{$ETIQUETA_NUMERO_TELEFONO}</td>
                <td width="20%" nowrap="nowrap">{$ETIQUETA_TRONCAL}</td>
                <td width="15%" nowrap="nowrap">{$ETIQUETA_DESDE}</td>
            </tr>
        </table>
        <div class="llamadas" id="outgoingAgentsContainer" style="min-height: 240px; max-height: clamp(280px, 48vh, 520px);">
            <table>
                <tbody id="outgoingAgentsBody">
                </tbody>
            </table>
        </div>
    </td>
</tr></table>

</div>
