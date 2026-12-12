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

<!-- end of Message board -->
<form method="POST" name="form_formulario">
    <table class="form_designer_layout" width="100%" border="0" cellspacing="0" cellpadding="0" align="center">
        <tr>
            <td>
                <table class="form_designer_actions" width="100%" cellpadding="3" cellspacing="0" border="0">
                    <tr>
                        <td align="left">
                        <input class="button" type="button" name="apply_changes" value="{$SAVE}" />
                        <input class="button" type="submit" name="cancel" value="{$CANCEL}" />
                        </td>
                    </tr>
                </table>
            </td>
        </tr>
        <tr>
            <td>
                <table width="100%" border="0" cellspacing="0" cellpadding="0" class="tabForm">
                    <tr>
                        <td align="right" valign="top">{$form_nombre.LABEL}: <span class="required" {$style_field}>*</span></td>
                        <td valign="top">{$form_nombre.INPUT}</td>
                    </tr>
                    <tr>
                        <td align="right" valign="top">{$form_description.LABEL}:</td>
                        <td valign="top">{$form_description.INPUT}</td>
                    </tr>
                    <tr><td colspan="2">
<div class="formfield_list_wrap">
<table class="formfield_list" border="0" cellspacing="0" cellpadding="0" width="100%" align="center">
<thead>
<tr>
    <td class="formfield_col_order">{$LABEL_ORDER|escape:html}</td>
    <td>{$LABEL_NAME|escape:html}</td>
    <td>{$LABEL_TYPE|escape:html}</td>
    <td>{$LABEL_ENUMVAL|escape:html}</td>
    <td class="formfield_col_actions">&nbsp;</td>
</tr>
</thead>
<tbody id="tbody_fieldlist">
<tr title="{$TOOLTIP_DRAGDROP}">
    <td valign="top"><span class="formfield_order">?</span><input type="hidden" name="formfield_id" value="" /></td>
    <td valign="top" class="formfield_name"><input type="text" name="formfield_name" value="(no name)" placeholder="{$LABEL_NEWFIELD|escape:html}" /></td>
    <td valign="top" class="formfield_type"><select>{$CMB_TIPO}</select></td>
    <td valign="top" class="formfield_enumval">
        <span class="formfield_enumval_wrap">
            <span class="formfield_enumval_passive"></span>
            <div class="formfield_enumval_active">
                <table class="formfield_enumval_table" width="100%" border="0" cellspacing="0" cellpadding="0">
                    <tr>
                        <td rowspan="2" valign="top"><input type="text" name="formfield_enumlist_newitem" id="formfield_enumlist_newitem" value="" /></td>
                        <td valign="top"><input class="button" type="button" name="formfield_additem" value=">>" /></td>
                        <td rowspan="2" valign="top">
                            <select name="formfield_enumlist_items" size="4" class="formfield_enumlist_items"></select>
                        </td>
                    </tr>
                    <tr>
                        <td><input class="button" type="button" name="formfield_delitem" value="<<" /></td>
                    </tr>
                </table>
            </div>
        </span>
    </td>
    <td class="formfield_order formfield_actions"><input class="button" type="button" name="formfield_add" value="{$LABEL_FFADD|escape:html}" /><input class="button" type="button" name="formfield_del" value="{$LABEL_FFDEL|escape:html}" /></td>
</tr>
</tbody>
</table>
</div>
                    </td></tr>
                </table>
            </td>
        </tr>
    </table>
    {$id_formulario.INPUT}
</form>
<script type="text/javascript">
CAMPOS_FORM = {$CAMPOS_FORM};
</script>