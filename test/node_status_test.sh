#!/bin/sh

# Tests for nethermind/node-status.sh, the healthcheck that prints the node status report
# Run from anywhere with any POSIX sh: sh test/node_status_test.sh
# Needs jq and the shared helpers of dappnode/staker-package-scripts, by default in a
# sibling clone; set NODE_STATUS_TOOLS to use another copy. The JSON-RPC is stubbed by a
# curl function.

cd "$(dirname "$0")/.." || exit 1
NODE_STATUS_TOOLS=${NODE_STATUS_TOOLS:-../staker-package-scripts/scripts/node_status_tools.sh}
if [ ! -r "$NODE_STATUS_TOOLS" ]; then
    echo "Shared helpers not found at $NODE_STATUS_TOOLS (set NODE_STATUS_TOOLS)" >&2
    exit 1
fi
export NODE_STATUS_TOOLS
SCRIPT=nethermind/node-status.sh

PASS=0
FAIL=0
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT

# check <name> <expected> <actual>
check() {
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL: %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}

# Stub curl: logs the JSON-RPC method and prints the reply set in REPLY_<method>,
# or fails like a refused connection (exit 7) when that variable is unset
# shellcheck disable=SC2329 # called by the helpers under test
curl() {
    _body=""
    while [ $# -gt 0 ]; do
        [ "$1" = "--data" ] && _body=$2
        shift
    done
    _method=$(printf '%s' "$_body" | jq -r .method)
    printf '%s\n' "$_method" >>"$TMP/calls"
    case $_method in
    eth_syncing) _set=${REPLY_eth_syncing+x} _reply=${REPLY_eth_syncing-} ;;
    eth_getBlockByNumber) _set=${REPLY_eth_getBlockByNumber+x} _reply=${REPLY_eth_getBlockByNumber-} ;;
    net_peerCount) _set=${REPLY_net_peerCount+x} _reply=${REPLY_net_peerCount-} ;;
    health_nodeStatus) _set=${REPLY_health_nodeStatus+x} _reply=${REPLY_health_nodeStatus-} ;;
    *) _set="" ;;
    esac
    [ -n "$_set" ] || return 7
    printf '{"jsonrpc":"2.0","id":1,%s}' "$_reply"
}

# Canned replies of a node at block 0x1312d00 (20,000,000) with 25 peers and no health errors
node_up() {
    REPLY_eth_syncing='"result":false'
    REPLY_eth_getBlockByNumber='"result":{"number":"0x1312d00","timestamp":"0x6553f100","hash":"0x01"}'
    REPLY_net_peerCount='"result":"0x19"'
    REPLY_health_nodeStatus='"result":{"healthy":true,"messages":["Fully synced","Peers: 25"],"errors":[],"isSyncing":false}'
}

node_down() {
    unset REPLY_eth_syncing REPLY_eth_getBlockByNumber REPLY_net_peerCount REPLY_health_nodeStatus
}

# syncing <eth_syncing result>
syncing() {
    REPLY_eth_syncing="\"result\":$1"
}

# run_script: sets OUT (stdout), RC (exit status) and CALLS (methods called, space separated)
run_script() {
    : >"$TMP/calls"
    # shellcheck source=/dev/null
    OUT=$( (. "./$SCRIPT") 2>"$TMP/stderr")
    RC=$?
    CALLS=$(tr '\n' ' ' <"$TMP/calls")
    CALLS=${CALLS% }
}

# field <jq filter>: the filter applied to the last report, compact
field() {
    printf '%s\n' "$OUT" | jq -c "$1"
}

