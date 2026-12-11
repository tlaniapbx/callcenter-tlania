<?php
/* vim: set expandtab tabstop=4 softtabstop=4 shiftwidth=4:
  Encoding: UTF-8
  +----------------------------------------------------------------------+
  | Issabel version 4.0                                                  |
  | http://www.issabel.org                                               |
  +----------------------------------------------------------------------+
  | Copyright (c) 2019 Issabel Foundation                                |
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
*/

/**
 * AsteriskCompat - Central version-awareness helper for multi-version Asterisk support.
 *
 * Centralizes all version-branching logic so that the rest of the codebase
 * can use a single interface regardless of Asterisk version.
 *
 * Key differences handled:
 *   Asterisk 11 (chan_agent):       Agent/XXXX interface, Agentlogoff AMI cmd
 *   Asterisk 13+ (app_agent_pool): Local/XXXX@agents interface, Hangup to logout
 *
 * Tlania PBX ships Asterisk 22/24, so the app_agent_pool paths are the ones in
 * use. The pre-12 branches stay only for a CoreSettings reply that reports an
 * older version; a missing or unparseable reply falls back to DEFAULT_VERSION.
 */
class AsteriskCompat
{
    /** Version assumed when CoreSettings is missing or unparseable. */
    const DEFAULT_VERSION = array(24, 0, 0);

    private $_version = self::DEFAULT_VERSION;
    private $_hasAppAgentPool;   // Asterisk >= 12
    private $_hasCommaSeparator; // Asterisk >= 1.6
    private $_hasChanSip;        // Asterisk < 21

    public function __construct(array $version)
    {
        $this->_version = array_map('intval', array_values($version));
        $this->_hasAppAgentPool   = $this->_versionAtLeast(array(12, 0, 0));
        $this->_hasCommaSeparator = $this->_versionAtLeast(array(1, 6, 0));
        $this->_hasChanSip        = !$this->_versionAtLeast(array(21, 0, 0));
    }

    /**
     * Parse an AsteriskVersion string into array(major, minor, patch) of ints.
     *
     * Accepts "24.0.0", "22.5", "24.0.0-rc1", "certified/18.9-cert5" and
     * similar suffixed forms. Returns NULL when no "major.minor" number is
     * found (for example "GIT-master-abc123" or an empty string).
     */
    public static function parseVersion($sVersion)
    {
        if (!is_string($sVersion)) return NULL;
        if (!preg_match('/(?<![\w.])(\d+)\.(\d+)(?:\.(\d+))?/', $sVersion, $regs))
            return NULL;
        return array(
            (int)$regs[1],
            (int)$regs[2],
            isset($regs[3]) ? (int)$regs[3] : 0,
        );
    }

    /**
     * Extract and parse AsteriskVersion from a CoreSettings AMI reply.
     * Returns NULL if the reply failed, lacks AsteriskVersion or is unparseable.
     */
    public static function versionFromCoreSettings($r)
    {
        if (!is_array($r) || !isset($r['Response']) || $r['Response'] != 'Success'
            || !isset($r['AsteriskVersion']))
            return NULL;
        return self::parseVersion($r['AsteriskVersion']);
    }

    /**
     * Directory where MixMonitor writes relative file names, with a trailing
     * slash: astspooldir from the [directories] section of asterisk.conf plus
     * "monitor/" (Asterisk's ast_config_AST_MONITOR_DIR). Asterisk ignores a
     * [directories](!) template and uses its compiled default, so a template
     * section, an unreadable file or a missing key give the default
     * /var/spool/asterisk/monitor/, the path Issabel always used.
     */
    public static function monitorDir($sAsteriskConf = '/etc/asterisk/asterisk.conf')
    {
        static $cache = array();
        if (isset($cache[$sAsteriskConf])) return $cache[$sAsteriskConf];

        $sSpoolDir = '/var/spool/asterisk';
        $lineas = is_readable($sAsteriskConf) ? file($sAsteriskConf) : FALSE;
        if (is_array($lineas)) {
            $bDirectories = FALSE;
            foreach ($lineas as $s) {
                $s = trim(preg_replace('/;.*$/', '', $s));
                if (preg_match('/^\[([^\]]+)\]\s*(\(.*\))?$/', $s, $regs)) {
                    $bDirectories = (strtolower(trim($regs[1])) == 'directories' &&
                        !(isset($regs[2]) && strpos($regs[2], '!') !== FALSE));
                } elseif ($bDirectories && preg_match('/^astspooldir\s*=>?\s*(\S+)$/i', $s, $regs)) {
                    $sSpoolDir = $regs[1];
                    break;
                }
            }
        }
        return $cache[$sAsteriskConf] = rtrim($sSpoolDir, '/').'/monitor/';
    }

    /**
     * Recording file name as stored in call_recording.recordingfile: the
     * MIXMONITOR_FILENAME value without the monitor directory prefix, so the
     * web modules can join it back to the monitor directory. Paths outside
     * the monitor directory are kept absolute.
     */
    public static function recordingFileRelative($sRecordingFile, $sMonitorDir = NULL)
    {
        if (is_null($sMonitorDir)) $sMonitorDir = self::monitorDir();
        if (strpos($sRecordingFile, $sMonitorDir) === 0)
            $sRecordingFile = substr($sRecordingFile, strlen($sMonitorDir));
        return $sRecordingFile;
    }

