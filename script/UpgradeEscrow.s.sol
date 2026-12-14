// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import { Script, console } from "forge-std/Script.sol";
import { EscrowV1 } from "../src/EscrowV1.sol";
import { EscrowV2 } from "../src/EscrowV2.sol";

/// @notice Deploys EscrowV2 and upgrades the existing proxy to it (UUPS: the call
///         goes to the proxy, and V1's `upgradeToAndCall` swaps the implementation).
/// Env: PROXY_ADDRESS, FEE_RECIPIENT, FEE_BPS
/// Usage:
///   forge script script/UpgradeEscrow.s.sol --rpc-url $RPC_URL --private-key $PRIVATE_KEY --broadcast
contract UpgradeEscrow is Script {
    /// @dev ERC1967 implementation slot: bytes32(uint256(keccak256("eip1967.proxy.implementation")) - 1)
    bytes32 internal constant IMPLEMENTATION_SLOT =
        0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

    function run() external returns (address newImplementation) {
        address proxy = vm.envAddress("PROXY_ADDRESS");
        address feeRecipient = vm.envAddress("FEE_RECIPIENT");
        uint256 feeBps = vm.envOr("FEE_BPS", uint256(100));

        console.log("Version before :", EscrowV1(proxy).version());
        console.log("Impl before    :", _implementation(proxy));

        vm.startBroadcast();
        EscrowV2 v2 = new EscrowV2();
        EscrowV1(proxy)
            .upgradeToAndCall(
                address(v2), abi.encodeCall(EscrowV2.initializeV2, (feeRecipient, feeBps))
            );
        vm.stopBroadcast();

        newImplementation = address(v2);
        console.log("Version after  :", EscrowV2(proxy).version());
        console.log("Impl after     :", _implementation(proxy));
        console.log("Fee bps        :", EscrowV2(proxy).feeBps());
        console.log("Escrows kept   :", EscrowV2(proxy).escrowCount());
    }

    function _implementation(address proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(proxy, IMPLEMENTATION_SLOT))));
    }
}
