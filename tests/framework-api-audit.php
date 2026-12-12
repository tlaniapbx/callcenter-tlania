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
 * Framework API audit for the Call Center module on Tlania.
 *
 * Run on the Tlania VM (no credentials needed, nothing is written):
 *   php tests/framework-api-audit.php [--libs=/var/www/html/libs] [--verbose] [path...]
 *
 * Loads the installed framework libraries (paloSantoDB, paloSantoGrid,
 * paloSantoForm, paloSantoACL, paloSantoConfig, misc.lib.php and the Smarty
 * wrapper handed to modules) and compares every call the module makes into
 * them, found with the PHP tokenizer, against the real signatures obtained by
 * reflection:
 *   - global functions: must be a PHP built-in, defined by the module, or
 *     defined by a loaded framework lib with an acceptable argument count;
 *   - methods on receivers assigned "new <FrameworkClass>" (per file) and on
 *     $smarty: the method must exist and accept the argument count;
 *   - static calls <FrameworkClass>::method();
 *   - module functions/classes must not redeclare framework ones, and every
 *     include of a framework lib name must resolve to the framework copy.
 * Other framework libs the module includes as "libs/<file>" are loaded too, so
 * their functions resolve. Calls in branches that only run on pre-Issabel-2
 * frameworks are listed in $legacy with the reason they are harmless; they
 * are reported but do not fail the audit.
 * Exits 1 when any call is unresolved, 2 on setup errors, 0 otherwise.
 * Default paths: modules/, setup/installer.php, setup/usr/bin/.
 */

$repo = dirname(__DIR__);
$libs = '/var/www/html/libs';
$verbose = FALSE;
$paths = array();
foreach (array_slice($argv, 1) as $a) {
    if (strpos($a, '--libs=') === 0) $libs = rtrim(substr($a, 7), '/');
    elseif ($a == '--verbose' || $a == '-v') $verbose = TRUE;
    else $paths[] = $a;
}
if (count($paths) == 0)
    $paths = array("$repo/modules", "$repo/setup/installer.php", "$repo/setup/usr/bin");

// Libraries audited, in report order. Smarty is the object modules receive.
$libFiles = array(
    'paloSantoDB'     => 'paloSantoDB.class.php',
    'paloSantoGrid'   => 'paloSantoGrid.class.php',
    'paloSantoForm'   => 'paloSantoForm.class.php',
    'paloSantoACL'    => 'paloSantoACL.class.php',
    'paloSantoConfig' => 'paloSantoConfig.class.php',
    'misc.lib.php'    => 'misc.lib.php',
    'Smarty'          => 'TlaniaSmarty.class.php',
);
$classLib = array(
    'paloDB' => 'paloSantoDB', 'paloSantoGrid' => 'paloSantoGrid', 'paloForm' => 'paloSantoForm',
    'paloACL' => 'paloSantoACL', 'paloConfig' => 'paloSantoConfig', 'TlaniaSmarty' => 'Smarty',
);
// Functions reported as their own line in the summary.
$ownLine = array('_tr', 'load_language_module');
// file => framework symbol => why the mismatch is harmless.
$legacyReason = 'only reached when paloSantoGrid::setURL() is missing ($bIssabelNuevo false, pre-Issabel-2 framework); dead on Tlania';
$legacy = array(
    'modules/calls_detail/index.php' => array('paloSantoGrid::fetchGridPDF' => $legacyReason, 'paloSantoGrid::fetchGridXLS' => $legacyReason),
    'modules/reports_break/index.php' => array('paloSantoGrid::fetchGridPDF' => $legacyReason, 'paloSantoGrid::fetchGridXLS' => $legacyReason),
    'modules/rep_trunks_used_per_hour/index.php' => array('paloSantoGrid::calculatePagination' => $legacyReason),
);

