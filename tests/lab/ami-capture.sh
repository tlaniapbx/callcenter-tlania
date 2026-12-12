#!/usr/bin/env bash
# Tlania PBX
# Open Source IP Telephony and Unified Communications
# https://github.com/tlaniapbx
# Based on Issabel 5
#
# Copyright (C) 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
#
# SPDX-FileCopyrightText: 2026 Evert Daniel Romero Garrido <tlaniapbx@gmail.com>
# SPDX-License-Identifier: GPL-2.0-or-later

# Capture a live Asterisk AMI event stream on the Tlania VM, run as root:
#   tests/lab/lab.sh sync
#   tests/lab/lab.sh exec "bash /usr/src/callcenter-tlania/tests/lab/ami-capture.sh [outdir]"
#
# Logs in to AMI on 127.0.0.1:5038 as "admin" with "Events: on". The password
# is read at runtime from amiadminpwd in /etc/tlania.conf; it is sent only
# through bash builtins (never on a command line) and is never printed.
#
# While capturing, it drives these scenarios with AMI actions on a temporary
# dialplan context (Local channels only, no softphone needed) and a temporary
# app_agent_pool agent:
#   agent-login, queue-member, queue-caller-answered, queue-caller-abandon,
#   queue-caller-timeout, agent-logout, originate-answered, originate-failed,
#   bridged-dial, park-pickup, park-timeout, park-giveup, agent-dump,
#   peer-status-pjsip
# The park scenarios use the Call Center lot callcenter_hold (installer step 6,
# res_parking). agent-dump uses a second, plain Local queue member that answers
# and hangs up while the queue plays the member announcement.
# peer-status-pjsip appends two temporary PJSIP endpoints to pjsip_custom.conf:
# 9902 with a dynamic contact that Asterisk registers to itself (a temporary
# outbound registration to 127.0.0.1:5060, no authentication) and 9903 with a
# static contact on an unused loopback port. Qualify then reports 9902
# Reachable and 9903 Unreachable; unregistering 9902 removes its contact.
# Each scenario starts with a UserEvent marker; the stream is split on those
# markers into <outdir>/<scenario>.txt (LF line endings, Newexten/RTCP events
# dropped, host name and non-loopback IPv4 addresses replaced). The raw stream
# stays in <outdir>/raw/ (not meant to be committed).
#
# The temporary agent, queue member, dialplan context, PJSIP objects and
# channels are removed on exit and before the run, so a re-run is idempotent.
# Exits non-zero when a scenario did not produce its expected events.
set -uo pipefail

OUT=${1:-/var/tmp/ami-capture}
CONF=/etc/tlania.conf
AGENTS_CONF=/etc/asterisk/agents.conf
CTX=cc-ami-capture
AGENT=9901
QUEUE=default
# Same member model as the dialer on Asterisk 12+ (AsteriskCompat):
# Interface Local/XXXX@agents + StateInterface Agent:XXXX. The installer's
# [agents] context is not generated on Tlania yet, so the temporary context
# carries the same AgentRequest() extension.
MEMBER="Local/$AGENT@$CTX"
STATE_IF="Agent:$AGENT"
DUMP_MEMBER="Local/dump@$CTX/n"
PARKLOT=callcenter_hold
PJSIP_CONF=/etc/asterisk/pjsip_custom.conf
PJSIP_EP=9902
PJSIP_DEAD=9903
PJSIP_REG=cc-ami-capture-reg
MARK_BEGIN='; BEGIN tests/lab/ami-capture.sh (temporary, removed on exit)'
MARK_END='; END tests/lab/ami-capture.sh'
RAW="$OUT/raw/stream.txt"
READER=""
FAIL=0

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }
[ -r "$CONF" ] || { echo "$CONF not readable" >&2; exit 2; }

ast() { asterisk -rx "$1" 2>&1; }

# Prints the AMI password to stdout. Callers only use it inside $(...) passed
# to bash builtins or through process substitution.
ami_secret() {
    sed -n 's/^[[:space:]]*amiadminpwd[[:space:]]*=[[:space:]]*//p' "$CONF" | tail -n 1 | tr -d '\r'
}

