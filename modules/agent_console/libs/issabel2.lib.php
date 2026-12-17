<?php
/*
 * Tlania PBX
 * Open Source IP Telephony and Unified Communications
 * https://github.com/tlaniapbx
 * Based on Issabel 5
 *
 * Modifications Copyright (C) 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 * Modified for Tlania: first modification 2026-12-11, last modification 2026-12-17.
 *
 * SPDX-FileCopyrightText: Copyright (c) 2006 Palosanto Solutions S. A.
 * SPDX-FileCopyrightText: The Initial Developer of the Original Code is PaloSanto Solutions
 * SPDX-FileCopyrightText: 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
 * SPDX-License-Identifier: GPL-2.0-only
 */

/* vim: set expandtab tabstop=4 softtabstop=4 shiftwidth=4:
  Codificación: UTF-8
  +----------------------------------------------------------------------+
  | Issabel version 0.5                                                  |f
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
  $Id: new_campaign.php $ */

/**
 * Esta biblioteca contiene funciones que existen en Issabel 2 pero no en
 * Elastix 1.6. De esta manera se puede programar asumiendo un entorno
 * equivalente a Elastix 2. Por medio de las verificaciones de function_exists()
 * se evita declarar la función cuando se ejecuta realmente en Issabel 2.
 *
 * EN: This library contains functions that exist in Issabel 2 but not in
 * Elastix 1.6. This way you can program assuming an environment
 * equivalent to Elastix 2. Through function_exists() checks, the function
 * is avoided from being declared when running actually in Issabel 2.
 */

// Función de conveniencia para pedir traducción de texto, si existe
// EN: Convenience function to request text translation, if it exists
if (!function_exists('_tr')) {
function _tr($s)
{
    global $arrLang;
    return isset($arrLang[$s]) ? $arrLang[$s] : $s;
}
}

/**
* Funcion que sirve para obtener los valores de los parametros de los campos en los
* formularios, Esta funcion verifiva si el parametro viene por POST y si no lo encuentra
* trata de buscar por GET para poder retornar algun valor, si el parametro ha consultar no
* no esta en request retorna null.
*
* EN: Function that serves to obtain the values of the field parameters in forms.
* This function verifies if the parameter comes by POST and if not found, tries to
* search by GET to be able to return some value, if the parameter to query is not
* in request it returns null.
*
* Ejemplo: $nombre = getParameter('nombre');
* EN: Example: $name = getParameter('name');
*/
if (!function_exists('getParameter')) {
    function getParameter($parameter)
    {
        if(isset($_POST[$parameter]))
            return $_POST[$parameter];
        else if(isset($_GET[$parameter]))
            return $_GET[$parameter];
        else
            return null;
    }
}

/**
 * EN: Read one key from a "key = value" configuration file under /etc.
 * Returns NULL (without Notice/Warning) when the file is missing or
 * unreadable, or when the key is absent.
 *
 * @param   string  $sArchivo   File name relative to /etc (e.g. 'tlania.conf')
 * @param   string  $sClave     Key to read
 * @param   string  $ruta_base  Base path for library inclusion
 *
 * @return  mixed   NULL if not available, or the value as a string
 */
if (!function_exists('callcenter_leer_clave_config')) {
function callcenter_leer_clave_config($sArchivo, $sClave, $ruta_base='')
{
    if (!is_readable("/etc/$sArchivo")) return NULL;
    require_once $ruta_base.'libs/paloSantoConfig.class.php';
    $pConfig = new paloConfig("/etc", $sArchivo, "=", "[[:space:]]*=[[:space:]]*");
    $listaParam = $pConfig->leer_configuracion(FALSE);
    if (!is_array($listaParam) || !isset($listaParam[$sClave]['valor']))
        return NULL;
    return $listaParam[$sClave]['valor'];
}
}

/**
 * EN: Read the FreePBX database parameters (AMPDBENGINE, AMPDBUSER,
 * AMPDBPASS, AMPDBHOST). Tries /etc/tlania.conf first, then
 * /etc/amportal.conf. The first file that holds all four keys wins.
 *
 * @return  mixed   NULL if no file holds all keys, or an associative array
 */
