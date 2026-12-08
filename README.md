# 💧 DripPay — subscriptions that settle by the second

**Aevum Builder Challenge #1 · Invoice Payments / Decentralized Payments · QDay Aevum Testnet (chain 44005)**

A subscriber deposits tUSD8 **once** into a stream to a merchant. The merchant
earns it **continuously, second by second**, and can withdraw whatever has
accrued at any moment. The subscriber can cancel at any second: the merchant
keeps exactly what has accrued, and every un-accrued unit is refunded
instantly. No monthly charge, no refund tickets, no chasing invoices.

> Netflix pricing, but the money actually moves every second — and cancelling
> is free.

## Why this is different

We mapped the field before building (169 public repos for this challenge,
per a competitor's published census, cross-checked against the named entries):

| Pattern | In the field | DripPay |
|---|---|---|
| Invoices | ~74 repos | ✗ |
| Escrow | ~44 repos | ✗ |
| Spend caps / session keys / agent vaults | ~40 repos | ✗ |
| Batch / scheduled bulk pay | several (e.g. RelayPay) | ✗ |
| Payment routers / x402 gates / agent netting | a handful, incl. a strong netting entry | ✗ |
| **Streaming, settle-by-the-second subscriptions** | **0** | **✓ this repo** |

Scheduled batches are not streaming: there is no continuous accrual and no
cancel-anytime pro-rata settlement. DripPay is the only entry where the
earned/refundable split is exact **at every second** and enforceable by the
contract itself.

## The problem

Subscriptions force one side to trust the other for a whole billing period.
Subscribers prepay a month and fight support for refunds; merchants deliver
first and chase payment later. Streaming removes the trust window: at any
second, what the merchant has earned and what the subscriber can still
reclaim are both public, exact, and settled by one `cancel` call.

Built for: SaaS and API plans, data feeds, rentals, creator subscriptions —
any recurring payment where "pay for exactly what you used, stop whenever"
is the fair deal. It only makes sense on a chain like Aevum: at ~1 gwei,
settling by the second costs effectively nothing.

## How it works

```
 Subscriber ──approve + createStream(deposit)──►  DripPay (escrow of one stream)
                                                      │  accrues at ratePerSecond
 Merchant   ──withdraw() any time────────────────►  ◄──┘  pays accrued − withdrawn
 Subscriber ──cancel() any time──────────────────►  merchant gets accrued,
                                                      subscriber refunded the rest
 Subscriber ──topUp()────────────────────────────►  extends the stream
```

States: a stream is **active** until the subscriber cancels it (settled and
**closed** forever). Accrual is `min(deposit, elapsed × rate)` — it stops
at the deposit, so a stream can run dry but can never overdraw.

### Safety & trust (by construction)

- **No owner, no admin keys, no upgrade path, no fee.** A stream's deposit
  can only ever go to its own merchant (the accrued part) or back to its own
  subscriber (the un-accrued part). There is no function that can move money
  anywhere else.
- **Least privilege in time:** the most a subscriber can ever lose is the
  seconds already consumed; the most a merchant can ever wait is one
  `withdraw` call.
- Checks-effects-interactions everywhere, return-value-checked transfers
  (tolerates no-return tokens), a reentrancy lock on every value-moving
  function, and a full event trail (`StreamCreated`, `StreamToppedUp`,
  `Withdrawn`, `StreamClosed`) for on-chain auditability.
- A stream must fund at least 60 seconds, so it is never born already dry.

## Repository layout

```
src/DripPay.sol        the streaming contract (the whole product)
test/DripPay.t.sol     20 unit tests (lifecycle, exact split math, reverts)
test/ForkDrip.t.sol    fork tests against the REAL tUSD8 on Aevum Testnet
test/MockUSD8.sol      test-only ERC-20 stand-in (never deployed as product)
script/Deploy.s.sol    one-command deployment to Aevum Testnet
script/demo.sh         scripted end-to-end demo (local fork or live testnet)
ui/index.html          single-file UI: connect, open a stream, live accrual
                       ticker, withdraw / top up / cancel
```

## Run it

Prereqs: Foundry (`forge`, `cast`).

```bash
forge build
forge test                                    # 20 unit tests, offline
forge test --fork-url https://rpc-test.qday.info --match-contract ForkDripTest -vvv
                                              # full lifecycle vs real tUSD8
```

**Scripted demo on a local fork** (real tUSD8 state, time fast-forwarded):

```bash
anvil --fork-url https://rpc-test.qday.info --port 8555 --hardfork shanghai
RPC_URL=http://127.0.0.1:8555 LOCAL_FORK=1 \
SUBSCRIBER_PRIVATE_KEY=<test key> MERCHANT_PRIVATE_KEY=<test key> \
  bash script/demo.sh
```

**Deploy to Aevum Testnet** (needs a little tQDAY from faucet.qday.info):

```bash
DEPLOYER_PRIVATE_KEY=<testnet-only key> \
  forge script script/Deploy.s.sol --rpc-url https://rpc-test.qday.info --broadcast
```

Then paste the deployed address into `ui/index.html` (`DRIPPAY_ADDRESS`) and
open it in any static host / local server with MetaMask on chain 44005.

## Network & addresses

| | |
|---|---|
| Chain | QDay Aevum Testnet, ID `44005` |
| RPC | `https://rpc-test.qday.info` |
| Explorer | https://explorer-test.qday.info |
| tUSD8 | `0x456569838f1d43009A91ebA4263147Afd7233483` (ERC-20, 6 decimals) |
| DripPay | *deployed address is added here and in the submission the moment the live deployment lands* |

**Contract verification:** the documented Blockscout flow is
`forge verify-contract --chain-id 44005 --verifier blockscout --verifier-url https://explorer-test.qday.info/api …`,
but the official QDay starter-kit docs note explorer verification is
**not working yet** platform-side and prescribe exactly what this repo does
instead: publish the address plus a link to the exact commit. Source here is
the deployed source, byte for byte.

## Known constraints

- Accrual uses block timestamps (1-second resolution); on a ~1 gwei testnet
  this is a feature, not a limitation.
- One token (tUSD8) and one subscriber→merchant pair per stream; group and
  multi-token streams are roadmap items.
- `eth_getLogs` on Aevum is limited to 1,000-block ranges; the UI reads
  streams by id (`streamCount` + `getStream`) instead of scanning logs.

## Roadmap

Per-stream pause/resume · multi-token streams · merchant-side stream
requests (shareable payment links) · x402-style per-call streams for APIs ·
mainnet launch with QDay (Feb 2027) and a small protocol fee tier for
businesses (the contract in this repo stays fee-free forever).

## License

MIT. Built for the Aevum Builder Challenge #1 (build window 16 Nov –
11 Dec 2026); all code in this repo was written inside that window.
Dependencies: forge-std (Apache-2.0/MIT) for tests only.
