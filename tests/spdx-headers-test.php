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
 * Deterministic audit test for Tlania PBX copyright and SPDX license headers
 * across modified upstream files and newly authored Tlania files.
 *
 *   php tests/spdx-headers-test.php
 *
 * Never reads git history or a fixed commit. Exits 0 when every check passes.
 */
error_reporting(E_ALL);
ini_set('display_errors', 'stderr');

$GLOBALS['failures'] = 0;
$GLOBALS['checked'] = 0;

function fail($msg)
{
    fwrite(STDERR, "FAIL: $msg\n");
    $GLOBALS['failures']++;
}

function checkHeader($relPath, $expectedKind, $expectedSpdx = NULL, $mustPreserveRegex = NULL)
{
    $root = dirname(__DIR__);
    $full = $root.'/'.$relPath;
    $GLOBALS['checked']++;
    if (!is_file($full)) {
        fail("$relPath: file missing");
        return;
    }
    $raw = file_get_contents($full);
    if ($raw === FALSE) {
        fail("$relPath: unreadable");
        return;
    }

    // No UTF-8 BOM before shebang / <?php / <?xml
    if (substr($raw, 0, 3) === "\xEF\xBB\xBF") {
        fail("$relPath: unexpected UTF-8 BOM at start of file");
    }

    $lines = preg_split('/\r?\n/', $raw, 65);
    $head = implode("\n", array_slice($lines, 0, 60));
    $line1 = isset($lines[0]) ? $lines[0] : '';
    $line2 = isset($lines[1]) ? $lines[1] : '';

    // 1. Placement / opening syntax checks
    $ext = strtolower(pathinfo($relPath, PATHINFO_EXTENSION));
    $base = basename($relPath);
    if ($base === 'dialerd' || $base === 'issabel-callcenter-local-dnc') {
        if (strpos($line1, '#!/usr/bin/php') !== 0) {
            fail("$relPath: line 1 must keep #!/usr/bin/php shebang (got: $line1)");
        }
        if (trim($line2) !== '<?php') {
            fail("$relPath: line 2 must be <?php (got: $line2)");
        }
    } elseif ($ext === 'php' || $ext === 'lang') {
        if (strpos($line1, '<?php') !== 0) {
            fail("$relPath: line 1 must start with <?php with zero leading whitespace (got: $line1)");
        }
    } elseif ($ext === 'sh' || in_array($relPath, array('debian/rules', 'debian/postinst', 'debian/prerm', 'debian/postrm', 'setup/dialer_process/callcenter_dialer'), TRUE)) {
        if (strpos($line1, '#!') !== 0) {
            fail("$relPath: line 1 must preserve #! shebang (got: $line1)");
        }
    } elseif ($ext === 'xml') {
        if (strpos($line1, '<?xml') !== 0) {
            fail("$relPath: line 1 must preserve <?xml declaration");
        }
    } elseif ($ext === 'tpl') {
        if (strpos(ltrim($line1), '{*') !== 0) {
            fail("$relPath: Smarty .tpl header must use {* ... *} comments (got: $line1)");
        }
    } elseif ($ext === 'sql') {
        if (strpos($line1, '--') !== 0) {
            fail("$relPath: SQL header must use -- comments");
        }
    }

    // 2. Required Tlania + SPDX markers in top 60 lines
    if (strpos($head, 'Tlania PBX') === FALSE) {
        fail("$relPath: missing 'Tlania PBX' header");
        return;
    }
    if (strpos($head, 'SPDX-FileCopyrightText: 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>') === FALSE) {
        fail("$relPath: missing Tlania SPDX-FileCopyrightText");
    }

    $spdxCount = preg_match_all('/SPDX-License-Identifier:\s*([^\r\n*]+)/', $head, $spdxMatches);
    if ($spdxCount !== 1) {
        fail("$relPath: expected exactly 1 SPDX-License-Identifier in header, found $spdxCount");
    } else {
        $actualSpdx = trim($spdxMatches[1][0]);
        $allowed = array('GPL-2.0-only', 'GPL-2.0-or-later', 'BSD-3-Clause', 'LGPL-2.1-only', 'MIT', 'MIT OR GPL-2.0-or-later');
        if (!in_array($actualSpdx, $allowed, TRUE)) {
            fail("$relPath: unexpected SPDX-License-Identifier '$actualSpdx'");
        }
        if ($expectedSpdx !== NULL && $actualSpdx !== $expectedSpdx) {
            fail("$relPath: expected SPDX '$expectedSpdx', got '$actualSpdx'");
        }
    }

    // Check no duplicate Tlania header blocks in top 120 lines (comment lines only)
    $top120 = implode("\n", array_slice(preg_split('/\r?\n/', $raw, 125), 0, 120));
    if (preg_match_all('/^[ \t*#{-]*https:\/\/github\.com\/tlaniapbx[ \t]*$/m', $top120) > 1) {
        fail("$relPath: duplicate Tlania header block detected");
    }

    // 3. Modified vs New specific assertions
    if ($expectedKind === 'modified' || $expectedKind === 'third-party') {
        if (strpos($head, 'Modifications Copyright (C) 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>') === FALSE) {
            fail("$relPath: modified file missing 'Modifications Copyright (C) 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>'");
        }
        if (!preg_match('/Modified for Tlania: first modification (\d{4}-\d{2}-\d{2}), last modification (\d{4}-\d{2}-\d{2})\./', $head, $dm)) {
            fail("$relPath: missing 'Modified for Tlania: first modification YYYY-MM-DD, last modification YYYY-MM-DD.'");
        } elseif ($dm[1] > $dm[2]) {
            fail("$relPath: first modification {$dm[1]} is after last modification {$dm[2]}");
        }
    } elseif ($expectedKind === 'new') {
        if (strpos($head, 'Copyright (C) 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>') === FALSE) {
            fail("$relPath: new Tlania file missing Copyright (C) 2026 Evert Daniel Romero Garrido");
        }
    }

    // 4. Preserve upstream / third-party copyright text
    if ($mustPreserveRegex !== NULL && !preg_match($mustPreserveRegex, $raw)) {
        fail("$relPath: original copyright/license attribution missing (pattern: $mustPreserveRegex)");
    }
}