if (!function_exists('callcenter_leer_parametros_ampdb')) {
function callcenter_leer_parametros_ampdb($ruta_base='')
{
    $listaClaves = array('AMPDBENGINE', 'AMPDBUSER', 'AMPDBPASS', 'AMPDBHOST');
    foreach (array('tlania.conf', 'amportal.conf') as $sArchivo) {
        $param = array();
        foreach ($listaClaves as $sClave) {
            $sValor = callcenter_leer_clave_config($sArchivo, $sClave, $ruta_base);
            if (is_null($sValor)) { $param = NULL; break; }
            $param[$sClave] = $sValor;
        }
        if (!is_null($param)) return $param;
    }
    return NULL;
}
}

/**
 * Función para obtener la clave MySQL de usuarios bien conocidos de Elastix.
 * Los usuarios conocidos hasta ahora son 'root' (sacada de /etc/issabel.conf)
 * y 'asteriskuser' (sacada de /etc/amportal.conf)
 *
 * EN: Function to obtain the MySQL password of well-known Elastix users.
 * The known users so far are 'root' (taken from /etc/tlania.conf or
 * /etc/issabel.conf) and 'asteriskuser' (taken from /etc/tlania.conf or
 * /etc/amportal.conf)
 *
 * @param   string  $sNombreUsuario     Nombre de usuario para interrogar
 *                                      EN: Username to query
 * @param   string  $ruta_base          Ruta base para inclusión de librerías
 *                                      EN: Base path for library inclusion
 *
 * @return  mixed   NULL si no se reconoce usuario, o la clave en plaintext
 *                  EN: NULL if user is not recognized, or the password in plaintext
 */
if (!function_exists('obtenerClaveConocidaMySQL')) {
function obtenerClaveConocidaMySQL($sNombreUsuario, $ruta_base='')
{
    switch ($sNombreUsuario) {
    case 'root':
        // EN: Tlania keeps mysqlrootpwd in /etc/tlania.conf, Issabel in
        // /etc/issabel.conf. No hardcoded fallback password.
        foreach (array('tlania.conf', 'issabel.conf') as $sArchivo) {
            $sClave = callcenter_leer_clave_config($sArchivo, 'mysqlrootpwd', $ruta_base);
            if (!is_null($sClave)) return $sClave;
        }
        break;
    case 'asteriskuser':
        // EN: /etc/tlania.conf first, then /etc/amportal.conf.
        foreach (array('tlania.conf', 'amportal.conf') as $sArchivo) {
            $sClave = callcenter_leer_clave_config($sArchivo, 'AMPDBPASS', $ruta_base);
            if (!is_null($sClave)) return $sClave;
        }
        break;
    }
    return NULL;
}
}

/**
 * EN: Fallback for the framework function that returns the AMI password of
 * the 'admin' user. The Tlania framework (libs/misc.lib.php) defines its own
 * version, which wins when loaded first. Lookup order: amiadminpwd in
 * /etc/tlania.conf, AMPMGRPASS in /etc/amportal.conf, amiadminpwd in
 * /etc/issabel.conf. No hardcoded fallback password.
 *
 * @param   string  $ruta_base          Base path for library inclusion
 *
 * @return  string  AMI admin password in plaintext, or '' if not found
 */
if (!function_exists('obtenerClaveAMIAdmin')) {
function obtenerClaveAMIAdmin($ruta_base='')
{
    $listaFuentes = array(
        array('tlania.conf',   'amiadminpwd'),
        array('amportal.conf', 'AMPMGRPASS'),
        array('issabel.conf',  'amiadminpwd'),
    );
    foreach ($listaFuentes as $tupla) {
        $sClave = callcenter_leer_clave_config($tupla[0], $tupla[1], $ruta_base);
        if (!is_null($sClave) && $sClave !== '') return $sClave;
    }
    return '';
}
}

/**
 * Función para construir un DSN para conectarse a varias bases de datos
 * frecuentemente utilizadas en Issabel. Para cada base de datos reconocida, se
 * busca la clave en /etc/issabel.conf o en /etc/amportal.conf según corresponda.
 *
 * EN: Function to build a DSN to connect to various databases frequently used
 * in Issabel. For each recognized database, the password is searched in
 * /etc/tlania.conf, /etc/issabel.conf or /etc/amportal.conf as appropriate.
 *
 * @param   string  $sNombreUsuario     Nombre de usuario para interrogar
 *                                      EN: Username to query
 * @param   string  $sNombreDB          Nombre de base de datos para DNS
 *                                      EN: Database name for DSN
 * @param   string  $ruta_base          Ruta base para inclusión de librerías
 *                                      EN: Base path for library inclusion
 *
 * @return  mixed   NULL si no se reconoce usuario, o el DNS con clave resuelta
 *                  EN: NULL if user is not recognized or its credentials are
 *                  not available, or the DSN with resolved password
 */
