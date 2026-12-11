# Asterisk 24 AMI event fixtures

Real AMI event streams captured on the Tlania lab VM (Tlania PBX 0.1.0 alpha.7,
Asterisk 24.0.0, `app_agent_pool` loaded by the Call Center installer) with
`tests/lab/ami-capture.sh`. Nothing in these files was written by hand.

## How they were made

```sh
tests/lab/lab.sh fresh
tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/ami-capture.sh /var/tmp/ami-capture"
tests/lab/lab.sh exec 'tar -C /var/tmp/ami-capture --exclude=raw -cf - .' | tar -x -C tests/fixtures/ami/asterisk24
```

The script logs in to AMI as `admin` with `Events: on` (password read from
`/etc/tlania.conf` at run time) and drives each scenario with AMI actions on a
temporary in-memory dialplan context `cc-ami-capture` and a temporary agent
`9901` (`[9901](agent-defaults)` appended to `agents.conf`). Both are removed
when the script exits. Only Local channels are used, because the lab has no
softphone or trunk.

Each scenario starts with a `UserEvent` marker (`UserEvent: AmiCapture`,
`Scenario: <name>`). The stream is split on those markers. Then:

- line endings are LF (AMI sends CRLF);
- `Newexten`, `RTCPSent` and `RTCPReceived` are dropped (the dialer filters them out too);
- the markers are dropped; the `Response:` blocks of the script's own actions are kept;
- the host name and non-loopback IPv4 addresses would be replaced by
  `tlania-host` / `192.0.2.10` (none occurred);
- caller IDs are the fictitious `5550100`-`5550112`. There are no real numbers.
  `Uniqueid`/`Linkedid` are VM epoch timestamps.

The queue member uses the same model the dialer uses on Asterisk 12+
(`AsteriskCompat::getAgentQueueInterface()` / `getAgentStateInterface()`):
`Interface: Local/9901@<context>` with `StateInterface: Agent:9901` and an
extension that runs `AgentRequest(9901)`. The context is `cc-ami-capture`, not
`agents`: the installer's `[agents]` context is not generated on Tlania yet
(Phase 4 dialplan item). The queue is Tlania's stock `default` queue.

## Files

| File | Scenario | Driven by |
|---|---|---|
| `agent-login.txt` | Agent 9901 logs in through `AgentLogin(9901,s)` on a Local channel | `Originate Local/agent@cc-ami-capture/n` -> `Wait(600)` |
| `agent-show-all.txt` | CLI `agent show all` output right after the login | `asterisk -rx` |
| `queue-member.txt` | Member added, paused, unpaused, removed | `QueueAdd`, `QueuePause` x2, `QueueRemove` |
| `queue-caller-answered.txt` | Caller joins `default`, the queue rings the agent, the agent connects, the caller hangs up | `QueueAdd`, `Originate Local/queue@...` (caller hangs up after 6 s) |
| `queue-caller-abandon.txt` | Only member paused; the caller hangs up while waiting | `QueuePause`, `Originate` (caller hangs up after 3 s) |
| `queue-caller-timeout.txt` | Only member paused; `Queue()` times out after 3 s, then the member is unpaused and removed | `Originate Local/qshort@...`, `QueuePause`, `QueueRemove` |
| `agent-logout.txt` | Agent logged off; the login channel hangs up | `AgentLogoff` action |
| `originate-answered.txt` | Async originate that is answered | `Originate Local/answer@...` (`Answer`, `Wait(3)`) |
| `originate-failed.txt` | Async originates that fail: busy (`Reason: 5`) and a non-existent extension (`Reason: 0`) | `Originate Local/busy@...`, `Originate Local/nosuchexten@...` |
| `bridged-dial.txt` | Two-party bridged call through `Dial()` | `Originate Local/dial@...` -> `Dial(Local/answer@.../n)` |
| `park-pickup.txt` | A call parks itself in `callcenter_hold` (space 70001) and a second call retrieves it | `Originate Local/park@...` (`Park(callcenter_hold,st(60))`), then `Originate Local/unpark@...` (`ParkedCall(callcenter_hold)`) |
| `park-timeout.txt` | A parked call times out after 3 s and goes to the `c()` comeback extension | `Originate Local/parkto@...` (`Park(callcenter_hold,st(3)c(cc-ami-capture,parkret,1))`) |
| `park-giveup.txt` | The parked caller hangs up while parked | `Originate Local/park@...` with `Wait(4)` on the caller side |
| `peer-status-pjsip.txt` | Temporary PJSIP endpoint `9902` registers to Asterisk itself (outbound registration `cc-ami-capture-reg` to `127.0.0.1:5060`, no auth) and qualifies Reachable; endpoint `9903` has a static contact on unused port `127.0.0.1:5999` and qualifies Unreachable; then `9902` unregisters and its contact is removed. Both are appended to `pjsip_custom.conf` and removed with a `res_pjsip` reload | `module reload res_pjsip.so`, CLI `pjsip send unregister cc-ami-capture-reg` |
| `agent-dump.txt` | A plain Local member (`Local/dump@.../n`, `Answer`, `Wait(1)`, `Hangup`) answers and hangs up while the queue plays the member announcement; the queue retries it until the caller leaves | `QueueAdd`, `Originate Local/qdump@...` (`Queue(default,,,tt-monkeys,15)`), `QueueRemove` |