    /**
     * Compare detected version against a minimum version array.
     */
    private function _versionAtLeast(array $min)
    {
        $len = max(count($this->_version), count($min));
        for ($i = 0; $i < $len; $i++) {
            $v = isset($this->_version[$i]) ? (int)$this->_version[$i] : 0;
            $m = isset($min[$i]) ? (int)$min[$i] : 0;
            if ($v > $m) return TRUE;
            if ($v < $m) return FALSE;
        }
        return TRUE; // equal
    }

    /** TRUE if Asterisk 12+ (app_agent_pool) */
    public function hasAppAgentPool()
    {
        return $this->_hasAppAgentPool;
    }

    /** TRUE if Asterisk 11 or earlier (chan_agent) */
    public function hasChanAgent()
    {
        return !$this->_hasAppAgentPool;
    }

    /**
     * TRUE if this Asterisk version can still ship chan_sip (before 21).
     * chan_sip was removed in Asterisk 21, so on Tlania (22/24) every SIP
     * device is a chan_pjsip endpoint and the "sip ..." CLI commands do not
     * exist. Same version rule as Tlania's core_chan_sip_available(), which
     * below 21 also asks the manager whether chan_sip is loaded.
     */
    public function hasChanSip()
    {
        return $this->_hasChanSip;
    }

    /**
     * Channel or queue interface to send to Asterisk for a callback agent
     * channel or device name. Decision D5: without chan_sip (Asterisk 21+)
     * a SIP/<ext> agent or extension is the chan_pjsip endpoint with the
     * same name, so SIP/<ext> becomes PJSIP/<ext>. Before 21, and for any
     * other technology (PJSIP, IAX2, DAHDI, Agent, Local), the value is
     * returned unchanged.
     */
    public function getChannelInterface($sChannel)
    {
        if (!$this->_hasChanSip && is_string($sChannel)
            && preg_match('|^SIP/(.+)$|', $sChannel, $regs))
            return 'PJSIP/'.$regs[1];
        return $sChannel;
    }

    /**
     * Inverse of getChannelInterface() for names reported by AMI events:
     * on Asterisk 21+ PJSIP/<name> returns SIP/<name>, the logical name a
     * SIP-typed agent keeps in the database and in ECCP. Returns NULL before
     * 21 or when the name is not a PJSIP/ one, so callers try it only as a
     * fallback after the exact name.
     */
    public function getSipAliasForChannel($sChannel)
    {
        if (!$this->_hasChanSip && is_string($sChannel)
            && preg_match('|^PJSIP/(.+)$|', $sChannel, $regs))
            return 'SIP/'.$regs[1];
        return NULL;
    }

    /**
     * Get queue member interface for an Agent-type agent.
     * Asterisk 11:  Agent/XXXX
     * Asterisk 12+: Local/XXXX@agents
     */
    public function getAgentQueueInterface($agentNumber)
    {
        if ($this->_hasAppAgentPool) {
            return 'Local/'.$agentNumber.'@agents';
        }
        return 'Agent/'.$agentNumber;
    }

    /**
     * Get StateInterface for QueueAdd.
     * Asterisk 11:  NULL (not used with chan_agent)
     * Asterisk 12+: Agent:XXXX
     */
    public function getAgentStateInterface($agentNumber)
    {
        if ($this->_hasAppAgentPool) {
            return 'Agent:'.$agentNumber;
        }
        return NULL;
    }

    /**
     * Normalize a queue interface string back to canonical Agent/XXXX format.
     * On Asterisk 12+: Local/XXXX@agents -> Agent/XXXX
     * On Asterisk 11:  Agent/XXXX is already canonical, returned as-is.
     *
     * Returns NULL if the interface does not match an agent pattern.
     */
    public function normalizeAgentFromInterface($sInterface)
    {
        if ($this->_hasAppAgentPool) {
            if (preg_match('|^Local/(\d+)@agents|', $sInterface, $regs)) {
                return 'Agent/'.$regs[1];
            }
        }
        // On chan_agent or if already Agent/XXXX format
        if (preg_match('|^Agent/(\d+)|', $sInterface)) {
            return $sInterface;
        }
        return NULL;
    }

    /**
     * Check if a given interface string is an agent queue interface
     * (either Local/XXXX@agents or Agent/XXXX depending on version).
     * Returns the agent number if matched, or NULL.
     */
    public function extractAgentNumberFromInterface($sInterface)
    {
        if ($this->_hasAppAgentPool) {
            if (preg_match('|^Local/(\d+)@agents|', $sInterface, $regs)) {
                return $regs[1];
            }
        } else {
            if (preg_match('|^Agent/(\d+)|', $sInterface, $regs)) {
                return $regs[1];
            }
        }
        return NULL;
    }

    /**
     * Get the variable/parameter separator for Originate commands.
     * Asterisk < 1.6: |
     * Asterisk 1.6+:  ,
     */
    public function getVariableSeparator()
    {
        return $this->_hasCommaSeparator ? ',' : '|';
    }

    /**
     * Get the agent module name for reload commands.
     * Asterisk 11:  chan_agent.so
     * Asterisk 12+: app_agent_pool.so
     */
    public function getAgentModuleName()
    {
        if ($this->_hasAppAgentPool) {
            return 'app_agent_pool.so';
        }
        return 'chan_agent.so';
    }

    /**
     * Get human-readable version string.
     */
    public function getVersionString()
    {
        return implode('.', $this->_version);
    }
}
?>