// ---- load the framework -----------------------------------------------------
$builtinFunctions = array_flip(get_defined_functions()['internal']);
$builtinClasses = array_flip(array_map('strtolower', get_declared_classes()));
if (!is_dir($libs)) { fwrite(STDERR, "framework libs not found: $libs\n"); exit(2); }
chdir(dirname($libs));      // framework libs use paths relative to the web root
error_reporting(E_ALL & ~E_DEPRECATED);
foreach ($libFiles as $lib => $f) {
    if (!is_file("$libs/$f")) { fwrite(STDERR, "missing framework lib: $libs/$f\n"); exit(2); }
    require_once "$libs/$f";
}
// Other framework libs the module includes by their framework path.
$files = sourceFiles($paths);
$extraLibs = array();
foreach ($files as $f) {
    preg_match_all('#\b(?:require|include)(?:_once)?\s*\(?\s*["\']libs/([\w.-]+\.php)["\']#', file_get_contents($f), $m);
    foreach ($m[1] as $lf) if (!in_array($lf, $libFiles) && is_file("$libs/$lf")) $extraLibs[$lf] = TRUE;
}
ksort($extraLibs);
foreach (array_keys($extraLibs) as $lf) require_once "$libs/$lf";
foreach (array_keys($classLib) as $c) {
    if (!class_exists($c, FALSE)) { fwrite(STDERR, "framework class $c not declared\n"); exit(2); }
}
$fwFunctions = array();     // lowercase name => ReflectionFunction
foreach (get_defined_functions()['user'] as $fn) {
    $rf = new ReflectionFunction($fn);
    if (strpos(realpath($rf->getFileName()), realpath($libs)) === 0) $fwFunctions[$fn] = $rf;
}
$fwClassesLc = array();
foreach (get_declared_classes() as $c) {
    $rc = new ReflectionClass($c);
    if (!$rc->isInternal() && strpos(realpath($rc->getFileName()), realpath($libs)) === 0)
        $fwClassesLc[strtolower($c)] = $c;
}

// ---- tokenizer helpers --------------------------------------------------------
function sourceFiles($paths)
{
    $out = array();
    foreach ($paths as $p) {
        if (is_file($p)) { $out[] = $p; continue; }
        if (!is_dir($p)) continue;
        $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($p, FilesystemIterator::SKIP_DOTS));
        foreach ($it as $f) {
            $n = $f->getPathname();
            if (preg_match('/\.(php|inc)$/', $n) || (is_file($n) && strpos(file_get_contents($n, FALSE, NULL, 0, 64), '<?php') !== FALSE && strpos($n, '/bin/') !== FALSE))
                $out[] = $n;
        }
    }
    sort($out);
    return array_values(array_unique($out));
}

function significant($code)
{
    $t = array();
    foreach (token_get_all($code) as $tok) {
        if (is_array($tok) && in_array($tok[0], array(T_WHITESPACE, T_COMMENT, T_DOC_COMMENT))) continue;
        $t[] = $tok;
    }
    return $t;
}
function tid($tok) { return is_array($tok) ? $tok[0] : $tok; }
function tstr($tok) { return is_array($tok) ? $tok[1] : $tok; }

// Number of arguments of the call whose "(" is at $i, or NULL when unknown (spread).
function argCount($t, $i)
{
    $depth = 0; $n = 0; $any = FALSE; $lastComma = FALSE;
    for ($k = $i; $k < count($t); $k++) {
        $s = tstr($t[$k]);
        if (in_array($s, array('(', '[', '{')) || tid($t[$k]) == T_CURLY_OPEN || tid($t[$k]) == T_DOLLAR_OPEN_CURLY_BRACES) { $depth++; if ($k == $i) continue; }
        elseif (in_array($s, array(')', ']', '}'))) { $depth--; if ($depth == 0) break; }
        if ($depth == 1 && $k > $i) {
            if (tid($t[$k]) == T_ELLIPSIS) return NULL;
            if ($s == ',') { $n++; $lastComma = TRUE; continue; }
            $any = TRUE; $lastComma = FALSE;
        } elseif ($depth > 1) { $any = TRUE; $lastComma = FALSE; }
    }
    if (!$any) return 0;
    return $lastComma ? $n : $n + 1;
}