$root = dirname(__DIR__);

// 1. VERSION must stay plain version string (no comments)
$ver = trim((string)file_get_contents($root.'/VERSION'));
if (!preg_match('/^[0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9.]+)?$/', $ver)) {
    fail("VERSION corrupted: '$ver'");
}

// 2. All 31 modules/*/lang/es.lang (modified upstream)
foreach (glob($root.'/modules/*/lang/es.lang') as $f) {
    $rel = substr($f, strlen($root) + 1);
    checkHeader($rel, 'modified', 'GPL-2.0-only', '/Palosanto Solutions|Issabel Foundation/i');
}

// 3. Key modified upstream PHP, JS, CSS, TPL, SH, SQL, XML, YML files
$modifiedUpstream = array(
    'setup/dialer_process/dialer/dialerd' => '/Palosanto Solutions/i',
    'setup/dialer_process/dialer/CampaignProcess.class.php' => '/Palosanto Solutions/i',
    'setup/dialer_process/dialer/AMIEventProcess.class.php' => '/Palosanto Solutions/i',
    'setup/dialer_process/dialer/AsteriskCompat.class.php' => '/Issabel Foundation|PaloSanto Solutions/i',
    'setup/dialer_process/dialer/ECCPConn.class.php' => '/Palosanto Solutions/i',
    'setup/dialer_process/dialer/SQLWorkerProcess.class.php' => '/Palosanto Solutions/i',
    'setup/dialer_process/dialer/Llamada.class.php' => '/Palosanto Solutions/i',
    'setup/dialer_process/dialer/Agente.class.php' => '/Palosanto Solutions/i',
    'setup/dialer_process/dialer/ListaAgentes.class.php' => '/Palosanto Solutions/i',
    'setup/dialer_process/dialer/ConfigDB.class.php' => '/Palosanto Solutions/i',
    'setup/dialer_process/dialer/eccp-cert.sh' => NULL,
    'setup/usr/bin/issabel-callcenter-local-dnc' => NULL,
    'setup/installer.php' => '/Palosanto Solutions/i',
    'setup/call_center.sql' => NULL,
    'menu.xml' => NULL,
    '.github/workflows/build-rpm.yml' => NULL,
    'modules/agent_console/index.php' => '/Palosanto Solutions/i',
    'modules/agent_console/libs/paloSantoConsola.class.php' => '/Palosanto Solutions/i',
    'modules/agent_console/themes/default/agent_console.tpl' => '/Palosanto Solutions/i',
    'modules/agent_console/themes/default/login_agent.tpl' => '/Palosanto Solutions/i',
    'modules/agent_console/themes/default/css/issabel-callcenter.css' => NULL,
    'modules/agent_console/themes/default/js/javascript.js' => NULL,
    'modules/cb_extensions/libs/Agentes.class.php' => '/Palosanto Solutions/i',
    'modules/campaign_out/index.php' => '/Palosanto Solutions/i',
    'modules/campaign_monitoring/themes/default/js/javascript.js' => NULL,
    'modules/campaign_monitoring/themes/default/css/styles.css' => NULL,
    'modules/campaign_monitoring/themes/default/informacion_campania.tpl' => NULL,
    'modules/calls_detail/index.php' => '/Palosanto Solutions/i',
    'modules/calls_detail/themes/default/css/styles.css' => NULL,
    'modules/client/themes/default/form.tpl' => NULL,
    'modules/client/themes/default/js/base.js' => NULL,
    'modules/form_designer/themes/default/form.tpl' => NULL,
    'modules/form_designer/themes/default/css/styles.css' => NULL,
    'modules/graphic_calls/index.php' => '/Palosanto Solutions/i',
    'modules/graphic_calls/themes/default/filter-graphic-calls.tpl' => NULL,
    'modules/rep_agents_monitoring/themes/default/js/javascript.js' => NULL,
    'modules/rep_incoming_calls_monitoring/themes/default/js/javascript.js' => NULL,
    'modules/rep_incoming_campaigns_panel/themes/default/js/javascript.js' => NULL,
    'modules/rep_incoming_campaigns_panel/themes/default/css/styles.css' => NULL,
    'modules/rep_incoming_campaigns_panel/themes/default/informacion_campania.tpl' => NULL,
    'modules/rep_outgoing_campaigns_panel/themes/default/js/javascript.js' => NULL,
    'modules/rep_outgoing_campaigns_panel/themes/default/css/styles.css' => NULL,
    'modules/rep_outgoing_campaigns_panel/themes/default/informacion_campania.tpl' => NULL,
);
foreach ($modifiedUpstream as $rel => $pat) {
    checkHeader($rel, 'modified', 'GPL-2.0-only', $pat);
}