# Channels that belong to the temporary context (name or current context).
test_channels() {
    ast 'core show channels concise' | awk -F'!' -v c="$CTX" 'index($1, "@" c) || $2 == c { print $1 }'
}

# Waits until only the agent login channel (if any) is left.
wait_idle() {
    local i
    for i in $(seq 1 "${1:-30}"); do
        [ -z "$(test_channels | grep -v "^Local/agent@$CTX-")" ] && return 0
        sleep 1
    done
    return 1
}

cleanup_state() {
    local ch
    for ch in $(test_channels); do
        ast "channel request hangup $ch" >/dev/null
    done
    for _ in $(seq 1 15); do [ -z "$(test_channels)" ] && break; sleep 1; done
    [ -z "$(test_channels)" ] || echo "WARN: channels left in $CTX: $(test_channels | tr '\n' ' ')" >&2
    ast "queue remove member $MEMBER from $QUEUE" >/dev/null
    ast "queue remove member $DUMP_MEMBER from $QUEUE" >/dev/null
    if grep -qF "$MARK_BEGIN" "$AGENTS_CONF" 2>/dev/null; then
        sed -i "\\|^${MARK_BEGIN}\$|,\\|^${MARK_END}\$|d" "$AGENTS_CONF"
        ast 'module reload app_agent_pool.so' >/dev/null
    fi
    ast "dialplan remove context $CTX" >/dev/null
    cleanup_pjsip
}

# Dynamic contacts of the temporary endpoints (sorcery astdb keys).
pjsip_contacts() {
    ast 'database show registrar/contact' |
        sed -n -E "s|^/registrar/contact/(($PJSIP_EP\|$PJSIP_DEAD);@[^ :]*).*|\1|p"
}

cleanup_pjsip() {
    local k
    if grep -qF "$MARK_BEGIN" "$PJSIP_CONF" 2>/dev/null; then
        if [[ $(ast 'pjsip show registrations') == *"$PJSIP_REG/"* ]]; then
            ast "pjsip send unregister $PJSIP_REG" >/dev/null
            for _ in $(seq 1 10); do [ -z "$(pjsip_contacts)" ] && break; sleep 1; done
        fi
        sed -i "\\|^${MARK_BEGIN}\$|,\\|^${MARK_END}\$|d" "$PJSIP_CONF"
        ast 'module reload res_pjsip.so' >/dev/null
    fi
    for k in $(pjsip_contacts); do
        ast "database del registrar/contact $k" >/dev/null
    done
}

# Appends the temporary PJSIP objects to pjsip_custom.conf (no secrets: the
# endpoints have no auth and the registration sends no credentials).
add_pjsip() {
    printf '%s\n' "$MARK_BEGIN" \
        "[$PJSIP_EP]" 'type=aor' 'max_contacts=1' 'remove_existing=yes' \
        'qualify_frequency=5' 'qualify_timeout=1.0' \
        "[$PJSIP_EP]" 'type=endpoint' "aors=$PJSIP_EP" "context=$CTX" 'disallow=all' 'allow=ulaw' \
        "[$PJSIP_DEAD]" 'type=aor' "contact=sip:$PJSIP_DEAD@127.0.0.1:5999" \
        'qualify_frequency=3' 'qualify_timeout=1.0' \
        "[$PJSIP_DEAD]" 'type=endpoint' "aors=$PJSIP_DEAD" "context=$CTX" 'disallow=all' 'allow=ulaw' \
        "[$PJSIP_REG]" 'type=registration' 'transport=transport-udp' \
        'server_uri=sip:127.0.0.1:5060' "client_uri=sip:$PJSIP_EP@127.0.0.1:5060" \
        "contact_user=$PJSIP_EP" 'retry_interval=60' 'expiration=120' \
        "$MARK_END" >> "$PJSIP_CONF"
    ast 'module reload res_pjsip.so' >/dev/null
}

on_exit() {
    [ -n "$READER" ] && kill "$READER" 2>/dev/null
    exec 3>&-
    cleanup_state
}

# ---- AMI connection -------------------------------------------------------
send() { printf '%s\r\n' "$@" '' >&3; }