function signature($r)
{
    $p = array();
    foreach ($r->getParameters() as $pp) {
        $s = ($pp->isPassedByReference() ? '&' : '').($pp->isVariadic() ? '...' : '').'$'.$pp->getName();
        if ($pp->isDefaultValueAvailable()) $s .= ' = '.var_export($pp->getDefaultValue(), TRUE);
        $p[] = $s;
    }
    return '('.implode(', ', $p).')';
}

// NULL when $argc fits, else the reason.
function argProblem($r, $argc)
{
    if (is_null($argc)) return NULL;
    if ($argc < $r->getNumberOfRequiredParameters())
        return "too few arguments: $argc given, ".$r->getNumberOfRequiredParameters().' required';
    if (!$r->isVariadic() && $argc > $r->getNumberOfParameters() && !preg_match('/func_get_args|func_num_args/', implode('', array_slice(file($r->getFileName()), $r->getStartLine() - 1, $r->getEndLine() - $r->getStartLine() + 1))))
        return "too many arguments: $argc given, at most ".$r->getNumberOfParameters().' accepted';
    return NULL;
}

// ---- pass 1: what the module defines -----------------------------------------
$tokens = array();
$moduleFunctions = array();     // lowercase => file:line
$problems = array();
$shadowDecls = array();         // module copies of framework classes: array(file, class, line)
foreach ($files as $f) {
    $t = significant(file_get_contents($f));
    $tokens[$f] = $t;
    $depth = 0; $classDepth = -1;
    for ($i = 0; $i < count($t); $i++) {
        $id = tid($t[$i]); $s = tstr($t[$i]);
        if ($s == '{' || $id == T_CURLY_OPEN || $id == T_DOLLAR_OPEN_CURLY_BRACES) $depth++;
        elseif ($s == '}') { $depth--; if ($depth == $classDepth) $classDepth = -1; }
        if (in_array($id, array(T_CLASS, T_INTERFACE, T_TRAIT)) && isset($t[$i + 1]) && tid($t[$i + 1]) == T_STRING
            && !($i > 0 && tid($t[$i - 1]) == T_DOUBLE_COLON)) {
            $c = tstr($t[$i + 1]);
            $classDepth = $depth;
            if (isset($fwClassesLc[strtolower($c)]))
                $shadowDecls[] = array($f, $fwClassesLc[strtolower($c)], $t[$i + 1][2]);
        }
        if ($id == T_FUNCTION && $classDepth < 0 && isset($t[$i + 1]) && tid($t[$i + 1]) == T_STRING) {
            $fn = strtolower(tstr($t[$i + 1]));
            $moduleFunctions[$fn] = substr($f, strlen($repo) + 1).':'.$t[$i + 1][2];
            if (isset($fwFunctions[$fn])) {
                // Allowed only when guarded by function_exists().
                $guarded = preg_match('/function_exists\s*\(\s*[\'"]'.preg_quote($fn, '/').'[\'"]/i', file_get_contents($f));
                if (!$guarded) $problems[] = array($moduleFunctions[$fn], "module redeclares framework function $fn()");
            }
        }
    }
}

// ---- module copies of framework classes ---------------------------------------
// Tlania's paloSantoNavigation::includeModule() puts modules/<module>/libs first
// on include_path, so inside module M a bare require "X.php" (also one made by
// a framework lib) loads modules/M/libs/X.php when it exists. A module copy of a
// framework class is acceptable when it is API-compatible with the framework
// class and no page loads both copies (a fatal class redeclaration).

