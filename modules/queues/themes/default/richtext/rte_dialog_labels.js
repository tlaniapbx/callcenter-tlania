/*
 * Tlania PBX
 * Open Source IP Telephony and Unified Communications
 * https://github.com/tlaniapbx
 * Based on Issabel 5
 *
 * Copyright (C) 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 *
 * SPDX-FileCopyrightText: 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * Traduce una ventana del editor de guion (insert_link.htm, insert_table.htm,
 * insert_special_char.htm). Los textos traducidos vienen de la ventana del
 * editor (window.rteLabels, ver rte_labels.js). Se carga al final del <body>.
 * EN: Translates a script editor window (insert_link.htm, insert_table.htm,
 * EN: insert_special_char.htm). The translated texts come from the editor
 * EN: window (window.rteLabels, see rte_labels.js). Loaded at the end of <body>.
 */
(function () {
    var labels = null;
    try {
        labels = (window.opener && window.opener.rteLabels) || null;
    } catch (e) {
        labels = null;
    }
    if (!labels) return;
    var tr = function (s) {
        return Object.prototype.hasOwnProperty.call(labels, s) ? labels[s] : s;
    };

    document.title = tr(document.title);

    // Textos sueltos: se traduce el texto sin espacios y se conservan los
    // espacios de alrededor.
    // EN: Text nodes: the trimmed text is translated and the surrounding
    // EN: spaces are kept.
    var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null, false);
    var node;
    while ((node = walker.nextNode())) {
        if (node.parentNode && /^(SCRIPT|STYLE)$/.test(node.parentNode.nodeName)) continue;
        var m = /^(\s*)([\s\S]*?)(\s*)$/.exec(node.nodeValue);
        if (m[2] !== '' && Object.prototype.hasOwnProperty.call(labels, m[2])) {
            node.nodeValue = m[1] + labels[m[2]] + m[3];
        }
    }

    var buttons = document.querySelectorAll('input[type=submit], input[type=button]');
    for (var i = 0; i < buttons.length; i++) buttons[i].value = tr(buttons[i].value);

    // Los avisos de la ventana (por ejemplo, «Please enter a url.»).
    // EN: The window's alerts (for example, "Please enter a url.").
    var nativeAlert = window.alert;
    window.alert = function (msg) {
        nativeAlert.call(window, tr(String(msg)));
    };
})();
