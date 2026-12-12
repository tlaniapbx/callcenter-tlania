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
 * Credential lookup check for modules/agent_console/libs/issabel2.lib.php,
 * run on the Tlania VM with php-cli. Prints "key=value" lines and exits 1 on
 * a failed check or any PHP notice, warning or deprecation. Secrets are never
 * printed: passwords are compared by length and hash, the DSN is masked.
 *
 *   runuser -u asterisk -- php credential-lookup-test.php framework
 *       Loads libs/misc.lib.php first (as the web does), then the bundled
 *       lib, and checks obtenerClaveAMIAdmin() against amiadminpwd in
 *       /etc/tlania.conf plus the 'asteriskuser' password/DSN against
 *       /etc/amportal.conf.
 *   runuser -u asterisk -- php credential-lookup-test.php bundled
 *       Same checks with only the bundled lib loaded (its fallbacks).
 *   runuser -u www-data -- php credential-lookup-test.php missing
 *       Bundled lib only, run as a user that cannot read /etc/tlania.conf or
 *       /etc/amportal.conf: generarDSNSistema('asteriskuser', ...) and
 *       obtenerClaveConocidaMySQL('asteriskuser') must return NULL and
 *       obtenerClaveAMIAdmin() must return '' without any notice.
 */
error_reporting(E_ALL);
ini_set('display_errors', 'stderr');
$GLOBALS['php_errors'] = 0;
set_error_handler(function ($errno, $errstr, $errfile, $errline) {
    $GLOBALS['php_errors']++;
    fwrite(STDERR, "PHP error [$errno] $errstr at $errfile:$errline\n");
    return TRUE;
});

$sModo = isset($argv[1]) ? $argv[1] : '';
if (!in_array($sModo, array('framework', 'bundled', 'missing'))) {
    fwrite(STDERR, "usage: php credential-lookup-test.php framework|bundled|missing\n");
    exit(2);
}
chdir('/var/www/html');
if ($sModo == 'framework') require_once 'libs/misc.lib.php';
require_once 'modules/agent_console/libs/issabel2.lib.php';

// Independent reader of "key = value" files (does not reuse the lib).
function leer_referencia($sArchivo, $sClave)
{
    if (!is_readable($sArchivo)) return NULL;
    foreach (file($sArchivo) as $sLinea) {
        if (preg_match('/^\s*'.preg_quote($sClave, '/').'\s*=\s*(.*?)\s*$/', $sLinea, $regs))
            return $regs[1];
    }
    return NULL;
}

$bOk = TRUE;
function check($sNombre, $bValor)
{
    global $bOk;
    echo "$sNombre=".($bValor ? 'yes' : 'no')."\n";
    if (!$bValor) $bOk = FALSE;
}

echo "mode=$sModo\n";
$sAmi = obtenerClaveAMIAdmin();
$sPass = obtenerClaveConocidaMySQL('asteriskuser');
$sDSN = generarDSNSistema('asteriskuser', 'asterisk');
echo "dsn=".(is_null($sDSN) ? 'NULL' : preg_replace('#^(\w+://[^:@/]*):[^@]*@#', '$1:****@', $sDSN))."\n";

if ($sModo == 'missing') {
    check('dsn_is_null', is_null($sDSN));
    check('asteriskuser_pass_is_null', is_null($sPass));
    check('ami_is_empty', $sAmi === '');
} else {
    $sRefAmi = leer_referencia('/etc/tlania.conf', 'amiadminpwd');
    check('ami_nonempty', is_string($sAmi) && $sAmi !== '');
    check('ami_length_match', !is_null($sRefAmi) && strlen($sAmi) === strlen($sRefAmi));
    check('ami_hash_match', !is_null($sRefAmi) && hash('sha256', $sAmi) === hash('sha256', $sRefAmi));
    $sRefPass = leer_referencia('/etc/amportal.conf', 'AMPDBPASS');
    check('asteriskuser_pass_match', !is_null($sPass) && $sPass === $sRefPass);
    $sRefDSN = leer_referencia('/etc/amportal.conf', 'AMPDBENGINE').'://'.
        rawurlencode((string)leer_referencia('/etc/amportal.conf', 'AMPDBUSER')).':'.
        rawurlencode((string)$sRefPass).'@'.
        leer_referencia('/etc/amportal.conf', 'AMPDBHOST').'/asterisk';
    check('dsn_match', !is_null($sDSN) && $sDSN === $sRefDSN);
}
check('no_php_errors', $GLOBALS['php_errors'] == 0);
echo 'result='.($bOk ? 'PASS' : 'FAIL')."\n";
exit($bOk ? 0 : 1);
