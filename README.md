# Tlania Call Center (`tlania-callcenter`)

Call Center module for **Tlania PBX** (inbound and outbound predictive campaigns,
real-time Agent Console over SSE, breaks, forms, callbacks, Do Not Call list,
monitoring panels, and reports), ported from the Issabel 5 Call Center module
for Debian 13, Asterisk 24 LTS, PHP 8.4, and MariaDB 11.8.

> **Upstream heritage:** Based on the Issabel 5 Call Center module (originally
> developed by PaloSanto Solutions S.A. for Elastix and maintained by the
> Issabel Foundation and community). The legacy Issabel 5 / Rocky 8 scripts and
> RPM specification remain untouched under `build/5.0/`.

## Requirements (Tlania PBX)

Validated against **Tlania PBX 0.1.0 alpha.7 / beta.1**:

- **OS:** Debian 13 (`trixie`), `x86_64` (architecture-independent package)
- **Asterisk:** Asterisk 24 LTS or 22+ (`tlania-asterisk`, tested on Asterisk 24.0.0 with `chan_pjsip`, `chan_iax2`, `chan_dahdi`, `app_queue`, `app_mixmonitor`, `res_parking`; the installer enables `app_agent_pool.so` via `/etc/asterisk/modules_callcenter.conf`)
- **PHP:** PHP 8.4+ (`php8.4-cli`, `php8.4-fpm`, `php8.4-mysql`, `php8.4-mbstring`, `php8.4-xml`, `openssl`; tested on PHP 8.4.28 and linted on PHP 8.5.4)
- **Database:** MariaDB 11.8+ (tested on MariaDB 11.8.9, `utf8mb4`, compatible with `ONLY_FULL_GROUP_BY`)
- **Web Framework:** `tlania-framework` (tested on `5.0.0.58`), Apache 2 with `php8.4-fpm` socket `/run/php/tlania-fpm.sock`

## Installation

### Option 1: Install from a Debian package (`.deb`)

Build the package on Debian 13 (only `dpkg-dev` and `make` are required; no `debhelper`):

```bash
git clone https://github.com/tlaniapbx/callcenter-tlania.git
cd callcenter-tlania
dpkg-buildpackage -us -uc -b
```

Install or upgrade the resulting package as `root`:

```bash
dpkg -i ../tlania-callcenter_<version>_all.deb
apt-get install -f   # only if any dependency needs to be pulled in
```

Remove or purge the package:

```bash
# Remove binaries, web modules, unit, and Asterisk hooks (keeps call_center DB and /etc/tlania/dialer)
dpkg -r tlania-callcenter

# Purge everything, including the call_center database, callcenter@localhost user, and /etc/tlania/dialer
dpkg -P tlania-callcenter
```

The package stages the module tree under `/usr/share/tlania/module_installer/tlania-callcenter`
and runs `build/tlania/install-tlania-callcenter.sh -l` during `postinst` (after checking
that `mariadb.service` and `asterisk.service` are active). Credentials are read at run time
from `/etc/tlania.conf` and never stored in the package.

### Option 2: Install from a local checkout

Run as `root` on the Tlania PBX host:

```bash
cd /usr/src
git clone https://github.com/tlaniapbx/callcenter-tlania.git
cd callcenter-tlania

# Preview installation without changing the system
bash build/tlania/install-tlania-callcenter.sh -l --dry-run

# Install (or re-run to update in place while preserving DB, data, and credentials)
bash build/tlania/install-tlania-callcenter.sh -l

# Inspect all options and installed paths
bash build/tlania/install-tlania-callcenter.sh -h
```

Update an existing checkout installation:

```bash
bash build/tlania/update-tlania-callcenter.sh -l --dry-run
bash build/tlania/update-tlania-callcenter.sh -l
```

Remove a checkout installation:

```bash
# Keep call_center DB, callcenter@localhost user, and /etc/tlania/dialer
bash build/tlania/remove-tlania-callcenter.sh --dry-run
bash build/tlania/remove-tlania-callcenter.sh

# Drop database, DB user, /etc/tlania/dialer, and /var/log/callcenter-module
bash build/tlania/remove-tlania-callcenter.sh --purge
```

## Service Management & CLI Tools

### Dialer systemd service

```bash
systemctl start tlania-dialer
systemctl status tlania-dialer
systemctl stop tlania-dialer
systemctl restart tlania-dialer
```

The web UI Start/Stop control on **Call Center > Configuration** (`callcenter_config`)
invokes `/usr/share/tlania/privileged/callcenter_dialer` via `tlania-helper`.

Dialer files live in `/opt/tlania/dialer`, configuration and TLS certificates in
`/etc/tlania/dialer` (`db.conf`, `eccp.pem`, `eccp.key`), and module debug logs in
`/var/log/callcenter-module`.

### Do Not Call list CLI (`issabel-callcenter-local-dnc`)

Installed to `/usr/bin/issabel-callcenter-local-dnc` (reads DB credentials at run time
from `/etc/tlania/dialer/db.conf`):

```bash
issabel-callcenter-local-dnc /path/to/file.csv     # bulk upload (first column, digits only)
issabel-callcenter-local-dnc --load /path/to/file.csv
issabel-callcenter-local-dnc --add NUMBER...       # add or reactivate numbers
issabel-callcenter-local-dnc --remove NUMBER...    # remove numbers from the list
issabel-callcenter-local-dnc --check NUMBER        # check whether NUMBER is active on the list
issabel-callcenter-local-dnc --list                # print number<TAB>status<TAB>date_income
issabel-callcenter-local-dnc --help                # show usage and exit codes
```