if (!function_exists('generarDSNSistema')) {
function generarDSNSistema($sNombreUsuario, $sNombreDB, $ruta_base='')
{
    switch ($sNombreUsuario) {
    case 'root':
        $sClave = obtenerClaveConocidaMySQL($sNombreUsuario, $ruta_base);
        if (is_null($sClave)) return NULL;
        // EN: paloDB::parseDSN() applies rawurldecode to user and password
        return 'mysql://root:'.rawurlencode($sClave).'@localhost/'.$sNombreDB;
    case 'asteriskuser':
        $param = callcenter_leer_parametros_ampdb($ruta_base);
        if (is_null($param)) return NULL;
        return $param['AMPDBENGINE']."://".
               rawurlencode($param['AMPDBUSER']). ":".
               rawurlencode($param['AMPDBPASS']). "@".
               $param['AMPDBHOST']. "/".$sNombreDB;
    }
    return NULL;
}
}

if (!function_exists('load_language_module')) {
function load_language_module($module_id, $ruta_base='')
{
    $lang = get_language($ruta_base);
    include_once $ruta_base."modules/$module_id/lang/en.lang";
    $lang_file_module = $ruta_base."modules/$module_id/lang/$lang.lang";
    if ($lang != 'en' && file_exists("$lang_file_module")) {
        $arrLangEN = $arrLangModule;
        include_once "$lang_file_module";
        $arrLangModule = array_merge($arrLangEN, $arrLangModule);
    }

    global $arrLang;
    global $arrLangModule;
    $arrLang = array_merge($arrLang,$arrLangModule);
}
}

/**
 * Las siguientes son funciones de compatibilidad para que el módulo haga uso de
 * funcionalidad de Elastix 2, mientras que siga funcionando con Elastix 1.6.
 *
 * EN: The following are compatibility functions for the module to use
 * Elastix 2 functionality, while continuing to work with Elastix 1.6.
 */

/**
 * Procedimiento para interrogar si el framework contiene soporte de mostrar el
 * título del formulario como parte de la plantilla del framework. Esta
 * verificación es necesaria para evitar mostrar títulos duplicados en los
 * formularios
 *
 * EN: Procedure to query whether the framework contains support to display
 * the form title as part of the framework template. This verification is
 * necessary to avoid showing duplicate titles in forms.
 *
 * @return bool VERDADERO si el soporte existe, FALSO si no.
 *             EN: TRUE if support exists, FALSE otherwise.
 */
function existeSoporteTituloFramework()
{
	global $arrConf;
    
    if (!isset($arrConf['mainTheme'])) return FALSE;
    $bExisteSoporteTitulo = FALSE;
    foreach (array(
        "themes/{$arrConf['mainTheme']}/_common/index.tpl",
        "themes/{$arrConf['mainTheme']}/_common/_menu.tpl",
    ) as $sArchivo) {
    	$h = fopen($sArchivo, 'r');
        if ($h) {
            while (!feof($h)) {
            	if (strpos(fgets($h), '$title') !== FALSE) {
            		$bExisteSoporteTitulo = TRUE;
                    break;
            	}
            }
        	fclose($h);
        }
        if ($bExisteSoporteTitulo) return $bExisteSoporteTitulo;
    }
    return $bExisteSoporteTitulo;
}

/**
 * SSE (Server-Sent Events) Helper Functions for PHP-FPM compatibility
 * These functions handle output buffering and flushing required for SSE
 * to work correctly with PHP-FPM's FastCGI protocol.
 */

/**
 * Detect SSE mode from request parameter
 * @return bool True if SSE mode requested
 */
if (!function_exists('detectSSEMode')) {
function detectSSEMode() {
    $sModoEventos = getParameter('serverevents');
    return (!is_null($sModoEventos) && $sModoEventos);
}
}

/**
 * Setup long-polling/SSE session parameters
 */
if (!function_exists('setupSSESession')) {
function setupSSESession() {
    ignore_user_abort(true);
    set_time_limit(0);
}
}

