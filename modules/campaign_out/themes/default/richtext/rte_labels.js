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
    // Las ventanas del editor (rte_dialog_labels.js) leen aquí sus textos.
    // EN: The editor windows (rte_dialog_labels.js) read their texts here.
    window.rteLabels = labels;
    rteTranslateDialogs(rteID, tr);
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

/*
 * Reemplaza las funciones del editor que preguntan o avisan con textos en
 * inglés fijos en richtext_compressed.js. Hacen lo mismo que las originales,
 * con los textos traducidos.
 * EN: Replaces the editor functions that prompt or alert with English texts
 * EN: hard-coded in richtext_compressed.js. They behave like the originals,
 * EN: with the texts translated.
 */
function rteTranslateDialogs(rteID, tr)
{
    var blocked = 'Your browser blocked the editor window. Allow pop-up windows for this site and try again.';
    // page puede ser una función: así lee selectionText después de setRange().
    // EN: page may be a function, so it reads selectionText after setRange().
    var openDialog = function (rte, page, name, width, height) {
        setRange(rte);
        currentRTE = rte;
        if (typeof page === 'function') page = page();
        var win = popUpWin(includesPath + page, name, width, height, '');
        if (win) {
            setTimeout(function () { win.focus(); }, 100);
        } else {
            alert(tr(blocked));
        }
        return win;
    };

    window.addImage = function (rte) {
        var imagePath = prompt(tr('Enter Image URL:'), 'http://');
        if (imagePath !== null && imagePath !== '') {
            rteCommand(rte, 'InsertImage', imagePath);
        }
    };
    window.dlgInsertLink = function (rte) {
        if (cmdInsertHTMLEnabled) {
            openDialog(rte, function () { return 'insert_link.htm?selectionText=' + selectionText; },
                'InsertLink', 360, 180);
        } else {
            var url = prompt(tr('Enter URL'), 'http://');
            if (url !== null && url !== '') rteCommand(rte, 'createlink', url);
        }
    };
    window.dlgInsertTable = function (rte) {
        openDialog(rte, 'insert_table.htm', 'InsertTable', 360, 180);
    };
    window.dlgInsertSpecialChar = function (rte) {
        openDialog(rte, 'insert_special_char.htm', 'InsertSpecialChar', 360, 250);
    };

    // La revisión original usaba ieSpell, un complemento de Internet Explorer;
    // en otros navegadores solo mostraba un error. Ahora activa la revisión
    // del propio navegador, que subraya las palabras con error.
    // EN: The original check used ieSpell, an Internet Explorer add-on; in
    // EN: other browsers it only showed an error. It now turns on the
    // EN: browser's own spell check, which underlines misspelled words.
    window.checkspell = function () {
        var frame = document.getElementById(rteID);
        var doc = frame && (frame.contentDocument || (frame.contentWindow && frame.contentWindow.document));
        if (doc && doc.body) {
            doc.body.spellcheck = true;
            doc.body.focus();
        }
        alert(tr('Your browser checks the spelling while you type: misspelled words are underlined.'));
    };
}
