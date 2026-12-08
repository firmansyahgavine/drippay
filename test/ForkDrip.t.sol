// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {DripPay} from "../src/DripPay.sol";

interface IERC20Full {
    function approve(address spender, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function decimals() external view returns (uint8);
}

/// @notice Fork test: runs the complete DripPay flow against the REAL tUSD8
///         contract on a fork of Aevum Testnet (chain 44005). Balances are
///         provisioned with the `deal` cheatcode, which only affects the
///         local fork - no live funds move.
///         Run with: forge test --fork-url https://rpc-test.qday.info \
///                   --match-contract ForkDripTest -vvv
contract ForkDripTest is Test {
    // Canonical tUSD8 on Aevum Testnet (wiki.qday.info, Network Configuration).
    address internal constant TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;

    IERC20Full internal token;
    DripPay internal drip;

    address internal subscriber = makeAddr("forkSubscriber");
    address internal merchant = makeAddr("forkMerchant");

    uint256 internal constant RATE = 10_000; // 0.01 tUSD8 / second
    uint256 internal constant DEPOSIT = 60_000000; // 60 tUSD8

    function setUp() public {
        // Only meaningful on a fork of Aevum Testnet (chain 44005); skip in
        // the default offline run so `forge test` stays green without network.
        if (block.chainid != 44005) vm.skip(true);
        token = IERC20Full(TUSD8);
        drip = new DripPay(TUSD8);
        deal(TUSD8, subscriber, 1_000_000000);
        vm.prank(subscriber);
        token.approve(address(drip), type(uint256).max);
    }

    function test_ForkTokenIsRealTUSD8() public view {
        assertEq(token.decimals(), 6);
        assertEq(token.balanceOf(subscriber), 1_000_000000);
    }

    function test_ForkStreamWithdrawCancelLifecycle() public {
        vm.prank(subscriber);
        uint256 id = drip.createStream(merchant, RATE, DEPOSIT, "Fork demo - data API plan");
        assertEq(token.balanceOf(address(drip)), DEPOSIT);

        // 10 minutes pass: 600 s * 0.01 = 6 tUSD8 accrued.
        vm.warp(block.timestamp + 600);
        assertEq(drip.accruedOf(id), 600 * RATE);

        // Merchant takes what has accrued.
        vm.prank(merchant);
        drip.withdraw(id);
        assertEq(token.balanceOf(merchant), 600 * RATE);

        // 5 more minutes, then the subscriber cancels: merchant keeps the
        // extra 3 tUSD8, subscriber is refunded the remaining 51 tUSD8.
        vm.warp(block.timestamp + 300);
        vm.prank(subscriber);
        drip.cancel(id);
        assertEq(token.balanceOf(merchant), 900 * RATE);
        assertEq(token.balanceOf(subscriber), 1_000_000000 - 900 * RATE);
        assertEq(token.balanceOf(address(drip)), 0);
    }
}