# Offset of the current scenario in the raw stream; wait_for only looks after it.
OFFSET=0
wait_for() {
    local pattern=$1 timeout=${2:-15} i
    for i in $(seq 1 $((timeout * 2))); do
        tail -c +$((OFFSET + 1)) "$RAW" | tr -d '\r' | grep -E "$pattern" >/dev/null && return 0
        sleep 0.5
    done
    echo "FAIL: [$SCENARIO] no '$pattern' within ${timeout}s" >&2
    FAIL=1
    return 1
}

SCENARIO=""
mark() {
    SCENARIO=$1
    wait_idle 20 || echo "WARN: channels still up before $SCENARIO" >&2
    sleep 1
    OFFSET=$(stat -c %s "$RAW")
    send 'Action: UserEvent' "ActionID: mark-$SCENARIO" 'UserEvent: AmiCapture' "Scenario: $SCENARIO"
    wait_for "^Scenario: $SCENARIO\$" 5
    echo "== $SCENARIO"
}

originate() { # originate <actionid> <exten> <wait seconds> <callerid> [extra header...]
    local id=$1 exten=$2 secs=$3 cid=$4
    shift 4
    send 'Action: Originate' "ActionID: $id" "Channel: Local/$exten@$CTX/n" \
        'Application: Wait' "Data: $secs" "CallerID: \"AMI Capture\" <$cid>" \
        'Timeout: 15000' 'Async: true' "$@"
}

queue_add() { # queue_add [interface] (default: the agent member)
    local hdr=("Interface: $MEMBER" "StateInterface: $STATE_IF" "MemberName: Agent $AGENT")
    [ -n "${1:-}" ] && hdr=("Interface: $1" 'MemberName: dump')
    send 'Action: QueueAdd' "ActionID: qadd-$SCENARIO" "Queue: $QUEUE" "${hdr[@]}" 'Paused: false'
    wait_for '^Event: QueueMemberAdded$'
}
queue_pause() { # queue_pause true|false
    OFFSET=$(stat -c %s "$RAW")
    send 'Action: QueuePause' "ActionID: qpause-$1-$SCENARIO" "Queue: $QUEUE" "Interface: $MEMBER" \
        "Paused: $1" 'Reason: ami-capture'
    wait_for '^Event: QueueMemberPause$'
}
queue_remove() { # queue_remove [interface]
    send 'Action: QueueRemove' "ActionID: qremove-$SCENARIO" "Queue: $QUEUE" "Interface: ${1:-$MEMBER}"
    wait_for '^Event: QueueMemberRemoved$'
}

# ---- Setup ----------------------------------------------------------------
cleanup_state
trap on_exit EXIT
rm -rf "$OUT"
mkdir -p "$OUT/raw"
: > "$RAW"
chmod 700 "$OUT/raw"

printf '%s\n' "$MARK_BEGIN" "[$AGENT](agent-defaults)" 'fullname=AMI Capture' "$MARK_END" >> "$AGENTS_CONF"
ast 'module reload app_agent_pool.so' >/dev/null

# Temporary dialplan, created in memory only (never written to a .conf file).
add_ext() { # add_ext <exten> <priority> <app> [data]
    ast "dialplan add extension $1,$2,$3${4:+($4)} into $CTX replace" >/dev/null
}
add_ext agent 1 AgentLogin "$AGENT,s"
add_ext "$AGENT" 1 AgentRequest "$AGENT"
add_ext "$AGENT" 2 Hangup
add_ext answer 1 Answer
add_ext answer 2 Wait 3
add_ext answer 3 Hangup
add_ext busy 1 Busy 1
add_ext queue 1 Answer
add_ext queue 2 Queue "$QUEUE,,,,20"
add_ext queue 3 Hangup
add_ext qshort 1 Answer
add_ext qshort 2 Queue "$QUEUE,,,,3"
add_ext qshort 3 Hangup
add_ext dial 1 Dial "Local/answer@$CTX/n,10"
add_ext dial 2 Hangup
# Parking: park uses a 60 s timeout, well above the scenario length;
# parkto times out after 3 s and comes back to parkret; unpark retrieves the
# first call parked in the lot.
add_ext park 1 Answer
add_ext park 2 Park "$PARKLOT,st(60)"
add_ext park 3 Hangup
add_ext parkto 1 Answer
add_ext parkto 2 Park "$PARKLOT,st(3)c($CTX,parkret,1)"
add_ext parkto 3 Hangup
add_ext parkret 1 Wait 1
add_ext parkret 2 Hangup
add_ext unpark 1 Answer
add_ext unpark 2 ParkedCall "$PARKLOT"
add_ext unpark 3 Hangup
# AgentDump: the queue plays an announcement to the answering member (4th
# Queue() argument); the member hangs up during it.
add_ext qdump 1 Answer
add_ext qdump 2 Queue "$QUEUE,,,tt-monkeys,15"
add_ext qdump 3 Hangup
add_ext dump 1 Answer
add_ext dump 2 Wait 1
add_ext dump 3 Hangup
[[ $(ast "dialplan show $CTX") == *"'dump'"* ]] || { echo "could not create dialplan context $CTX" >&2; exit 1; }