Exit codes:

- `0`: success (or number is active on the Do Not Call list for `--check`)
- `1`: error (database failure, unreadable file, failed bulk upload, or `--remove` for a number not on the list)
- `2`: invalid usage, no arguments, `--help`, or non-digit number
- `3`: number is not active on the Do Not Call list (`--check`)

## ECCP TLS & Firewall

The dialer runs the ECCP server over TLS on `0.0.0.0:20005`. On Tlania, `eccp-cert.sh`
defaults to `reuse-tlania` mode, copying the Tlania web TLS certificate when readable and
valid or falling back to a self-signed ECDSA certificate with SANs under `/etc/tlania/dialer/`.

The Agent Console and reports connect over loopback (`127.0.0.1`), so **no firewall rule is
needed for normal operation**. The installer does not add any firewall rules, and Tlania's
default `tlania-security` policy rejects external traffic to TCP `20005`.

**Never open TCP 20005 to the WAN.** To permit a specific external LAN ECCP client, follow
the scoped rule instructions in [`docs/tlania-firewall.md`](docs/tlania-firewall.md).

## Queue Configuration Recommendations

Outbound and predictive campaigns rely on accurate per-agent device-state tracking in
`QueueShadow` and `Predictor`. For queues used by Call Center campaigns in **PBX > Queues**:

- Set **Skip Busy Agents** to **`ringinuse=no`**
- Set **Autofill** to **`autofill=yes`**
- Use a single-agent ring strategy (`rrmemory`, `leastrecent`, `fewestcalls`, or `linear`); **avoid `ringall`**
- Keep extensions `70000`–`70100` free for the dedicated `[callcenter_hold]` parking lot

See [`docs/tlania-queues.md`](docs/tlania-queues.md) for the full explanation and
Asterisk verification commands.

## Migration Notes & Known Limits

- **PJSIP migration from Issabel 5 (`chan_sip`):** Asterisk 24 removes `chan_sip`. On
  Asterisk 21+, legacy `SIP/<ext>` callback agents and `SIP/<trunk>` campaign trunks are
  mapped automatically to `PJSIP/` (`AsteriskCompat::hasChanSip() === FALSE`), and
  **Callback Extensions** (`cb_extensions`) discovers PJSIP extensions from
  `asterisk.devices`. `IAX2` and `DAHDI` trunks/extensions remain supported.
- **Tlania framework array-parameter handling:** Call Center modules guard their own scalar
  parameters against PHP 8.4 `TypeError`s, but unhandled array-valued GET/POST parameters
  reaching `tlania-framework` helpers (`construirURL()` / `paloSantoValidar`) remain
  framework behavior outside this module.
- **Dashboard `ProcessesStatus` applet:** On Tlania, `ProcessesStatus` belongs to
  `tlania-system` and exposes no drop-in hook. This module intentionally does not patch it
  so `dpkg --verify tlania-system` stays clean.
- **Help page screenshots:** English and Spanish help prose under `modules/*/help/` has been
  updated for Tlania PBX; legacy static PNG screenshots under `modules/*/images/` remain
  until refreshed.
- **Analog DAHDI/FXO functional test (T17):** Hardware FXO campaign testing
  (`tests/functional/T17.md`) is optional and requires a live analog trunk (`T17_DRYRUN=1`
  verifies the harness without dialing PSTN). Automated functional tests T1–T16 are
  documented under `tests/functional/` and should be re-run against new Tlania PBX releases.
- **Upstream Issabel 5 preserved:** All Issabel 5 / Rocky 8 scripts and RPM specs under
  `build/5.0/` are left untouched for upstream compatibility.

## Testing & Verification

Offline checks (no Asterisk or MariaDB required):

```bash
bash tests/lint.sh
php tests/asterisk-compat-test.php
php tests/sip-pjsip-channel-map-test.php
php tests/ami-fixture-fields-test.php
php tests/ami-manager-conf-test.php
php tests/audit-timestamp-test.php
php tests/campaign-trunk-template-test.php
php tests/cb-extensions-pjsip-test.php
php tests/graphic-calls-chart-test.php
php tests/pbx-config-test.php
php tests/callcenter-config-dialer-test.php
bash tests/asterisk-chan-sip-test.sh
bash tests/debian-pkg-checks.sh    # requires Docker for debian:13 container build check
```

## License & Attribution

Licensed under the **GNU General Public License version 2 or later (GPL-2.0-or-later)**.

- Original Code & Copyright (c) 2006–2024 PaloSanto Solutions S.A.
- Issabel Foundation and community contributors (including Nicolás Gudiño, Hamza, Julio Pacheco, and the Issabel community)
- Tlania PBX port Copyright (c) 2026 Evert Daniel Romero Garrido and Tlania PBX contributors

> This program is free software; you can redistribute it and/or modify it
> under the terms of the GNU General Public License as published by the Free
> Software Foundation; either version 2 of the License, or (at your option)
> any later version.
>
> This program is distributed in the hope that it will be useful, but WITHOUT
> ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
> FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for
> more details.
>
> You should have received a copy of the GNU General Public License along with
> this program; if not, write to the Free Software Foundation, Inc., 51
> Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
