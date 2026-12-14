# Escrow Smart Contract with UUPS Upgradeable Proxy

| | |
|---|---|
| **Student name** | `YOUR NAME HERE` |
| **Student ID** | `YOUR STUDENT ID HERE` |
| **Course** | Solidity & Blockchain Development — Practical Assignment |
| **Tooling** | Solidity 0.8.24 · Foundry · OpenZeppelin Contracts Upgradeable v5.4.0 |

An escrow contract that holds ETH between a **buyer** and a **seller** until the deal is
completed, refunded, or settled by an **arbitrator**. It is deployed behind an
**ERC1967 proxy** using the **UUPS** upgrade pattern, then upgraded from **V1 to V2**
without losing any stored escrows or locked funds.

---

## 1. Short explanation

### What is an escrow?
An escrow is a trusted middle-man. The buyer does not pay the seller directly — the
money is locked in the contract first. It only moves when the agreed conditions are met.
On-chain, the "middle-man" is code, so nobody (not even the contract owner) can take the
money: it can only go to the buyer or the seller.

### Roles

| Role | Can do |
|---|---|
| **Buyer** | Create escrow, deposit funds, release funds to seller, raise dispute, cancel (refund) before the seller accepts |
| **Seller** | Accept escrow, raise dispute, refund the buyer (e.g. cannot deliver) |
| **Arbitrator** | Resolve a dispute — pay the seller **or** refund the buyer |
| **Owner** (admin) | Upgrade the implementation (V1 → V2), set the V2 platform fee. Cannot touch escrow funds. |

### Escrow lifecycle (state machine)

```
 createEscrow        deposit          acceptEscrow         releaseFunds
 ───────────► Created ──────► Funded ─────────────► Accepted ───────────► Released (seller paid)
                                │  │                   │
                   refundBuyer  │  └── raiseDispute ──►│◄── raiseDispute
                                ▼                      ▼
                            Refunded ◄──────────── Disputed ──────────────► Released
                          (buyer paid)   resolveDispute(false)   resolveDispute(true)
```
The seller may also `refundBuyer` while `Accepted`.

| Function | Who | Required state | New state |
|---|---|---|---|
| `createEscrow(seller, arbitrator, amount)` | buyer | — | `Created` |
| `deposit(id)` *(payable, exact amount)* | buyer | `Created` | `Funded` |
| `acceptEscrow(id)` | seller | `Funded` | `Accepted` |
| `releaseFunds(id)` | buyer | `Accepted` | `Released` (seller paid) |
| `raiseDispute(id)` | buyer or seller | `Funded` / `Accepted` | `Disputed` |
| `resolveDispute(id, releaseToSeller)` | arbitrator | `Disputed` | `Released` or `Refunded` |
| `refundBuyer(id)` | seller (`Funded`/`Accepted`) or buyer (`Funded` only) | see left | `Refunded` (buyer paid) |

### How the UUPS proxy works here

```
 users ──call──► ERC1967Proxy  (stores ALL data + holds the ETH, address never changes)
                     │ delegatecall
                     ▼
               EscrowV1 / EscrowV2 implementation (only code, no state)
```

* The **proxy** keeps the storage (escrows, balances) and forwards every call with
  `delegatecall` to the current implementation.