exec 3<>/dev/tcp/127.0.0.1/5038 || { echo "cannot connect to AMI on 127.0.0.1:5038" >&2; exit 1; }
cat <&3 >> "$RAW" &
READER=$!
send 'Action: Login' 'ActionID: login' 'Username: admin' "Secret: $(ami_secret)" 'Events: on'
SCENARIO=login
wait_for '^Message: Authentication accepted$' 5 || exit 1

# ---- Scenarios ------------------------------------------------------------
mark agent-login
originate orig-agent agent 600 5550100
wait_for '^Event: AgentLogin$'
sleep 1
ast 'agent show all' | tee "$OUT/agent-show-all.txt"

mark queue-member
queue_add
queue_pause true
queue_pause false
queue_remove

mark queue-caller-answered
queue_add
originate orig-queue-answered queue 6 5550101
wait_for '^Event: AgentConnect$' 20
wait_for '^Event: AgentComplete$' 20
wait_for '^Event: QueueCallerLeave$' 20
wait_idle 20

mark queue-caller-abandon
queue_pause true
originate orig-queue-abandon queue 3 5550102
wait_for '^Event: QueueCallerAbandon$' 20

mark queue-caller-timeout
originate orig-queue-timeout qshort 15 5550103
wait_for '^Event: QueueCallerLeave$' 20
wait_idle 20
queue_pause false
queue_remove

mark agent-logout
send 'Action: AgentLogoff' 'ActionID: agent-logoff' "Agent: $AGENT"
wait_for '^Event: AgentLogoff$'
wait_for '^Event: Hangup$'

mark originate-answered
originate orig-answered answer 1 5550104
wait_for '^Response: Success$'
wait_for '^Event: OriginateResponse$'
wait_for '^Event: Hangup$'

mark originate-failed
originate orig-busy busy 1 5550105
originate orig-noexten nosuchexten 1 5550106
wait_for '^ActionID: orig-busy$'
wait_for '^ActionID: orig-noexten$'
wait_for '^Response: Failure$'

mark bridged-dial
originate orig-dial dial 8 5550107
wait_for '^Event: DialEnd$'
wait_for '^Event: BridgeEnter$'
wait_for '^Event: BridgeLeave$' 20
wait_idle 20

mark park-pickup
originate orig-park park 10 5550108
wait_for '^Event: ParkedCall$'
originate orig-unpark unpark 3 5550109
wait_for '^Event: UnParkedCall$'
wait_idle 30

mark park-timeout
originate orig-parkto parkto 15 5550110
wait_for '^Event: ParkedCall$'
wait_for '^Event: ParkedCallTimeOut$' 15
wait_idle 30

mark park-giveup
originate orig-giveup park 4 5550111
wait_for '^Event: ParkedCall$'
wait_for '^Event: ParkedCallGiveUp$' 15
wait_idle 20

mark agent-dump
queue_add "$DUMP_MEMBER"
originate orig-dump qdump 15 5550112
wait_for '^Event: AgentDump$' 20
wait_idle 30
queue_remove "$DUMP_MEMBER"