// 4. All 9 third-party modified files (exact third-party license preservation)
$thirdParty = array(
    'modules/agent_console/libs/JSON.php'                                    => array('BSD-3-Clause', '/Migurski/i'),
    'setup/dialer_process/dialer/phpagi.php'                                 => array('LGPL-2.1-only', '/Matthew Asham|David Eder/i'),
    'modules/agent_console/themes/default/css/layout-default-latest.css'     => array('MIT OR GPL-2.0-or-later', '/Fabrizio Balliano|Kevin Dalman/i'),
    'modules/campaign_monitoring/themes/default/js/ember-1.5.1.min.js'       => array('MIT', '/Tilde Inc/i'),
    'modules/rep_incoming_campaigns_panel/themes/default/js/ember-1.5.1.min.js' => array('MIT', '/Tilde Inc/i'),
    'modules/rep_outgoing_campaigns_panel/themes/default/js/ember-1.5.1.min.js' => array('MIT', '/Tilde Inc/i'),
    'modules/campaign_in/themes/default/richtext/rte.css'                    => array('GPL-2.0-or-later', NULL),
    'modules/campaign_out/themes/default/richtext/rte.css'                   => array('GPL-2.0-or-later', NULL),
    'modules/queues/themes/default/richtext/rte.css'                         => array('GPL-2.0-or-later', NULL),
);
foreach ($thirdParty as $rel => $spec) {
    checkHeader($rel, 'third-party', $spec[0], $spec[1]);
}

