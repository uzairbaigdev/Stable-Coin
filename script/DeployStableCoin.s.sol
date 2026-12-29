// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { StableCoin } from "../src/StableCoin.sol";
import { StableCoinEngine } from "../src/StableCoinEngine.sol";
import { MockPriceFeed } from "../src/mocks/MockPriceFeed.sol";

/// @dev Minimal subset of Foundry's cheatcode interface, declared locally so
///      this project has zero external dependencies.
interface Vm {
    function startBroadcast() external;
    function stopBroadcast() external;
    function envOr(string calldata name, address defaultValue) external returns (address);
}

/// @title DeployStableCoin
/// @notice Deploys the price feed (mock if none is configured), the sUSD
///         token, and the engine, then wires the engine into the token.
/// @dev Usage (local Anvil):
///        anvil
///        forge script script/DeployStableCoin.s.sol:DeployStableCoin \
///          --rpc-url http://127.0.0.1:8545 \
///          --private-key <ANVIL_PRIVATE_KEY> --broadcast
///
///      Usage (Sepolia): set ETH_USD_PRICE_FEED to the real Chainlink
///      ETH/USD feed for the network, then
///        forge script script/DeployStableCoin.s.sol:DeployStableCoin \
///          --rpc-url sepolia --private-key $PRIVATE_KEY --broadcast
///
///      If ETH_USD_PRICE_FEED is not set, a MockPriceFeed at $2,000/ETH is
///      deployed instead — suitable for local testing only, never for a
///      live network with real funds.
contract DeployStableCoin {
    Vm internal constant vm = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);

    int256 public constant MOCK_ETH_PRICE = 2000e8; // $2,000, 8 decimals

    function run() external returns (StableCoin stableCoin, StableCoinEngine engine, address priceFeed) {
        priceFeed = vm.envOr("ETH_USD_PRICE_FEED", address(0));

        vm.startBroadcast();
        if (priceFeed == address(0)) {
            priceFeed = address(new MockPriceFeed(8, MOCK_ETH_PRICE));
        }
        stableCoin = new StableCoin();
        engine = new StableCoinEngine(priceFeed, address(stableCoin));
        stableCoin.setEngine(address(engine));
        vm.stopBroadcast();
    }
}
