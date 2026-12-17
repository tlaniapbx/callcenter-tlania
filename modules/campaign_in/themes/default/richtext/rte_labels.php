<?php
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
 * Textos en inglés de la barra y de los diálogos del editor de guion
 * (richtext_compressed.js y sus ventanas *.htm). index.php los traduce con
 * _tr(); rte_labels.js los cambia en la página y rte_dialog_labels.js en
 * cada ventana.
 * EN: English texts of the script editor toolbar and dialogs
 * EN: (richtext_compressed.js and its *.htm windows). index.php translates
 * EN: them with _tr(); rte_labels.js applies them to the page and
 * EN: rte_dialog_labels.js to each window.
 */
return array(
    // Botones: atributos title y alt
    // EN: Buttons: title and alt attributes
    'Add Image', 'Align Left', 'Align Right', 'Background Color', 'Bold',
    'Center', 'Copy', 'Cut', 'Decrease Font Size', 'Horizontal Rule',
    'Increase Font Size', 'Indent', 'Insert Link', 'Insert Special Character',
    'Insert Table', 'Italic', 'Justify Full', 'Ordered List', 'Outdent',
    'Paste', 'Redo', 'Remove Formatting', 'Remove Link', 'Spell Check',
    'Strikethrough', 'Subscript', 'Superscript', 'Text Color', 'Underline',
    'Undo', 'Unordered List',
    // Listas Estilo, Fuente y Tamaño
    // EN: Style, Font and Size lists
    '[Style]', '[Font]', '[Size]', 'Paragraph', 'Heading 1', 'Heading 2',
    'Heading 3', 'Heading 4', 'Heading 5', 'Heading 6', 'Address', 'Formatted',
    // Ventana Insertar enlace (insert_link.htm)
    // EN: Insert Link window (insert_link.htm)
    'Tip:', 'To insert an email link, start your URL with "mailto:"', 'URL:',
    'Text:', 'Target:', '_blank', '_parent', '_self', '_top', 'Cancel',
    'Please enter a url.', 'Please enter link text.',
    // Ventana Insertar tabla (insert_table.htm)
    // EN: Insert Table window (insert_table.htm)
    'Rows:', 'Columns:', 'Table width:', 'pixels', 'percent',
    'Border thickness:', 'Cell padding:', 'Cell spacing:',
    // Ventana Caracteres especiales (insert_special_char.htm)
    // EN: Special Characters window (insert_special_char.htm)
    'RTE Special Characters',
    // Preguntas y avisos en la página del editor (rte_labels.js)
    // EN: Prompts and alerts on the editor page (rte_labels.js)
    'Enter Image URL:', 'Enter URL',
    'Your browser blocked the editor window. Allow pop-up windows for this site and try again.',
    'Your browser checks the spelling while you type: misspelled words are underlined.',
);
