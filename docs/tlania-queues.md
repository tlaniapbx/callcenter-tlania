# Queue Configuration Recommendations on Tlania PBX

Queues attached to Call Center campaigns (both inbound and outbound) are
created and managed in **PBX > Queues** in TlaniaPBX. The Call Center
installer does not modify existing PBX queues; administrators must verify
the queue settings below so the dialer's agent-state tracker
(`QueueShadow.class.php`) and predictive dialer (`Predictor.class.php`)
pace calls accurately.

These recommendations follow the post-install queue contract in
`build/5.0/install-issabel-callcenter.sh:552-563` and the state model in
`setup/dialer_process/dialer/QueueShadow.class.php` and
`setup/dialer_process/dialer/Predictor.class.php`.

## Recommended Queue Settings (PBX > Queues)

| TlaniaPBX field | `queues_additional.conf` key | Recommended value | Required for |
|---|---|---|---|
| Ring Strategy | `strategy` | `rrmemory`, `leastrecent`, `fewestcalls`, or `linear` (**never `ringall`**) | Outbound & predictive dialing; accurate multi-campaign rotation |
| Skip Busy Agents | `ringinuse` | **Yes + (ringinuse=no)** (`ringinuse=no`) | Predictive dialing, free-agent counting, avoiding failed deliveries |
| Autofill | `autofill` | **Yes** (`autofill=yes`) | Delivering answered callers to multiple idle agents concurrently |
| Event flags | `eventwhencalled`, `eventmemberstatus` | Enabled natively by Asterisk 24 (no manual flag required) | Real-time `QueueShadow` tracking without polling fallback |

## Why `ringinuse=no` Is Required

Both `QueueShadow::infoPrediccionCola()` and `Predictor::infoPrediccionCola()`
classify every queue member strictly from its `Paused` flag, active call
tracking, and Asterisk device state:

1. **Paused members** are ignored.
2. **Busy / on-call members** (a live `LinkStart` in `QueueShadow` or a
   bridged `AppQueue` channel in `Predictor`, while device status is
   `INUSE`, `BUSY`, `RINGINUSE`, or `RINGING`) are placed in
   `AGENTES_POR_DESOCUPAR` so `Predictor::predecirNumeroLlamadas()` can
   estimate call completions via its Erlang calculation.
3. **Free members** (`AGENTES_LIBRES` / `AGENTES_LIBRES_LISTA`) include
   only unpaused members not on a live call whose Asterisk device state is
   strictly `NOT_INUSE` (`AST_DEVICE_NOT_INUSE`).

A member whose device state is `RINGING` is already being offered a call
and is **not** counted as free in any mode until its device returns to
`NOT_INUSE`. Both `QueueShadow` and `Predictor` explicitly rely on
`ringinuse=no` for this invariant:

- With `ringinuse=no`, Asterisk does not offer a second call to an agent
  who is already `INUSE` or `RINGING`. Every free-agent slot counted by
  the dialer corresponds to a genuinely idle agent ready to take one call.
- With `ringinuse=yes`, Asterisk can ring agents who are already busy on a
  call (or already ringing on another call). The agent cannot answer the
  second offer, which the dialer accounts as a failed delivery, skewing
  outbound pacing, call-abandonment rates, and multi-campaign agent
  allocation (`CampaignProcess::_resolveAgentRotation()`).

## Why `ringall` Must Be Avoided

Do **not** set `strategy=ringall` on queues used by Call Center outgoing
campaigns:

- `ringall` rings **every** idle queue member simultaneously for a single
  call.
- While that call is ringing, every idle member transitions from
  `NOT_INUSE` to `RINGING`. Because `QueueShadow` and `Predictor` exclude
  `RINGING` members from `AGENTES_LIBRES`, one waiting call momentarily
  hides all remaining free agents from the dialer.
- The dialer cannot tell which agent will answer or how many agents remain
  truly available, breaking predictive pacing and starving sibling
  campaigns that share agents in `CampaignProcess`.

Use a single-agent strategy instead so only one member rings per offered
call and all other idle members stay `NOT_INUSE`:

- **`rrmemory`** (recommended default): round-robin with memory; spreads
  calls evenly without starving agents or distorting free-agent counts.
- **`leastrecent`**: delivers to the agent idle the longest; well suited
  for balanced utilization across outbound/blended teams.
- **`fewestcalls`**: balances total answered calls across agents.
- **`linear`**: rings members in configured order; useful when tiers or
  overflow priority are desired.

Pair a single-agent strategy with **`autofill=yes`** (**Autofill: Yes**).
Without `autofill=yes`, `app_queue` hands out only one waiting caller at a
time, leaving callers already answered by the outbound dialer sitting in
the queue even while other agents are idle.

## How Tlania PBX Configures Queues and Call Center Members

### Queue Storage and Generated Files