* In **UUPS**, the upgrade function `upgradeToAndCall` lives in the **implementation**
  (inherited from OpenZeppelin's `UUPSUpgradeable`), and access is controlled by
  `_authorizeUpgrade`, which here is `onlyOwner`.
* Implementations have no constructor logic — they use `initialize()` (V1) and
  `initializeV2()` (`reinitializer(2)`) instead, and the constructor calls
  `_disableInitializers()` so nobody can take over the bare implementation contract.

### What V2 changes
`EscrowV2` inherits `EscrowV1` and **only appends** new storage variables, so the old
layout is untouched (verified with `forge inspect EscrowV2 storageLayout`: V1 uses slots
0–49 including a `__gap`, V2's new variables start at slot 50).

New in V2:
* **Platform fee** (`feeBps`, max 10%) taken when funds are released to the seller —
  either by the buyer or by the arbitrator. Refunds to the buyer are fee-free.
* `setFee(recipient, bps)` — owner only.
* `totalFeesCollected` counter and `version()` returns `"2.0.0"`.

An escrow that was opened and funded under V1 can be finished under V2 (see screenshot 3).

### Security points
* `nonReentrant` on every function that sends ETH, plus checks-effects-interactions
  (state is updated before the transfer).
* Exact deposit amount required; each escrow can only move forward through its states,
  so funds cannot be released or refunded twice.
* If a payment fails the whole transaction reverts — funds stay locked, never lost
  (tested with a seller contract that rejects ETH).
* Only the owner can upgrade; implementations cannot be initialized directly.

---

## 2. Project structure

```
src/
  EscrowV1.sol            Escrow logic + UUPS (version 1.0.0)
  EscrowV2.sol            Adds platform fee (version 2.0.0)
script/
  DeployEscrow.s.sol      Proxy deployment: EscrowV1 + ERC1967Proxy, calls initialize()
  UpgradeEscrow.s.sol     Upgrade: deploys EscrowV2, calls upgradeToAndCall() on the proxy
  demo-local.sh           Full demo on Anvil: deploy -> transactions -> upgrade
test/
  Escrow.t.sol            37 tests (unit + upgrade + fuzz)
screenshots/              Deployment, transactions, upgrade and test results
```

---

## 3. How to run

### Prerequisites
[Git](https://git-scm.com/) and [Foundry](https://getfoundry.sh/) (`forge`, `anvil`, `cast`).

```bash
git clone --recurse-submodules https://github.com/mkhalidh/Escrow-UUPS.git
cd Escrow-UUPS
# if cloned without submodules:
git submodule update --init --recursive
```

### Build and test
```bash
forge build
forge test -vv
forge coverage --report summary
```

### Deploy locally (Anvil)
Terminal 1:
```bash
anvil
```
Terminal 2 — one command runs the whole demo (deploy, 12 escrow transactions, upgrade):
```bash
bash script/demo-local.sh
```

Or step by step (the key below is Anvil's public default test key #0 — local chain only):
```bash
export RPC_URL=http://127.0.0.1:8545
export PRIVATE_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80

# 1) Deploy V1 behind the proxy
forge script script/DeployEscrow.s.sol --rpc-url $RPC_URL --private-key $PRIVATE_KEY --broadcast

# 2) Upgrade the proxy to V2 (1% fee)
export PROXY_ADDRESS=<proxy address printed in step 1>
export FEE_RECIPIENT=0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65
export FEE_BPS=100
forge script script/UpgradeEscrow.s.sol --rpc-url $RPC_URL --private-key $PRIVATE_KEY --broadcast
```

### Deploy to Sepolia (optional)
Copy `.env.example` to `.env`, fill in a Sepolia RPC URL and a **test wallet** key, then
run the same two scripts with `--rpc-url $RPC_URL`. `.env` is git-ignored — never commit a
private key.

---

## 4. Test cases

`forge test` — **37 passed, 0 failed** (including a 256-run fuzz test).
Coverage: **100% lines and functions** on both `EscrowV1.sol` and `EscrowV2.sol`.

| Area | What is tested |
|---|---|
| Initialization | owner + version set, cannot initialize twice, implementation cannot be initialized |
| Create | stores all fields and emits event; rejects zero address, zero amount, invalid parties |
| Deposit | exact amount only, buyer only, no double deposit |
| Accept | seller only, must be funded |
| Release | pays seller, buyer only, must be accepted, no double release, failed transfer reverts and keeps funds |
| Dispute | buyer/seller can raise, stranger cannot, blocks release and refund; arbitrator resolves both ways, only arbitrator |
| Refund | seller refund after accept, buyer cancel before accept, buyer cannot cancel after accept, stranger cannot |
| Upgrade | only owner can upgrade; state, owner and locked ETH survive; V1 escrow finished with V2 fee; `initializeV2` cannot run twice; fee limits and access |
| Fuzz | for any amount and fee, `seller + treasury == amount` and the contract ends empty |

---

## 5. Screenshots

Terminal output from a local Anvil chain (chain id 31337). The raw text is also saved in
[`screenshots/`](screenshots).

**Tests passing + coverage**

![Tests](screenshots/01-tests-passing.png)

**Deployment of V1 proxy and escrow transactions** (happy path, dispute path, open escrow)

![Deploy and transactions](screenshots/02-deploy-and-transactions.png)

**Upgrade V1 → V2** — same proxy address, implementation changes, version `1.0.0 → 2.0.0`,
3 escrows kept, escrow #3 (funded under V1) released under V2 with a 1% fee (0.03 ETH)

![Upgrade](screenshots/03-upgrade-v1-to-v2.png)

### Local deployment addresses (Anvil)

| Contract | Address |
|---|---|
| Proxy (users interact with this) | `0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512` |
| EscrowV1 implementation | `0x5FbDB2315678afecb367f032d93F642f64180aa3` |
| EscrowV2 implementation | `0x9fE46736679d2D9a65F0992F2272dE9f3c7fa6e0` |
