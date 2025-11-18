# Troyvest Presale Smart Contract

This repository contains the **TroyvestPresale** smart contract --- a
three-phase token presale system supporting **USDT, BUSD, and BNB**
payments with automatic token locking.

The contract is built using **Solidity 0.8.20**, OpenZeppelin security
modules, and **Chainlink price feeds** for accurate BNB/USD conversion.

## 🚀 Features

### ✅ Multi-Phase Presale (3 phases)

Each phase includes: - Configurable token price (in USD, 1e18 format) -
Phase hardcap - Raised amount tracking - Activation/deactivation by
owner - Automatic phase advancement

### ✅ Accepts Multiple Payment Types

Users can purchase TROY with: - **USDT** - **BUSD** - **BNB** (via live
Chainlink BNB/USD feed)

### ✅ Automatic Token Locking

Purchased tokens are sent to a **locker contract** and locked for a
phase-specific duration.

### ✔ Default Lock Durations

-   Phase 0 → 60 days\
-   Phase 1 → 90 days\
-   Phase 2 → 120 days

### ✅ Fiat Allocation Support

The owner can manually allocate token purchases for off-chain buyers
(credit card, bank transfer, etc.).

### ✅ Security Modules

-   ReentrancyGuard\
-   Ownable\
-   SafeERC20\
-   Chainlink oracle integration

## 📦 Contract Overview

### Core Contracts

  Contract                   Description
  -------------------------- -------------------------
  **TroyvestPresale.sol**    Main presale contract
  **ITroyvestTokenLocker**   Token locking interface

## 📄 How It Works

### Buying Tokens

Users can buy TROY using: - buyWithUSDT\
- buyWithBUSD\
- buyWithBNB

The contract: 1. Converts payment → USD\
2. Calculates TROY amount\
3. Locks tokens in locker contract

## ⚙️ Deployment

### Constructor Arguments

-   Token & stablecoin addresses\
-   Locker contract\
-   Chainlink oracle address\
-   Sale start & end timestamps

## 🔧 Admin Functions

-   setPhase\
-   advancePhase\
-   pauseSale / resumeSale\
-   setLockDurations\
-   setSaleWindow\
-   setLocker\
-   recoverTokens / recoverBNB

## 📊 Read-Only Quote Functions

-   quoteTroyForBNB\
-   quoteTroyForUSDT\
-   quoteTroyForBUSD\
-   quoteTroyForUSD\
-   quotePhaseRemaining\
-   quotePresaleStats\
-   quoteLockEndTimestamp

## 🔒 Security Notes

Recommended before mainnet deployment: - Replace transfer with call for
BNB\
- Enforce non-zero price\
- Validate Chainlink data freshness\
- Use multisig owner

## 🧪 Testing

Supports Hardhat, Foundry, Truffle.

## 📜 License

MIT License.
