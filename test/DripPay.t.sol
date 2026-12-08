// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {DripPay} from "../src/DripPay.sol";
import {MockUSD8} from "./MockUSD8.sol";

contract DripPayTest is Test {
    MockUSD8 internal token;
    DripPay internal drip;

    address internal subscriber = makeAddr("subscriber");
    address internal merchant = makeAddr("merchant");
    address internal stranger = makeAddr("stranger");

    // Demo-friendly numbers: 0.01 tUSD8 per second, 60 tUSD8 deposit = 100 minutes.
    uint256 internal constant RATE = 10_000; // base units (6 dp) per second
    uint256 internal constant DEPOSIT = 60_000000; // 60 tUSD8

    event StreamClosed(uint256 indexed id, uint256 merchantPaid, uint256 subscriberRefunded);
    event Withdrawn(uint256 indexed id, address indexed merchant, uint256 amount);

    function setUp() public {
        token = new MockUSD8();
        drip = new DripPay(address(token));
        token.mint(subscriber, 1_000_000000);
        vm.prank(subscriber);
        token.approve(address(drip), type(uint256).max);
    }

    function _create() internal returns (uint256 id) {
        vm.prank(subscriber);
        id = drip.createStream(merchant, RATE, DEPOSIT, "API access - pro plan");
    }

    // ------------------------------------------------------------- create

    function test_CreatePullsDepositAndStoresFields() public {
        uint256 id = _create();
        DripPay.Stream memory s = drip.getStream(id);
        assertEq(s.subscriber, subscriber);
        assertEq(s.merchant, merchant);
        assertEq(s.ratePerSecond, RATE);
        assertEq(s.deposit, DEPOSIT);
        assertEq(s.withdrawn, 0);
        assertFalse(s.closed);
        assertEq(token.balanceOf(address(drip)), DEPOSIT);
        assertEq(token.balanceOf(subscriber), 1_000_000000 - DEPOSIT);
        assertEq(drip.streamCount(), 1);
        assertEq(drip.endTimeOf(id), block.timestamp + DEPOSIT / RATE);
    }

    function test_CreateRevertsOnZeroMerchant() public {
        vm.prank(subscriber);
        vm.expectRevert(DripPay.InvalidMerchant.selector);
        drip.createStream(address(0), RATE, DEPOSIT, "x");
    }

    function test_CreateRevertsOnSelfAsMerchant() public {
        vm.prank(subscriber);
        vm.expectRevert(DripPay.InvalidMerchant.selector);
        drip.createStream(subscriber, RATE, DEPOSIT, "x");
    }

    function test_CreateRevertsOnZeroRate() public {
        vm.prank(subscriber);
        vm.expectRevert(DripPay.InvalidRate.selector);
        drip.createStream(merchant, 0, DEPOSIT, "x");
    }

    function test_CreateRevertsOnZeroDeposit() public {
        vm.prank(subscriber);
        vm.expectRevert(DripPay.InvalidDeposit.selector);
        drip.createStream(merchant, RATE, 0, "x");
    }

    function test_CreateRevertsOnDepositBelowMinimumDuration() public {
        vm.prank(subscriber);
        vm.expectRevert(abi.encodeWithSelector(DripPay.DepositTooSmall.selector, RATE * 59, RATE));
        drip.createStream(merchant, RATE, RATE * 59, "x");
    }

    function test_CreateRevertsWithoutApproval() public {
        address broke = makeAddr("broke");
        token.mint(broke, DEPOSIT);
        vm.prank(broke);
        vm.expectRevert(DripPay.TransferFailed.selector);
        drip.createStream(merchant, RATE, DEPOSIT, "x");
    }

    // ------------------------------------------------------------ accrual

    function test_AccrualIsLinearAndCappedAtDeposit() public {
        uint256 id = _create();
        vm.warp(block.timestamp + 100);
        assertEq(drip.accruedOf(id), 100 * RATE);
        assertEq(drip.withdrawableOf(id), 100 * RATE);
        assertEq(drip.refundableOf(id), DEPOSIT - 100 * RATE);

        vm.warp(block.timestamp + 10_000); // far past dry
        assertEq(drip.accruedOf(id), DEPOSIT);
        assertEq(drip.refundableOf(id), 0);
    }

    // ----------------------------------------------------------- withdraw

    function test_MerchantWithdrawsAccruedInSlices() public {
        uint256 id = _create();
        vm.warp(block.timestamp + 60);
        vm.expectEmit(true, true, false, true, address(drip));
        emit Withdrawn(id, merchant, 60 * RATE);
        vm.prank(merchant);
        drip.withdraw(id);
        assertEq(token.balanceOf(merchant), 60 * RATE);

        vm.warp(block.timestamp + 30);
        vm.prank(merchant);
        drip.withdraw(id);
        assertEq(token.balanceOf(merchant), 90 * RATE);
        assertEq(drip.withdrawableOf(id), 0);
    }

    function test_WithdrawRevertsWhenNothingAccrued() public {
        uint256 id = _create();
        vm.prank(merchant);
        vm.expectRevert(abi.encodeWithSelector(DripPay.NothingToWithdraw.selector, id));
        drip.withdraw(id);
    }

    function test_WithdrawRevertsForNonMerchant() public {
        uint256 id = _create();
        vm.warp(block.timestamp + 60);
        vm.prank(subscriber);
        vm.expectRevert(abi.encodeWithSelector(DripPay.NotMerchant.selector, id, subscriber));
        drip.withdraw(id);
    }

    // -------------------------------------------------------------- cancel

    function test_CancelSplitsExactlyAtThatSecond() public {
        uint256 id = _create();
        vm.warp(block.timestamp + 200); // 200 s * RATE = 2 tUSD8 earned
        vm.expectEmit(true, false, false, true, address(drip));
        emit StreamClosed(id, 200 * RATE, DEPOSIT - 200 * RATE);
        vm.prank(subscriber);
        drip.cancel(id);

        assertEq(token.balanceOf(merchant), 200 * RATE);
        assertEq(token.balanceOf(subscriber), 1_000_000000 - 200 * RATE);
        assertEq(token.balanceOf(address(drip)), 0);
        DripPay.Stream memory s = drip.getStream(id);
        assertTrue(s.closed);
        assertEq(drip.accruedOf(id), 200 * RATE); // frozen at close
    }

    function test_CancelAfterPartialWithdrawalPaysOnlyTheRemainder() public {
        uint256 id = _create();
        vm.warp(block.timestamp + 100);
        vm.prank(merchant);
        drip.withdraw(id); // takes 100 * RATE
        vm.warp(block.timestamp + 50); // 150 s total
        vm.prank(subscriber);
        drip.cancel(id);
        assertEq(token.balanceOf(merchant), 150 * RATE);
        assertEq(token.balanceOf(subscriber), 1_000_000000 - 150 * RATE);
        assertEq(token.balanceOf(address(drip)), 0);
    }

    function test_CancelAfterDryPaysMerchantEverything() public {
        uint256 id = _create();
        vm.warp(block.timestamp + 10_000);
        vm.prank(subscriber);
        drip.cancel(id);
        assertEq(token.balanceOf(merchant), DEPOSIT);
        assertEq(token.balanceOf(subscriber), 1_000_000000 - DEPOSIT);
    }

    function test_CancelRevertsForNonSubscriber() public {
        uint256 id = _create();
        vm.prank(merchant);
        vm.expectRevert(abi.encodeWithSelector(DripPay.NotSubscriber.selector, id, merchant));
        drip.cancel(id);
    }

    function test_ClosedStreamRejectsEverything() public {
        uint256 id = _create();
        vm.prank(subscriber);
        drip.cancel(id);

        vm.prank(subscriber);
        vm.expectRevert(abi.encodeWithSelector(DripPay.StreamIsClosed.selector, id));
        drip.cancel(id);

        vm.prank(merchant);
        vm.expectRevert(abi.encodeWithSelector(DripPay.StreamIsClosed.selector, id));
        drip.withdraw(id);

        vm.prank(subscriber);
        vm.expectRevert(abi.encodeWithSelector(DripPay.StreamIsClosed.selector, id));
        drip.topUp(id, RATE * 60);
    }

    // -------------------------------------------------------------- top up

    function test_TopUpExtendsStream() public {
        uint256 id = _create();
        uint256 endBefore = drip.endTimeOf(id);
        vm.prank(subscriber);
        drip.topUp(id, 30_000000);
        assertEq(drip.getStream(id).deposit, DEPOSIT + 30_000000);
        assertEq(drip.endTimeOf(id), endBefore + 30_000000 / RATE);
        assertEq(token.balanceOf(address(drip)), DEPOSIT + 30_000000);
    }

    function test_TopUpRevertsForNonSubscriber() public {
        uint256 id = _create();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(DripPay.NotSubscriber.selector, id, stranger));
        drip.topUp(id, RATE * 60);
    }

    // ---------------------------------------------------------------- misc

    function test_GetStreamRevertsOnUnknownId() public {
        vm.expectRevert(abi.encodeWithSelector(DripPay.StreamNotFound.selector, 7));
        drip.getStream(7);
    }

    function test_TwoStreamsAreIndependent() public {
        uint256 a = _create();
        vm.prank(subscriber);
        uint256 b = drip.createStream(stranger, RATE * 2, DEPOSIT, "second stream");
        vm.warp(block.timestamp + 100);
        assertEq(drip.accruedOf(a), 100 * RATE);
        assertEq(drip.accruedOf(b), 100 * RATE * 2);
        vm.prank(subscriber);
        drip.cancel(a);
        assertFalse(drip.getStream(b).closed);
    }
}
