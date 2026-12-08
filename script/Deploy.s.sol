// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {DripPay} from "../src/DripPay.sol";

/// @notice Deploys DripPay wired to the canonical tUSD8 on Aevum Testnet.
///
///   DEPLOYER_PRIVATE_KEY=<key> forge script script/Deploy.s.sol \
///     --rpc-url https://rpc-test.qday.info --broadcast
///
/// The deployer needs a little tQDAY for gas (faucet.qday.info). After the
/// deploy, verify (currently failing platform-side — see README) with:
///   forge verify-contract --chain-id 44005 --verifier blockscout \
///     --verifier-url https://explorer-test.qday.info/api \
///     <DEPLOYED_ADDRESS> src/DripPay.sol:DripPay \
///     --constructor-args $(cast abi-encode "constructor(address)" 0x456569838f1d43009A91ebA4263147Afd7233483)
contract Deploy is Script {
    // Canonical tUSD8 on Aevum Testnet (wiki.qday.info, Network Configuration).
    address internal constant TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;

    function run() external returns (DripPay drip) {
        uint256 key = vm.envUint("DEPLOYER_PRIVATE_KEY");
        vm.startBroadcast(key);
        drip = new DripPay(TUSD8);
        vm.stopBroadcast();
        console.log("DripPay deployed:", address(drip));
        console.log("Token (tUSD8):  ", TUSD8);
        console.log("Explorer: https://explorer-test.qday.info/address/%s", address(drip));
    }
}