/**
 * Initialize SSE connection with PHP-FPM compatible settings
 * @param bool $bSSE True for SSE mode, false for JSON polling
 */
if (!function_exists('initSSE')) {
function initSSE($bSSE) {
    if ($bSSE) {
        /* EN: SSE output is sent right below, so the response headers go out
         * before the long-lived loop. PHP >= 7.2 refuses session_start() once
         * headers are sent while session.use_cookies is on, so the loop could
         * never reopen the session to store its state. The cookie is already
         * set and the session id stays known after session_write_close(), so
         * reopen the session now without cookie or cache-limiter headers. The
         * session stays active (and locked) until the caller releases it with
         * session_commit() before its wait loop, as before. */
        if (session_status() === PHP_SESSION_ACTIVE && !headers_sent()) {
            session_write_close();
            ini_set('session.use_cookies', '0');
            ini_set('session.cache_limiter', '');
            session_start();
        }

        // Clear all output buffers
        while (ob_get_level() > 0) {
            ob_end_clean();
        }

        header('Content-Type: text/event-stream');
        header('Cache-Control: no-cache');
        header('Connection: keep-alive');

        @ini_set('output_buffering', 'off');
        @ini_set('zlib.output_compression', 0);
        @ini_set('implicit_flush', 1);
        ob_implicit_flush(1);

        // 4KB padding to prime browser buffer
        printflush(":" . str_repeat(' ', 4096) . "\n");
        printflush("retry: 5000\n");
    } else {
        header('Content-Type: application/json');
    }
}
}

/**
 * Print and flush output (PHP-FPM compatible)
 * @param string $s Output string
 */
if (!function_exists('printflush')) {
function printflush($s) {
    print $s;
    while (ob_get_level() > 0) {
        ob_end_flush();
    }
    flush();
}
}

/**
 * Tiempo máximo de vida de un flujo SSE, en segundos. Detrás de NAT o de una
 * VPN, el cierre de una pestaña puede no llegar nunca a Apache y el proceso de
 * PHP-FPM seguía en el bucle unos 20 minutos; con pocos monitores abiertos y
 * cerrados se ocupaban todos los procesos. Al cumplirse, el servidor avisa con
 * {"sse_reconnect":true} y el navegador abre un flujo nuevo. (Tlania PBX)
 * EN: maximum lifetime of an SSE stream, in seconds. Behind NAT or a VPN a
 * closed tab may never reach Apache and the PHP-FPM worker stayed in the loop
 * for about 20 minutes; a few monitors opened and closed took every worker.
 * When it is reached the server sends {"sse_reconnect":true} and the browser
 * opens a new stream.
 */
if (!defined('SSE_MAX_LIFETIME')) define('SSE_MAX_LIFETIME', 300);

/**
 * Whether an SSE stream started at $iInicio has reached SSE_MAX_LIFETIME
 * @param bool $bSSE True for SSE mode (long polling is never limited)
 * @param int $iInicio Start of the stream (time())
 * @param int|null $iAhora Current time, time() when NULL
 * @return bool
 */
if (!function_exists('sseTiempoAgotado')) {
function sseTiempoAgotado($bSSE, $iInicio, $iAhora = NULL) {
    if (!$bSSE) return FALSE;
    if (is_null($iAhora)) $iAhora = time();
    return ($iAhora - $iInicio) >= SSE_MAX_LIFETIME;
}
}

/**
 * Tell the browser to open a new SSE stream (SSE mode only)
 * @param bool $bSSE True for SSE mode
 */
if (!function_exists('sseCerrarParaReconectar')) {
function sseCerrarParaReconectar($bSSE) {
    if ($bSSE) jsonflush(TRUE, array('sse_reconnect' => TRUE));
}
}

/**
 * JSON encode and flush with optional SSE format
 * @param bool $bSSE True for SSE format, false for raw JSON
 * @param mixed $data Data to encode
 */
if (!function_exists('jsonflush')) {
function jsonflush($bSSE, $respuesta){
    $json = new Services_JSON();
    $r = $json->encode($respuesta);
    if ($bSSE)
        printflush("data: $r\n\n");
    else printflush($r);
}
}

/**
 * Generate and store state hash for incremental updates
 * @param string $module_name Module identifier
 * @param array $estadoCliente Client state array
 * @return string MD5 hash of state
 */
