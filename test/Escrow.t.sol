// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import { Test } from "forge-std/Test.sol";
import { ERC1967Proxy } from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {
    OwnableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import { Initializable } from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import { EscrowV1 } from "../src/EscrowV1.sol";
import { EscrowV2 } from "../src/EscrowV2.sol";

/// @dev Seller that rejects ETH, to prove failed transfers revert and keep funds safe.
contract RejectingSeller {
    function accept(EscrowV1 e, uint256 id) external {
        e.acceptEscrow(id);
    }

    receive() external payable {
        revert("no thanks");
    }
}

contract EscrowTest is Test {
    EscrowV1 internal escrow; // proxy, typed as V1
    EscrowV1 internal implV1;

    address internal owner = makeAddr("owner");
    address internal buyer = makeAddr("buyer");
    address internal seller = makeAddr("seller");
    address internal arbitrator = makeAddr("arbitrator");
    address internal stranger = makeAddr("stranger");
    address internal treasury = makeAddr("treasury");

    uint256 internal constant AMOUNT = 1 ether;
    bytes32 internal constant IMPL_SLOT =
        0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

    function setUp() public {
        implV1 = new EscrowV1();
        ERC1967Proxy proxy =
            new ERC1967Proxy(address(implV1), abi.encodeCall(EscrowV1.initialize, (owner)));
        escrow = EscrowV1(address(proxy));
        vm.deal(buyer, 10 ether);
    }

    // ---------------------------------------------------------------- helpers
    function _create() internal returns (uint256 id) {
        vm.prank(buyer);
        id = escrow.createEscrow(seller, arbitrator, AMOUNT);
    }

    function _funded() internal returns (uint256 id) {
        id = _create();
        vm.prank(buyer);
        escrow.deposit{ value: AMOUNT }(id);
    }

    function _accepted() internal returns (uint256 id) {
        id = _funded();
        vm.prank(seller);
        escrow.acceptEscrow(id);
    }

    function _state(uint256 id) internal view returns (EscrowV1.State) {
        return escrow.getEscrow(id).state;
    }

    // ------------------------------------------------------- initialization
    function test_InitializeSetsOwnerAndVersion() public view {
        assertEq(escrow.owner(), owner);
        assertEq(escrow.version(), "1.0.0");
        assertEq(escrow.escrowCount(), 0);
    }

    function test_CannotInitializeTwice() public {
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        escrow.initialize(stranger);
    }

    function test_ImplementationCannotBeInitialized() public {
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        implV1.initialize(stranger);
    }

    // --------------------------------------------------------- createEscrow
    function test_CreateEscrow() public {
        vm.expectEmit(true, true, true, true);
        emit EscrowV1.EscrowCreated(1, buyer, seller, arbitrator, AMOUNT);
        uint256 id = _create();

        EscrowV1.Deal memory d = escrow.getEscrow(id);
        assertEq(id, 1);
        assertEq(d.buyer, buyer);
        assertEq(d.seller, seller);
        assertEq(d.arbitrator, arbitrator);
        assertEq(d.amount, AMOUNT);
        assertEq(uint256(d.state), uint256(EscrowV1.State.Created));
    }

    function test_CreateEscrow_RevertsOnBadInput() public {
        vm.startPrank(buyer);
        vm.expectRevert(EscrowV1.ZeroAddress.selector);
        escrow.createEscrow(address(0), arbitrator, AMOUNT);
        vm.expectRevert(EscrowV1.ZeroAddress.selector);
        escrow.createEscrow(seller, address(0), AMOUNT);
        vm.expectRevert(EscrowV1.ZeroAmount.selector);
        escrow.createEscrow(seller, arbitrator, 0);
        vm.expectRevert(EscrowV1.InvalidParties.selector);
        escrow.createEscrow(buyer, arbitrator, AMOUNT);
        vm.expectRevert(EscrowV1.InvalidParties.selector);
        escrow.createEscrow(seller, seller, AMOUNT);
        vm.stopPrank();
    }

    function test_GetEscrow_RevertsForUnknownId() public {
        vm.expectRevert(abi.encodeWithSelector(EscrowV1.EscrowNotFound.selector, 99));
        escrow.getEscrow(99);
    }

    // --------------------------------------------------------------- deposit
    function test_Deposit() public {
        uint256 id = _funded();
        assertEq(uint256(_state(id)), uint256(EscrowV1.State.Funded));
        assertEq(address(escrow).balance, AMOUNT);
    }

    function test_Deposit_RevertsOnWrongAmount() public {
        uint256 id = _create();
        vm.prank(buyer);
        vm.expectRevert(
            abi.encodeWithSelector(EscrowV1.IncorrectDeposit.selector, AMOUNT, 0.5 ether)
        );
        escrow.deposit{ value: 0.5 ether }(id);
    }

    function test_Deposit_OnlyBuyer() public {
        uint256 id = _create();
        vm.deal(stranger, AMOUNT);
        vm.prank(stranger);
        vm.expectRevert(EscrowV1.NotAuthorized.selector);
        escrow.deposit{ value: AMOUNT }(id);
    }

    function test_Deposit_CannotDepositTwice() public {
        uint256 id = _funded();
        vm.prank(buyer);
        vm.expectRevert(
            abi.encodeWithSelector(EscrowV1.InvalidState.selector, EscrowV1.State.Funded)
        );
        escrow.deposit{ value: AMOUNT }(id);
    }

    // ---------------------------------------------------------------- accept
    function test_AcceptEscrow() public {
        uint256 id = _accepted();
        assertEq(uint256(_state(id)), uint256(EscrowV1.State.Accepted));
    }

    function test_Accept_OnlySeller() public {
        uint256 id = _funded();
        vm.prank(buyer);
        vm.expectRevert(EscrowV1.NotAuthorized.selector);
        escrow.acceptEscrow(id);
    }

    function test_Accept_RequiresFunding() public {
        uint256 id = _create();
        vm.prank(seller);
        vm.expectRevert(
            abi.encodeWithSelector(EscrowV1.InvalidState.selector, EscrowV1.State.Created)
        );
        escrow.acceptEscrow(id);
    }

    // --------------------------------------------------------------- release
    function test_ReleaseFunds_PaysSeller() public {
        uint256 id = _accepted();
        vm.prank(buyer);
        escrow.releaseFunds(id);

        assertEq(seller.balance, AMOUNT);
        assertEq(address(escrow).balance, 0);
        assertEq(uint256(_state(id)), uint256(EscrowV1.State.Released));
    }

    function test_Release_OnlyBuyer() public {
        uint256 id = _accepted();
        vm.prank(seller);
        vm.expectRevert(EscrowV1.NotAuthorized.selector);
        escrow.releaseFunds(id);
    }

    function test_Release_RequiresAccepted() public {
        uint256 id = _funded();
        vm.prank(buyer);
        vm.expectRevert(
            abi.encodeWithSelector(EscrowV1.InvalidState.selector, EscrowV1.State.Funded)
        );
        escrow.releaseFunds(id);
    }

    function test_Release_CannotReleaseTwice() public {
        uint256 id = _accepted();
        vm.startPrank(buyer);
        escrow.releaseFunds(id);
        vm.expectRevert(
            abi.encodeWithSelector(EscrowV1.InvalidState.selector, EscrowV1.State.Released)
        );
        escrow.releaseFunds(id);
        vm.stopPrank();
    }

    function test_Release_RevertsIfSellerRejectsEth() public {
        RejectingSeller bad = new RejectingSeller();
        vm.prank(buyer);
        uint256 id = escrow.createEscrow(address(bad), arbitrator, AMOUNT);
        vm.prank(buyer);
        escrow.deposit{ value: AMOUNT }(id);
        bad.accept(escrow, id);

        vm.prank(buyer);
        vm.expectRevert(EscrowV1.TransferFailed.selector);
        escrow.releaseFunds(id);
        // Whole tx reverted: funds still locked, state unchanged.
        assertEq(address(escrow).balance, AMOUNT);
        assertEq(uint256(_state(id)), uint256(EscrowV1.State.Accepted));
    }

    // --------------------------------------------------------------- dispute
    function test_RaiseDispute_ByBuyerOrSeller() public {
        uint256 a = _accepted();
        vm.prank(buyer);
        escrow.raiseDispute(a);
        assertEq(uint256(_state(a)), uint256(EscrowV1.State.Disputed));

        uint256 b = _funded();
        vm.prank(seller);
        escrow.raiseDispute(b);
        assertEq(uint256(_state(b)), uint256(EscrowV1.State.Disputed));
    }

    function test_RaiseDispute_RejectsStrangerAndWrongState() public {
        uint256 id = _create();
        vm.prank(stranger);
        vm.expectRevert(EscrowV1.NotAuthorized.selector);
        escrow.raiseDispute(id);

        vm.prank(buyer);
        vm.expectRevert(
            abi.encodeWithSelector(EscrowV1.InvalidState.selector, EscrowV1.State.Created)
        );
        escrow.raiseDispute(id);
    }

    function test_Dispute_BlocksRelease() public {
        uint256 id = _accepted();
        vm.prank(seller);
        escrow.raiseDispute(id);
        vm.prank(buyer);
        vm.expectRevert(
            abi.encodeWithSelector(EscrowV1.InvalidState.selector, EscrowV1.State.Disputed)
        );
        escrow.releaseFunds(id);
    }

    function test_ResolveDispute_InFavourOfSeller() public {
        uint256 id = _accepted();
        vm.prank(buyer);
        escrow.raiseDispute(id);

        vm.prank(arbitrator);
        escrow.resolveDispute(id, true);
        assertEq(seller.balance, AMOUNT);
        assertEq(uint256(_state(id)), uint256(EscrowV1.State.Released));
    }

    function test_ResolveDispute_InFavourOfBuyer() public {
        uint256 id = _accepted();
        uint256 before = buyer.balance;
        vm.prank(seller);
        escrow.raiseDispute(id);

        vm.prank(arbitrator);
        escrow.resolveDispute(id, false);
        assertEq(buyer.balance, before + AMOUNT);
        assertEq(uint256(_state(id)), uint256(EscrowV1.State.Refunded));
    }

    function test_ResolveDispute_OnlyArbitrator() public {
        uint256 id = _accepted();
        vm.prank(buyer);
        escrow.raiseDispute(id);
        vm.prank(buyer);
        vm.expectRevert(EscrowV1.NotAuthorized.selector);
        escrow.resolveDispute(id, false);
    }

    function test_ResolveDispute_RequiresDispute() public {
        uint256 id = _accepted();
        vm.prank(arbitrator);
        vm.expectRevert(
            abi.encodeWithSelector(EscrowV1.InvalidState.selector, EscrowV1.State.Accepted)
        );
        escrow.resolveDispute(id, true);
    }

    // ---------------------------------------------------------------- refund
    function test_Refund_BySellerAfterAccept() public {
        uint256 id = _accepted();
        uint256 before = buyer.balance;
        vm.prank(seller);
        escrow.refundBuyer(id);
        assertEq(buyer.balance, before + AMOUNT);
        assertEq(uint256(_state(id)), uint256(EscrowV1.State.Refunded));
    }

    function test_Refund_ByBuyerBeforeAccept() public {
        uint256 id = _funded();
        uint256 before = buyer.balance;
        vm.prank(buyer);
        escrow.refundBuyer(id);
        assertEq(buyer.balance, before + AMOUNT);
    }

    function test_Refund_BuyerCannotCancelAfterAccept() public {
        uint256 id = _accepted();
        vm.prank(buyer);
        vm.expectRevert(
            abi.encodeWithSelector(EscrowV1.InvalidState.selector, EscrowV1.State.Accepted)
        );
        escrow.refundBuyer(id);
    }

    function test_Refund_StrangerCannotRefund() public {
        uint256 id = _funded();
        vm.prank(stranger);
        vm.expectRevert(EscrowV1.NotAuthorized.selector);
        escrow.refundBuyer(id);
    }

    function test_Refund_NotPossibleWhileDisputed() public {
        uint256 id = _accepted();
        vm.prank(buyer);
        escrow.raiseDispute(id);
        vm.prank(seller);
        vm.expectRevert(
            abi.encodeWithSelector(EscrowV1.InvalidState.selector, EscrowV1.State.Disputed)
        );
        escrow.refundBuyer(id);
    }

    // --------------------------------------------------------------- upgrade
    function _upgradeToV2(uint256 feeBps) internal returns (EscrowV2 v2) {
        EscrowV2 impl = new EscrowV2();
        vm.prank(owner);
        escrow.upgradeToAndCall(
            address(impl), abi.encodeCall(EscrowV2.initializeV2, (treasury, feeBps))
        );
        v2 = EscrowV2(address(escrow));
        assertEq(address(uint160(uint256(vm.load(address(escrow), IMPL_SLOT)))), address(impl));
    }

    function test_Upgrade_OnlyOwner() public {
        EscrowV2 impl = new EscrowV2();
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, stranger)
        );
        escrow.upgradeToAndCall(address(impl), "");
    }

    function test_Upgrade_PreservesStateAndFunds() public {
        uint256 id = _accepted(); // 1 ETH locked under V1
        EscrowV2 v2 = _upgradeToV2(250); // 2.5%

        assertEq(v2.version(), "2.0.0");
        assertEq(v2.owner(), owner);
        assertEq(v2.escrowCount(), 1);
        assertEq(address(v2).balance, AMOUNT);
        EscrowV1.Deal memory d = v2.getEscrow(id);
        assertEq(d.buyer, buyer);
        assertEq(d.seller, seller);
        assertEq(uint256(d.state), uint256(EscrowV1.State.Accepted));

        // The V1-era escrow now completes with V2 logic (fee applied).
        vm.prank(buyer);
        v2.releaseFunds(id);
        assertEq(treasury.balance, 0.025 ether);
        assertEq(seller.balance, 0.975 ether);
        assertEq(v2.totalFeesCollected(), 0.025 ether);
    }

    function test_V2_RefundHasNoFee() public {
        EscrowV2 v2 = _upgradeToV2(500);
        uint256 id = _accepted();
        uint256 before = buyer.balance;
        vm.prank(seller);
        v2.refundBuyer(id);
        assertEq(buyer.balance, before + AMOUNT);
        assertEq(treasury.balance, 0);
    }

    function test_V2_ArbitratorReleaseChargesFee() public {
        EscrowV2 v2 = _upgradeToV2(100); // 1%
        uint256 id = _accepted();
        vm.prank(buyer);
        v2.raiseDispute(id);
        vm.prank(arbitrator);
        v2.resolveDispute(id, true);
        assertEq(treasury.balance, 0.01 ether);
        assertEq(seller.balance, 0.99 ether);
    }

    function test_V2_CannotReinitialize() public {
        EscrowV2 v2 = _upgradeToV2(100);
        vm.prank(owner);
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        v2.initializeV2(stranger, 0);
    }

    function test_V2_FeeLimitsAndAccess() public {
        EscrowV2 v2 = _upgradeToV2(100);
        vm.startPrank(owner);
        vm.expectRevert(abi.encodeWithSelector(EscrowV2.FeeTooHigh.selector, 1_001));
        v2.setFee(treasury, 1_001);
        vm.expectRevert(EscrowV1.ZeroAddress.selector);
        v2.setFee(address(0), 100);
        v2.setFee(stranger, 0);
        vm.stopPrank();
        assertEq(v2.feeRecipient(), stranger);
        assertEq(v2.feeBps(), 0);

        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, stranger)
        );
        v2.setFee(stranger, 100);
    }

    // ------------------------------------------------------------------ fuzz
    function testFuzz_FullFlowConservesEth(uint96 amount, uint16 feeBps) public {
        amount = uint96(bound(amount, 1, 100 ether));
        feeBps = uint16(bound(feeBps, 0, 1_000));
        EscrowV2 v2 = _upgradeToV2(feeBps);
        vm.deal(buyer, amount);

        vm.prank(buyer);
        uint256 id = v2.createEscrow(seller, arbitrator, amount);
        vm.prank(buyer);
        v2.deposit{ value: amount }(id);
        vm.prank(seller);
        v2.acceptEscrow(id);
        vm.prank(buyer);
        v2.releaseFunds(id);

        assertEq(seller.balance + treasury.balance, amount);
        assertEq(address(v2).balance, 0);
    }
}