# The report is one line of valid JSON that follows the contract
check_report() {
    check "$1: one line" "1" "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')"
    check "$1: nothing on stderr" "" "$(cat "$TMP/stderr")"
    valid=$(printf '%s\n' "$OUT" | jq -e '
        def int: type == "number" and . == floor and . >= 0;
        def text($n): type == "string" and length > 0 and length <= $n;
        type == "object"
        and (keys - ["version", "state", "phase", "progress", "height", "headTime", "position", "target",
            "unit", "peers", "awaitingTarget", "background", "issues", "details"] == [])
        and .version == 1
        and (.state | IN("starting", "syncing", "synced", "error"))
        and (.phase == null or (.phase | text(60)))
        and (.progress == null or (.progress | type == "number" and . >= 0 and . <= 100))
        and (.progress == null or .state == "synced" or .progress <= 99.9)
        and all(.height, .headTime, .position, .target, .peers; . == null or int)
        and (.awaitingTarget == null or .awaitingTarget == true)
        and (.background == null or (.background | text(60)))
        and (.issues == null or (.issues | type == "array" and length <= 5 and all(text(120))))
        and (.progress == null or .position == null)
        and (tojson | utf8bytelength <= 2048)
    ' 2>/dev/null)
    check "$1: valid report" "true" "$valid"
}

echo "Node not answering"
node_down
run_script
check_report "down"
check "down: starting" '{"version":1,"state":"starting"}' "$OUT"
check "down: exit 0" "0" "$RC"
check "down: stops after the first call" "eth_syncing" "$CALLS"

echo "Synced"
node_up
run_script
check_report "synced"
check "synced: report" '{"version":1,"state":"synced","height":20000000,"headTime":1700000000,"peers":25}' "$OUT"
check "synced: exit 0" "0" "$RC"
check "synced: calls" "eth_syncing eth_getBlockByNumber net_peerCount health_nodeStatus" "$CALLS"

echo "Fresh start, no consensus client yet (live 2.2.2 reply)"
node_up
syncing '{"startingBlock":"0x0","currentBlock":"0x0","highestBlock":"0x0"}'
REPLY_eth_getBlockByNumber='"result":{"number":"0x0","timestamp":"0x67d80ec0"}'
REPLY_health_nodeStatus='"result":{"healthy":false,"messages":["Sync degraded","Peers: 6"],"errors":["SyncDegraded"],"isSyncing":true}'
run_script
check_report "awaiting"
check "awaiting: report" '{"version":1,"state":"syncing","phase":"Downloading block headers","height":0,"headTime":1742212800,"peers":25,"awaitingTarget":true}' "$OUT"
check "awaiting: exit 0" "0" "$RC"

echo "Headers and state download up to 2.2 (head at genesis, target known)"
node_up
syncing '{"startingBlock":"0x0","currentBlock":"0x0","highestBlock":"0x1312d00"}'
run_script
check_report "headers and state"
check "headers and state: phase" '"Downloading headers and state"' "$(field .phase)"
check "headers and state: no progress or blocks" "null null null" "$(field '[.progress, .position, .target] | map(tojson) | join(" ")' | tr -d '"')"
check "headers and state: no awaitingTarget" "null" "$(field .awaitingTarget)"

echo "State download from 2.3 (warp chunks, fixture of the old parser)"
node_up
syncing '{"startingBlock":"0x0","currentBlock":"0x0","highestBlock":"0x1312d00","warpChunksProcessed":2500,"warpChunksAmount":10000}'
run_script
check_report "state decimal"
check "state decimal: phase and progress" '["Downloading state",25]' "$(field '[.phase, .progress]')"

syncing '{"startingBlock":"0x0","currentBlock":"0x0","highestBlock":"0x1312d00","syncedAccounts":"0x3e8","warpChunksProcessed":"0xd05","warpChunksAmount":"0x2710"}'
run_script
check_report "state hex"
check "state hex: phase and progress" '["Downloading state",33.3]' "$(field '[.phase, .progress]')"

syncing '{"startingBlock":"0x0","currentBlock":"0x0","highestBlock":"0x1312d00","warpChunksProcessed":"0x270f","warpChunksAmount":"0x2710"}'
run_script
check "state almost done: progress below 100" '99.9' "$(field .progress)"

syncing '{"startingBlock":"0x0","currentBlock":"0x0","highestBlock":"0x1312d00","warpChunksProcessed":"0x0","warpChunksAmount":"0x2710"}'
run_script
check "state just started: progress 0" '0' "$(field .progress)"

echo "Healing from 2.3 (all warp chunks processed)"
syncing '{"startingBlock":"0x0","currentBlock":"0x0","highestBlock":"0x1312d00","healedTrienodes":"0x10","warpChunksProcessed":"0x2710","warpChunksAmount":"0x2710"}'
run_script
check_report "healing"
check "healing: phase without progress" '["Healing state",null]' "$(field '[.phase, .progress]')"

echo "Catching up (head past genesis, more than 8 blocks behind)"
node_up
syncing '{"startingBlock":"0x0","currentBlock":"0x1312ad8","highestBlock":"0x1312d00"}'
REPLY_eth_getBlockByNumber='"result":{"number":"0x1312ad8","timestamp":"0x6553e000"}'
run_script
check_report "catching up"
check "catching up: report" '{"version":1,"state":"syncing","phase":"Catching up","height":19999448,"headTime":1699995648,"position":19999448,"target":20000000,"peers":25}' "$OUT"

syncing '{"startingBlock":"0x1312d00","currentBlock":"0x1312cf7","highestBlock":"0x1312d00"}'
run_script
check "catching up: 9 blocks behind" '["Catching up",19999991,20000000]' "$(field '[.phase, .position, .target]')"

echo "Old bodies and receipts at the head (fixture of the old parser)"
node_up
syncing '{"startingBlock":"0x0","currentBlock":"0x1312d00","highestBlock":"0x1312d01"}'
run_script
check_report "old receipts"
check "old receipts: report" '{"version":1,"state":"syncing","height":20000000,"headTime":1700000000,"peers":25,"background":"Downloading old blocks and receipts"}' "$OUT"
check "old receipts: exit 0" "0" "$RC"

syncing '{"startingBlock":"0x0","currentBlock":"0x1312cf8","highestBlock":"0x1312d00"}'
run_script
check "old receipts: 8 blocks behind still counts as the head" '[null,"Downloading old blocks and receipts"]' "$(field '[.phase, .background]')"

echo "Health issues"
node_up
syncing '{"startingBlock":"0x0","currentBlock":"0x0","highestBlock":"0x1312d00"}'
REPLY_health_nodeStatus='"result":{"healthy":false,"messages":[],"errors":["ClUnavailable","NoPeers","SyncDegraded","LowDiskSpace","NotProcessingBlocks"],"isSyncing":true}'
run_script
check_report "issues"
check "issues: mapped, NoPeers and SyncDegraded left out" '["Consensus client not connected","Low disk space"]' "$(field .issues)"

REPLY_eth_syncing='"result":false'
REPLY_health_nodeStatus='"result":{"Healthy":false,"Messages":[],"Errors":["LowDiskSpace"],"IsSyncing":false}'
run_script
check_report "issues capitalised"
check "issues: capitalised Errors field, also when synced" '["synced",["Low disk space"]]' "$(field '[.state, .issues]')"

REPLY_health_nodeStatus='"result":{"healthy":true,"messages":[],"errors":null,"isSyncing":false}'
run_script
check "issues: null errors" 'null' "$(field .issues)"

REPLY_health_nodeStatus='"error":{"code":-32601,"message":"The method health_nodeStatus is not supported"}'
run_script
check_report "health disabled"
check "health disabled: report still complete" '{"version":1,"state":"synced","height":20000000,"headTime":1700000000,"peers":25}' "$OUT"

echo "Node stops answering half way"
node_up
syncing '{"startingBlock":"0x0","currentBlock":"0x0","highestBlock":"0x1312d00"}'
unset REPLY_eth_getBlockByNumber
run_script
check_report "partial"
check "partial: phase without block or peers" '{"version":1,"state":"syncing","phase":"Downloading headers and state"}' "$OUT"
check "partial: stops after the first failure" "eth_syncing eth_getBlockByNumber" "$CALLS"
check "partial: exit 0" "0" "$RC"

node_up
unset REPLY_net_peerCount
run_script
check "partial: no peers, no health call" "eth_syncing eth_getBlockByNumber net_peerCount" "$CALLS"
check "partial: block kept" '[20000000,null]' "$(field '[.height, .peers]')"

echo "Unexpected eth_syncing reply"
node_up
syncing 'null'
run_script
check_report "unexpected"
check "unexpected: syncing without phase" '["syncing",null]' "$(field '[.state, .phase]')"

syncing '{"currentBlock":"garbage"}'
run_script
check_report "garbage numbers"
check "garbage numbers: treated as 0" '["Downloading block headers",true]' "$(field '[.phase, .awaitingTarget]')"

echo
echo "Passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
