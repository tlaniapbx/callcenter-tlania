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
 * Traduce la barra del editor de guion después de rte.build(). El editor
 * (richtext_compressed.js) escribe sus textos en inglés; labels trae cada
 * texto en inglés con su traducción (ver rte_labels.php).
 * EN: Translates the script editor toolbar after rte.build(). The editor
 * EN: (richtext_compressed.js) writes its texts in English; labels maps each
 * EN: English text to its translation (see rte_labels.php).
 */
function rteTranslateToolbar(rteID, labels)
{
    if (!labels) return;
    var tr = function (s) {
        return Object.prototype.hasOwnProperty.call(labels, s) ? labels[s] : s;
    };
    ['toolbar1_', 'toolbar2_'].forEach(function (prefix) {
        var bar = document.getElementById(prefix + rteID);
        if (!bar) return;
        var imgs = bar.querySelectorAll('img.rteImage');
        for (var i = 0; i < imgs.length; i++) {
            var t = imgs[i].getAttribute('title');
            if (t !== null) {
                imgs[i].setAttribute('title', tr(t));
                imgs[i].setAttribute('alt', tr(t));
            }
        }
    });

    // Estilo: "Paragraph <p>" pasa a "Párrafo <p>"; la etiqueta HTML se
    // conserva porque es el valor de la opción.
    // EN: Style: "Paragraph <p>" becomes "Párrafo <p>"; the HTML tag is kept
    // EN: because it is the option value.
    var sel = document.getElementById('formatblock_' + rteID);
    if (sel) {
        for (var j = 0; j < sel.options.length; j++) {
            var o = sel.options[j];
            if (o.value === '') {
                o.text = tr('[Style]');
            } else {
                var suffix = ' ' + o.value;
                var name = o.text.slice(-suffix.length) === suffix
                    ? o.text.slice(0, -suffix.length) : o.text;
                o.text = tr(name) + suffix;
            }
        }
    }
    var lists = { fontname_: ['Font', '[Font]'], fontsize_: ['Size', '[Size]'] };
    for (var p in lists) {
        var s = document.getElementById(p + rteID);
        if (!s) continue;
        for (var k = 0; k < s.options.length; k++) {
            if (s.options[k].value === lists[p][0]) s.options[k].text = tr(lists[p][1]);
        }
    }
}