mark peer-status-pjsip
add_pjsip
wait_for "^Peer: PJSIP/$PJSIP_EP\$" 15
wait_for '^ContactStatus: Reachable$' 15
wait_for '^ContactStatus: Unreachable$' 15
sleep 2
ast "pjsip send unregister $PJSIP_REG" >/dev/null
wait_for '^ContactStatus: Removed$' 15
wait_for '^PeerStatus: Unreachable$' 15
# The res_pjsip reload that removes the objects also deletes the static
# contact of 9903 (Asterisk 24 sends no ContactStatus for it).
cleanup_pjsip
sleep 2

mark end
send 'Action: Logoff' 'ActionID: logoff'
for _ in $(seq 1 10); do kill -0 "$READER" 2>/dev/null || break; sleep 0.5; done
kill "$READER" 2>/dev/null
READER=""
exec 3>&-

# ---- Split and sanitize -----------------------------------------------------
HOST_SHORT=$(hostname -s)
HOST_FQDN=$(hostname -f 2>/dev/null || hostname)
tr -d '\r' < "$RAW" | awk -v out="$OUT" '
    BEGIN { RS = ""; ORS = "\n\n" }
    /(^|\n)Event: UserEvent(\n|$)/ && /\nUserEvent: AmiCapture(\n|$)/ {
        match($0, /\nScenario: [^\n]*/)
        scen = substr($0, RSTART + 11, RLENGTH - 11)
        next
    }
    scen == "" || scen == "end" { next }
    /(^|\n)Event: (Newexten|RTCPSent|RTCPReceived)(\n|$)/ { next }
    /(^|\n)ActionID: mark-/ { next }
    { print > (out "/" scen ".txt") }
'
for f in "$OUT"/*.txt; do
    sed -i -E \
        -e "s/\\b${HOST_FQDN//./\\.}\\b/tlania-host/g" \
        -e "s/\\b${HOST_SHORT//./\\.}\\b/tlania-host/g" \
        -e '/127\.0\.0\.1/!s/\b([0-9]{1,3}\.){3}[0-9]{1,3}\b/192.0.2.10/g' \
        "$f"
done

# The secret must never reach the output (pattern fed through a pipe, not argv).
SECRET_LEN=$(ami_secret | wc -c)
if [ "$SECRET_LEN" -gt 1 ] && grep -rqF -f <(ami_secret) "$OUT"; then
    echo "FAIL: the AMI secret appears in the capture output, removing it" >&2
    rm -rf "$OUT"
    exit 1
fi

# ---- Checks -----------------------------------------------------------------
expect() { # expect <scenario> <event...>
    local scen=$1 ev
    shift
    for ev in "$@"; do
        grep -qx "Event: $ev" "$OUT/$scen.txt" 2>/dev/null \
            || { echo "FAIL: $scen.txt has no $ev event" >&2; FAIL=1; }
    done
}
expect agent-login Newchannel AgentLogin
expect queue-member QueueMemberAdded QueueMemberPause QueueMemberRemoved
expect queue-caller-answered QueueCallerJoin AgentCalled AgentConnect BridgeEnter BridgeLeave AgentComplete QueueCallerLeave Hangup
expect queue-caller-abandon QueueCallerJoin QueueCallerAbandon QueueCallerLeave
expect queue-caller-timeout QueueCallerJoin QueueCallerLeave
expect agent-logout AgentLogoff Hangup
expect originate-answered Newchannel OriginateResponse Hangup
expect originate-failed OriginateResponse
expect bridged-dial DialBegin DialEnd BridgeEnter BridgeLeave Hangup
expect park-pickup ParkedCall UnParkedCall Hangup
expect park-timeout ParkedCall ParkedCallTimeOut Hangup
expect park-giveup ParkedCall ParkedCallGiveUp Hangup
expect agent-dump QueueCallerJoin AgentCalled AgentDump QueueCallerLeave
expect peer-status-pjsip ContactStatus PeerStatus DeviceStateChange

echo "== events per scenario"
for f in "$OUT"/*.txt; do
    printf '%-28s %s\n' "$(basename "$f")" "$(grep -c '^Event: ' "$f")"
done
[ "$FAIL" -eq 0 ] && echo "OK: capture written to $OUT" || echo "FAILED: see messages above" >&2
exit "$FAIL"