if (!function_exists('generarEstadoHash')) {
function generarEstadoHash($module_name, $estadoCliente) {
    $estadoHash = md5(serialize($estadoCliente));
    $_SESSION[$module_name]['estadoCliente'] = $estadoCliente;
    $_SESSION[$module_name]['estadoClienteHash'] = $estadoHash;
    return $estadoHash;
}
}

/**
 * ============================================================================
 * CALL CENTER WEB MODULES DEBUG INFRASTRUCTURE
 * ============================================================================
 * ES: Infraestructura de depuracion para modulos web del Call Center
 *
 * Global debug flag for all Call Center web modules.
 * Set to TRUE to enable debug logging (file + browser console).
 * Set to FALSE (default) to suppress all debug output.
 *
 * ES: Flag global de depuracion para todos los modulos web del Call Center.
 * Establecer en TRUE para habilitar el registro de depuracion (archivo + consola del navegador).
 * Establecer en FALSE (por defecto) para suprimir toda la salida de depuracion.
 *
 * Toggle: Edit this file and change to true/false.
 * Runtime toggle: $GLOBALS['CALLCENTER_DEBUG'] = true; from any module.
 */
if (!isset($GLOBALS['CALLCENTER_DEBUG'])) {
    $GLOBALS['CALLCENTER_DEBUG'] = false;
}

/**
 * Debug log file path for Call Center web modules.
 * ES: Ruta del archivo de registro de depuracion para los modulos web del Call Center.
 *
 * Log file is rotated via logrotate (/etc/logrotate.d/callcenter-modules)
 * ES: El archivo de registro es rotado via logrotate
 */
if (!isset($GLOBALS['CALLCENTER_DEBUG_FILE'])) {
    $GLOBALS['CALLCENTER_DEBUG_FILE'] = '/var/log/callcenter-module/debug.log';
}

/**
 * Centralized debug logging for Call Center web modules.
 * Logs to file /var/log/callcenter-module/debug.log with module name prefix.
 * Also collects messages for browser console output via _cc_debug_flush_html().
 *
 * ES: Registro centralizado de depuracion para los modulos web del Call Center.
 * Registra en archivo /var/log/callcenter-module/debug.log con prefijo del nombre del modulo.
 * Tambien recolecta mensajes para salida en consola del navegador via _cc_debug_flush_html().
 *
 * @param string $message     Debug message / ES: Mensaje de depuracion
 * @param string $module_name Module identifier (e.g. 'agent_console', 'campaign_out')
 *                            ES: Identificador del modulo
 */
if (!function_exists('_cc_debug')) {
function _cc_debug($message, $module_name = 'unknown')
{
    if (empty($GLOBALS['CALLCENTER_DEBUG'])) return;

    $sAgent = '(unset)';
    if (isset($_SESSION['callcenter']) && isset($_SESSION['callcenter']['agente']))
        $sAgent = $_SESSION['callcenter']['agente'];
    $sIP = isset($_SERVER['REMOTE_ADDR']) ? $_SERVER['REMOTE_ADDR'] : '(cli)';

    $logLine = sprintf("%s %s [%s] agent=%s %s\n",
        $sIP, date('Y-m-d H:i:s'), $module_name, $sAgent, $message);

    // File logging / ES: Registro en archivo
    file_put_contents($GLOBALS['CALLCENTER_DEBUG_FILE'], $logLine, FILE_APPEND | LOCK_EX);

    // Collect for browser console output / ES: Recolectar para consola del navegador
    if (!isset($GLOBALS['_CC_DEBUG_MESSAGES'])) {
        $GLOBALS['_CC_DEBUG_MESSAGES'] = array();
    }
    $GLOBALS['_CC_DEBUG_MESSAGES'][] = sprintf('[%s] agent=%s %s',
        $module_name, $sAgent, $message);
}
}

/**
 * Flush collected debug messages as browser console.log() statements.
 * Call this at the end of HTML-returning functions by appending the result
 * to the HTML string before returning it.
 * Returns empty string if debug is disabled or no messages were collected.
 *
 * ES: Vaciar los mensajes de depuracion recolectados como sentencias console.log() del navegador.
 * Llamar al final de funciones que retornan HTML, agregando el resultado
 * a la cadena HTML antes de retornarla.
 *
 * Usage: return $smarty->fetch("template.tpl") . _cc_debug_flush_html();
 *       ES: return $smarty->fetch("plantilla.tpl") . _cc_debug_flush_html();
 *
 * @return string HTML script tags with console.log calls, or empty string
 *         ES: Etiquetas HTML script con llamadas console.log, o cadena vacia
 */
