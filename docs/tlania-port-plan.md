# Call Center for Tlania PBX — Port Plan

Port the Issabel 5 Call Center module (`VERSION` 5.5.40) so it installs and runs on
**Tlania PBX 0.1.0 alpha.7** (lab VM 211): Debian 13, Asterisk 24.0.0, PHP 8.4.28, MariaDB 11.8.9.

- Repository: `tlaniapbx/callcenter-tlania` (`origin`), upstream `ISSABELPBX/callcenter-issabel5` (`upstream`).
- Branch: `main`.
- Rule: **nothing is pushed until it has been validated on a Tlania test VM.**

## How to read this plan

- Each phase has a **goal**, a **checklist** and an **exit criterion**. Do not start a phase until the
  previous exit criterion is met (Phase 5 and Phase 8 may run in parallel with Phase 4).
- `VERIFY ON VM` marks an assumption that must be confirmed on the lab VM before code is changed.
  Record the result in the [Findings log](#findings-log) at the end of this file.
- File references point at the current code base (`path:line`).

## Automated delivery loop

The port runs as an unattended loop driven by Gentle AI sub-agents. The owner has authorized the
loop to change code, test on the Tlania lab VMs, review, and push to `main` without asking, as long as
every gate below passes.

### Cycles (one SDD change each)

| Cycle | SDD change | Plan phases | Done when |
|---|---|---|---|
| C0 | `sdd-init` | — | Project context stored in Engram |
| C1 | `tlania-lab-baseline` | 0, 1 | Findings log answers every `VERIFY ON VM` item (no code changes) |
| C2 | `php84-compat` | 2, 3 | Phase 3 exit criterion |
| C3 | `mariadb-118-compat` | 5 | Phase 5 exit criterion |
| C4 | `asterisk24-compat` | 4 | Phase 4 exit criterion |
| C5 | `tlania-framework-integration` | 6 | Phase 6 exit criterion |
| C6 | `debian-installer-deb` | 7 | Phase 7 exit criterion |
| C7 | `tlania-identity-esmx` | 8 | Phase 8 exit criterion |
| C8 | delivery (no SDD) | 10 | T1–T17 pass on a clean VM; release tagged |

### Iteration (repeated inside each cycle until its exit criterion is met)

```
┌─► 1. PICK      next unchecked task of the current cycle (tasks artifact / this checklist)
│   2. ADAPT     writer sub-agent (opus) changes code for that one task
│   3. LOCAL     php -l + PHPCompatibility on changed files (fast fail, no VM)
│   4. DEPLOY    rollback VM to snapshot → copy working tree → run installer -l
│   5. TEST      tester sub-agent runs the task's checks + affected T-tests on the VM, collects logs
│   │              └─ fail → back to 2 with the exact error (max 3 attempts per task)
│   6. REVIEW    Gentle AI reviewers (risk + reliability, sonnet) on the diff
│   │              └─ blocker → one scoped correction → back to 3
│   7. DELIVER   conventional commit, push to origin/main, tick the checkbox, log in Findings log
└── 8. NEXT      until no unchecked tasks remain in the cycle → verify (sonnet) → archive (haiku)
```

### Model tiers

| Role | Model |
|---|---|
| Orchestrator (loop control, VM deploy, git) | Opus |
| explore, spec, tasks, verify, VM tester, reviewers | Sonnet |
| propose, design, writer/apply, correction | Opus |
| init, archive, findings-log bookkeeping | Haiku |

### Guard rails

- **Never push red:** a task is pushed only after LOCAL, TEST and REVIEW all pass on the same commit.
- **Attempts:** 3 adapt/test attempts per task, 1 review correction per task. When exhausted, the task is
  marked `BLOCKED` in the Findings log with the evidence and the loop moves to the next independent task.
- **Stop conditions** (the only reasons the loop halts): lab VM unreachable, snapshot/rollback fails,
  a design decision that changes scope (for example `app_agent_pool` missing), or every remaining task is blocked.
- **Secrets:** VM credentials live only in `~/.config/tlania/` on the operator machine; never in commits or logs.
- **Lab only:** the loop never touches a production PBX; every deploy starts from the clean snapshot.

### Lab prerequisites (blocking)

- [x] SSH key `id_ed25519_tlania_vm` authorized for root on VM 211 (`192.168.100.210`).
- [x] Proxmox host reachable over SSH with the same key (`tlania-pve`) for snapshot/rollback.
- [ ] Optional: VMs 205–208 reachable (DAHDI tests and clean-install runs).

## Current state vs. target

| Area | Today (Issabel 5) | Target (Tlania alpha.7, verified on VM 211) |
|---|---|---|
| OS / packages | Rocky 8, `dnf`/`rpm`, `.spec` | Debian 13, `apt`, `.deb` (`tlania-*` packages) |
| Asterisk | 13 / 16 / 18 / 20 (hard gate in installer) | 24.0.0 (`tlania-asterisk` 24.0.0-13) |
| Agents | `app_agent_pool` (`AgentLogin`, `Local/XXXX@agents`) | `app_agent_pool.so` shipped but **`noload`** in `modules.conf` (Tlania queues use Local channels) — see D1 |
| chan_sip | supported | **absent**; `chan_pjsip`, `chan_iax2`, `chan_dahdi` loaded |
| Recording | MixMonitor (`app_monitor` legacy refs) | `app_mixmonitor` loaded, `app_monitor` absent |
| AMI | `admin` user, port 5038 | `admin` user on `0.0.0.0:5038`, password `amiadminpwd` in `/etc/tlania.conf` |
| PHP | 7.4 – 8.0 | 8.4.28; `pcntl`, `posix`, `pdo_mysql`, `mbstring`, `openssl`, `sockets`, `xml`, `sqlite3` present; PEAR `Console_Getopt` **present** (`php-pear`, `/usr/share/php`), no longer used by `dialerd` |
| Database | MariaDB (Rocky 8) | 11.8.9, `sql_mode=STRICT_TRANS_TABLES,ERROR_FOR_DIVISION_BY_ZERO,NO_AUTO_CREATE_USER,NO_ENGINE_SUBSTITUTION`, utf8mb4, root via `mysql_native_password`; `mysql` client still available |
| Web server | Apache `httpd`, php-fpm `/run/php-fpm/www.sock` | `apache2` with `conf-available/tlania.conf`, php-fpm socket **`/run/php/tlania-fpm.sock`** |
| Web framework | Issabel framework, `/var/www/html` | `tlania-framework` 5.0.0.58, same `/var/www/html/libs` (`paloSanto*` + `Tlania*` classes), 66 modules |
| Menu install | `issabel-menumerge`, `/usr/share/issabel/module_installer/` | `tlania-menumerge`, **`/usr/share/tlania/module_installer/<pkg>/`** with `menu.xml` + `module.conf` + `setup/db/db.info`, applied by `tlania-module-sync` through a dpkg trigger |
| Credentials | `/etc/issabel.conf` (`mysqlrootpwd`), `/etc/amportal.conf` | **`/etc/tlania.conf`** (`mysqlrootpwd`, `amiadminpwd`), `/etc/amportal.conf` still present, `/etc/tlaniapbx.conf` |
| Service control | `sudo service issabeldialer ...` | sudoers allows `asterisk` to run **`/usr/sbin/tlania-service <unit> <verb>`**; `status`/`is-active`/`is-enabled` for any unit, but `start`/`stop`/`restart`/`reload`/`enable`/`disable` only for a hard-coded list (no dialer unit) |
| AGI libs | `/var/lib/asterisk/agi-bin/phpagi-asmanager.php` | present (same path) |
| Dashboard | `ProcessesStatus` applet patched with `sed` | `ProcessesStatus` applet present |
| Dialplan hooks | `extensions_custom.conf`, `res_parking_custom_general.conf`, `agents.conf` | first two exist (empty); `agents.conf` absent; `from-internal` exists |
| Packaging | `issabel-callcenter-ce` RPM | `tlania-callcenter` `.deb`, same layout as `tlania-reports` |
| Language | en/es + others | es-MX default, en kept |

## Components affected

| Component | Location | Port impact |
|---|---|---|
| 32 web modules | `modules/` → `/var/www/html/modules/` | Framework libs, PHP 8.4, theme, menu |
| Dialer daemon (PHP, ~47k lines) | `setup/dialer_process/dialer/` → `/opt/issabel/dialer/` | AMI events, PHP 8.4, PEAR, systemd unit |
| ECCP server (TLS :20005) | `ECCPProcess`, `ECCPConn` | Certificates path, PHP 8.4 |
| Agent console (SSE) | `modules/agent_console` | Apache/php-fpm snippet, sessions |
| DB schema + migrations | `setup/call_center.sql`, `setup/installer.php` | MariaDB 11.8, root auth |
| Dialplan generation | `setup/installer.php` (`extensions_custom.conf`, `agents.conf`, parking) | Asterisk 24 apps and channels |
| Installer / updater / remover | `build/5.0/*.sh`, `patches/` | Full Debian rewrite |
| RPM + CI | `build/5.0/issabel-callcenter.spec`, `.github/workflows/build-rpm.yml` | Replace with `debian/` + Debian 13 CI |

---

## Decisions

| ID | Decision | Default taken by the loop | Status |
|---|---|---|---|
| D1 | Agents without `app_agent_pool` (Tlania ships it `noload`) | Load it from a module-owned file (`load => app_agent_pool.so`) so the dialer logic stays intact; revisit a Local-channel agent model only if Tlania rejects it | Implemented (installer step 5) — verified on VM 211 |
| D2 | Package / service / path naming | Package `tlania-callcenter`, service `tlania-dialer` (keep `issabeldialer` alias for upgrades), code in `/opt/tlania/dialer`, config/certs in `/etc/tlania/dialer` | Open — fixed in C6 |
| D3 | Credentials source | Read `/etc/tlania.conf` (`mysqlrootpwd`, `amiadminpwd`) with fallback to `/etc/issabel.conf`; FreePBX DB from `/etc/amportal.conf` | Open — fixed in C3/C5 |
| D4 | Installer form | `.deb` is the target; a `build/tlania/install-tlania-callcenter.sh -l` script installs from a checkout during the loop | Taken |
| D5 | SIP agents/trunks | Map `SIP/` to `PJSIP/`; keep `IAX2` and `DAHDI` | Taken |

## Phase 0 — Lab access and safety net

**Goal:** a reproducible, revertible test VM with key-based access.

- [x] VM 211 (`192.168.100.210`) reachable by SSH as root with the dedicated key
      `~/.ssh/id_ed25519_tlania_vm` (added to `/root/.ssh/authorized_keys` from the Proxmox console).
- [x] Add a `Host tlania-vm211` alias to `~/.ssh/config` (key, `IdentitiesOnly yes`).
- [x] Take Proxmox snapshot **`callcenter-baseline`** (Tlania alpha.7, nothing installed) before touching anything.
- [ ] Bring up a second VM (206/207/208) as a clean install target for the final end-to-end run (running in Proxmox, but no IP reported by the guest agent yet).
- [x] Keep credentials only in `~/.config/tlania/` (mode 600). Never in the repo, commits, issues or logs.
- [x] Revert routine: `tests/lab/lab.sh rollback` (Proxmox `qm rollback 211 callcenter-baseline` + wait for Asterisk/MariaDB).

**Exit:** `ssh tlania-vm211 true` works and a clean snapshot exists. ✅ 2026-12-11

## Phase 1 — Baseline inventory of Tlania (read-only)

**Goal:** replace every assumption in this plan with facts from the VM. No changes on the VM.

OS and services
- [x] `cat /etc/os-release`, `uname -m`, `nproc`, `free -h`, `df -h`.
- [x] `systemctl list-units --type=service` — names of web server, php-fpm, MariaDB, Asterisk units.
- [x] `dpkg -l | rg -i 'tlania|asterisk|php|mariadb|apache|nginx'` — installed packages and versions.

Asterisk 24
- [x] `asterisk -rx 'core show version'` — exact version string (feeds the installer version gate).
- [x] `asterisk -rx 'module show like agent_pool'` — **app_agent_pool loaded?** (agents depend on it).
- [x] `module show like` for: `app_queue`, `app_mixmonitor`, `res_parking`, `chan_pjsip`, `chan_iax2`,
      `chan_dahdi`, `func_db`, `res_agi`, `app_monitor` (expected absent), `chan_sip` (expected absent).
- [x] `manager show settings`, `manager show users`, `cat /etc/asterisk/manager.conf` — AMI port, users,
      permissions, `displayconnects`; is `admin` still the AMI user?
- [x] Does `/etc/asterisk/extensions_custom.conf`, `res_parking_custom_general.conf`, `agents.conf`,
      `queues_additional.conf` exist, and who writes them (tlaniaPBX generator)?
- [x] Does `from-internal` exist in the dialplan (`dialplan show from-internal`)?

PBX / framework
- [x] Web root: is it still `/var/www/html`? Do `/var/www/html/libs/paloSantoDB.class.php`,
      `paloSantoGrid`, `paloSantoForm`, `paloSantoACL`, `misc.lib.php` exist with the same API?
- [x] Menu tool: `command -v issabel-menumerge` or Tlania equivalent; where is `/usr/share/issabel/module_installer/`?
- [x] Credential files: `/etc/issabel.conf` (`mysqlrootpwd`) and `/etc/amportal.conf` (`AMPDB*`) — present,
      renamed (e.g. `/etc/tlania*`), or replaced?
- [x] `/var/lib/asterisk/agi-bin/phpagi-asmanager.php` present?
- [x] Dashboard applet `/var/www/html/modules/dashboard/applets/ProcessesStatus/index.php` present?
- [x] `asterisk` DB tables used by the module exist: `trunks`, `devices`, `incoming`, `sip`, `iax`, `users`.
- [x] Inspect one Tlania module package (`tlania-reports`): `dpkg -L tlania-reports`,
      `/var/lib/dpkg/info/tlania-reports.postinst` — how it installs `menu.xml` and runs its DB setup.
- [ ] Theme: `themes/tlania` templates — which Smarty variables/blocks modules must provide.
      _Not probed in the 2026-12-11 inventory (not needed by the installer); deferred to Phase 8._

PHP 8.4
- [x] `php -v`, `php -m` — need `pcntl`, `posix`, `pdo_mysql`, `mbstring`, `openssl`, `sockets`, `xml`, `json`.
- [x] `pcntl` for the **CLI** SAPI (dialer) — enabled in `/etc/php/8.4/cli/`?
- [x] PEAR `Console/Getopt.php` available? (`php -r "require 'Console/Getopt.php';"`).
- [x] php-fpm socket path and pool user.

MariaDB 11.8
- [x] `mariadb --version`; is the `mysql` client name still available? (installer shells out to `mysql`).
- [x] `SELECT @@sql_mode, @@character_set_server, @@collation_server;`
- [x] Root authentication method (`unix_socket` vs password) — `SELECT user,host,plugin FROM mysql.user;`

**Exit:** every `VERIFY ON VM` item above has an answer in the Findings log, and this plan is updated.

## Phase 2 — Repository groundwork

**Goal:** prepare the repo so later phases are small, reviewable work units.

- [ ] Decide naming (record in Findings log):
  - package `tlania-callcenter`; service name (`tlania-dialer` with an `issabeldialer` alias, or keep `issabeldialer`);
  - install paths (`/opt/tlania/dialer` + `/etc/tlania/dialer`, or keep `/opt/issabel/...` for upgrade compatibility).
- [ ] Add `.atl/` and local tooling folders to `.gitignore`.
- [ ] Add `docs/tlania-port-plan.md` (this file) and keep it updated as the single source of progress.
- [x] Add a lint baseline script `tests/lint.sh`: `php -l` on every `.php` file and the `dialerd` script with PHP 8.4.
- [ ] Add static compatibility scan: PHPCompatibility (`phpcs --standard=PHPCompatibility --runtime-set testVersion 8.4`)
      and record the baseline report in `docs/`.
- [ ] Keep `build/5.0/` (Issabel) untouched until the Debian installer works; new code goes to `build/tlania/`.

**Exit:** lint and compatibility reports exist and are committed; naming decisions recorded.

## Phase 3 — PHP 8.4 compatibility

**Goal:** zero fatal errors and zero deprecations on PHP 8.4 in modules and dialer.

- [ ] Run `tests/lint.sh` on the VM's PHP 8.4; fix every parse error.
- [x] Replace PEAR `Console_Getopt` / `PEAR::isError` in `setup/dialer_process/dialer/dialerd:52-57` with native `getopt()` (PEAR is **not** installed on Tlania — the dialer cannot start without this fix).
- [x] Replace `PEAR::isError` in `modules/agent_console/libs/JSON.php:769` (or drop `JSON.php` and use `json_encode`/`json_decode`).
- [x] Fix `mysql_errno()` in `setup/dialer_process/dialer/phpagi.php:1731`.
- [x] Remove `E_STRICT` usage in `dialerd` (constant deprecated in PHP 8.4).
- [x] Implicit nullable parameters (`Type $x = null`) — convert to `?Type $x = null` (deprecated in 8.4). None found (multi-line scan of every signature).
- [ ] Dynamic properties (deprecated since 8.2): run dialer and modules with `error_reporting=E_ALL` and
      declare every property found; avoid `#[AllowDynamicProperties]` except as a temporary marker.
      Dialer: done. `ECCPProxyConn::$DEBUG` declared; the 10-minute `E_ALL` run with seeded data and ECCP
      sessions (`tests/lab/dialer-run.sh`) logged no other dynamic property. Web modules: follow-up.
- [x] Modernize the 72 `var $x` declarations to explicit visibility (cosmetic, same work unit as above).
      Dialer done (33 → `public`); web modules done (41 → `public`, the earlier "66" count included vendored JS).
- [x] Review `assert()` in `AMIEventProcess.class.php:621-622` (behavior changed with `zend.assertions`). Both removed; the invariant is a comment.
- [x] Sessions: verify `@session_start()` calls in `agent_console` and monitoring modules under PHP 8.4 + SSE.
- [x] Run the dialer in foreground with `display_errors=1` and `error_reporting=E_ALL` for 10 minutes; no warnings.
      `tests/lab/dialer-run.sh` (dialerd sets `E_ALL` and `display_errors=stderr`, the journal under systemd).

**Exit:** lint clean, PHPCompatibility clean for 8.4, dialer runs 10 min without deprecations.

## Phase 4 — Asterisk 24 compatibility

**Goal:** the dialer and console behave correctly against Asterisk 24 AMI and dialplan.

Version handling
- [ ] Installer gate (`build/5.0/install-issabel-callcenter.sh`, `setup/installer.php:254`): accept 22 and 24; reject unknown.
- [ ] `AsteriskCompat.class.php`: confirm the `>= 12` branch is the only one used; remove dead pre-12 paths
      (`Agent/XXXX`, `Agentlogoff`, `AgentCallbackLogin`, chan_agent) once tests pass.
- [x] Version parsing from `CoreSettings` (`AMIEventProcess.class.php:293-308`, `CampaignProcess.class.php:433-442`,
      `agent_console/index.php:49-53`) handles `24.x.y`.

AMI events (verify each against Asterisk 24 AMI docs and a live capture)
- [x] Capture a real event stream on the VM (`manager` session with `Events: on`) for: agent login/logout,
      inbound queue call answered/abandoned, outbound originate answered/failed, attended transfer, park/unpark, hangup.
- [ ] `Link`/`Unlink` handling with `Bridgestate=='Unlink'` (`AMIEventProcess.class.php:2956`) — legacy; ensure
      `BridgeEnter`/`BridgeLeave`/`BridgeDestroy` cover the same cases.
- [ ] `Join`/`Leave` aliases → `QueueCallerJoin`/`QueueCallerLeave`; `Dial` → `DialBegin`/`DialEnd`.
- [ ] `Agentlogin`/`Agentlogoff` → `AgentLogin`/`AgentLogoff` (app_agent_pool names); `AgentCalled`,
      `AgentConnect`, `AgentComplete`, `AgentDump` field names.
- [ ] `QueueMemberStatus`, `QueueMemberPause` (`QueueMemberPaused` alias), `QueueMemberAdded/Removed` field names
      (`Interface`, `StateInterface`, `Paused`, `PausedReason`).
- [ ] `ParkedCall`, `ParkedCallGiveUp` field names with `res_parking`.
- [ ] `PeerStatus` → also handle `ContactStatus`/`DeviceStateChange` for PJSIP endpoints.

AMI actions
- [ ] `Originate`, `Redirect`, `Hangup`, `SetVar`, `GetVar`, `QueueAdd`, `QueueRemove`, `QueuePause`,
      `QueueStatus`, `Park`, `Atxfer`, `MixMonitorMute`, `ExtensionState`, `Command` — exercise each on the VM.
- [ ] Remove unused actions from the `$_ami_cmds` table: `SIPPeers`, `SIPnotify`, `IAXPeers` (if unused), `Zap*`, `Monitor`, `MeetmeList`.
- [ ] `Command` with `database show/showkey/put/del` (`AMIEventProcess.class.php:1694`) still returns parseable output.
- [ ] AMI credentials: fallback to first user in `manager.conf` (`ConfigDB.class.php:333-344`) works with Tlania's `manager.conf` layout.

Channels and dialplan
- [ ] chan_sip is gone in Asterisk 24: SIP agent type must map to PJSIP; remove/disable `SIP/` paths in UI and dialer
      (about 110 references); keep `IAX2` and `DAHDI` (DAHDI tested on VM 205 only).
- [ ] Generated contexts in `setup/installer.php` (`llamada_agendada`, `agent-login`, `agents`, `atxfer-*`) load
      without warnings: `dialplan reload` + `dialplan show <ctx>`.
- [x] `agents.conf` `[agent-defaults]` template accepted by app_agent_pool on 24. (D1, VM 211: module Running with the template, `agent show all` and AgentLogin work.)
- [ ] Parking lot `callcenter_hold` (70000, 70001-70100) in `res_parking_custom_general.conf` loads and does not clash
      with tlaniaPBX parking.
- [ ] `Local/$OUTNUM$@from-internal` trunk default works with tlaniaPBX outbound routes.
- [ ] Recordings: MixMonitor files land where `calls_detail` reads them (`/var/spool/asterisk/monitor`).
- [ ] Queue strategy recommendations (no `ringall`, `autofill=yes`, `ringinuse=no`) applicable in tlaniaPBX queue module.

**Exit:** captured event fixtures committed under `tests/fixtures/ami/asterisk24/`, and the functional tests
T1–T8 in Phase 9 pass on the VM.

## Phase 5 — MariaDB 11.8

**Goal:** schema, migrations and queries work under MariaDB 11.8 defaults.

- [ ] Load `setup/call_center.sql` on 11.8; all tables and stored procedures created without warnings (`SHOW WARNINGS`).
- [ ] Root access in `setup/installer.php`: read `mysqlrootpwd` from `/etc/tlania.conf` (root uses `mysql_native_password` on Tlania), fallback `/etc/issabel.conf`.
- [ ] Replace `mysql` client calls with `mariadb` (or detect which binary exists).
- [ ] Change PDO DSNs from `charset=utf8` to `charset=utf8mb4` (`rep_agents_monitoring/index.php:418-596`, dialer workers).
- [ ] Test the 35 `GROUP BY` queries with `ONLY_FULL_GROUP_BY` and the server's default `sql_mode` (strict).
- [x] Remove the hardcoded fallback root password `iSsAbEl.2o17` (`modules/agent_console/libs/issabel2.lib.php:99`); the module fallback now reads `/etc/tlania.conf`, then `/etc/issabel.conf`.
- [x] Generate a random password for the `callcenter` DB user at install time (today: `callcenter`/`callcenter`)
      and write it to `dialerd.conf` and module configs; keep backward compatibility on upgrade.
      _Modules read it at run time from `/etc/tlania/dialer/db.conf` (`callcenter_db.lib.php`), falling back to
      `callcenter`/`callcenter` when the file is absent (Issabel); the upgrade path itself is tested with the `.deb`._
- [ ] `CREATE USER IF NOT EXISTS` / `ALTER USER ... IDENTIFIED BY` / `GRANT` sequence works on 11.8.
- [ ] Migrations in `installer.php` are idempotent: run the installer twice, no errors, no duplicate columns/indexes.

**Exit:** clean schema load, double-run installer is idempotent, reports render with real data.

## Phase 6 — Tlania framework and PBX integration

**Goal:** the module appears and works inside the Tlania web console like any other Tlania module.

- [x] Menu registration for checkout installs (`-l`): `menu.xml`, `module.conf` (`menu_remove=call_center`, `installer=none`) and `VERSION` staged in **`/usr/share/tlania/callcenter/`** and merged with `tlania-menumerge` (idempotent). A directory under `/usr/share/tlania/module_installer/` makes `tlania-module-sync --check` fail while dpkg does not know the package, so the `.deb` (Phase 7) moves it there and lets `tlania-module-sync` apply it. es-MX entry name "Centro de llamadas" is Phase 8.
- [ ] Framework libs: confirm API compatibility of `paloSantoDB`, `paloSantoGrid`, `paloSantoForm`, `paloSantoACL`,
      `paloSantoConfig`, `misc.lib.php`, `_tr`, `load_language_module`; adapt where signatures changed.
- [ ] Bundled `issabel2.lib.php`: credential lookup (`obtenerClaveAMIAdmin`, `obtenerClaveConocidaMySQL`,
      `generarDSNSistema`) reads Tlania's credential files.
- [ ] Replace hand-parsing of `/etc/amportal.conf` (`ECCPConn.class.php:1532`, `CampaignProcess.class.php:2132`)
      with one shared helper that knows Tlania's location.
- [ ] Dashboard: replace the `sed` patch on `ProcessesStatus/index.php` with the Tlania extension point, or drop it.
- [ ] `callcenter_config` start/stop (`paloSantoConfiguration.class.php:132-137`): call `sudo /usr/sbin/tlania-service <unit> start|stop|status`
      (already allowed for `asterisk` in `/etc/sudoers.d/tlania`); no new sudoers file.
- [ ] ACL: agent console and reports reachable for the right Tlania user groups.
- [ ] `phpagi-asmanager.php` dependency: use the system copy if Tlania ships it, otherwise bundle it inside the module.

**Exit:** all 32 modules open without PHP errors from the Tlania menu, with the Tlania theme.

## Phase 7 — Debian installer, service and packaging

**Goal:** one command installs, updates and removes the module on a clean Tlania VM.

Installer (`build/tlania/install-tlania-callcenter.sh`)
- [ ] `apt-get install` for missing deps (`php8.4-cli`, `php8.4-mysql`, `php8.4-mbstring`, `php8.4-xml`, `openssl`, ...).
- [ ] Remove Rocky-only steps: `dnf`, `rpm -q`, `util-linux-user`, `/etc/rocky-release` check, `chown asterisk.asterisk` (use `:`).
- [ ] Apache SSE snippet: install to `/etc/apache2/conf-available/tlania-callcenter-sse.conf` + `a2enconf`, socket
      `/run/php/tlania-fpm.sock`; reload `apache2`.
- [ ] Do not change the `asterisk` user's shell unless strictly required; document why if kept.
- [x] Flags: `-l` (local checkout), `-h` (help), `--dry-run`; logs to `/var/log/tlania-callcenter-install.log`.
- [ ] Update script and remove script for Debian; remove cleans dialplan includes, parking, sudoers, unit, apache conf.

Service
- [x] systemd unit with `After=`/`Requires=` the real MariaDB and Asterisk unit names on Tlania.
- [x] Consider `Type=simple` + foreground mode instead of `forking` + PID file; keep `User=asterisk`.
- [ ] Hardening: `ProtectSystem=full`, `PrivateTmp=yes`, `NoNewPrivileges=yes` (test that dialer still works).
- [ ] Logrotate files under `/etc/logrotate.d/`; log dir `/var/log/callcenter-module` (or Tlania naming).

ECCP TLS
- [ ] `eccp-cert.sh` writes to the chosen config path; reuse the Tlania certificate if one exists, else self-signed with SAN.
- [ ] Firewall: TCP 20005 allowed only where needed through `tlania-security` (document the rule; do not open to WAN).

Package
- [ ] `debian/` directory modeled on `tlania-reports` (`control`, `rules`, `postinst`, `prerm`, `postrm`, `copyright`).
- [ ] `postinst` runs DB setup idempotently and menu registration; `postrm purge` drops DB only on purge.
- [ ] Builds with `dpkg-buildpackage -us -uc` in a Debian 13 container.

**Exit:** on a freshly rolled-back VM: install → use → update → remove → reinstall, all without manual steps.

## Phase 8 — Tlania identity and es-MX

**Goal:** the module looks and reads like the rest of Tlania.

- [ ] Smarty templates use the `themes/tlania` tokens (light and dark), Inter and IBM Plex Mono.
- [ ] Replace Issabel names in UI strings with Tlania (keep license and authorship notices intact).
- [ ] `lang/es.lang` reviewed for es-MX wording; English kept as second language.
- [ ] Agent console usable on 1366×768 and on tablets.
- [ ] Help pages (`help/`) updated with Tlania screenshots.

**Exit:** visual review of every module in light and dark theme with no broken layout.

## Phase 9 — Functional test matrix (on VM)

Run after each phase that touches runtime code. Use two PJSIP softphones as agents and one as customer,
plus a SIP trunk or a local "fake trunk" extension for outbound.

| ID | Scenario | Pass criteria |
|---|---|---|
| T1 | Install on clean snapshot | Installer exits 0, dialer `active`, menu visible |
| T2 | Agent login/logout (PJSIP agent) | Console shows state; `queue show` lists member; logout removes it |
| T3 | Inbound campaign | Call enters queue, agent answers, form shown, `call_entry` row correct |
| T4 | Abandoned inbound call | Counted as abandoned in reports |
| T5 | Outbound campaign (predictive) | Numbers dialed, answered calls bridged to agent, failures retried per config |
| T6 | Scheduled callback (`llamada_agendada`) | Callback fires to the right agent at the scheduled time |
| T7 | Breaks / hold (`callcenter_hold` parking) | Pause, hold and resume update state and reports |
| T8 | Attended transfer | Transfer completes; call accounted once |
| T9 | Recording | MixMonitor file exists and plays from `calls_detail` |
| T10 | ECCP client over TLS | `eccp-examples/` login, getagentstatus, hangup work against :20005 |
| T11 | SSE agent console | Real-time updates without polling errors in Apache/php-fpm logs |
| T12 | Reports | All report modules render with data, no SQL errors |
| T13 | Do-not-call list + CLI tool | Number blocked in campaign; `issabel-callcenter-local-dnc` works |
| T14 | Dialer restart mid-call | Calls in progress survive; state recovers after restart |
| T15 | Asterisk restart | Dialer reconnects to AMI automatically |
| T16 | Update and remove | Update keeps data; remove leaves Asterisk config clean |
| T17 | DAHDI/FXO trunk (VM 205) | Outbound campaign through FXO works (optional) |

- [ ] Each test has a short script or step list in `tests/functional/Tn.md`.
- [ ] Results recorded in the Findings log with date, VM and commit.

## Phase 10 — Delivery

- [ ] One commit per work unit (conventional commits), each validated on the VM before push.
- [ ] Update `README.md`: Tlania requirements, install command, supported versions, known limits.
- [ ] Update `CHANGES.md` and bump `VERSION` (e.g. `6.0.0-alpha.1` — breaking platform change).
- [ ] Replace the Rocky RPM workflow with a Debian 13 workflow: lint, PHPCompatibility, `.deb` build.
- [ ] Tag the first working build and attach the `.deb` to a GitHub release.
- [ ] Open an issue in `tlaniapbx/tlania-distro` proposing the module as optional package.

## Risks

| Risk | Impact | Mitigation |
|---|---|---|
| `app_agent_pool` not shipped/loaded in `tlania-asterisk` | Agents cannot log in | Check in Phase 1; request module in `tlania-asterisk` or switch to dynamic queue members |
| AMI event names/fields changed between 20 and 24 | Silent state errors in dialer | Live capture fixtures + replay tests (Phase 4) |
| chan_sip removal | SIP agents/trunks break | Migrate all to PJSIP; migration note for Issabel users |
| tlaniaPBX overwrites `extensions_custom.conf` or parking files | Dialplan lost on PBX reload | Use dedicated include files owned by the module |
| Framework API drift in `tlania-framework` | Modules fail to render | Phase 6 compatibility check per lib |
| Hardcoded credentials (`callcenter`/`callcenter`, fallback root password) | Security exposure | Random passwords at install (Phase 5) |
| Tlania is alpha (0.1.0 alpha.7) | Platform changes under us | Pin tested Tlania version in README; re-run T1–T16 per Tlania release |

## Findings log

| Date | VM | Item | Result |
|---|---|---|---|
| 2026-12-11 | 211 | Web console | `https://192.168.100.210/` serves TLANIA PBX login, Issabel 5 framework with `themes/tlania` |
| 2026-12-11 | 211 | SSH | Root password login rejected by sshd; key injected through the QEMU guest agent from the Proxmox host |
| 2026-12-11 | 211 | Platform | `Tlania PBX 0.1.0 alpha.7`, Asterisk 24.0.0, PHP 8.4.28, MariaDB 11.8.9, 4 vCPU, 7.7 GiB RAM, 54 GB disk |
| 2026-12-11 | 211 | Snapshot | `callcenter-baseline` created; `tests/lab/lab.sh rollback` verified |
| 2026-12-11 | 211 | Lint | `tests/lint.sh` on PHP 8.4.28: 170 files, 0 errors, 0 compile-time deprecations |
| 2026-12-11 | 211 | Agents | `app_agent_pool.so` installed but `noload` by design (Tlania comment: queues use Local channels) → D1 |
| 2026-12-11 | 205–208 | Reachability | Running in Proxmox but unreachable on .212–.215 and no guest-agent IP; not used yet |
| 2026-12-11 | — | Proxmox | API token scoped to pool `ci` only; loop uses root SSH on the host instead |
| 2026-12-11 | local | PHP | Operator machine has PHP 8.5.4 for local lint; no git hooks installed |
| 2026-12-11 | 211 | dialerd startup (PHP 8.4) | PEAR `Console_Getopt` replaced by native `getopt('d')` (invalid option prints usage, exit 1); `E_STRICT` and `mysql_errno()` removed. Also needed to start: `AbstractProcess::inicioPostDemonio()`/`limpiezaDemonio()` signatures aligned with subclasses (PHP 8 fatal), `getIterator(): Traversable` in `ListaAgentes`/`ListaLlamadas`, optional 5th arg in error handlers, `exit()` no longer receives null and the error handler no longer writes to the closed log on shutdown. `dialerd -d` as `asterisk` from a copy of the dialer dir: monitor, HubProcess and AMIEventProcess start with no PHP fatal or deprecation; CampaignProcess/SQLWorkerProcess/ECCPWorkerProcess fail with `1045 Access denied for user 'callcenter'@'localhost'` (DB user not created yet), ECCPProcess fails reading `/etc/issabel/dialer/eccp.pem` (cert not installed), AMIEventProcess waits for AMI credentials. Pre-existing, not fixed: dialerd refuses root with exit 0; config is `dialerd.conf` next to the script, not `/etc/dialerd.conf`; `stream_select()` EINTR warning on SIGINT; ECCPProcess `finalizarServidor() on null` on failed startup |
| 2026-12-11 | 211 | Inventory: OS | Debian GNU/Linux 13 (trixie), `x86_64`; packages `apache2` 2.4.71-1~deb13u1, `php8.4-cli`/`php8.4-fpm` 8.4.28-1~deb13u1, `mariadb-server` 1:11.8.9+ds-0+deb13u1, `tlania-asterisk` 24.0.0-13, `tlania-framework` 5.0.0.58, `tlania-reports` 5.0.0.18, `tlania-pbx` 5.0.0.27; `nginx` absent |
| 2026-12-11 | 211 | Inventory: units | Web `apache2.service` (no nginx), `php8.4-fpm.service`, `mariadb.service` (aliases `mysql.service`, `mysqld.service`), `asterisk.service` (`Type=simple`, `User=asterisk`, `asterisk -f`). Tlania units: `tlania-dahdi`, `tlania-firewall`, `tlania-portknock` (active, oneshot), `tlania-firstboot`, `tlania-module-sync` (oneshot, `ConditionPathExistsGlob=/var/lib/tlania/modules/*.queued`), `tlania-geoip-update`/`tlania-postfix-stats` (timers). `platform_unit` in `/usr/share/tlania/platform.sh` maps apache→`apache2.service`, mariadb→`mariadb.service`, asterisk→`asterisk.service` |
| 2026-12-11 | 211 | Inventory: web / php-fpm | `DocumentRoot /var/www/html` (`000-default.conf`, `tlania-ssl.conf`); Apache runs as `www-data`; `conf-enabled/tlania.conf` sends `*.php` to pool `[tlania]` (`/etc/php/8.4/fpm/pool.d/tlania.conf`): `user/group = asterisk`, `listen = /run/php/tlania-fpm.sock` (owner `www-data:www-data`, 0660). Default `[www]` pool disabled by `zz-tlania-www-off.conf` (socket `/run/php/php8.4-fpm-www-disabled.sock`, root 0600) |
| 2026-12-11 | 211 | Inventory: module framework | `/usr/share/tlania/module_installer/<pkg>/` holds `module.conf` + `menu.xml` + `setup/db/db.info` (+ `install/`, `update/<db>/version_sql/`); `/usr/share/issabel/module_installer` and `issabel-menumerge` absent. `module.conf` keys: `menu_remove`, `menu_obsolete`, `installer=always\|install\|none` (runs `setup/installer.php` as `asterisk`), `db=<dir with db.info>`; unknown keys fail the module. Applied by `/usr/sbin/tlania-module-sync [--check\|--rearm]` (POSIX sh) through the `tlania-framework` dpkg file trigger (`interest-noawait /usr/share/tlania/module_installer`, `/var/www/html`); it calls `/usr/bin/tlania-menumerge` (PHP) and `/usr/bin/tlania-dbprocess`, state in `/var/lib/tlania/modules/<pkg>.version`/`.d`. **It takes the version from `dpkg-query`: a directory whose package dpkg does not know fails with "dpkg-query knows no version for it"**, so `install-tlania-callcenter.sh -l` must either install a `.deb` or call `tlania-menumerge`/`installer.php` itself. `tlania-reports` ships no postinst/prerm; its postrm `purge` only touches `/var/lib/tlania/modules/tlania-reports.purge` and fires the trigger. `tlania-reports` module.conf: `menu_remove=reports`, `installer=none`, `db=setup/db` (sqlite3 db in `/var/www/db`); `installer=always` is used by `tlania-pbx`, `tlania-security`, `tlania-email-admin`, `tlania-my-extension` |
| 2026-12-11 | 211 | Inventory: framework libs | `/var/www/html/libs/`: `paloSantoDB`, `paloSantoGrid`, `paloSantoForm`, `paloSantoACL`, `paloSantoConfig`, `paloSantoInstaller`, `paloSantoNavigation` `.class.php` and `misc.lib.php` present; `paloSantoModuloXML.class.php` absent (API compatibility is Phase 6). `/var/lib/asterisk/agi-bin/phpagi-asmanager.php` and `phpagi.php` present (`asterisk:asterisk`, not owned by any package). `modules/dashboard/applets/ProcessesStatus/index.php` present. `asterisk` DB tables `trunks`, `devices`, `incoming`, `sip`, `iax`, `users` exist; no `call_center` DB |
| 2026-12-11 | 211 | Inventory: service control | `/etc/sudoers.d/tlania`: `asterisk` may run `/sbin/shutdown`, `/usr/sbin/tlania-helper` and `/usr/sbin/tlania-service <unit> <verb>`. `tlania-service` allows `status`/`is-active`/`is-enabled` on any unit but `start`/`stop`/`restart`/`reload`/`enable`/`disable` only for `asterisk`, `httpd`/`apache2`, `postfix`, `mariadb`/`mysqld`, `prosody`, `openfire`, `hylafax`, `tlania-portknock`; any other unit exits 2. **The dialer unit cannot be started/stopped from the GUI through it as shipped** (affects Phase 6 `callcenter_config`) |
| 2026-12-11 | 211 | Inventory: credentials | `/etc/tlania.conf` present (`asterisk:asterisk` 0600), keys `mysqlrootpwd`, `amiadminpwd`, `cyrususerpwd`, `pbxapijwtsecret`. `/etc/issabel.conf` absent. `/etc/amportal.conf` present (`asterisk:asterisk` 0660), relevant keys `AMPDBHOST`, `AMPDBNAME`, `AMPDBUSER`, `AMPDBPASS`, `AMPDBENGINE`, `AMPMGRUSER`, `AMPMGRPASS`, `ASTMANAGERHOST`, `ASTMANAGERPORT`, `ASTETCDIR`, `ASTAGIDIR`, `ASTSPOOLDIR`, `MIXMON_DIR`, `AMPASTERISKUSER`, `AMPWEBROOT`. `/etc/tlaniapbx.conf` present (0660), PHP file setting `$amp_conf['AMPDBUSER'\|'AMPDBPASS'\|'AMPDBHOST'\|'AMPDBNAME'\|'AMPDBENGINE'\|'datasource']`. `/etc/elastix.conf` absent. Values not recorded |
| 2026-12-11 | 211 | Inventory: MariaDB | `mysql` and `mariadb` both in `/usr/bin` (client 15.2 from 11.8.9). `mysql.user`: `root`, `mysql`, `mariadb.sys`, `asteriskuser`, `roundcube` @`localhost`, plugin `mysql_native_password`; root also has an `auth_or` alternative, and `mariadb -uroot` without password succeeds as OS root (unix_socket). `@@sql_mode = STRICT_TRANS_TABLES,ERROR_FOR_DIVISION_BY_ZERO,NO_AUTO_CREATE_USER,NO_ENGINE_SUBSTITUTION` (no `ONLY_FULL_GROUP_BY`), `utf8mb4` / `utf8mb4_general_ci`. Databases: `asterisk`, `asteriskcdrdb`, `endpointconfig`, `meetme`, `roundcubedb` |
| 2026-12-11 | 211 | Inventory: Asterisk | `core show version`: `Asterisk 24.0.0 built by tlania @ tlania on a x86_64 running Linux on 2026-12-04 22:42:32 UTC`. Loaded: `app_queue`, `app_mixmonitor`, `res_parking`, `chan_pjsip`, `chan_iax2`, `chan_dahdi`, `func_db`, `res_agi`. Not loaded: `app_agent_pool` (`.so` present, `noload` at `modules.conf:103`); `app_monitor` and `chan_sip` absent (no `.so`). `from-internal` exists (includes `from-internal-noxfer`, `from-internal-xfer`). Default parking lot: ext 70, spaces 71-78 |
| 2026-12-11 | 211 | Inventory: AMI | `manager.conf`: `enabled = yes`, `bindaddr = 0.0.0.0`, `port = 5038`, single user `[admin]` (`permit=127.0.0.1/255.255.255.0`, read/write include `system,call,agent,user,config,command,dialplan,originate,...`), no `displayconnects` key; includes `manager_general_additional.conf`, `manager_additional.conf`, `manager_custom.conf` (empty). `manager show users` → `admin` only; TLS disabled |
| 2026-12-11 | 211 | Inventory: dialplan files | `extensions.conf` includes `extensions_override_tlaniapbx.conf`, `extensions_additional.conf`, `extensions_custom.conf`. `res_parking.conf`: `[general]` `#include res_parking_custom_general.conf`; `[default]` `#include res_parking_custom.conf`, `#include res_parking_additional.conf`. 32 `*_custom*.conf` files exist, all empty, `asterisk:asterisk`, among them `extensions_custom.conf`, `res_parking_custom.conf`, `res_parking_custom_general.conf`, `queues_custom.conf`, `modules_custom.conf`, `manager_custom.conf`. `*_additional.conf` are generated by TlaniaPBX ("Do NOT edit"); `agents.conf` absent |
| 2026-12-11 | 211 | Inventory: PHP CLI | PHP 8.4.28 (cli, NTS); `pcntl support => enabled` (built in, no ini), `posix` via `20-posix.ini`, `disable_functions` empty; `json mbstring openssl pcntl pdo_mysql pdo_sqlite posix sockets sqlite3 xml` loaded. **Correction:** PEAR is installed (`php-pear` 1:1.10.16, `/usr/bin/pear`), `Console/Getopt.php` resolves to `/usr/share/php/Console/Getopt.php`; the earlier "absent" note was wrong (`dialerd` no longer needs it) |
| 2026-12-11 | 211 | Inventory: asterisk user | `asterisk:x:988:988:Asterisk PBX:/var/lib/asterisk:/bin/bash`; groups `asterisk`, `www-data` (shell already `/bin/bash`, no change needed) |
| 2026-12-11 | 211 | Phase 1 summary | All read-only Phase 1 items answered on VM 211 after `tests/lab/lab.sh rollback`; PHP 8.4.28 lint clean (170 files). Theme item deferred to Phase 8. Installer must handle the `dpkg-query` requirement and the dialer unit gap in `tlania-service` (see rows above) |
| 2026-12-11 | 211 | Installer core (dialer path) | New `build/tlania/install-tlania-callcenter.sh` (`-l`, `-h`, `--dry-run`, appends to `/var/log/tlania-callcenter-install.log`; `tests/lab/lab.sh install` no longer tees into the same file). Preflight: root, Debian, Asterisk major in `24` (`asterisk -V`), `php8.4-cli`, MariaDB active; `apt-get` only for missing `php8.4-mysql`/`mbstring`/`xml`/`openssl`. Credentials read at run time from `/etc/tlania.conf` (fallback `/etc/issabel.conf`), never logged; root DB access via unix_socket (password fallback through `MYSQL_PWD`). `call_center` created with utf8mb4 and `call_center.sql` loaded only into an empty DB (24 tables; the schema defines no `call_center_ext`). `callcenter@localhost` gets a random `openssl rand -hex 24` password stored in `/etc/tlania/dialer/db.conf` (`root:asterisk` 0640); login with it succeeds, with `callcenter` fails. Dialer copied to `/opt/tlania/dialer` (`asterisk:asterisk`); generated `dialerd.conf` next to `dialerd` (`root:asterisk` 0640) carries the DB credentials, `[asterisk] astuser=admin`/`astpass` from `amiadminpwd` and `[eccp] tls_cert/tls_key=/etc/tlania/dialer/eccp.{pem,key}`. `ConfigDB` now takes AMI credentials from `dialerd.conf` when `valor_config` defines none (before the `manager.conf` fallback); `eccp-cert.sh` defaults to `/etc/tlania/dialer` and unit `tlania-dialer` when `/etc/tlania.conf` exists (`ECCP_CERT_DIR`, `ECCP_DIALER_UNIT` override). Cert generated with `ECCP_CERT_MODE=generate-san`. Unit `tlania-dialer.service`: `Type=simple`, `User=asterisk`, `ExecStart=/usr/bin/php8.4 /opt/tlania/dialer/dialerd -d`, `After`/`Requires` `mariadb.service asterisk.service`, `KillMode=mixed`. After `lab.sh fresh`: unit active (and after 60 s) and enabled; monitor, HubProcess, AMIEventProcess, CampaignProcess, ECCPProcess, SQLWorkerProcess and 2 ECCPWorkerProcess up; 4 `admin` AMI sessions from 127.0.0.1; ECCP TLS on `0.0.0.0:20005`; journal and `dialerd.log` free of FATAL/1045/deprecation. Second `lab.sh install` exits 0 and keeps DB, data, user password hash, `db.conf` and certificate. `--dry-run` changes no file, log or service. shellcheck clean on the installer; lint 170 files clean. Not done here: reuse of a Tlania certificate, web modules/menu, logrotate, hardening |
| 2026-12-11 | 211 | Installer: web modules + menu | `install-tlania-callcenter.sh -l` now also copies each `modules/<m>/` (31 dirs; the plan's "32" and the example `ccon_report` do not exist in the repo) over `/var/www/html/modules/<m>` (`asterisk:asterisk`, other files kept), stages `menu.xml`/`module.conf`/`VERSION` in `/usr/share/tlania/callcenter/` and runs `/usr/bin/tlania-menumerge` on it, as `tlania-module-sync` does. Staging under `module_installer/tlania-callcenter` was tried: `tlania-module-sync --check` then exits 1 (`pending: tlania-callcenter (error, package not configured)`, dpkg-query knows no version). Menu DB `/var/www/db/menu.db` (`menu(id, IdParent, Link, Name, Type, order_no)`): 37 rows under `call_center`, no duplicate ids, `menu`/`acl_resource` row counts unchanged by a second install; `--check` exits 0; dialer active after both installs. DB access: the 31 module configs and the 7 `new PDO(..., 'asterisk', 'asterisk')` calls in `agent_console`/`rep_agents_monitoring` use `callcenter_dsn()`/`callcenter_db_login()` (`modules/agent_console/libs/callcenter_db.lib.php`, reads `/etc/tlania/dialer/db.conf` at run time, readable by the `asterisk` php-fpm pool; no secret under the web root); `rep_incoming_calls_monitoring` also sets `cadena_dsn` (the framework default is `asterisk:asterisk`). Tlania renamed `$_SESSION['issabel_user']`/`$arrConf['issabel_dsn']` to `tlania_*`: `callcenter_framework_user()`/`callcenter_acl_dsn()` in `issabel2.lib.php` (used by `agent_console`, `campaign_monitoring`). New `tests/lab/web-smoke.sh` opens modules over https with an admin session built from `paloACL::sessionToken()` (no password) and checks the Apache, php-fpm and `/var/log/tlania-php/error.log` logs: `agent_console`, `campaign_monitoring`, `calls_detail` clean. Not installed (not needed to open the modules): `issabel-sse.conf` (Phase 7 SSE item, socket must become `/run/php/tlania-fpm.sock`), dashboard icon/patch (Phase 6), `/var/log/callcenter-module` + logrotate (only used with `CALLCENTER_DEBUG`). **Remaining gaps** seen with the smoke test on all 31 modules: `campaign_out` HTTP 500 (`TypeError: Cannot access offset of type string on string` in the framework grid template `_list.tpl` from `campaign_out/index.php:255`); `agents` warns on missing `/etc/asterisk/agents.conf` (D1); PHP 8 notices/deprecations (assign-by-reference of `new`, null to `trim`/`htmlentities`, dynamic properties, undefined keys) in `agents`, `calls_per_agent`, `calls_per_hour`, `campaign_in`, `cb_extensions`, `external_url`, `graphic_calls`, `reports_break`, `rep_trunks_used_per_hour`, `rep_incoming_calls_monitoring`, `agent_console/libs/JSON.php` (Phase 3) |
| 2026-12-11 | 211 | campaign_out HTTP 500 | Root cause: `listCampaign()` seeded the grid data with `$arrData[] = ''`, so the first grid row was the string `''` (the only row with no campaigns). The framework `_list.tpl` reads `$data['ctrl']` on every row; on PHP 8 a string offset with a string key throws `TypeError: Cannot access offset of type string on string` (PHP 7 only warned and showed an empty first row). Fix: start with `$arrData = array()` in `modules/campaign_out/index.php`; no framework change. `web-smoke.sh campaign_out` → HTTP 200 and no new lines in the Apache, php-fpm and `/var/log/tlania-php/error.log` logs, both with no campaigns and with one test campaign (its row renders in the grid). `agent_console`, `campaign_monitoring`, `calls_detail` still clean; lint 171 files clean; second `lab.sh install` exits 0 with `tlania-dialer` active. The campaign_out list request emits no other notices. Still emitting notices (unchanged): `agents`, `calls_per_agent`, `calls_per_hour`, `campaign_in`, `cb_extensions`, `external_url`, `graphic_calls`, `reports_break`, `rep_trunks_used_per_hour`, `rep_incoming_calls_monitoring`, `agent_console/libs/JSON.php` (Phase 3) |
| 2026-12-11 | 211 | Web notices: `agent_console` JSON.php, `agents`, `campaign_in` | `modules/agent_console/libs/JSON.php`: PEAR removed (`Services_JSON::isError()` is now a static `instanceof Services_JSON_Error` check with optional code; `Services_JSON_Error` is a standalone class keeping `getMessage()`/`getCode()`), `$use` declared (no dynamic property), `reduce_string()`/`decode()` accept null. The old non-PEAR check compared `get_class()` with a lowercase name and never matched, so encode errors are now detected as intended. `agents`/`campaign_in`: `=&` on `fetchTable()`/`getFirstRowQuery()`/`getCompletedCampaignData()` results dropped ("Only variables should be assigned by reference"); NULL `eccp_password` cast to string before `trim()` in the agent form; `adaptar_formato_rte()` casts the script to string; `listCampaign()` initialises `$arrCampaign` and reads `errMsg` from the model, not from the null result. Verified with seeded data (agent 9001 with NULL ECCP password, form, queue 8999, incoming campaign): `web-smoke.sh` HTTP 200 for list/new/edit of `agents` and `campaign_in`, `agent_console`, `rep_agents_monitoring`, `form_designer`; POSTs (agent update/create, campaign update/create/status, CSV, `agents` `reparar_db` JSON) leave no new Notice/Warning/Deprecated/Fatal from these modules; `php8.4` CLI `Services_JSON` encode/decode (UTF-8, nested, loose type, null input, resource error, suppress errors) correct; lint 171 files clean; second `lab.sh install` exits 0, `tlania-dialer` active. Only remaining warning: missing `/etc/asterisk/agents.conf` in `Agentes.class.php` (D1, not fatal: `file()` failure is handled). Still emitting notices: `calls_per_agent`, `calls_per_hour`, `cb_extensions`, `external_url`, `graphic_calls`, `reports_break`, `rep_trunks_used_per_hour`, `rep_incoming_calls_monitoring`, and `rep_agents_monitoring` ("Trying to access array offset on null" at `index.php:266-272` once an agent exists) |
| 2026-12-11 | 211 | p3-web-notices-reports-batch1 BLOCKED | Web notices in `calls_per_agent`, `calls_per_hour`, `reports_break`, `rep_trunks_used_per_hour` were fixed and passed VM checks (lint 171 files clean, HTTP 200 and no new Notice/Deprecated/Fatal lines), but criterion 6 failed: the changes were never committed or pushed (origin/main stayed at `d4f4cce`). Work saved as stash `blocked p3-web-notices-reports-batch1`; the task stays open for a retry |
| 2026-12-11 | 211 | Web notices: `calls_per_agent`, `calls_per_hour`, `reports_break`, `rep_trunks_used_per_hour` (RESOLVED, retry of the BLOCKED entry above) | `calls_per_agent`: filter values cast to string before `trim()` (`getParameter()` returns NULL), `paloSantoCallsAgent` declares `$_DB`/`$errMsg` (no dynamic properties), `$inbound`/`$outbound` and the per-type arrays initialised, agent name cast to string before `htmlspecialchars()` (calls with no agent give NULL from the `LEFT JOIN`). `calls_per_hour`: `=&` on `fetchTable()` dropped; filter form title `''` instead of NULL (framework `paloForm::fetchForm()` passes it to `htmlentities()`). `reports_break`: `=&` on both `fetchTable()` calls dropped; the totals row now reserves column 2 (Break Counts, added by the fork), so the overall-total cell exists from the start (before, its first use raised `Undefined array key`: `index.php:173` when a break was taken, `:187` otherwise; the rendered totals are unchanged). If `getReportesBreak()` returns NULL (an unparseable date such as a Spanish month name, or a query error) the report now renders empty instead of `foreach() argument must be of type array|object` / `Trying to access array offset on null` warnings. `rep_trunks_used_per_hour`: `array_shift(array_keys(...))` split into a variable ("Only variables should be passed by reference"); the query-error message reads `errMsg` from the report model instead of the undefined `$oCalls`. Verified after `lab.sh fresh` with seeded data (agent 9001, queue 8999, three incoming calls on trunk `SIP/trunk1` incl. two with no agent, one `Hold` break in `audit`): `web-smoke.sh` HTTP 200 and no new Notice/Warning/Deprecated/Fatal lines for the default view of the four modules and for filtered GETs (dates + agent/queue/type for `calls_per_agent`, dates + type/status/queue for `calls_per_hour`, dates for `reports_break`, dates + trunk for `rep_trunks_used_per_hour`); `agent_console`, `campaign_out`, `agents`, `campaign_in`, `calls_detail` clean before seeding (only the D1 `agents.conf` warning); lint 171 files clean; second `lab.sh install` exits 0, `tlania-dialer` active. New finding: once a call with no agent exists, `calls_detail/index.php:243` passes NULL to `htmlentities()` (Deprecated). Still emitting notices: `cb_extensions`, `external_url`, `graphic_calls`, `rep_incoming_calls_monitoring`, `rep_agents_monitoring` ("Trying to access array offset on null" at `index.php:266-272` once an agent exists), `calls_detail` (with agentless calls, see above) |
| 2026-12-11 | 211 | Web notices: `calls_detail`, `graphic_calls`, `hold_time`, `ingoings_calls_success` | `calls_detail`: agent name cast to string before `htmlentities()` (calls with no agent give NULL from the `LEFT JOIN`, `index.php:243`); when the date filter does not validate (e.g. `date_start=bad`) the filter controls now describe the submitted values instead of reading offsets of the NULL `$paramLista` (`Trying to access array offset on null` / `Undefined array key` warnings at `index.php:293-314`); `leerDetalleLlamadas()` no longer returns by reference (its `return NULL` would raise "Only variable references should be returned by reference"). `graphic_calls`: `=&` on `fetchTable()` dropped (`paloSantoCallsHour.class.php:155`); filter form title `""` instead of NULL (`paloForm::fetchForm()` passes it to `htmlentities()`); the chart `<img>` request (`action=graph_histogram`) died with `Class "Graph" not found` because Tlania ships only the `paloSantoGraphImage.lib.php` stub (no JpGraph), so it now answers with the stub's 1x1 placeholder PNG when `Graph` is missing (the chart itself is not drawn; porting it to Chart.js is open). `hold_time` and `ingoings_calls_success` raised nothing (no change). Verified after `lab.sh fresh` with seeded data (agent 9001, queue 8999, three incoming calls incl. two with no agent and one abandoned, an outgoing campaign with a Success and a NoAnswer call): HTTP 200, the module title in the page and no new Notice/Warning/Deprecated/Fatal lines in the Apache, php-fpm and `/var/log/tlania-php/error.log` logs for the default view, filtered GETs (dates for all four; plus type/state/queue for `graphic_calls` and `hold_time`) and filtered POSTs (dates + call type/agent and an invalid date for `calls_detail`, dates + type for `graphic_calls`, dates + type/state for `hold_time`, dates for `ingoings_calls_success`); seeded rows render in the grids. Before the fix the same runs logged the `htmlentities()` deprecations, the `=&` notice and the warnings above. Lint 171 files clean |
| 2026-12-11 | 211 | p3-web-notices-batch3 BLOCKED | Web notices in `agent_break`, `break_administrator`, `queues`, `client` were fixed and passed VM checks (fresh install, web-smoke, 26 non-default requests, lint 171 files clean), but criterion "committed, pushed, HEAD equals origin/main, working tree clean" failed: the changes were never committed or pushed (origin/main stayed at `c9a5574`). Work saved as stash `blocked p3-web-notices-batch3` (`stash@{0}`); the task stays open for a retry |
| 2026-12-11 | 211 | Web notices: `agent_break`, `break_administrator`, `queues`, `client` (RESOLVED, retry of the BLOCKED entry above) | `break_administrator`: break description cast to string before `htmlentities()` (`description` is nullable, `index.php:149`); a failed deactivation called `addAssign()` on the undefined `$respuesta` (leftover xajax code: `Undefined variable` warning plus `Call to a member function addAssign() on null` fatal, HTTP 500, e.g. `deactivate` with `id_break=abc`), it now assigns the error to Smarty like the activate branch; `=&` on `fetchTable()` dropped in `createBreak()` ("Only variables should be assigned by reference"). `queues`: `adaptar_formato_rte()` casts the script to string (an incoming queue with a NULL script raised the `str_replace()` deprecation on `action=edit_queue`). `client`: an upload POST with no `fileCRM` file raised `Undefined array key`/`array offset on null` warnings and then `ValueError: Path must not be empty` (HTTP 500), it now shows "Error while loading file"; `fgetcsv()` gets the explicit `$enclosure`/`$escape` defaults (PHP 8.4 deprecates the implicit `$escape`); empty CSV fields (NULL from `fgetcsv()` on blank lines) cast to string before `mb_convert_encoding()`; the unsupported-attribute message read the undefined `$sAtributo` instead of `$atributo` (warnings, empty attribute name in the message); a missing ID column (NULL) cast to string before `preg_match()`. `agent_break` raised nothing (no change). Verified with seeded data (breaks with NULL description and inactive status, a closed and an open break plus a closed `Hold` in `audit` for agent 9001, incoming queue with NULL script, CSV uploads with header, missing columns, extra column and two valid rows that insert then update contacts): HTTP 200 and no new Notice/Warning/Deprecated/Fatal lines in the Apache, php-fpm and `/var/log/tlania-php/error.log` logs for the default views, `agent_break` detailed/general with and without Hold, POSTed dates, invalid date and invalid type, CSV export; `break_administrator` new/edit/invalid id, save empty and duplicate name, activate/deactivate valid and invalid id; `queues` status filters all/invalid, `new_queue`, `edit_queue` valid/invalid, empty save, invalid status change; `client` form, POST without file, the uploads above and `csvdownload`. Before the fix the same runs logged the deprecations, warnings and both fatals above. Test data removed afterwards; `web-smoke.sh agent_break break_administrator queues client` clean before and after; lint 171 files clean |
| 2026-12-11 | 211 | p3-web-notices-batch4 BLOCKED | Web notices in `cb_extensions`, `external_url`, `rep_incoming_calls_monitoring`, `rep_agents_monitoring` were fixed and passed VM checks (fresh install, lint 171 files clean, 4-module smoke HTTP 200 with no new log lines, 34 GET/POST variants with no new log lines), but the commit and push criterion was not met: the work stayed uncommitted, HEAD equals origin/main at f89e97d. Work saved in stash `blocked p3-web-notices-batch4`. |
| 2026-12-11 | 211 | Web notices: `cb_extensions`, `external_url`, `rep_incoming_calls_monitoring`, `rep_agents_monitoring` (RESOLVED, retry of the BLOCKED entry above) | Before (fresh install, `web-smoke.sh` on the four modules): `cb_extensions` "Only variables should be assigned by reference" (`=&` on `fetchTable()`, `libs/Agentes.class.php:88`); `external_url` the same on `getFirstRowQuery()` (`libs/externalUrl.class.php:51`); `rep_incoming_calls_monitoring` `Undefined array key` x6 at `index.php:127` (with no incoming queue the totals row read keys never set); `rep_agents_monitoring` raised nothing only because the dialer failed the request (see below). With seeded data (agent `Agent/9001`, agent `PJSIP/9002` added to Asterisk queue `default`, `queue_call_entry` row `default`, one `campaign_external_url` row) the known `Trying to access array offset on null` x6 at `rep_agents_monitoring/index.php:266-272` reproduced (no agent in a Call Center queue leaves `$tuplaTotal` NULL), plus, while the dialer had not loaded a new agent yet, `foreach() argument must be of type array` and `Attempt to read property "status" on array` in `agent_console/libs/paloSantoConsola.class.php:1277,1296` (the ECCP `getmultipleagentstatus` failure reply has no `agents` element). Non-default requests added: `cb_extensions` `Undefined array key "id_agent"` + `preg_match()` NULL deprecation (`index.php:194`, POST `id_campaign` without `id_agent`) and `trim()` NULL deprecation (`index.php:277`, agent with NULL `eccp_password` saved without ECCP fields); `external_url` `Undefined array key "id_url"` + `ctype_digit()` NULL deprecation (`index.php:130`, the POST check read `$_GET['id_url']`); `checkStatus` with `clientstatehash` in a session that never opened the page: `Undefined array key` on `$_SESSION[module]` in both monitoring modules; `rep_agents_monitoring` `checkStatus` with a hand-made `clientstate`: `Undefined array key "oncallupdate"/"onhold"` and a fatal `TypeError: Cannot access offset of type string on string` (HTTP 500). Fixes: `=&` dropped in both libs; `rep_incoming` totals cell prints `''` when the key is unset; `rep_agents` starts an empty totals tuple (agents/calls `''`, times 0) when no agent row was emitted, so the row renders as before (same 84101-byte page); `paloSantoConsola` skips the missing `agents` element and reads `status` with `isset()` (status `''`, as before); `cb_extensions` checks `id_agent` is set and casts the fields to string before `trim()`; `external_url` validates `$_POST['id_url']` (cast to string); both `checkStatus` hash checks read the session hash with `isset()` (a missing hash still answers `mismatch`); `rep_agents` drops non-array rows of a submitted `clientstate` and defaults `status`/`oncallupdate`/`onhold`. After: `lab.sh install` + `web-smoke.sh cb_extensions external_url rep_incoming_calls_monitoring rep_agents_monitoring` HTTP 200 with no new lines in the Apache, php-fpm and `/var/log/tlania-php/error.log` logs, with seeded data, with an agent in no queue, with an agent not yet loaded by the dialer and with no data; 39 non-default GET/POST requests (status filters, delete/disconnect, new/edit/cancel forms with valid, duplicate, mismatched, non-numeric and empty values, invalid ids, shift filters incl. overnight and invalid, unknown actions, `checkStatus` long-poll/hash/`clientstate` variants) all clean; `agent_console`, `campaign_monitoring`, `calls_detail` still clean; test data removed; lint 171 files clean. Independent before/after check: the `HEAD` copy of `rep_agents_monitoring/index.php` deployed over the fixed one with only agent `Agent/9001` seeded logged the six `Trying to access array offset on null` warnings at lines 266, 268-272 in `/var/log/tlania-php/error.log`, and the fixed file (after `systemctl reload php8.4-fpm`, since opcache kept serving the old script for the next request) logged none. `/var/log/tlania-php/error.log` is created on the first PHP error, so it is absent after a clean `lab.sh fresh`; `web-smoke.sh` then has nothing to check there. Round 2 (array-valued parameters, HTTP 500 before): `rep_agents_monitoring?shift_from[]=1&shift_to[]=2` logged `Array to string conversion` (`index.php:92`) and a fatal `urlencode(): Argument #1 must be of type string, array given` (framework `construirURL()` merges `$_GET`, called by `fetchGrid()`); `cb_extensions?cbo_estado[]=x` a fatal `Cannot access offset of type array in isset or empty` (`index.php:108`); `cb_extensions?action=edit_agent&id_agent[]=1` a fatal `preg_match(): Argument #2 must be of type string` (`index.php:192`). Fixes: both shift checks require `is_string()`; the grid URL passes `shift_from`/`shift_to` as sent when scalar and NULL (dropped by `construirURL()`) when array, so valid requests render the same URL; `cbo_estado`, `agent_number`, `id_agent`, `id_url` and the form fields are checked with `is_string()` before `isset()`/`preg_match()`/`ctype_digit()`/`trim()`. After: those variants answer 200 (`id_agent[]` redirects 302 to the list, like any invalid id) with no log lines, with and without agent `9001` seeded; lint 171 files clean. New findings for other components: (1) dialer `ECCPConn::_listarAgentes()` (`setup/dialer_process/dialer/ECCPConn.class.php:1624-1631`) returns an undefined `$listaAgentes` when the `agent` table has no active rows, so `getmultipleagentstatus` dies with `array_keys(): Argument #1 must be of type array, null given`, the ECCP worker crashes and `rep_agents_monitoring` shows "worker crash while handling request" on a fresh install; (2) dialer `ECCPServer.class.php:47` creates the dynamic property `ECCPProxyConn::$DEBUG` (Deprecated on every ECCP connection); (3) `cb_extensions` `Agentes::getUnusedExtensions()` reads the extension list from the `asterisk` DB tables `sip`/`iax` (`keyword = "Dial"`); on this VM `sip` has 2 such rows and the form shows no error, but whether Tlania keeps PJSIP extensions there should be checked in Phase 6; (4) framework `construirURL()` (`/var/www/html/libs/misc.lib.php:227`) calls `urlencode()` on every `$_GET` value, so any array-valued GET parameter not overridden by the module (for example `action[]=x` or `foo[]=1`) still gives a fatal `TypeError` (HTTP 500) in every grid page, including `cb_extensions`, `external_url` and `rep_incoming_calls_monitoring`; it is framework code and is left to the Tlania framework |
| 2026-12-11 | 211 | Web notices: `agent_journey`, `dont_call_list`, `eccp_users`, `login_logout` | Before (after `lab.sh fresh`): `web-smoke.sh agent_journey dont_call_list eccp_users login_logout` HTTP 200 and clean for the default views; non-default requests with seeded data (agents 9001 active / 9002 inactive, a `B` break with NULL description, a `Hold` break, queue_call_entry `default`, closed, open and corrupted (open but not latest) login sessions, one incoming call, two DNC numbers, one ECCP user) logged: `dont_call_list` `A non-numeric value encountered` x2 at `index.php:235` on every `action=add` (`calcularMaxSubida()` multiplied the `ini_get()` string `1024M`); empty save `Undefined array key "new_accion"` (`:167`, `:180`); a file-mode POST with no file part `Undefined array key "file_number"` + `Trying to access array offset on null` (`:181`, `:199`) and a fatal `ValueError: Path must not be empty` (HTTP 500); text mode without `txt_new_number` `Undefined array key` + fatal `PDOException: Column 'caller_id' cannot be null` (HTTP 500); any CSV upload `fgetcsv(): the $escape parameter must be provided` per line, `trim()` NULL deprecation on blank lines and, at the end of a file ending in a newline (or an empty file), a fatal `count(): Argument #1 must be of type Countable\|array, false given` (`libs/paloSantoDontCall.class.php:157`, HTTP 500: uploads of normal files always failed after inserting their rows); `eccp_users` `ctype_digit(): Argument of type array` deprecation for `action=edit_user&id[]=1` (`index.php:139`) and a delete POST with `id[]=1` (`:85`); `agent_journey?agent[]=1` fatal `preg_match(): Argument #2 must be of type string, array given` (framework validator), `agent_journey?holdincluded[]=yes` and `login_logout?detailtype[]=D` fatal `urlencode()` TypeError (framework `construirURL()`), `login_logout?queue[]=1` fatal `trim()` TypeError (`index.php:157`). Fixes: `calcularMaxSubida()` reads the number with `(int)` and the suffix with `substr()` (same result); `new_accion`/`txt_new_number` read with `isset()`+`is_string()` (missing number behaves like an empty one); a missing `$_FILES['file_number']` is reported as `UPLOAD_ERR_NO_FILE` ("No file uploaded"); `cargarArchivo()` passes explicit `fgetcsv()` `$enclosure`/`$escape` defaults, skips the `FALSE` end-of-file result and casts the first field to string; `eccp_users` checks `is_string()` before `ctype_digit()`; both report filters only take string parameters (array values fall back to the defaults, so the grid URL never carries an array). After (`lab.sh install`, php-fpm reloaded): the same 47 GET/POST requests (date/agent/hold/queue/type filters by GET and POST, invalid and Spanish-month dates, CSV export, DNC add/empty save/text/empty text/missing number/no file/bad mode/CSV with blank line, extra column, non-numeric and quoted rows, empty CSV, CSV without final newline, delete valid/invalid id, paging, cancel; ECCP new/edit/invalid id/non-numeric id/empty save/password mismatch/create/duplicate/update/delete invalid/delete without id, array-valued ids and filters) gave HTTP 200/302 and no new Notice/Warning/Deprecated/Fatal lines in the Apache, php-fpm and `/var/log/tlania-php/error.log` logs; the CSV upload now reports its totals (4 inserted, `abc` rejected). Test data removed; `web-smoke.sh` on the four modules plus `agent_console`, `campaign_monitoring`, `calls_detail` clean; lint 171 files clean; `tlania-dialer` active. Left as is: a framework `paloSantoValidar` fatal (`preg_match()` TypeError) for any array-valued field POSTed to `paloForm::validateForm()` (e.g. `dont_call_list` `txt_new_number[]=1`; framework code, like `construirURL()` above); `dont_call_list` still accepts an empty number in text mode (inserts `''`, pre-existing behaviour, not a notice). Remaining Phase 3 web modules not yet swept: `callcenter_config`, `campaign_monitoring`, `form_designer`, `form_list`, `rep_agent_information`, `rep_incoming_campaigns_panel`, `rep_outgoing_campaigns_panel` |
| 2026-12-11 | 211 | Web notices: `campaign_out`, `campaign_monitoring`, `form_designer`, `form_list` | Before (after `lab.sh fresh`): `web-smoke.sh campaign_out campaign_monitoring form_designer form_list` HTTP 200 and clean for the default views; non-default requests with seeded data (queues 9801/9802 in `asterisk.queues_config`, campaign 901 with NULL trunk/`num_completadas`/`promedio`/URLs, campaign 902 with a form, calls, attributes and collected form data, forms 901 (TEXT/LIST/DATE/TEXTAREA/LABEL fields), 902 inactive, 903 empty, agent 9901, incoming queue 9802, call progress log rows) logged: `campaign_out` change status without `status_campaing_sel` `Undefined array key` (`index.php:143`, `:148`); `id_campaign[]=1` `ctype_digit()` array deprecation (`:98` list POST, `:277` edit); a new-campaign save without the optional `trunk`/`external_url*` selects `Undefined array key` x4 (`:507`, `:515`-`:517`) plus `trim()` NULL deprecation (`libs/paloSantoCampaignCC.class.php:183`), and editing a campaign with a NULL trunk the same `trim()` deprecation (`:426`); `load_contacts` with `uploader_action[]` `Array to string conversion` (`:647`); a CSV upload POST without `encoding` `Undefined array key` (`uploaders/CSV/index.php:48`); every CSV upload `fgetcsv(): the $escape parameter must be provided` per line (`:117`) and a blank line `mb_convert_encoding()` NULL deprecation (`:121`); `csv_data&id_campaign[]=1` fatal `preg_match()` TypeError (`:889`, HTTP 500); `campaign_monitoring` `campaignid[]`/`beforeid[]` `ctype_digit()` array deprecations (`index.php:193`, `:354`, `:359`); `form_designer` `edit&id[]=1` `Array to string conversion` (framework `paloSantoDB.class.php:143`); `action=save` with `formfields=abc` or a LIST field with a string `value` fatal `count()` TypeError (`libs/paloSantoDataForm.class.php:221`, `:284`, HTTP 500), `nombre[]=x` fatal `trim()` TypeError (`:217`, HTTP 500), a field without `tipo` `Undefined array key` (`:275`); `form_list?cbo_estado[]=A` fatal `urlencode()` TypeError (framework `construirURL()` from the preview link, `index.php:103`, HTTP 500) and `preview&id[]=1` `Array to string conversion`. Fixes: request ids and actions are checked with `is_string()` before `ctype_digit()`/`preg_match()`/`method_exists()` (array values behave like an invalid id); `status_campaing_sel` and the optional `trunk`/`external_url*` selects default to `''` (same result as before: NULL trunk and URLs); `createEmptyCampaign()`/`updateCampaign()` cast the trunk to string before `trim()`; the CSV uploader treats a missing `encoding` as invalid, passes explicit `fgetcsv()` `$enclosure`/`$escape` defaults and casts fields to string before `mb_convert_encoding()`/`trim()`; `form_designer` save only takes a string name/description and an array field list, and checks `tipo`, `etiqueta`, `value` and `id` types (bad input now gets the existing validation errors instead of a fatal); the `form_designer` edit and `form_list` preview links are built from the validated filter (`array_merge($url, ...)`), so an array-valued `cbo_estado` no longer reaches `construirURL()`; array `id` values redirect to the list like an unknown id. A re-run with the committed `tests/lab/web-requests-batch6.sh` (66 seeded requests) found two more before the fix: `campaign_out?cbo_estado[]=A` fatal `Cannot access offset of type array in isset or empty` (`index.php:165`, HTTP 500) and `Undefined array key "nombre"` (`index.php:577`) when editing a campaign while no outgoing queue exists (the form defaults are skipped); the status filter now checks `is_string()` for GET and POST, and the edit title falls back to the stored campaign name. Also hardened (not reproduced, no live ECCP events in the lab): `campaign_monitoring` `checkStatus` without a stored state hash returns `mismatch` instead of reading an undefined session key, `formatoAgente()` reads `callinfo` with `isset()` (agents not on a call), `formatoLogCampania()` casts NULL log fields to string for `str_replace()`. After (`lab.sh install`): the same 75 GET/POST requests plus `checkStatus` on a fresh session and `form_designer?cbo_estado[]=A` (77 in total: status filters all/I/T/invalid, change status/delete/purge with missing or invalid ids, new/edit with valid, unknown, non-numeric and array ids, empty, partial, full and duplicate saves, `load_contacts` with and without file and encoding, valid/invalid/empty CSV, CSV export for campaigns with and without data, unknown and array ids, monitoring `getCampaigns`/`getCampaignDetail`/`loadPreviousLogEntries`/`getAgentLastCalls`/`checkStatus` with valid and invalid parameters, form designer list filters, add/edit/invalid id, saves with bad and valid field lists, activate/deactivate/remove, form list filters and previews) gave HTTP 200/302, no HTTP 500 (re-run of the 66 requests in `tests/lab/web-requests-batch6.sh` after the last two fixes: same result) and no new Notice/Warning/Deprecated/Fatal lines in the Apache, php-fpm and `/var/log/tlania-php/error.log` logs. Test data removed; `web-smoke.sh` on the four modules clean; lint 171 files clean; `tlania-dialer` active. Left as is: framework `construirURL()` still fails for other array-valued GET parameters not overridden by the module (see the batch 4 row). Remaining Phase 3 web modules not yet swept: `rep_agent_information`, `rep_incoming_campaigns_panel`, `rep_outgoing_campaigns_panel`, `callcenter_config` |
| 2026-12-11 | 211 | p3-web-notices-batch7 BLOCKED | Not committed: VM tests passed (`lab.sh fresh`, 44 seeded requests HTTP 200, lint 171 files clean), but the commit and push criterion was not met and `/var/log/tlania-php/error.log` does not exist on the VM, so the log check used only the Apache and php-fpm logs. Failed work saved in stash `blocked p3-web-notices-batch7` (includes the four module edits, `tests/lab/web-requests-batch7.sh` and the batch7 Findings row) |
| 2026-12-11 | 211 | Web notices: `rep_agent_information`, `rep_incoming_campaigns_panel`, `rep_outgoing_campaigns_panel`, `callcenter_config` (RESOLVED, retry of the BLOCKED entry above) | Before (after `lab.sh fresh`): `web-smoke.sh rep_agent_information rep_incoming_campaigns_panel rep_outgoing_campaigns_panel callcenter_config` HTTP 200 and clean for the default views (no queue, agent or campaign on a fresh install). Non-default requests with the new `tests/lab/web-requests-batch7.sh` (seeds PBX queues 9870/9871 in `asterisk.queues_config`, incoming queue 9870 with an active incoming campaign and finished/abandoned/active `call_entry` rows, an active outgoing campaign on 9871 with pending/success/failure calls, agent 9872 with a closed and an open login session, a closed break and an open break, agent 9873 with an open session and only an open break; saves and restores `valor_config`; the dialer start/stop button is not exercised) logged: `rep_agent_information` `agent[]=9872`, `queue[]=9870` and `date_start[]=x` fatal `preg_match()` TypeError in the framework validator (`paloSantoValidar.class.php:83` from `validateForm()`, `index.php:132`, HTTP 500 x3), and the report for an agent whose only break is still open fatal `DivisionByZeroError` (`index.php:222`, HTTP 500; found on the re-run once the seeded dates used the C locale, the line was unchanged); `callcenter_config` save with `asterisk_astuser[]=x` fatal `trim()` TypeError (`index.php:130`, HTTP 500), a save with missing fields `Undefined array key` for `dialer_qos` (`:155`), every field (`:181`, `:183`) and the passwords (`:165`, `:177`), and `asterisk_asthost[]=x` passed validation and reached the database as an array (`Array to string conversion`, framework `paloSantoDB.class.php:143`); `rep_incoming_campaigns_panel` and `rep_outgoing_campaigns_panel` were clean (panel data with default, overnight, invalid and array shifts, array `action`, `checkStatus` with the current, a wrong and an array hash). Fixes: `rep_agent_information` only takes string filter values (an array keeps the default, like a missing value) and shows `0.00 %` for breaks when no break has a duration yet; `callcenter_config` only takes string values for the posted fields and, for a save, validates and stores a normalized copy where a missing or non-string field is empty (`off` for the checkboxes, the value their hidden input posts when unchecked), so missing or array values get the existing validation errors instead of a notice, a fatal or a stored array. Also hardened (not reproduced, needs live ECCP calls/pauses): both panels cast the queue/dial start and pause start to string before `strpos()` (`formatoLlamadaNoConectada()`, `formatoAgente()`). After (`lab.sh install`): the same 44 GET/POST requests (13 `rep_agent_information`, 10 per panel, 11 `callcenter_config`) gave HTTP 200, no HTTP 500 and no new Notice/Warning/Deprecated/Fatal lines in the Apache and php-fpm logs (`/var/log/tlania-php/error.log` does not exist on the VM); test data removed and `valor_config` restored; `web-smoke.sh` on the four modules clean; lint 171 files clean; `tlania-dialer` active |
| 2026-12-11 | 211 | Dialer `var` visibility, `assert()`, implicit nullable (commit: `refactor(php84): explicit property visibility in dialer and drop redundant assert`) | The 33 `var $x` declarations in `setup/dialer_process/dialer` (`Llamada` 12, `Campania` 11, `phpagi.php` 7, `Agente`, `Predictor`, `QueueShadow` 1 each) became `public $x` (same visibility, no types or defaults changed); 66 `var` declarations remain in the web modules (follow-up). `AMIEventProcess::_agregarInfoLlamadaCampania()`: `assert($llamada->agente === $a)` was tautological (`$a` was just read from `$llamada->agente`) and was removed; `assert($llamada === $a->llamada)` was replaced by a comment documenting the invariant, so behavior no longer depends on `zend.assertions` (with assertions on, a broken back-reference would have thrown `AssertionError` inside the AMI event loop; nothing else relied on it). No `assert()` is left under `setup/`. Implicit nullable parameters: a multi-line scan of all 2143 function signatures in the repo (parameter list parsed across lines, typed parameter defaulting to `null` without `?`, `|null` or `mixed`) found none, and PHP 8.4 lint (which reports this deprecation) is clean, so nothing was converted. After `lab.sh install` (exit 0): `tlania-dialer` active, new instance logged no Warning/Deprecated/Fatal line in the journal or `/opt/tlania/dialer/dialerd.log` after 60 s; the only warnings around the install were `stream_select(): Unable to select [4]: Interrupted system call` from the previous instance's processes while handling SIGTERM on restart (pre-existing, not from this change). Lint 171 files clean |
| 2026-12-11 | 211 | p3-dialer-eccp-fixes BLOCKED | Not committed: fresh install, lint (171 files clean) and the empty and seeded agent-table checks passed on VM 211, but the commit, push and clean-status criterion was not met and the crash-free page body was not verified (size only). Failed work saved in stash `blocked p3-dialer-eccp-fixes` (ECCPConn, ECCPProxyConn and MultiplexServer fixes plus this doc change) |
| 2026-12-11 | 211 | Dialer ECCP fixes: empty agent table crash, `ECCPProxyConn::$DEBUG` dynamic property, closed connection in `MultiplexServer` I/O loop (RESOLVED, retry of the BLOCKED entry above; commit: `fix(php84): fix ECCP worker crash on empty agent table and dynamic ECCPProxyConn::$DEBUG property`) | Before (`HEAD` after `lab.sh fresh`, empty `agent` table): opening `rep_agents_monitoring` (HTTP 200, page text "worker crash while handling request") logged in `/opt/tlania/dialer/dialerd.log` `Warning: ECCPConn.class.php line 1629 - Undefined variable $listaAgentes` and `ECCPWorkerProcess-N - unhandled exception: array_keys(): Argument #1 ($array) must be of type array, null given`, plus `Deprecated: ECCPServer.class.php line 47 - Creation of dynamic property ECCPProxyConn::$DEBUG is deprecated` for the ECCP connection; a bare TCP connect to port 20005 that closes without a TLS handshake (`TLS negotiation failed, closing connection K_n`) logged `Warning: MultiplexServer.class.php line 184` and `line 196 - Trying to access array offset on false` (the accepted connection is closed inside `_procesarConexionNueva()` and stays `FALSE` in `_conexiones` until the `array_filter()` at the end of the pass, but the read/write loop of the same pass still indexed it). Fixes: `ECCPConn::_listarAgentes()` initialises `$listaAgentes = array()` before the loop, so it returns an empty list (its only callers, `getmultipleagentstatus` and `getmultipleagentqueues`, pass it to `array_keys()` and then report unknown agents with 404 as before); `ECCPProxyConn` declares `public $DEBUG = FALSE`, set by `ECCPServer::procesarInicial()` (not read elsewhere); `MultiplexServer::_ejecutarIO()` skips connections already closed (`FALSE`) in its read/write loop, also covering a connection closed by a write error before its read check. After (`lab.sh install`): `tlania-dialer` active; `web-smoke.sh rep_agents_monitoring` HTTP 200 without the crash text, three bare TCP connects to port 20005 (still logged as the expected `WARN: ... TLS negotiation failed`), and no new Warning/Deprecated/Fatal/`TypeError` lines in `dialerd.log` or the `tlania-dialer` journal, with the empty `agent` table and with one seeded active agent (`Agent/9001`, removed afterwards); lint 171 files clean. The before run used the `HEAD` copies of the three files in `/opt/tlania/dialer` on the same install. Retry (after `lab.sh fresh`): `tests/lab/web-smoke.sh` now also fails when a page contains "worker crash"; with the `HEAD` copies of `ECCPConn`/`ECCPProxyConn` it failed `rep_agents_monitoring` and the dialer logged the `$listaAgentes`, `array_keys()` and `ECCPProxyConn::$DEBUG` lines again; with the fixed files `web-smoke.sh rep_agents_monitoring agent_console` passed (HTTP 200, no crash text) with the empty `agent` table and with one seeded active agent (removed afterwards), no new Warning/Deprecated/Fatal/`TypeError`/`array_keys()`/worker crash lines in `dialerd.log` or the `tlania-dialer` journal, three bare TCP connects to port 20005 logged only the expected TLS `WARN`, `tlania-dialer` active; lint 171 files clean |
| 2026-12-11 | 211 | Dialer 10-minute `E_ALL` run (RESOLVED, retry of p3-dialer-10min-eccp-run, which passed on the VM but was never committed; commit: `fix(php84): clean dialerd stream_select warnings and add 10-minute dialer run test`) | New `tests/lab/dialer-run.sh` (run as root on the VM): seeds agent `Agent/9881`, an incoming queue with campaign `zz_dr_in` and an outgoing campaign `zz_dr_out` with two pending calls on Asterisk queue `default`, restarts `tlania-dialer`, opens three ECCP sessions over TLS on port 20005 (start, +300 s, +600 s; login with a temporary `eccp_authorized_clients` row `zz_dr_eccp` with a random password, then `getagentstatus`, `getmultipleagentstatus`, `getcampaignlist`, `getincomingqueuelist`, `getcampaignstatus`, `getqueuescript`, `getpauses`, `dumpstatus`), checks every 10 s that the unit is active, then counts `PHP (Warning|Notice|Deprecated|Fatal)\|Deprecated:\|Warning:\|Notice:\|Fatal error` lines written during the window to `/opt/tlania/dialer/dialerd.log` and `journalctl -u tlania-dialer`; seeded rows are removed. How errors are reported: the unit runs `/usr/bin/php8.4 /opt/tlania/dialer/dialerd -d` (foreground, `Type=simple`); `dialerd` sets `error_reporting` to `E_ALL` and its `daemonErrorHandler()` writes every non-fatal error to `dialerd.log`; `display_errors` was `0`, so a fatal error only reached the journal through the CLI `log_errors=On`. Now `dialerd` sets `display_errors=stderr` (stderr is the journal under systemd, stdout is never used) and logs `PHP 8.4.28, error_reporting = 30719 (E_ALL), display_errors = stderr` at start-up (30719 is `E_ALL` on PHP 8.4). Before (`HEAD`, after `lab.sh fresh`, 600 s): unit active at every check, 0 restarts, 3/3 ECCP sessions OK, campaigns loaded and reviewed every cycle; `dialerd.log` 2696 lines with 5 matches, journal 0: `Warning: MultiplexServer.class.php line 170 - stream_select(): Unable to select [4]: Interrupted system call` once in each of `HubProcess`, `AMIEventProcess`, `CampaignProcess`, `ECCPProcess`, `SQLWorkerProcess` when SIGTERM stops the previous instance (`systemctl restart`). The call is already `@stream_select()` and the `FALSE` result is handled (`INFO: select() ...`), but on PHP 8 `@` no longer sets `error_reporting()` to 0 and `daemonErrorHandler()` logged every error regardless. Fix: `daemonErrorHandler()` returns early when the error level is not in `error_reporting()`, so `@` is honoured (errors without `@` are logged as before). No other Warning/Notice/Deprecated/Fatal or dynamic property appeared. After (`lab.sh install`, 600 s): unit active at every check, 0 restarts, 3/3 ECCP sessions OK, `dialerd.log` 2704 lines with 0 matches, journal 0; lint 171 files clean. Note: `eccp_authorized_clients` is empty after `lab.sh fresh` (the Tlania installer does not run `setup/installer.php`; the agent console inserts its own client row on first use), hence the temporary client. The before state is reproducible on the fixed install: `git show 7f4ca7e:setup/dialer_process/dialer/dialerd | tests/lab/lab.sh exec "cat > /opt/tlania/dialer/dialerd && systemctl restart tlania-dialer"`, then `dialer-run.sh` (its restart stops the pre-fix instance; a 60 s rerun gave the same 5 `stream_select()` lines in `dialerd.log`, 0 in the journal). Retry (on the `lab.sh fresh` install of the earlier attempt, after `lab.sh install`): `dialer-run.sh` also counts `TypeError` lines; `dialer-run.sh 120` PASS (unit active at every check, 0 restarts, 3/3 ECCP sessions OK, start-up line `PHP 8.4.28, error_reporting = 30719 (E_ALL), display_errors = stderr`, `dialerd.log` 942 lines with 0 matches, journal 4 lines with 0 matches); lint 171 files clean |
| 2026-12-11 | 211 | p3-var-visibility-web BLOCKED | Web module `var` to `public` conversion passed on a clean VM 211 (rollback to callcenter-baseline, lint 171 files clean, `lab.sh install` exit 0, 25 modules HTTP 200, no new PHP errors), but delivery was not done: the 28 changes were never committed or pushed, so HEAD stayed at origin/main. Failed work saved in stash `blocked p3-var-visibility-web` (28 files, including the plan tick and this log's previous row) |
| 2026-12-11 | 211 | p3-var-visibility-web-retry: web module `var` visibility (commit: `refactor(php84): declare explicit visibility for legacy var properties in web modules`; stash `blocked p3-var-visibility-web` popped, checks re-run) | `rg -n '^\s*var \$' modules --glob '*.php'`: 41 matches in 27 class files before, 0 after (the earlier "66 remain" estimate counted vendored JS such as `handlebars-1.3.0.js` and `jquery.layout-1.4.0.js`, which still match a plain `rg` and are not PHP). Every declaration became `public $x` (same visibility as `var`; no types, defaults or comments changed), including the mechanical change in the framework copy `agent_console/libs/paloSantoDB.class.php`. Also `agents/libs/Agentes.class.php`: the four `file($this->AGENT_FILE)` reads are guarded with `is_readable()` and return `FALSE` as before, so the missing `/etc/asterisk/agents.conf` (D1) no longer logs `PHP Warning: file(...): Failed to open stream` in `/var/log/tlania-php/error.log` (every caller already handled `FALSE` with "Unable to read agent file"). That warning is pre-existing: with the `HEAD` copy of the file and a php-fpm reload, `web-smoke.sh agents` failed with it at line 523; with the guarded file it passed. After `lab.sh rollback` + `lab.sh install` (exit 0): lint 171 files clean on PHP 8.4, `web-smoke.sh` over the 25 edited modules HTTP 200 with no new Notice/Warning/Deprecated/Fatal lines in the Apache, php-fpm and `/var/log/tlania-php/error.log` logs, `tlania-dialer` active |
| 2026-12-11 | 211 | p3-session-lock: `session_start` / session lock under PHP 8.4 + SSE | Guarded every in-loop `session_start()` with `session_status() === PHP_SESSION_NONE` (agent_console checkStatus and checkLogin long-poll, campaign_monitoring, rep_agents_monitoring, rep_incoming_calls_monitoring, rep_incoming_campaigns_panel, rep_outgoing_campaigns_panel). `initSSE()` in `modules/agent_console/libs/issabel2.lib.php` now closes an active session, sets `session.use_cookies=0` and an empty `session.cache_limiter`, and reopens it before SSE headers. Reproduced with a php8.4 test server: without the fix, "Session cannot be started after headers have already been sent"; with it, data persists across requests. New `tests/lab/session-lock.sh`: with an SSE or long-poll `checkStatus` stream open, agent_console, rep_agents_monitoring and campaign_monitoring took 0.23-0.35 s (limit 2 s), no new log lines. Lint 171 files, 0 errors (PHP 8.4.28). `web-smoke.sh` on the 6 modules: HTTP 200, no new log lines. `tlania-dialer` active.
| 2026-12-11 | 211 | p4-agent-pool-load (D1): `app_agent_pool` loaded by the installer | `modules.conf` `noload => app_agent_pool.so` overrides a `load` from `modules_custom.conf` (checked on 24.0.0), so the installer comments out only that line (timestamped backup first) and loads the module through `/etc/asterisk/modules_callcenter.conf` included once from `modules_custom.conf`. Adds the `[agent-defaults]` template to `agents.conf` when missing (manual `module load` failed without it). Step 5 of `build/tlania/install-tlania-callcenter.sh`. First install exit 0, module Running; second install keeps every file, each line appears once; after `systemctl restart asterisk` the module still loads, Asterisk 24.0.0; `agent show all` and AgentLogin work; asterisk and tlania-dialer active. Dry run changed no checksum and created no file. Lint 171 files, 0 errors. |
| 2026-12-11 | 211 | p4-asterisk24-version-handling: `AsteriskCompat::parseVersion()` / `versionFromCoreSettings()` | Live AMI `CoreSettings` returns `AsteriskVersion` `24.0.0` (no suffix) and parses to `[24,0,0]`. Parser accepts `24.0.0-rc1`, `22.5`, `18.20.0-cert1`, `certified/18.9-cert5`; returns NULL for `GIT-master-abc123`, empty and `unknown`. Unparseable or missing CoreSettings now logs an ERR line and uses 24.0.0 (old 1.4.x and 11.25.3 fallbacks removed from AMIEventProcess, CampaignProcess, ECCPWorkerProcess and agent_console). New `tests/asterisk-compat-test.php` (E_ALL, notices fail): PASS for 24.0.0, 22.x, 18.x, default and `--live`. `tests/lint.sh` on PHP 8.4.28: 171 files, 0 errors or deprecations. dialerd log over 60 s shows `CoreSettings reports Asterisk 24.0.0`, no PHP notices or warnings. agent_console HTTP 200 with no new PHP errors. Lab state: `lab.sh install` on top of the existing state, not `fresh`.
| 2026-12-11 | 211 | AMI fixtures (Asterisk 24.0.0) | `tests/lab/ami-capture.sh` captures live AMI events (agent login/logout, queue answered/abandon/timeout, originate answered/failed, bridged dial); fixtures in `tests/fixtures/ami/asterisk24/`; secret-leak guard in script; tester passed on VM 211 |
