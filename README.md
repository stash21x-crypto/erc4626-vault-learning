# ERC-4626 Strategy Vault

An educational ERC-4626 vault built with Foundry. The vault issues shares for a single ERC-20 asset and can route deposits into one active strategy. The repository includes an Aave v3 strategy, adversarial tests, fuzz tests, and invariant tests.

> This project is for learning and Sepolia testing. It has not been audited and is not intended to hold production funds.

## How it works

- Deposits mint vault shares using OpenZeppelin ERC-4626 accounting and a virtual share offset.
- Deposits are invested into the active strategy. With no strategy, assets stay in the vault.
- Withdrawals use idle vault assets first, then request the remainder from the strategy.
- `totalAssets()` includes idle assets and the active strategy's reported assets.
- `maxWithdraw()` and `maxRedeem()` account for available strategy liquidity.
- The vault checks the actual tokens received on strategy withdrawals. A strategy migration reverts unless the old strategy returns its full reported balance.
- Vault operations and strategy changes are protected against reentrancy.

Strategies implement `IStrategy`: `asset`, `deposit`, `withdraw`, `totalAssets`, and `maxWithdraw`. Strategy accounting remains a trust assumption: a strategy can misreport its value or liquidity.

## Requirements

- [Foundry](https://getfoundry.sh/) installed
- A Sepolia RPC endpoint
- A funded Sepolia account for deployment gas
- A deployed Sepolia ERC-20 asset address

The deployment script uses an existing ERC-20; it does not deploy an asset token. For an Aave strategy, you also need the Sepolia Aave v3 Pool and matching aToken addresses. Obtain and verify those addresses from Aave's current official deployment information before use; this repository intentionally does not hardcode them.

## Configure Sepolia

Copy the example environment file and fill in local values:

```sh
cp .env.example .env
```

Set these values in `.env`:

| Variable | Required for | Description |
| --- | --- | --- |
| `SEPOLIA_RPC_URL` | all Sepolia commands | Sepolia RPC URL from your provider |
| `PRIVATE_KEY` | deployments | Private key for the testnet deployer; keep `.env` private |
| `ASSET_ADDRESS` | vault deployment | Existing Sepolia ERC-20 contract |
| `VAULT_OWNER` | optional | Owner address; defaults to the deployer |
| `VAULT_NAME` | optional | Share token name; defaults to `Sepolia Vault Share` |
| `VAULT_SYMBOL` | optional | Share token symbol; defaults to `svSHARE` |
| `ETHERSCAN_API_KEY` | optional verification | Sepolia Etherscan API key, needed with `VERIFY=true` |
| `VAULT_ADDRESS` | Aave strategy setup | Deployed vault address |
| `AAVE_POOL_ADDRESS` | Aave strategy setup | Sepolia Aave v3 Pool contract |
| `A_TOKEN_ADDRESS` | Aave strategy setup | aToken for the vault's underlying asset |

`.env` is ignored by Git. Never commit a real private key, even if it is only funded on a testnet.

## Deploy the vault

Compile and run the unit, fuzz, and invariant tests first:

```sh
make build
make test
```

First simulate the vault deployment. This runs the script against Sepolia state without broadcasting a transaction:

```sh
make simulate-vault-sepolia
```

Deploy the vault using `ASSET_ADDRESS`. The owner defaults to the account derived from `PRIVATE_KEY`, unless `VAULT_OWNER` is set.

```sh
make deploy-vault-sepolia
```

To publish verified source on Sepolia Etherscan, set `ETHERSCAN_API_KEY` in `.env` and run:

```sh
make deploy-vault-sepolia VERIFY=true
```

The script prints the vault address, asset, owner, and deployer. Foundry also records broadcast details under `broadcast/DeployVault.s.sol/11155111/`.

## Optionally attach the Aave v3 strategy

After deploying the vault, set `VAULT_ADDRESS`, `AAVE_POOL_ADDRESS`, and `A_TOKEN_ADDRESS` in `.env`. The `PRIVATE_KEY` account must be the vault owner. The script deploys an `AaveV3Strategy` and calls `setStrategy` on the vault.

Simulate the configuration before broadcasting:

```sh
make simulate-aave-strategy-sepolia
```

```sh
make set-aave-strategy-sepolia
```

For source verification, set `ETHERSCAN_API_KEY` and run:

```sh
make set-aave-strategy-sepolia VERIFY=true
```

The Aave strategy only supports the asset and aToken pair configured at deployment. Verify the pool, aToken, and underlying asset all belong to the same Sepolia market before sending tokens to the vault.

## Tests and formatting

Run all tests:

```sh
make test
```

Run the vault unit, adversarial, and invariant suites:

```sh
forge test --match-path 'test/Vault*.t.sol'
```

Run the Aave mainnet-fork test only when `MAINNET_RPC_URL` is configured:

```sh
forge test --match-contract AaveForkTest -vv
```

Format Solidity files:

```sh
make fmt
```

## Repository layout

```text
src/       Vault, Aave strategy, mock strategy, and strategy interface
script/    Sepolia vault and Aave strategy deployment scripts
test/      Unit, adversarial, fuzz, invariant, inflation-attack, and fork tests
Makefile   Build, test, format, and Sepolia deployment commands
```