// Literal include targets of a PHP source: array(target, topLevel, function).
function includeTargets($code)
{
    $t = significant($code); $out = array(); $depth = 0; $fn = ''; $fnDepth = -1;
    for ($i = 0; $i < count($t); $i++) {
        $id = tid($t[$i]); $s = tstr($t[$i]);
        if ($s == '{' || $id == T_CURLY_OPEN || $id == T_DOLLAR_OPEN_CURLY_BRACES) $depth++;
        elseif ($s == '}') { $depth--; if ($depth == $fnDepth) { $fn = ''; $fnDepth = -1; } }
        if ($id == T_FUNCTION && isset($t[$i + 1]) && tid($t[$i + 1]) == T_STRING && $fnDepth < 0) { $fn = tstr($t[$i + 1]); $fnDepth = $depth; }
        if (!in_array($id, array(T_REQUIRE, T_REQUIRE_ONCE, T_INCLUDE, T_INCLUDE_ONCE))) continue;
        $expr = '';
        for ($k = $i + 1; $k < count($t) && tstr($t[$k]) != ';'; $k++) $expr .= tstr($t[$k]);
        $expr = trim($expr, " ()");
        if (preg_match('/^["\']([^"\']+)["\']$/', $expr, $m)) $target = $m[1];
        elseif (preg_match('/^"([^"]*)"$/', $expr, $m) || preg_match('/["\']([^"\']*)["\']\s*$/', $expr, $m)) $target = $m[1];
        else continue;
        $out[] = array($target, $depth == 0, $fn);
    }
    return $out;
}
$fwIncludes = array();      // framework lib basename => includeTargets()
foreach (glob("$libs/*.php") as $lf) $fwIncludes[basename($lf)] = includeTargets(file_get_contents($lf));
$moduleIncludes = array();
foreach ($files as $f) $moduleIncludes[$f] = includeTargets(file_get_contents($f));

// Public API of a class declared in $file, read in a separate PHP process.
function classApi($file, $class)
{
    $code = 'error_reporting(0); require $argv[1]; $o = array(); $r = new ReflectionClass($argv[2]);'
          . 'foreach ($r->getMethods(ReflectionMethod::IS_PUBLIC) as $m) $o[strtolower($m->getName())] = array($m->getNumberOfRequiredParameters(), $m->isVariadic() ? 99 : $m->getNumberOfParameters());'
          . 'echo json_encode($o);';
    $out = shell_exec(escapeshellarg(PHP_BINARY).' -r '.escapeshellarg($code).' '.escapeshellarg($file).' '.escapeshellarg($class));
    return json_decode((string)$out, TRUE);
}

$shadowReport = array();
foreach ($shadowDecls as $d) {
    list($f, $c, $line) = $d;
    $rel = substr($f, strlen($repo) + 1);
    $base = basename($f);
    $fwFile = (new ReflectionClass($c))->getFileName();
    $owner = preg_match('#^modules/([^/]+)/libs/[^/]+$#', $rel, $m) ? $m[1] : NULL;
    // Framework libs that would pick this copy through include_path (bare name).
    $bareLoaders = array();
    foreach ($fwIncludes as $lf => $incs) foreach ($incs as $inc) if ($inc[0] == $base) $bareLoaders[$lf] = TRUE;
    // Framework libs that load the framework copy by its framework path.
    $fwLoaders = array(basename($fwFile) => array(TRUE, ''));
    foreach ($fwIncludes as $lf => $incs) foreach ($incs as $inc)
        if ($inc[0] == 'libs/'.basename($fwFile) || substr($inc[0], -strlen('/libs/'.basename($fwFile))) == '/libs/'.basename($fwFile))
            $fwLoaders[$lf] = array($inc[1], $inc[2]);
    $loadedIn = array(); $notes = array();
    foreach (glob("$repo/modules/*", GLOB_ONLYDIR) as $dir) {
        $n = basename($dir);
        $copy = FALSE; $fwTop = array(); $fwLazy = array();
        foreach ($files as $g) {
            if (strpos($g, "$dir/") !== 0) continue;
            foreach ($moduleIncludes[$g] as $inc) {
                $target = str_replace('$module_name', $n, $inc[0]);
                $tb = basename($target);
                if (preg_match('#(^|/)'.preg_quote($rel, '#').'$#', $target)
                    || ($n == $owner && $target == $base)) $copy = TRUE;
                if (preg_match('#^libs/([^/]+)$#', $target, $mm) && isset($fwIncludes[$mm[1]])) {
                    $lib = $mm[1];
                    if (isset($bareLoaders[$lib])) {
                        if ($n == $owner) $copy = TRUE; else $fwTop[] = $lib;
                    }
                    if (isset($fwLoaders[$lib])) {
                        if ($fwLoaders[$lib][0]) $fwTop[] = $lib; else $fwLazy[] = "$lib ".$fwLoaders[$lib][1].'()';
                    }
                }
            }
        }
        if (!$copy) continue;
        $loadedIn[] = $n;
        if ($fwTop) $problems[] = array("$rel:$line", "module $n loads this copy of $c and also the framework copy through ".implode(', ', array_unique($fwTop)).' (class redeclaration)');
        if ($fwLazy) $notes[] = "$n: framework lazily loads its copy in ".implode(', ', array_unique($fwLazy)).', reached only by that method';
    }
    if ($loadedIn) {
        $mine = classApi($f, $c); $theirs = classApi($fwFile, $c);
        if (!is_array($mine) || !is_array($theirs)) $problems[] = array("$rel:$line", "cannot reflect $c to compare it with $fwFile");
        else foreach ($theirs as $meth => $sig) {
            if (!isset($mine[$meth])) $problems[] = array("$rel:$line", "copy of $c lacks framework method $meth()");
            elseif ($mine[$meth][0] > $sig[0] || $mine[$meth][1] < $sig[1]) $problems[] = array("$rel:$line", "copy of $c::$meth() takes {$mine[$meth][0]}..{$mine[$meth][1]} arguments, framework {$sig[0]}..{$sig[1]}");
        }
    }
    $shadowReport[] = array($rel, $c, $fwFile, $loadedIn, $notes);
}