## Observed events, fields and consuming dialer handler

Fields are listed in wire order (union over all files). `Privilege` is present
on every event and left out below. "Channel block" means: `Channel,
ChannelState, ChannelStateDesc, CallerIDNum, CallerIDName, ConnectedLineNum,
ConnectedLineName, Language, AccountCode, Context, Exten, Priority, Uniqueid,
Linkedid`. "Dest block" is the same set prefixed with `Dest`. Handlers are
methods of `AMIEventProcess` in `setup/dialer_process/dialer/AMIEventProcess.class.php`
(event names are matched case-insensitively by `AMIClientConn`). The queue
handlers also call the same-named `QueueShadow` method.

| Event | Fields observed | Dialer handler |
|---|---|---|
| `AgentLogin` | Channel block, `Agent` | `msg_Agentlogin` (registered as `Agentlogin`) |
| `AgentLogoff` | Channel block, `Agent`, `Logintime` | `msg_Agentlogoff` (registered as `Agentlogoff`) |
| `AgentCalled` | Channel block, Dest block, `Queue, Interface, MemberName` | `msg_AgentCalled` |
| `AgentConnect` | Channel block, Dest block, `Queue, Interface, MemberName, HoldTime, RingTime` | `msg_AgentConnect` |
| `AgentComplete` | Channel block, Dest block, `Queue, Interface, MemberName, HoldTime, TalkTime, Reason` | `msg_AgentComplete` |
| `QueueMemberAdded` | `Queue, MemberName, Interface, StateInterface, Membership, Penalty, CallsTaken, LastCall, LastPause, LoginTime, InCall, Status, Paused, PausedReason, Ringinuse, Wrapuptime` | `msg_QueueMemberAdded` |
| `QueueMemberPause` | same as `QueueMemberAdded` | `msg_QueueMemberPaused` (registered for `QueueMemberPause`) |
| `QueueMemberStatus` | same as `QueueMemberAdded` | `msg_QueueMemberStatus` |
| `QueueMemberRemoved` | same as `QueueMemberAdded` | `msg_QueueMemberRemoved` |
| `QueueCallerJoin` | Channel block, `Queue, Position, Count` | `msg_Join` (registered for `QueueCallerJoin`) |
| `QueueCallerLeave` | Channel block, `Queue, Position, Count` | `msg_Leave` (registered for `QueueCallerLeave`) |
| `QueueCallerAbandon` | Channel block, `Queue, Position, OriginalPosition, HoldTime` | `msg_QueueCallerAbandon` |
| `Newchannel` | Channel block | `msg_Newchannel` |
| `Newstate`, `NewCallerid` (+`CID-CallingPres`), `NewConnectedLine` | Channel block | none |
| `HangupRequest`, `SoftHangupRequest` | Channel block, `Cause` | none |
| `Hangup` | Channel block, `Cause, Cause-txt` | `msg_Hangup` |
| `OriginateResponse` | `ActionID, Response, Channel, Application, Data, Reason, Uniqueid, CallerIDNum, CallerIDName` | `msg_OriginateResponse` |
| `DialBegin` | Dest block, `DialString`, Channel block | `msg_Dial` (registered for `DialBegin`) |
| `DialState` | Channel block, Dest block, `DialStatus` | none |
| `DialEnd` | Dest block, `DialStatus`, Channel block | none (only `Dial`/`DialBegin` reach `msg_Dial`) |
| `AgentDump` | Channel block, Dest block, `Queue, Interface, MemberName` | `msg_AgentDump` |
| `ParkedCall` | `Parkee*` channel block, `ParkerDialString, Parkinglot, ParkingSpace, ParkingTimeout, ParkingDuration` | `msg_ParkedCall` |
| `ParkedCallGiveUp`, `ParkedCallTimeOut` | same as `ParkedCall` | `msg_ParkedCallGiveUp`; `ParkedCallTimeOut` none (registration commented out) |
| `UnParkedCall` | same as `ParkedCall` plus a `Retriever*` channel block | none |
| `BridgeCreate`, `BridgeDestroy` | `BridgeUniqueid, BridgeType, BridgeTechnology, BridgeCreator, BridgeName, BridgeNumChannels, BridgeVideoSourceMode` | none (see mismatches) |
| `BridgeEnter` | bridge fields as above, Channel block | `msg_BridgeEnter` |
| `BridgeLeave` | bridge fields as above, Channel block | none |
| `LocalBridge` | `LocalOne*` and `LocalTwo*` channel blocks, `Context, Exten, LocalOptimization` | none |
| `VarSet` | Channel block, `Variable, Value` | `msg_VarSet` |
| `DeviceStateChange` | `Device, State` (PJSIP endpoints: `Device: PJSIP/<endpoint>`, `NOT_INUSE` when registered, `UNAVAILABLE` after the contact is removed) | none |
| `PeerStatus` | `ChannelType, Peer, PeerStatus` (`ChannelType: PJSIP`, `Peer: PJSIP/<endpoint>`, `PeerStatus` `Reachable`/`Unreachable`) | `msg_PeerStatus` |
| `ContactStatus` | `URI, ContactStatus, AOR, EndpointName, RoundtripUsec` (`ContactStatus` `NonQualified`, `Reachable`, `Unreachable`, `Removed`) | none |
| `Registry` | `ChannelType, Username, Domain, Status` (outbound registration of Asterisk itself) | none |
| `Reload` | `Module, Status` | `msg_Reload` |
| `MusicOnHoldStart` (+`Class`), `MusicOnHoldStop` | Channel block | none |

