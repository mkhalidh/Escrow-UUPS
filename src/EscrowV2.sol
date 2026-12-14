// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import { EscrowV1 } from "./EscrowV1.sol";

/// @title EscrowV2
/// @notice Second implementation. Keeps every V1 variable in the same storage slot
///         (it inherits V1) and only APPENDS new variables, so existing escrows
///         survive the upgrade untouched.
///
/// New in V2:
///   - Platform fee (in basis points) taken when funds are released to the seller.
///   - Owner can change the fee and fee recipient.
///   - `version()` returns "2.0.0".
contract EscrowV2 is EscrowV1 {
    /// @notice Highest fee the owner may set: 10%.
    uint256 public constant MAX_FEE_BPS = 1_000;

    // ---- new storage (appended after all V1 storage, including its __gap) ----
    uint256 public feeBps;
    address public feeRecipient;
    uint256 public totalFeesCollected;

    event FeeUpdated(address indexed recipient, uint256 feeBps);
    event FeeCharged(uint256 indexed id, address indexed recipient, uint256 fee);

    error FeeTooHigh(uint256 feeBps);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// @notice Called once, in the same transaction as the upgrade.
    function initializeV2(address recipient, uint256 bps) external reinitializer(2) onlyOwner {
        _setFee(recipient, bps);
    }

    function setFee(address recipient, uint256 bps) external onlyOwner {
        _setFee(recipient, bps);
    }

    function version() external pure override returns (string memory) {
        return "2.0.0";
    }

    function _setFee(address recipient, uint256 bps) internal {
        if (recipient == address(0)) revert ZeroAddress();
        if (bps > MAX_FEE_BPS) revert FeeTooHigh(bps);
        feeRecipient = recipient;
        feeBps = bps;
        emit FeeUpdated(recipient, bps);
    }

    /// @dev Same as V1, but sends `feeBps` of the amount to the fee recipient first.
    function _payoutToSeller(uint256 id, Deal storage d) internal override {
        uint256 fee = (d.amount * feeBps) / 10_000;
        uint256 sellerAmount = d.amount - fee;

        emit FundsReleased(id, d.seller, sellerAmount);
        if (fee > 0) {
            totalFeesCollected += fee;
            emit FeeCharged(id, feeRecipient, fee);
            _send(feeRecipient, fee);
        }
        _send(d.seller, sellerAmount);
    }
}