TlaniaPBX stores queue definitions in MariaDB (`asterisk.queues_config`
and `asterisk.queues_details`) and regenerates
`/etc/asterisk/queues_additional.conf` whenever configuration is applied.
Do not edit `queues_additional.conf` by hand; place any manual Asterisk
overrides in `/etc/asterisk/queues_custom.conf`.

For call recordings, TlaniaPBX records via `sub-record-check` and does not
write `monitor-format` into `queues_additional.conf`; the dialer falls back
to `asterisk.queues_details` (`keyword = 'monitor-format'`) when reading
the queue's recording format (`CampaignProcess::_formatoGrabacionCola()`).

### Dynamic / Callback Members (`PJSIP/<ext>`)

Tlania PBX ships Asterisk 24 without `chan_sip`; all SIP extensions are
`chan_pjsip` endpoints (`PJSIP/<ext>`).

- Callback agents are configured under **Call Center > Callback
  Extensions** (`cb_extensions`) and discovered from `asterisk.devices`.
- When an agent logs in or out of the Agent Console, `AMIEventProcess`
  adds or removes the member dynamically via AMI `QueueAdd` /
  `QueueRemove`.
- On Asterisk 21+, `AsteriskCompat::hasChanSip()` is `FALSE` and
  `AsteriskCompat::getChannelInterface()` maps legacy `SIP/<ext>` callback
  entries to `PJSIP/<ext>` automatically (decision D5). `IAX2/<ext>`
  callback agents keep their `IAX2/` interface unchanged.
- **Do not** list Call Center callback extensions as static queue members
  in **PBX > Queues** if they use the Agent Console; otherwise Asterisk
  will route queue calls to their phone even when they are logged out of
  Call Center.

### `app_agent_pool` Members (`Local/<n>@agents`)

Classic Call Center `Agent/<n>` logins (**Call Center > Agents**) use
Asterisk's `app_agent_pool.so` (Asterisk 12+ baseline):

- Stock Tlania ships `noload => app_agent_pool.so` in
  `/etc/asterisk/modules.conf` because plain TlaniaPBX queues use `Local/`
  extension channels. The Call Center installer
  (`build/tlania/install-tlania-callcenter.sh`, decision D1) disables that
  `noload`, loads `app_agent_pool.so` from a module-owned include in
  `modules_custom.conf`, writes the `[agent-defaults](!)` template to
  `/etc/asterisk/agents.conf`, and installs the `[agent-login]`,
  `[agents]`, and `[atxfer-*]` contexts in
  `/etc/asterisk/extensions_custom.conf`.
- When an `Agent/<n>` logs in, the dialer dials `[agent-login]` to start
  `AgentLogin(<n>)` and joins each assigned queue via `QueueAdd` with:
  - `Interface`: `Local/<n>@agents` (`AsteriskCompat::getAgentQueueInterface()`)
  - `StateInterface`: `Agent:<n>` (`AsteriskCompat::getAgentStateInterface()`)
- Setting `StateInterface=Agent:<n>` lets `app_queue` read the agent's
  real `app_agent_pool` state (`NOT_INUSE`, `INUSE`, `RINGING`,
  `UNAVAILABLE`) instead of a generic `Local/` channel state, so
  `ringinuse=no`, `QueueShadow`, and `Predictor` work identically for
  `Agent`-type and `PJSIP` callback agents.

### Agent Hold and the `callcenter_hold` Parking Lot

The Agent Console **Hold** button parks the customer's channel into the
dedicated `[callcenter_hold]` parking lot installed in
`/etc/asterisk/res_parking_custom_general.conf` (`setup/installer.php`):

- `parkext = 70000`, `parkpos = 70001-70100` (100 concurrent hold slots)
- `parkingtime = 900` (15 minutes; matches the `Wait(900)` timers in the
  `[atxfer-*]` hold-wait dialplan contexts)
- `context = parkedcalls`, `comebacktoorigin = no`, `findslot = first`,
  `parkedcalltransfers = caller`, `parkedcallreparking = caller`,
  `parkedmusicclass = default`
- `courtesytone` is deliberately unset so Hold / End Hold is silent for
  both agent and customer (matching `Bridge()` resume after a cancelled
  attended transfer), while leaving Tlania's default PBX parking lot
  (`70`, slots `71-78`) untouched.

Avoid assigning numbers `70000`–`70100` to extensions, queues, or ring
groups in TlaniaPBX so they do not collide with `callcenter_hold`.

## Verification Commands

Run these read-only commands on the Tlania PBX host to confirm queue,
agent-pool, and parking configuration:

```bash
# Confirm strategy, ringinuse disabled, and member Interface / StateInterface
asterisk -rx 'queue show <queue>'

# Confirm generated queue settings in queues_additional.conf
grep -E '^(\[<queue>\]|(strategy|ringinuse|autofill)=)' /etc/asterisk/queues_additional.conf

# Confirm app_agent_pool is loaded (required for Agent/<n> logins)
asterisk -rx 'module show like app_agent_pool'

# Confirm the dedicated hold parking lot alongside the default lot (70, 71-78)
asterisk -rx 'parking show callcenter_hold'
```
