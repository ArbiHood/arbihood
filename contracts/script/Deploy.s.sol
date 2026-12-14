// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {ArbihoodEngine} from "../src/ArbihoodEngine.sol";
import {ArbihoodRunner, ArbihoodDesk} from "../src/ArbihoodPeriphery.sol";
import {ArbihoodLens} from "../src/ArbihoodLens.sol";

/// Robinhood Chain mainnet addresses (chain id 4663), read from chain.
library RH {
    address internal constant FACTORY = 0x1f7d7550B1b028f7571E69A784071F0205FD2EfA; // Uniswap v3 factory
    address internal constant USDG = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168; // Global Dollar, 6 decimals
    address internal constant WETH = 0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73;
    // runtime code hash every Robinhood stock token proxy shares
    bytes32 internal constant STOCK_CODEHASH = 0x6c1fdd40002dcb440c7fff6a84171404d279ccb057803b65826f7546acd65630;
}

/// @notice Deploys the whole Arbihood stack from the Arbihood deployer.
///         The deployer is owner of the engine and desk and receives the protocol fee as treasury.
///
///   forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --account arbihood
///   (or --ledger, or --interactives 1; the key must belong to DEPLOYER or forge refuses)
contract Deploy is Script {
    address public constant DEPLOYER = 0xe6bB9001289EeD35c766e9cC28228398Ac6E9C82;
    uint16 public constant FEE_BPS = 1000; // 10% of profit
    uint16 public constant DESK_BOUNTY_BPS = 2000; // keepers keep 20% of what the desk earns

    function run() external {
        require(block.chainid == 4663, "Deploy: not Robinhood Chain (4663)");

        vm.startBroadcast(DEPLOYER);
        ArbihoodEngine engine =
            new ArbihoodEngine(RH.FACTORY, RH.USDG, RH.WETH, RH.STOCK_CODEHASH, DEPLOYER, DEPLOYER, FEE_BPS);
        ArbihoodRunner runner = new ArbihoodRunner(address(engine));
        ArbihoodDesk desk = new ArbihoodDesk(address(engine), DEPLOYER, DESK_BOUNTY_BPS);
        ArbihoodLens lens = new ArbihoodLens();
        vm.stopBroadcast();

        require(engine.owner() == DEPLOYER && engine.treasury() == DEPLOYER, "Deploy: owner");
        require(desk.owner() == DEPLOYER, "Deploy: desk owner");

        console2.log("engine", address(engine));
        console2.log("runner", address(runner));
        console2.log("desk  ", address(desk));
        console2.log("lens  ", address(lens));

        // a dry run (no --broadcast) only prints; the site reads this file, so only a real deploy writes it
        if (!vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) && !vm.isContext(VmSafe.ForgeContext.ScriptResume)) {
            console2.log("dry run: nothing written. Add --broadcast to deploy.");
            return;
        }
        string memory k = "deploy";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "deployer", DEPLOYER);
        vm.serializeAddress(k, "engine", address(engine));
        vm.serializeAddress(k, "runner", address(runner));
        vm.serializeAddress(k, "desk", address(desk));
        string memory json = vm.serializeAddress(k, "lens", address(lens));
        vm.writeJson(json, "./deployments/4663.json");
    }
}

/// @notice Writes the runtime code of the engine and lens (with the engine's immutables set for
///         Robinhood Chain) so the site and bot can quote through an eth_call state override before
///         anything is deployed. No RPC, no broadcast:  forge script script/Deploy.s.sol:PreviewCode
contract PreviewCode is Script {
    function run() external {
        ArbihoodEngine engine = new ArbihoodEngine(
            RH.FACTORY, RH.USDG, RH.WETH, RH.STOCK_CODEHASH, address(0xdead), address(0xdead), 1000
        );
        ArbihoodLens lens = new ArbihoodLens();
        string memory k = "preview";
        vm.serializeBytes(k, "engine", address(engine).code);
        string memory json = vm.serializeBytes(k, "lens", address(lens).code);
        vm.writeJson(json, "./deployments/preview.json");
    }
}
