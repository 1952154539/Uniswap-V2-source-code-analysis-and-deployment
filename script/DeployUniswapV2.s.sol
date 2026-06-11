// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Script.sol";
import "forge-std/console2.sol";
import "../src/core/UniswapV2Factory.sol";
import "../src/periphery/WETH9.sol";
import "../src/periphery/UniswapV2Router02.sol";
import "../src/periphery/libraries/UniswapV2Library.sol";

/**
 * @title DeployUniswapV2
 * @dev Deploy Uniswap V2 protocol on local Anvil network
 *
 * Deployment order:
 * 1. WETH9 - Wrapped Ether
 * 2. UniswapV2Factory - Core factory contract
 * 3. UniswapV2Router02 - Router contract
 *
 * IMPORTANT: After deployment, the init_code_hash must be updated in
 * UniswapV2Library.pairFor() to match the compiled Pair bytecode hash.
 * This script computes and outputs the actual init_code_hash.
 */
contract DeployUniswapV2 is Script {
    // Anvil default account #0 private key
    uint256 deployerPrivateKey;

    function setUp() public {
        deployerPrivateKey = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    }

    function run() external {
        vm.startBroadcast(deployerPrivateKey);

        // 1. Deploy WETH9
        console2.log("=== Step 1: Deploy WETH9 ===");
        WETH9 weth = new WETH9();
        console2.log("WETH9 deployed at:", address(weth));

        // 2. Deploy UniswapV2Factory
        console2.log("=== Step 2: Deploy UniswapV2Factory ===");
        UniswapV2Factory factory = new UniswapV2Factory(msg.sender);
        console2.log("UniswapV2Factory deployed at:", address(factory));

        // 3. Deploy UniswapV2Router02
        console2.log("=== Step 3: Deploy UniswapV2Router02 ===");
        UniswapV2Router02 router = new UniswapV2Router02(address(factory), address(weth));
        console2.log("UniswapV2Router02 deployed at:", address(router));

        vm.stopBroadcast();

        // Output deployment summary
        console2.log("\n=== Deployment Summary ===");
        console2.log("WETH9:", address(weth));
        console2.log("UniswapV2Factory:", address(factory));
        console2.log("UniswapV2Router02:", address(router));

        // Compute and output init code hash
        // CRITICAL: this hash must match the hardcoded value in UniswapV2Library.pairFor()
        bytes memory pairCreationCode = type(UniswapV2Pair).creationCode;
        bytes32 initCodeHash = keccak256(pairCreationCode);

        console2.log("\n=== INIT CODE HASH (CRITICAL) ===");
        console2.logBytes32(initCodeHash);
        console2.log("Update this hash in UniswapV2Library.sol pairFor() function!");

        // Verify pairFor address computation
        console2.log("\n=== Verify CREATE2 Address Computation ===");
        console2.log("Factory address:", address(factory));
    }
}