// 5. Newly created Tlania files (packaging, installer, libs, CI, tests)
$newTlania = array(
    'build/tlania/install-tlania-callcenter.sh',
    'build/tlania/update-tlania-callcenter.sh',
    'build/tlania/remove-tlania-callcenter.sh',
    'debian/rules',
    'debian/postinst',
    'debian/prerm',
    'debian/postrm',
    'setup/dialer_process/callcenter_dialer',
    'setup/dialer_process/tlania-dialer.service',
    'setup/tlania-dialer.logrotate',
    'setup/tlania-sse.conf',
    'modules/agent_console/libs/callcenter_db.lib.php',
    'modules/agent_console/libs/phpagi_asmanager.lib.php',
    '.github/workflows/ci-debian13.yml',
);
foreach (glob($root.'/tests/*.{php,sh}', GLOB_BRACE) as $f) {
    $newTlania[] = substr($f, strlen($root) + 1);
}
foreach (glob($root.'/tests/lab/*.{php,sh}', GLOB_BRACE) as $f) {
    $newTlania[] = substr($f, strlen($root) + 1);
}
$newTlania = array_values(array_unique($newTlania));
foreach ($newTlania as $rel) {
    checkHeader($rel, 'new', 'GPL-2.0-or-later', NULL);
}

// 6. Extracted dialer helpers with Issabel/PaloSanto heritage
checkHeader('setup/dialer_process/dialer/AMIManagerConf.class.php', 'modified', 'GPL-2.0-only', '/Issabel Foundation|PaloSanto/i');
checkHeader('setup/dialer_process/dialer/PBXConfig.class.php', 'modified', 'GPL-2.0-only', '/Palosanto Solutions/i');

// 7. Also validate EVERY remaining file in modules/ and setup/ that has a Tlania PBX header
$it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($root));
foreach ($it as $fi) {
    if (!$fi->isFile()) continue;
    $rel = substr($fi->getPathname(), strlen($root) + 1);
    if (preg_match('#^(\.git|odd|docs|patches|build/5\.0|tests/fixtures)/#', $rel)) continue;
    if (in_array($rel, array('debian/changelog', 'debian/control', 'debian/copyright', 'debian/module.conf', 'debian/source/format', 'VERSION', '.gitignore', 'debian/.gitignore'), TRUE)) continue;
    if (in_array(strtolower($fi->getExtension()), array('md', 'hlp', 'png', 'gif', 'jpg', 'svg', 'txt'), TRUE)) continue;
    $raw = file_get_contents($fi->getPathname());
    if ($raw !== FALSE && strpos($raw, 'https://github.com/tlaniapbx') !== FALSE) {
        if (!isset($modifiedUpstream[$rel]) && !isset($thirdParty[$rel]) && !in_array($rel, $newTlania, TRUE)
            && !preg_match('#^modules/[^/]+/lang/es\.lang$#', $rel)
            && $rel !== 'setup/dialer_process/dialer/AMIManagerConf.class.php'
            && $rel !== 'setup/dialer_process/dialer/PBXConfig.class.php') {
            $kind = (strpos($raw, 'Modifications Copyright (C) 2026') !== FALSE) ? 'modified' : 'new';
            checkHeader($rel, $kind, NULL, NULL);
        }
    }
}

echo "Checked {$GLOBALS['checked']} files, failures: {$GLOBALS['failures']}\n";
exit($GLOBALS['failures'] === 0 ? 0 : 1);