if (!function_exists('_cc_debug_flush_html')) {
function _cc_debug_flush_html()
{
    if (empty($GLOBALS['CALLCENTER_DEBUG'])) return '';
    if (empty($GLOBALS['_CC_DEBUG_MESSAGES'])) return '';

    $output = "<script>\n";
    foreach ($GLOBALS['_CC_DEBUG_MESSAGES'] as $msg) {
        // Safely embed $msg as a JSON/JS string literal. json_encode() escapes
        // quotes, backslashes and control characters, and (with JSON_HEX_TAG)
        // encodes '<' and '>' so a literal "</script>" can never appear in the
        // output and break out of this <script> block.
        // ES: Incrustar $msg de forma segura como literal JSON/JS. json_encode()
        // escapa comillas, barras invertidas y caracteres de control, y con
        // JSON_HEX_TAG codifica '<' y '>' para que nunca aparezca un
        // "</script>" literal que rompa este bloque <script>.
        $safeMsg = json_encode((string)$msg, JSON_HEX_TAG | JSON_HEX_AMP | JSON_HEX_APOS | JSON_HEX_QUOT | JSON_UNESCAPED_UNICODE);
        if ($safeMsg === false) {
            // Encoding failed (e.g. invalid UTF-8) - emit a safe placeholder
            // instead of risking raw/unescaped content reaching the page.
            // ES: Fallo la codificacion (p.ej. UTF-8 invalido) - emitir un
            // marcador seguro en vez de arriesgar contenido sin escapar.
            $safeMsg = json_encode('[unencodable debug message omitted]');
        }
        $output .= "console.log('[CC_DEBUG] ' + " . $safeMsg . ");\n";
    }
    $output .= "</script>\n";

    $GLOBALS['_CC_DEBUG_MESSAGES'] = array();
    return $output;
}
}

/**
 * Attach collected debug messages to a JSON response array.
 * Call this before encoding the response to JSON.
 * Client-side JavaScript can optionally read response._cc_debug
 * and log each entry via console.log().
 *
 * ES: Adjuntar los mensajes de depuracion recolectados a un arreglo de respuesta JSON.
 * Llamar antes de codificar la respuesta a JSON.
 *
 * Usage: _cc_debug_attach_json($respuesta); return $json->encode($respuesta);
 *       ES: _cc_debug_attach_json($respuesta); return $json->encode($respuesta);
 *
 * @param array &$response The response array to attach debug messages to
 *                         ES: Arreglo de respuesta al que se adjuntan los mensajes
 */
if (!function_exists('_cc_debug_attach_json')) {
function _cc_debug_attach_json(&$response)
{
    if (empty($GLOBALS['CALLCENTER_DEBUG'])) return;
    if (empty($GLOBALS['_CC_DEBUG_MESSAGES'])) return;

    $response['_cc_debug'] = $GLOBALS['_CC_DEBUG_MESSAGES'];
    $GLOBALS['_CC_DEBUG_MESSAGES'] = array();
}
}
/**
 * Framework user and ACL database across framework flavors: Tlania keeps
 * them in $_SESSION['tlania_user'] and $arrConf['tlania_dsn'], Issabel in
 * $_SESSION['issabel_user'] and $arrConf['issabel_dsn'].
 *
 * ES: Usuario del framework y base ACL en Tlania (tlania_*) e Issabel (issabel_*).
 */
if (!function_exists('callcenter_framework_user')) {
function callcenter_framework_user()
{
    foreach (array('tlania_user', 'issabel_user') as $k) {
        if (isset($_SESSION[$k]) && is_string($_SESSION[$k]) && trim($_SESSION[$k]) !== '')
            return $_SESSION[$k];
    }
    return NULL;
}
}

if (!function_exists('callcenter_acl_dsn')) {
function callcenter_acl_dsn()
{
    global $arrConf;
    foreach (array('tlania_dsn', 'issabel_dsn') as $k) {
        if (isset($arrConf[$k]['acl'])) return $arrConf[$k]['acl'];
    }
    return NULL;
}
}
?>
