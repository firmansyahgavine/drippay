#!/usr/bin/env bash
# DripPay end-to-end demo: deploy -> open stream -> accrue -> merchant
# withdraws -> subscriber cancels -> exact pro-rata settlement.
#
# Works against:
#   * a local fork of Aevum Testnet (LOCAL_FORK=1) — gas and tUSD8 are
#     provisioned with anvil cheat RPCs, and time is fast-forwarded, so the
#     whole lifecycle runs in under a minute; or
#   * the live Aevum Testnet (default) — the two accounts must already hold
#     tQDAY (gas) and tUSD8; the warp steps are skipped and accrual happens
#     in real time (withdraw/cancel then settle whatever has accrued).
#
# Required env: SUBSCRIBER_PRIVATE_KEY, MERCHANT_PRIVATE_KEY
# Optional env: RPC_URL (default https://rpc-test.qday.info),
#               EXPLORER (default https://explorer-test.qday.info),
#               LOCAL_FORK=1, TUSD8 (default canonical testnet address)
set -euo pipefail

RPC_URL="${RPC_URL:-https://rpc-test.qday.info}"
EXPLORER="${EXPLORER:-https://explorer-test.qday.info}"
TUSD8="${TUSD8:-0x456569838f1d43009A91ebA4263147Afd7233483}"
RATE=10000          # 0.01 tUSD8 per second
DEPOSIT=60000000    # 60 tUSD8
cd "$(dirname "$0")/.."

SUB_ADDR=$(cast wallet address --private-key "$SUBSCRIBER_PRIVATE_KEY")
MER_ADDR=$(cast wallet address --private-key "$MERCHANT_PRIVATE_KEY")
echo "== DripPay demo =="
echo "RPC:        $RPC_URL"
echo "Subscriber: $SUB_ADDR"
echo "Merchant:   $MER_ADDR"
echo "Token:      tUSD8 $TUSD8"

if [ "${LOCAL_FORK:-0}" = "1" ]; then
  echo "-- local fork: provisioning gas + tUSD8 via anvil cheats (fork only)"
  cast rpc anvil_setBalance "$SUB_ADDR" 0x56BC75E2D63100000 --rpc-url "$RPC_URL" > /dev/null
  cast rpc anvil_setBalance "$MER_ADDR" 0x56BC75E2D63100000 --rpc-url "$RPC_URL" > /dev/null
  # tUSD8 keeps balances in the mapping at storage slot 11 (verified on the fork).
  KEY=$(cast index address "$SUB_ADDR" 11)
  cast rpc anvil_setStorageAt "$TUSD8" "$KEY" 0x00000000000000000000000000000000000000000000000000000002540be400 --rpc-url "$RPC_URL" > /dev/null
fi

bal() { cast call "$TUSD8" "balanceOf(address)(uint256)" "$1" --rpc-url "$RPC_URL"; }
echo "Subscriber tUSD8 before: $(bal "$SUB_ADDR")"

echo "-- deploying DripPay"
DEPLOY_JSON=$(forge create src/DripPay.sol:DripPay --rpc-url "$RPC_URL" \
  --private-key "$SUBSCRIBER_PRIVATE_KEY" --broadcast \
  --constructor-args="$TUSD8" --json)
DRIP=$(echo "$DEPLOY_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["deployedTo"])')
DTX=$(echo "$DEPLOY_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["transactionHash"])')
echo "DripPay deployed: $DRIP"
echo "  tx: $DTX  ($EXPLORER/tx/$DTX)"

echo "-- subscriber approves + opens stream: 60 tUSD8 at 0.01 tUSD8/sec"
cast send "$TUSD8" "approve(address,uint256)" "$DRIP" "$DEPOSIT" \
  --private-key "$SUBSCRIBER_PRIVATE_KEY" --rpc-url "$RPC_URL" > /dev/null
TX=$(cast send "$DRIP" "createStream(address,uint256,uint256,string)" \
  "$MER_ADDR" "$RATE" "$DEPOSIT" "Demo - data API pro plan" \
  --private-key "$SUBSCRIBER_PRIVATE_KEY" --rpc-url "$RPC_URL" --json \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["transactionHash"])')
ID=$(( $(cast call "$DRIP" "streamCount()(uint256)" --rpc-url "$RPC_URL") - 1 ))
echo "Stream #$ID created. tx: $TX  ($EXPLORER/tx/$TX)"

if [ "${LOCAL_FORK:-0}" = "1" ]; then
  echo "-- fast-forward 600 seconds (10 minutes of subscription)"
  cast rpc evm_increaseTime 600 --rpc-url "$RPC_URL" > /dev/null
  cast rpc evm_mine --rpc-url "$RPC_URL" > /dev/null
fi
echo "Accrued so far: $(cast call "$DRIP" "accruedOf(uint256)(uint256)" "$ID" --rpc-url "$RPC_URL") base units (6 tUSD8 expected after 600 s)"

echo "-- merchant withdraws the accrued amount"
TX=$(cast send "$DRIP" "withdraw(uint256)" "$ID" \
  --private-key "$MERCHANT_PRIVATE_KEY" --rpc-url "$RPC_URL" --json \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["transactionHash"])')
echo "  tx: $TX  ($EXPLORER/tx/$TX)"
echo "Merchant tUSD8 now: $(bal "$MER_ADDR")"

if [ "${LOCAL_FORK:-0}" = "1" ]; then
  echo "-- fast-forward 300 more seconds, then subscriber cancels"
  cast rpc evm_increaseTime 300 --rpc-url "$RPC_URL" > /dev/null
  cast rpc evm_mine --rpc-url "$RPC_URL" > /dev/null
fi
echo "Refundable if cancelled now: $(cast call "$DRIP" "refundableOf(uint256)(uint256)" "$ID" --rpc-url "$RPC_URL")"
TX=$(cast send "$DRIP" "cancel(uint256)" "$ID" \
  --private-key "$SUBSCRIBER_PRIVATE_KEY" --rpc-url "$RPC_URL" --json \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["transactionHash"])')
echo "Cancel tx: $TX  ($EXPLORER/tx/$TX)"

echo "== Final balances (base units, 6 decimals) =="
echo "Merchant:   $(bal "$MER_ADDR")  (9 tUSD8 = 900 s of stream)"
echo "Subscriber: $(bal "$SUB_ADDR")  (deposit minus the 9 tUSD8 earned)"
echo "Contract:   $(bal "$DRIP")  (must be 0 - everything settled)"
echo "Contract page: $EXPLORER/address/$DRIP"
