# Firewall and the ECCP port (TCP 20005) on Tlania

The dialer (`tlania-dialer.service`) runs the ECCP server over TLS on
`0.0.0.0:20005`. The agent console and the reports reach it through
loopback (`127.0.0.1`), so no firewall rule is needed for the module to work.
**Never open 20005 to the WAN.**

## Mechanism (verified on Tlania beta.1, VM 206, 2026-12-11)

- The firewall belongs to `tlania-security`. The rules are stored in
  `/var/www/db/iptables.db` (tables `filter` and `port`; also `whitelist`).
  You edit them in the web interface under **Security > Firewall >
  Firewall Rules** (`sec_rules`) and **Define Ports** (`sec_ports`).
- `/usr/share/tlania/privileged/fwconfig` turns them into the nftables
  table `inet tlania` and loads it with `nft -f`. The unit
  `tlania-firewall.service` runs `fwconfig --boot` at boot. `fwconfig
  --isactive` prints whether the firewall is on.
- `fwconfig` has CLI actions only for the whitelist (`--add_wl`,
  `--remove_wl`), countries and fail2ban. It has none for port rules. A
  whitelisted address skips every rule and reaches every port. Rules added
  by hand with `nft` are lost on the next `fwconfig --load`/`--boot`.
  That is why the installer adds no rule and the remover deletes none.

## Default policy

With the firewall enabled (the default), chain `input` accepts `iif "lo"`.
Chain `tlania_input` accepts only the ports defined in its rules (20005 is
not one of them) and ends with `reject`.

Verified from a network namespace attached to the VM through a veth pair
(source 198.18.55.2, a non-loopback address):

| Firewall | `127.0.0.1:20005` | `198.18.55.1:20005` from the peer | `:22` from the peer |
|----------|-------------------|-----------------------------------|---------------------|
| enabled  | connects          | rejected ("connection refused")   | connects            |
| disabled (`fwconfig --flush`) | connects | **connects**            | connects            |

So by default 20005 is reachable from the PBX itself only. If the firewall
is disabled, every host that can route to the PBX can reach it. At the end
of each run, `build/tlania/install-tlania-callcenter.sh` reports the
firewall state. It prints a `WARNING` when the firewall is disabled, and it
lists any existing `tlania_input` rule for 20005.

## Allowing an external ECCP client (manual rule)

Open the port to the exact client address or LAN CIDR only:

1. **Security > Firewall > Define Ports**: new port, name `ECCP`, protocol
   `TCP`, port `20005`.
2. **Security > Firewall > Firewall Rules**: new rule, traffic `INPUT`,
   interface the LAN interface (or `ANY`), source `<client CIDR>` (for
   example `192.0.2.10/32`; never `0.0.0.0/0`), protocol `TCP`,
   destination port `ECCP`, target `ACCEPT`. Move it above the final
   `REJECT` rule, then apply the changes.
3. Check it: `nft list chain inet tlania tlania_input | grep 20005` should
   show a single `ip saddr <client CIDR> tcp dport 20005 accept` rule
   (nft prints a `/32` source as a bare address). The installer lists it
   on its next run.

To revoke it, delete that rule (and the `ECCP` port) in the same pages.
Do not add the client to the whitelist for this: a whitelisted address
reaches every port, not just 20005.