// ---- pass 2: calls -------------------------------------------------------------
$usage = array();       // lib => key => array(signature, calls, minArgc, maxArgc, file)
$accepted = array();
$skippedReceivers = 0;
function record(&$usage, $lib, $key, $r, $argc)
{
    if (!isset($usage[$lib][$key])) $usage[$lib][$key] = array(signature($r), 0, PHP_INT_MAX, -1, $r->getFileName());
    $u =& $usage[$lib][$key];
    $u[1]++;
    if (!is_null($argc)) { $u[2] = min($u[2], $argc); $u[3] = max($u[3], $argc); }
}
foreach ($tokens as $f => $t) {
    $rel = substr($f, strlen($repo) + 1);
    // Receiver typing for this file: "$x = new C" / "$this->p = new C".
    $types = array('$smarty' => array('TlaniaSmarty'));
    for ($i = 0; $i < count($t); $i++) {
        if (tid($t[$i]) != T_NEW || !isset($t[$i + 1])) continue;
        $c = tstr($t[$i + 1]);
        $k = $i - 1;
        if ($k >= 0 && tstr($t[$k]) == '&') $k--;
        if ($k < 1 || tstr($t[$k]) != '=') continue;
        $k--;
        if (tid($t[$k]) == T_STRING && $k >= 2 && tid($t[$k - 1]) == T_OBJECT_OPERATOR && tstr($t[$k - 2]) == '$this')
            $recv = '$this->'.tstr($t[$k]);
        elseif (tid($t[$k]) == T_VARIABLE && !($k > 0 && in_array(tid($t[$k - 1]), array(T_OBJECT_OPERATOR, T_DOUBLE_COLON))))
            $recv = tstr($t[$k]);
        else continue;
        $types[$recv][] = (tid($t[$i + 1]) == T_STRING || tid($t[$i + 1]) == T_NAME_FULLY_QUALIFIED) ? ltrim($c, '\\') : '?';
    }
    for ($i = 0; $i < count($t); $i++) {
        $id = tid($t[$i]);
        // Method call: RECV -> name (
        if ($id == T_STRING && isset($t[$i + 1]) && tstr($t[$i + 1]) == '(' && $i >= 2 && tid($t[$i - 1]) == T_OBJECT_OPERATOR) {
            if (tid($t[$i - 2]) == T_VARIABLE && !($i >= 3 && in_array(tid($t[$i - 3]), array(T_OBJECT_OPERATOR, T_DOUBLE_COLON))))
                $recv = tstr($t[$i - 2]);
            elseif (tid($t[$i - 2]) == T_STRING && $i >= 4 && tid($t[$i - 3]) == T_OBJECT_OPERATOR && tstr($t[$i - 4]) == '$this'
                    && !($i >= 5 && in_array(tid($t[$i - 5]), array(T_OBJECT_OPERATOR, T_DOUBLE_COLON))))
                $recv = '$this->'.tstr($t[$i - 2]);
            else continue;
            if (!isset($types[$recv])) continue;
            $cls = array_unique($types[$recv]);
            $fw = array_values(array_filter($cls, function ($c) use ($classLib) { return isset($classLib[$c]); }));
            if (count($fw) == 0) continue;
            if (count($fw) != count($cls)) { $skippedReceivers++; continue; }   // also a non-framework class: cannot tell
            $m = tstr($t[$i]); $argc = argCount($t, $i + 1);
            $hit = NULL; $why = array();
            foreach ($fw as $c) {
                if (method_exists($c, $m)) {
                    $rm = new ReflectionMethod($c, $m);
                    $p = argProblem($rm, $argc);
                    if (is_null($p)) { $hit = $rm; break; }
                    $why[] = "$c::$m".signature($rm).": $p";
                } elseif (method_exists($c, '__call')) {
                    $hit = new ReflectionMethod($c, '__call'); break;
                } else $why[] = "$c::$m() does not exist";
            }
            $lib = $classLib[$fw[0]];
            if ($hit) record($usage, $lib, $hit->class.'::'.$m, $hit, $argc);
            elseif (isset($legacy[$rel][$fw[0].'::'.$m])) $accepted[] = array("$rel:".$t[$i][2], "$recv->$m(): ".implode('; ', $why), $legacy[$rel][$fw[0].'::'.$m]);
            else $problems[] = array("$rel:".$t[$i][2], "$recv->$m(): ".implode('; ', $why));
            continue;
        }
        // Static call: Class :: name (
        if ($id == T_STRING && isset($t[$i + 1]) && tstr($t[$i + 1]) == '(' && $i >= 2 && tid($t[$i - 1]) == T_DOUBLE_COLON
            && isset($classLib[tstr($t[$i - 2])])) {
            $c = tstr($t[$i - 2]); $m = tstr($t[$i]); $argc = argCount($t, $i + 1);
            if (!method_exists($c, $m)) { $problems[] = array("$rel:".$t[$i][2], "$c::$m() does not exist"); continue; }
            $rm = new ReflectionMethod($c, $m);
            if ($p = argProblem($rm, $argc)) $problems[] = array("$rel:".$t[$i][2], "$c::$m".signature($rm).": $p");
            else record($usage, $classLib[$c], "$c::$m", $rm, $argc);
            continue;
        }
        // Constructor: new FrameworkClass(
        if ($id == T_NEW && isset($t[$i + 2]) && isset($classLib[tstr($t[$i + 1])]) && tstr($t[$i + 2]) == '(') {
            $c = tstr($t[$i + 1]); $argc = argCount($t, $i + 2);
            $rc = new ReflectionClass($c); $ctor = $rc->getConstructor();
            if ($ctor && ($p = argProblem($ctor, $argc))) $problems[] = array("$rel:".$t[$i + 1][2], "new $c".signature($ctor).": $p");
            elseif ($ctor) record($usage, $classLib[$c], "$c::__construct", $ctor, $argc);
            continue;
        }
        // Global function call: name (
        if (($id == T_STRING || $id == T_NAME_FULLY_QUALIFIED) && isset($t[$i + 1]) && tstr($t[$i + 1]) == '(') {
            $prev = $i > 0 ? tid($t[$i - 1]) : NULL;
            if (in_array($prev, array(T_OBJECT_OPERATOR, T_NULLSAFE_OBJECT_OPERATOR, T_DOUBLE_COLON, T_FUNCTION, T_NEW, T_CONST))) continue;
            if ($i > 1 && tstr($t[$i - 1]) == '&' && tid($t[$i - 2]) == T_FUNCTION) continue;
            $fn = strtolower(ltrim(tstr($t[$i]), '\\'));
            if (isset($builtinFunctions[$fn])) continue;
            // The framework is loaded before any module, so its definition wins
            // over a module fallback guarded by function_exists().
            if (!isset($fwFunctions[$fn]) && isset($moduleFunctions[$fn])) continue;
            if (in_array($fn, array('self', 'parent', 'static', 'fn', 'match'))) continue;
            if (!isset($fwFunctions[$fn])) {
                if (preg_match('/function_exists\s*\(\s*[\'"]'.preg_quote($fn, '/').'[\'"]/i', file_get_contents($f))) continue;
                $problems[] = array("$rel:".$t[$i][2], "$fn() is not a PHP built-in, a module function or a function of the audited framework libs");
                continue;
            }
            $rf = $fwFunctions[$fn]; $argc = argCount($t, $i + 1);
            if ($p = argProblem($rf, $argc)) { $problems[] = array("$rel:".$t[$i][2], "$fn".signature($rf).": $p"); continue; }
            $lib = in_array($fn, $ownLine) ? $fn : (basename($rf->getFileName()) == 'misc.lib.php' ? 'misc.lib.php' : basename($rf->getFileName()));
            record($usage, $lib, $rf->getName(), $rf, $argc);
        }
    }
}

