// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import { Script, console } from "forge-std/Script.sol";
import { ERC1967Proxy } from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import { EscrowV1 } from "../src/EscrowV1.sol";

/// @notice Deploys EscrowV1 (implementation) + ERC1967Proxy and initializes it.
/// Usage:
///   forge script script/DeployEscrow.s.sol --rpc-url $RPC_URL --private-key $PRIVATE_KEY --broadcast
contract DeployEscrow is Script {
    function run() external returns (address proxy, address implementation) {
        vm.startBroadcast();
        address owner = msg.sender; // the broadcasting wallet becomes the upgrade admin

        EscrowV1 impl = new EscrowV1();
        bytes memory initData = abi.encodeCall(EscrowV1.initialize, (owner));
        ERC1967Proxy p = new ERC1967Proxy(address(impl), initData);

        vm.stopBroadcast();

        proxy = address(p);
        implementation = address(impl);
        console.log("EscrowV1 implementation:", implementation);
        console.log("Escrow proxy (use this) :", proxy);
        console.log("Owner                   :", owner);
        console.log("Version                 :", EscrowV1(proxy).version());
    }
}
