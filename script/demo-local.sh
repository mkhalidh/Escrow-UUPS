#!/usr/bin/env bash
# End-to-end demo on a local Anvil node:
#   deploy V1 behind proxy -> run escrow transactions -> upgrade to V2 -> show state kept.
# Start anvil in another terminal first:  anvil
# Then run:                                 bash script/demo-local.sh
#
# The keys below are Anvil's PUBLIC default test keys (same on every machine).
# They hold fake ETH on the local chain only. Never use them on a real network.
set -euo pipefail

RPC=${RPC_URL:-http://127.0.0.1:8545}

# A restarted anvil chain does not match old local broadcast files, so clear them.
rm -rf broadcast/*/31337

OWNER_PK=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80      # anvil #0
BUYER_PK=0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d      # anvil #1
SELLER_PK=0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a     # anvil #2
ARBITER_PK=0x7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6    # anvil #3

OWNER=$(cast wallet address $OWNER_PK)
BUYER=$(cast wallet address $BUYER_PK)
SELLER=$(cast wallet address $SELLER_PK)
ARBITER=$(cast wallet address $ARBITER_PK)
TREASURY=0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65                              # anvil #4

line() { printf '\n==================== %s ====================\n' "$1"; }
tx() { cast send "$@" --rpc-url "$RPC" --json | sed -n 's/.*"transactionHash":"\([^"]*\)".*/  tx: \1/p'; }
state() {
  local s; s=$(cast call "$PROXY" "getEscrow(uint256)((address,address,address,uint256,uint8))" "$1" --rpc-url "$RPC")
  echo "  escrow #$1 -> $s"
}
echo "owner=$OWNER buyer=$BUYER seller=$SELLER arbitrator=$ARBITER treasury=$TREASURY"

line "1. Deploy EscrowV1 + ERC1967Proxy"
forge script script/DeployEscrow.s.sol --rpc-url "$RPC" --private-key $OWNER_PK --broadcast 2>&1 \
  | tee /tmp/escrow-deploy.log | grep -E "implementation|proxy|Owner|Version|ONCHAIN EXECUTION"
PROXY=$(grep "Escrow proxy" /tmp/escrow-deploy.log | awk '{print $NF}')
echo "  PROXY=$PROXY"

line "2. Happy path: create -> deposit -> accept -> release"
echo "  seller balance before: $(cast balance $SELLER --rpc-url $RPC --ether) ETH"
tx $PROXY "createEscrow(address,address,uint256)" $SELLER $ARBITER 1ether --private-key $BUYER_PK
tx $PROXY "deposit(uint256)" 1 --value 1ether --private-key $BUYER_PK
tx $PROXY "acceptEscrow(uint256)" 1 --private-key $SELLER_PK
tx $PROXY "releaseFunds(uint256)" 1 --private-key $BUYER_PK
state 1
echo "  seller balance after : $(cast balance $SELLER --rpc-url $RPC --ether) ETH"

line "3. Dispute path: create -> deposit -> accept -> dispute -> arbitrator refunds buyer"
tx $PROXY "createEscrow(address,address,uint256)" $SELLER $ARBITER 2ether --private-key $BUYER_PK
tx $PROXY "deposit(uint256)" 2 --value 2ether --private-key $BUYER_PK
tx $PROXY "acceptEscrow(uint256)" 2 --private-key $SELLER_PK
tx $PROXY "raiseDispute(uint256)" 2 --private-key $SELLER_PK
tx $PROXY "resolveDispute(uint256,bool)" 2 false --private-key $ARBITER_PK
state 2

line "4. Escrow left OPEN before upgrade (funded + accepted, 3 ETH locked)"
tx $PROXY "createEscrow(address,address,uint256)" $SELLER $ARBITER 3ether --private-key $BUYER_PK
tx $PROXY "deposit(uint256)" 3 --value 3ether --private-key $BUYER_PK
tx $PROXY "acceptEscrow(uint256)" 3 --private-key $SELLER_PK
state 3
echo "  proxy balance: $(cast balance $PROXY --rpc-url $RPC --ether) ETH"

line "5. Upgrade V1 -> V2 (1% platform fee)"
PROXY_ADDRESS=$PROXY FEE_RECIPIENT=$TREASURY FEE_BPS=100 \
  forge script script/UpgradeEscrow.s.sol --rpc-url "$RPC" --private-key $OWNER_PK --broadcast 2>&1 \
  | grep -E "Version|Impl|Fee bps|Escrows kept|ONCHAIN EXECUTION"

line "6. Same proxy address, old data still there, finish escrow #3 with V2 logic"
state 1
state 3
echo "  treasury before: $(cast balance $TREASURY --rpc-url $RPC --ether) ETH"
tx $PROXY "releaseFunds(uint256)" 3 --private-key $BUYER_PK
state 3
echo "  treasury after : $(cast balance $TREASURY --rpc-url $RPC --ether) ETH  (1% of 3 ETH = 0.03)"
echo "  totalFeesCollected: $(cast call $PROXY 'totalFeesCollected()(uint256)' --rpc-url $RPC)"
echo "  version(): $(cast call $PROXY 'version()(string)' --rpc-url $RPC)"
echo
echo "State enum: 0=None 1=Created 2=Funded 3=Accepted 4=Disputed 5=Released 6=Refunded"
