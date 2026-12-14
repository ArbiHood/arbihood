<p align="center">
  <img src="https://arbihood.com/brand/og.jpg" alt="Arbihood" width="100%" />
</p>

<h1 align="center">Arbihood</h1>

<p align="center"><i>Take from the rich pool. Give to the poor one.</i></p>

<p align="center">
  <a href="https://arbihood.com"><img alt="Live" src="https://img.shields.io/badge/live-arbihood.com-ccff00?style=flat-square&labelColor=0b1a10" /></a>
  <img alt="Chain" src="https://img.shields.io/badge/Robinhood%20Chain-4663-00c805?style=flat-square&labelColor=0b1a10" />
  <img alt="Solidity" src="https://img.shields.io/badge/Solidity-0.8.28-363636?style=flat-square&labelColor=0b1a10" />
  <img alt="Foundry" src="https://img.shields.io/badge/built%20with-Foundry-ffd000?style=flat-square&labelColor=0b1a10" />
  <img alt="License" src="https://img.shields.io/badge/license-MIT-ccff00?style=flat-square&labelColor=0b1a10" />
</p>

<p align="center">
  <a href="https://arbihood.com">Website</a> ·
  <a href="https://arbihood.com/app">App</a> ·
  <a href="https://arbihood.com/oracle">Oracle</a> ·
  <a href="https://arbihood.com/docs">Docs</a> ·
  <a href="https://x.com/RunArbihood">X</a> ·
  <a href="https://t.me/arbihood_bot">Telegram bot</a>
</p>

---

**Arbihood is a public flash-arbitrage engine for Robinhood stock tokens on Robinhood Chain.**

Every tokenized stock (NVDA, TSLA, SPY, GLD and 35 more) trades in several Uniswap v3 pools, against USDG and
WETH, at the 0.01 / 0.05 / 0.30 / 1.00 % fee tiers. Those pools drift apart. When two of them disagree by more
than their fees, Arbihood buys in the cheap pool and sells in the rich one **in a single transaction**, using
the first pool's flash swap as the only capital.

- **No capital.** The first pool lends the input through its swap callback; the cycle repays it from the proceeds.
- **No loss.** A cycle that does not end with more than it borrowed reverts. The worst case is the gas.
- **No custody.** The engine holds nothing between transactions and never asks for an allowance.
- **Exact quotes.** Every quote runs the real swaps against live pool state and reverts them, so the number you
  see is the number you get, to the unit.

The caller keeps 90 % of the profit, and the protocol keeps 10 %.

## Contents

