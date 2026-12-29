# Stable Coin · Over-Collateralized ETH-Backed sUSD

A clean, dependency-free **Foundry + Solidity** implementation of a
collateral-backed stablecoin: lock ETH, mint **Saylani Dollar (sUSD)** pegged
to $1, and get liquidated if your position falls below 150% collateralization.

> **Saylani Bootcamp — Assignment #18 · Stable Coin** (assigned 12/10/2026)
> Author: [Uzair Baig](https://github.com/uzairbaigdev)

## Design

- **Collateral:** native ETH, locked in `StableCoinEngine`.
- **Stablecoin:** sUSD, an 18-decimal ERC-20 targeting a $1 peg. Only the
  engine can mint or burn it, and only against collateral — there is no
  unbacked supply.
- **Over-collateralization:** every position must stay at least **150%
  collateralized**. The engine expresses this as a *health factor*:

  ```text
  healthFactor = (collateralValueUsd * 2 / 3) / debt
  ```

  The 2/3 factor is exactly the 150% rule (1 / (2/3) = 1.5): $150 of ETH
  backs at most $100 of sUSD, at which point the health factor is exactly 1.
  Below 1, the position can be liquidated.
- **Price oracle:** a Chainlink-style ETH/USD feed
  (`AggregatorV3Interface`, declared locally). Answers older than **3 hours**
  are rejected as stale, so the engine never acts on outdated prices.
- **Liquidation bonus:** liquidators earn **10% extra collateral**, which
  incentivizes third parties to keep the system solvent.

## How it works

### Mint

Deposit ETH and mint sUSD against it, in one call or two:

```solidity
engine.depositAndMint{value: 10 ether}(10_000 ether); // or depositCollateral() + mintStableCoin(amount)
```

**Numeric example (ETH = $2,000):** 10 ETH is worth $20,000. At 150%
collateralization you may mint up to 13,333.33 sUSD. Minting 10,000 sUSD
gives a health factor of (20,000 × 2/3) / 10,000 = **1.333**. Trying to mint
13,334 sUSD reverts with `BreaksHealthFactor`.

### Burn and redeem

Approve the engine to spend your sUSD, then repay debt and/or withdraw ETH:

```solidity
stableCoin.approve(address(engine), 4_000 ether);
engine.burnAndRedeem(4_000 ether, 2 ether); // repay 4,000 sUSD, withdraw 2 ETH
```

Withdrawing collateral that would push the health factor below 1 reverts.
Users with no debt can withdraw everything.

### Liquidation

If ETH falls to $1,400, the example position holds $14,000 against 10,000
sUSD of debt: health factor (14,000 × 2/3) / 10,000 = **0.933**, so anyone
may liquidate it:

```solidity
stableCoin.approve(address(engine), 5_000 ether);
engine.liquidate(user, 5_000 ether); // repay half the debt
```

The liquidator repays 5,000 sUSD and receives ETH worth $5,500 (the debt
plus the 10% bonus) = **3.928571… ETH** at $1,400. The user is left with
~6.0714 ETH ($8,500) against 5,000 sUSD, a health factor of **1.133** —
healthy again. A partial liquidation must improve the health factor, and
repaying the full debt always succeeds, even if the position is underwater
(the liquidator then receives whatever collateral remains).

## Features

- ✅ Deposit ETH / mint sUSD, combined or separately (`depositAndMint`)
- ✅ Burn sUSD / redeem ETH, combined or separately (`burnAndRedeem`)
- ✅ 150% minimum collateralization enforced by health factor on every action
- ✅ Liquidations with 10% bonus and health-factor-improvement check
- ✅ Chainlink-style price feed with 3-hour staleness protection
- ✅ `MockPriceFeed` for tests and local deployment
- ✅ Local reentrancy guard, checks-effects-interactions ordering
- ✅ Token mint/burn restricted to the engine; engine set exactly once
- ✅ Custom errors, events for every state change, full NatSpec
- ✅ Zero external dependencies; 22 Foundry tests with exact numeric assertions

## Project structure

```text
Stable-Coin/
├── src/
│   ├── StableCoin.sol                    # sUSD ERC-20 (engine-only mint/burn)
│   ├── StableCoinEngine.sol              # Collateral, debt, health factor, liquidation
│   ├── interfaces/
│   │   └── AggregatorV3Interface.sol     # Chainlink price-feed interface
│   └── mocks/
│       └── MockPriceFeed.sol             # Settable feed for tests/local use
├── test/
│   └── StableCoinEngine.t.sol            # 22 Foundry tests
├── script/
│   └── DeployStableCoin.s.sol            # Deployment script
├── foundry.toml
└── README.md
```

## Key constants

| Constant | Value | Meaning |
| --- | --- | --- |
| `MIN_HEALTH_FACTOR` | `1e18` | Below this, a position is liquidatable |
| Liquidation threshold | `2 / 3` | Only 2/3 of collateral value counts → 150% rule |
| `LIQUIDATION_BONUS_PERCENT` | `10` | Extra collateral paid to liquidators |
| `PRICE_TIMEOUT` | `3 hours` | Maximum accepted price-feed age |

## Risk and security notes

- **Price risk:** if ETH crashes faster than liquidators act, positions can
  become under-collateralized and sUSD can lose its peg. The 150% buffer and
  10% bonus exist to make that unlikely, not impossible.
- **Oracle risk:** the engine trusts the price feed completely. Stale or
  manipulated prices directly affect minting and liquidations; the staleness
  check limits, but does not eliminate, this risk.
- **No governance, fees, or interest:** debt does not grow over time and
  there is no stability fee, so this is a simplified educational model of
  systems like MakerDAO/DAI and Liquity.
- **Reentrancy:** all state-changing entry points are guarded, and ETH is
  only sent after accounting is updated and health-factor checks pass.

> ⚠️ This is an educational implementation for a bootcamp assignment. It has
> not been audited — do not use it to custody real funds.

## Quick start

### Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation)

### Build and test

```bash
git clone https://github.com/uzairbaigdev/Stable-Coin.git
cd Stable-Coin
forge build
forge test -vvv
```

Expected result: **22 tests passed, 0 failed.**

### Deploy locally (Anvil)

```bash
anvil   # in a separate terminal

forge script script/DeployStableCoin.s.sol:DeployStableCoin \
  --rpc-url http://127.0.0.1:8545 \
  --private-key <ANVIL_PRIVATE_KEY> \
  --broadcast
```

With no feed configured, the script deploys a `MockPriceFeed` at
$2,000/ETH, then the token and engine, and wires them together.

### Deploy to Sepolia

Set `ETH_USD_PRICE_FEED` to the real Chainlink ETH/USD feed for the network,
then:

```bash
forge script script/DeployStableCoin.s.sol:DeployStableCoin \
  --rpc-url sepolia \
  --private-key $PRIVATE_KEY \
  --broadcast
```

## Tech stack

- **Solidity** 0.8.26
- **Foundry** (Forge build/test, Anvil, deploy scripts)
- **ERC-20** token standard, **Chainlink** AggregatorV3 price feeds

## License

[MIT](./LICENSE)