Values seen: `QueueMember*` `Status` 1 (not in use), 2 (in use), 5
(unavailable); `Paused` 0/1; `OriginateResponse` `Reason` 4 (answered), 5
(busy), 0 (no channel); `AgentComplete` `Reason: caller`; `DialStatus` `RINGING`, `ANSWER`, `BUSY`; agent bridges are
`BridgeType: agent_hold` / `BridgeTechnology: holding_bridge` /
`BridgeCreator: AgentPool` while the agent waits, and `basic` / `simple_bridge`
during the call.

## Mismatches between observed fields and what the dialer reads (analysis only)

1. `msg_BridgeDestroy()` exists, but `BridgeDestroy` is not in the handler
   registration list (`AMIEventProcess.class.php` around line 354), so it is never
   called. `BridgeLeave` has no handler either. Only `BridgeEnter` is consumed.
2. `OriginateResponse` with `Response: Failure` carries `Uniqueid: <unknown>`.
   `Llamada::llamadaFueOriginada()` only maps `<null>` to NULL, so a failed call
   can get the literal uniqueid `<unknown>`.
3. A `Queue()` timeout (`QUEUESTATUS=TIMEOUT`) also emits `QueueCallerAbandon`
   (with `ABANDONED=TRUE` in `VarSet`) before `QueueCallerLeave`. The dialer
   treats every `QueueCallerAbandon` as an abandoned call
   (`llamadaFinalizaSeguimiento()`), so it cannot tell a timeout from a caller
   hangup by the event alone.