// ---- report -------------------------------------------------------------------
echo 'Framework API audit: PHP '.PHP_VERSION.", libs $libs, ".count($files)." module files\n\n";
$order = array_merge(array_slice(array_keys($libFiles), 0, 6), $ownLine, array('Smarty'), array_keys($extraLibs));
foreach (array_keys($usage) as $l) if (!in_array($l, $order)) $order[] = $l;
printf("%-22s %-50s %8s %6s\n", 'library', 'file on VM', 'symbols', 'calls');
foreach ($order as $lib) {
    $u = isset($usage[$lib]) ? $usage[$lib] : array();
    $calls = 0; foreach ($u as $x) $calls += $x[1];
    if (isset($libFiles[$lib])) $file = "$libs/".$libFiles[$lib];
    elseif (isset($fwFunctions[$lib])) $file = $fwFunctions[$lib]->getFileName();
    elseif (isset($extraLibs[$lib])) $file = "$libs/$lib";
    else $file = $u ? reset($u)[4] : '-';
    printf("%-22s %-50s %8d %6d\n", $lib, $file, count($u), $calls);
}
echo "\nSignatures compared (symbol, framework signature, calls, module argument counts):\n";
foreach ($order as $lib) {
    if (!isset($usage[$lib])) continue;
    ksort($usage[$lib]);
    foreach ($usage[$lib] as $k => $x)
        printf("  %-40s %-60s %4d  argc %s\n", $k, $x[0], $x[1], $x[3] < 0 ? '?' : ($x[2] == $x[3] ? $x[2] : "$x[2]..$x[3]"));
}
if ($shadowReport) {
    echo "\nModule copies of framework classes (include_path puts modules/<module>/libs first):\n";
    foreach ($shadowReport as $r) {
        printf("  %s declares %s (framework: %s): %s\n", $r[0], $r[1], $r[2],
            $r[3] ? 'loaded by '.implode(', ', $r[3]).'; API-compatible check and double-load check run' : 'never loaded');
        foreach ($r[4] as $note) echo "    note: $note\n";
    }
}
if ($verbose) echo "\nReceivers skipped (also assigned a non-framework class): $skippedReceivers\n";
echo "\nAccepted legacy-branch mismatches (harmless): ".count($accepted)."\n";
foreach ($accepted as $p) echo "  $p[0]: $p[1]\n    reason: $p[2]\n";
echo "\nUnresolved calls: ".count($problems)."\n";
foreach ($problems as $p) echo "  $p[0]: $p[1]\n";
exit(count($problems) ? 1 : 0);
