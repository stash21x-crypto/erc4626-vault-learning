.PHONY: help build test fmt simulate-vault-sepolia deploy-vault-sepolia simulate-aave-strategy-sepolia set-aave-strategy-sepolia

VERIFY_FLAG = $(if $(filter true,$(VERIFY)),--verify,)

help:
	@printf '%s\n' \
	  'build                         Compile contracts' \
	  'test                          Run the Foundry test suite' \
	  'fmt                           Format Solidity files' \
	  'simulate-vault-sepolia        Simulate vault deployment without broadcasting' \
	  'deploy-vault-sepolia          Deploy a vault using ASSET_ADDRESS' \
	  'simulate-aave-strategy-sepolia Simulate Aave strategy setup without broadcasting' \
	  'set-aave-strategy-sepolia     Deploy and attach the configured Aave strategy' \
	  'Use VERIFY=true to verify a deployment on Etherscan.'

build:
	@forge build

test:
	@forge test

fmt:
	@forge fmt

simulate-vault-sepolia:
	@forge script script/DeployVault.s.sol:DeployVault --rpc-url sepolia

deploy-vault-sepolia:
	@forge script script/DeployVault.s.sol:DeployVault --rpc-url sepolia --broadcast $(VERIFY_FLAG)

simulate-aave-strategy-sepolia:
	@forge script script/DeployAaveV3Strategy.s.sol:DeployAaveV3Strategy --rpc-url sepolia

set-aave-strategy-sepolia:
	@forge script script/DeployAaveV3Strategy.s.sol:DeployAaveV3Strategy --rpc-url sepolia --broadcast $(VERIFY_FLAG)