4. `msg_Dial` still looks for `SubEvent`, `SrcUniqueID`, `UniqueID`,
   `DestUniqueID` and `Destination`. None of them exist on 24. It falls back to
   `Uniqueid` / `DestUniqueid` / `DestChannel`, which are present. `DialEnd`
   (the old `SubEvent: End`) is not registered, so the `SubEvent` branch is dead.
5. `msg_Join` reads `CallerID` (pre-12 name) after `CallerIDNum`. Only
   `CallerIDNum` exists now, so the result is correct, but the `CallerID` read is dead.
6. `QueueShadow` reads `Location` (`QueueMember*`) and `Member`
   (`AgentConnect`/`AgentComplete`) first. Neither exists on 24. It falls back to
   `Interface`, which is present.
7. The legacy names `Agentlogin`/`Agentlogoff`, `Join`/`Leave`, `Link`/`Bridge`
   and `QueueMemberPaused` never appear on 24. `AgentLogin`/`AgentLogoff` still
   reach `msg_Agentlogin`/`msg_Agentlogoff` because names are matched
   case-insensitively. `Link`/`Bridge` (`msg_Link` with `Bridgestate`) is only
   reached through `msg_BridgeEnter`.
8. Right after `AgentLogin`, the `Agent:9901` device state is still
   `UNAVAILABLE` (`agent show all`, and `Status: 5` on the first
   `QueueMemberAdded`). It becomes `NOT_INUSE` with the first
   `DeviceStateChange`. The queue still delivered the call.
9. PJSIP sends `PeerStatus` with `Peer: PJSIP/<endpoint>`, the same string
   as the Tlania `devices.dial` value the dialer stores as the agent's login
   extension (`ListaAgentes` index `extension`), so `msg_PeerStatus` finds the
   agent. PJSIP never sends `PeerStatus: Unregistered`: when the last contact
   is removed (unregister or expiry) it sends `ContactStatus: Removed` and then
   `PeerStatus: Unreachable`, which `msg_PeerStatus` also handles. `PeerStatus`
   follows the endpoint (all contacts), not each contact: an endpoint that was
   never Reachable (`9903`) gets only `ContactStatus: Unreachable` and no
   `PeerStatus`.

## Not captured

| Scenario / event | Reason |
|---|---|
| Outbound originate through a trunk (`Reason: 3` no answer, `1` hung up, congestion) | The lab has no trunk or reachable endpoint. Busy and invalid destination were captured instead. |
| Attended transfer, DTMF one-touch parking | They need DTMF feature codes from a real phone. Planned with the softphone tests (T-series). The park events themselves are captured with `Park()` from the dialplan. |
| `QueueParams`, `QueueMember`, `QueueEntry`, `QueueStatusComplete`, `Agents`, `AgentsComplete` | These are responses to the dialer's own `QueueStatus`/`Agents` actions, sent only to the session that asked. They are not broadcast events. |
| `Reload` of `app_agent_pool` | It runs before the agent login and after the logoff, outside the capture window. The `res_pjsip` reloads of `peer-status-pjsip` are captured. |
| `UserEvent` from the Call Center dialplan (`ConsultationEnd`, `AtxferHoldWait`, ...) | The installer's dialplan contexts are not loaded on Tlania yet. The capture's own `UserEvent` markers are removed. |