- [How a cycle works](#how-a-cycle-works)
- [Deployed contracts](#deployed-contracts)
- [Routes and what the engine checks](#routes-and-what-the-engine-checks)
- [Quoting and running a cycle](#quoting-and-running-a-cycle)
- [Runner, Desk and Lens](#runner-desk-and-lens)
- [Fees and owner powers](#fees-and-owner-powers)
- [The $ARBIHOOD flywheel](#the-arbihood-flywheel)
- [Telegram bot](#telegram-bot)
- [What is in this repository](#what-is-in-this-repository)
- [Build, test and deploy](#build-test-and-deploy)
- [Security](#security)
- [License](#license)

## How a cycle works

```
            borrow amountIn of USDG (flash, through the swap callback)
   ┌────────────────────────────────────────────────────────────────────┐
   │                                                                    ▼
 caller ──arb()──▶ ENGINE ──swap──▶ pool A  (NVDA cheap: USDG → NVDA, 0.30 %)
                     ▲                 │
                     │                 ▼ inside A's callback
                     │              pool B  (NVDA rich:  NVDA → USDG, 0.05 %)
                     │                 │
                     │                 ▼
                     │       repay pool A exactly what it asked
                     │                 │
                     └──── profit = out − in ──▶ 90 % to `to`, 10 % to treasury
```

1. `arb(pools, start, amountIn, minProfit, to, deadline)` validates the whole route first: every pool must be
   the factory's canonical pool, the route must be cyclic and start in USDG or WETH, and every token on the
   path must be a Robinhood stock token (or USDG / WETH).
2. The engine swaps `amountIn` in the first pool. In that pool's callback it runs every later hop, each
   paid from what the previous hop returned, and requires a full fill on each.
3. If the last hop returns no more than the first pool asked for, the cycle reverts with `Unprofitable`.
   Otherwise the engine repays the first pool exactly and splits the profit. `minProfit` protects the caller's
   share against price moves between quote and inclusion.

Cycles are 2 to 4 hops. Cross-quote routes work too, for example
`USDG → WETH (0.01 %) → NVDA (WETH pool) → USDG (USDG pool)`.

## Deployed contracts

Robinhood Chain mainnet (chain id `4663`), deployed from
[`0xe6bB9001289EeD35c766e9cC28228398Ac6E9C82`](https://robinhoodchain.blockscout.com/address/0xe6bB9001289EeD35c766e9cC28228398Ac6E9C82)
at block 137,810,025.

| Contract | Address | Role |
| --- | --- | --- |
| `ArbihoodEngine` | [`0xe83332D0a26709485cc06F367dcC4919A980006b`](https://robinhoodchain.blockscout.com/address/0xe83332D0a26709485cc06F367dcC4919A980006b) | flash cycles, exact quotes |
| `ArbihoodRunner` | [`0x3ebaE50c9Da520aE1db9F50eFB4C59ec3451CA8b`](https://robinhoodchain.blockscout.com/address/0x3ebaE50c9Da520aE1db9F50eFB4C59ec3451CA8b) | tries up to 16 candidates, keeps the first that pays |
| `ArbihoodDesk` | [`0x3871aFFd917038eC8ECE4e80942DD60051406233`](https://robinhoodchain.blockscout.com/address/0x3871aFFd917038eC8ECE4e80942DD60051406233) | keeper desk with bounty accounting |
| `ArbihoodLens` | [`0x56b01aE8a67996Ec156487B26f10169867Fe1F89`](https://robinhoodchain.blockscout.com/address/0x56b01aE8a67996Ec156487B26f10169867Fe1F89) | read-only pool state and TWAPs in one call |

External addresses the engine is built on:

| | Address |
| --- | --- |
| Uniswap v3 factory | `0x1f7d7550B1b028f7571E69A784071F0205FD2EfA` |
| USDG (Global Dollar, 6 decimals) | `0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168` |
| WETH | `0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73` |
| WETH/USDG 0.01 % (the ETH price) | `0x52e65B17fB6E5BA00Ed806f37Afcd2DaA50271Ca` |

Addresses are also in [`core/deployment.json`](core/deployment.json) and [`core/config.ts`](core/config.ts).

## Routes and what the engine checks

| Check | Error |
| --- | --- |
| 2 to 4 pools, no pool twice | `RouteLength`, `RepeatedPool` |
| every pool is the factory's pool for its tokens and fee | `NotCanonical` |
| the route starts and ends in `start`, which is USDG or WETH | `BadStart`, `NotCyclic`, `NotOnPath` |
| every token is USDG, WETH or a stock token (runtime code hash allowlist) | `TokenNotAllowed` |
| only the expected pool may call back, only once per hop | `UnexpectedCallback` |
| each hop fills completely | `PartialFill` |
| the cycle ends with more than it borrowed | `Unprofitable` |
| the caller's share is at least `minProfit` | `MinProfit` |
| not after `deadline`, not while paused, `to` is a real recipient | `Expired`, `IsPaused`, `BadRecipient` |

Stock tokens are recognized by the runtime code hash every Robinhood stock token proxy shares
(`STOCK_CODEHASH`). The owner can allow a new hash when Robinhood ships a new token implementation
(`setStockCode`). It cannot add arbitrary tokens.

The engine keeps its per-cycle state in **transient storage** (EIP-1153): the reentrancy lock, the expected
pool, the route hash and the amounts. Nothing survives the transaction.

## Quoting and running a cycle

The ABI is in [`core/abi.ts`](core/abi.ts) (ethers v6 human-readable).

**Quote.** `quote` runs the real swaps and reverts them with the result. Call it with `eth_call`
(`staticCall`), never in a transaction. `quoteMany` quotes many routes and sizes at once. A failing entry
returns `ok = false` and may spend at most 10M gas, so one bad entry cannot starve the batch.

```ts
import { Contract, JsonRpcProvider } from 'ethers';
import { ENGINE_ABI } from './core/abi';

const provider = new JsonRpcProvider('https://4663.rpc.thirdweb.com');
const engine = new Contract('0xe83332D0a26709485cc06F367dcC4919A980006b', ENGINE_ABI, provider);

const USDG = '0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168';
// NVDA: buy in its USDG 0.30 % pool, sell in its USDG 0.05 % pool
const route = ['0xB944cec30Bd4175855215D767ADC81F39e5f7E2B', '0xd4EB21209C4D6093f80B5b84f5C45cc093EA14a3'];

const [used, out] = await engine.quote.staticCall(route, USDG, 1_000_000_000n); // 1,000 USDG
console.log('profit', out - used); // negative: no gap right now
```

**Run.** Size it from a grid of quotes, keep a margin in `minProfit`, and send:

```ts
const signer = await new BrowserProvider(window.ethereum).getSigner();
const profit = out - used;
const minProfit = (profit * 9n / 10n) * 95n / 100n; // your 90 % share, minus a 5 % margin
const deadline = Math.floor(Date.now() / 1000) + 60;
await engine.connect(signer).arb(route, USDG, used, minProfit, await signer.getAddress(), deadline);
```

`path(pools, start)` returns the token path after every check `arb` runs, which is useful to validate a route
before quoting it.

The [App](https://arbihood.com/app) does all of this for you. It scans every stock, finds the best route and
size, shows the engine's exact quote and runs it from your wallet.

## Runner, Desk and Lens

- **ArbihoodRunner.** `runFirstProfitable(routes, starts, amounts, minProfits, to, deadline, gasPerCandidate)`
  tries up to 16 candidates, best first, each under its own gas cap, and keeps the first one that pays. The
  engine pays `to` directly, so the runner never holds funds. It reverts with `NoneProfitable` if nothing pays.
- **ArbihoodDesk.** Keepers the owner allows run cycles with the desk as the recipient. Each profit is booked as
  a bounty share for the keeper (20 % by default) and the rest for the owner. Both sides withdraw with
  `claim(token)`.
- **ArbihoodLens.** Read-only. `readPools` returns every pool's price, tick, liquidity and both balances in one
  `eth_call`. `twaps` returns a time-weighted tick per pool. The site, the Oracle page and the Telegram bot
  read through it.

## Fees and owner powers

- **Protocol fee.** 10 % of profit (`feeBps = 1000`), paid in the start token to the treasury. A hard cap of 20 %
  (`MAX_FEE_BPS`) is compiled in.
- **Owner functions.**
  - `setFee` (up to 20 %).
  - `setPaused`.
  - `setTreasury`.
  - `setStockCode`.
  - `rescue`, for tokens sent to the engine by mistake. Cycles never leave funds there.
  - Two-step `transferOwnership` / `acceptOwnership`.
- **`renounceOwnership` is disabled.**
- **What the owner cannot do.** The owner cannot take a caller's funds, change a running cycle or add
  non-stock tokens.

## The $ARBIHOOD flywheel

> Status: **in development**. It turns on when $ARBIHOOD launches.

When $ARBIHOOD launches on [Pons](https://ponsfamily.com), every engine run pays a toll that goes into the token:

| You hold $ARBIHOOD | You don't |
| --- | --- |
| **100,000 $ARBIHOOD** is burned | **$10 in ETH** buys $ARBIHOOD in its Pons pool, and every token bought is burned |

- The ETH toll is priced by the WETH/USDG pool's time-weighted average, not its spot price, so it cannot be
  cheapened inside a block.
- Both amounts are adjustable by the owner.
- ETH paid as toll can only ever leave as a buyback.
- Every burn and buyback appears on a live burn dashboard at arbihood.com and is posted by
  [@RunArbihood](https://x.com/RunArbihood).
- Mention @RunArbihood with **"status"** and it replies with the live numbers.

## Telegram bot

[@arbihood_bot](https://t.me/arbihood_bot) is read-only and holds no key.

| Command | What it does |
| --- | --- |
| `/gaps` | the widest live gaps across every stock |
| `/price NVDA` | consensus price and every pool |
| `/quote NVDA` | the engine's exact quote at the best size |
| `/oracle` | median gap, widest stock, ETH price, block |
| `/engine` | status, fee and contracts |
| `/tape` | the latest cycles |
| `/alerts on 5` · `/alerts off` | a message when a gap opens wider than 5 bps |

## What is in this repository

This repository publishes the on-chain core and the shared configuration:

```
contracts/
  src/ArbihoodEngine.sol       flash cycles, exact quotes, route validation
  src/ArbihoodPeriphery.sol    Runner and Desk
  src/ArbihoodLens.sol         read-only pool state and TWAPs
  src/interfaces/              minimal Uniswap v3 and ERC20 surfaces
  script/Deploy.s.sol          the deployment, as broadcast
  foundry.toml
core/
  abi.ts                       ethers v6 ABIs for every contract
  config.ts                    chain, tokens, Uniswap, protocol constants
  deployment.json              deployed addresses
  preview.json                 compiled runtime code for eth_call state-override quotes
```

Not included: the website (App, Oracle, Docs), the market scanner and route finder, the Telegram bot, the
keeper and the fork test suite.

## Build, test and deploy

Requirements: [Foundry](https://book.getfoundry.sh) (Solidity 0.8.28, `via_ir`, Cancun EVM).

```bash
cd contracts
forge install foundry-rs/forge-std
forge build
```

The engine was tested against a fork of Robinhood Chain. One test closes a real NVDA gap from zero capital:
2,500 USDG in, 9.85 USDG profit, 317k gas, with the quote exact to the unit. The suite also covers a
three-hop cross-quote cycle, every guard and error, the fee split and cap, ownership, the Runner and the Desk.

Deploy (from the owner key only). `--interactives 1` asks for the key in the terminal; `--account <keystore>`
or `--ledger` also work. Without `--broadcast` it is a dry run.

```bash
forge script script/Deploy.s.sol:Deploy --rpc-url https://4663.rpc.thirdweb.com --broadcast --slow --interactives 1
```

Public RPCs: `https://4663.rpc.thirdweb.com`, `https://robinhood.drpc.org`,
`https://rpc.mainnet.chain.robinhood.com`. Explorer:
[robinhoodchain.blockscout.com](https://robinhoodchain.blockscout.com).

## Security

- The contracts are **not audited**. Use at your own risk.
- An unprofitable or failing cycle reverts as a whole and costs only gas. Your loss is bounded by the gas you pay.
- Set `minProfit` and a short `deadline` on every run. A cycle that would pay you less reverts.
- The engine never holds funds between transactions and never grants or requests token allowances.
- Found a problem? Open an issue, or DM [@RunArbihood](https://x.com/RunArbihood) for anything sensitive.

Arbihood is not affiliated with Robinhood Markets. Stock tokens are Robinhood's; Arbihood only trades their
public pools. Nothing here is financial advice.

## License

[MIT](LICENSE) · © 2026 Robinhood Builders Camp
