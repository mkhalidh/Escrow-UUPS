// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import { Initializable } from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {
    UUPSUpgradeable
} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {
    OwnableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {
    ReentrancyGuardUpgradeable
} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";

/// @title EscrowV1
/// @notice Holds ETH between a buyer and a seller until the deal is completed,
///         refunded, or settled by an arbitrator. Deployed behind an ERC1967 proxy
///         and upgradeable through the UUPS pattern (only the owner can upgrade).
///
/// Lifecycle:
///   createEscrow (buyer) -> Created
///   deposit      (buyer) -> Funded
///   acceptEscrow (seller)-> Accepted
///   releaseFunds (buyer) -> Released   (seller is paid)
///   raiseDispute (buyer/seller, while Funded/Accepted) -> Disputed
///   resolveDispute (arbitrator) -> Released (seller paid) or Refunded (buyer paid)
///   refundBuyer  (seller while Funded/Accepted, or buyer while Funded) -> Refunded
contract EscrowV1 is
    Initializable,
    OwnableUpgradeable,
    ReentrancyGuardUpgradeable,
    UUPSUpgradeable
{
    enum State {
        None,
        Created,
        Funded,
        Accepted,
        Disputed,
        Released,
        Refunded
    }

    struct Deal {
        address buyer;
        address seller;
        address arbitrator;
        uint256 amount;
        State state;
    }

    /// @notice Number of escrows created; also the id of the latest escrow (ids start at 1).
    uint256 public escrowCount;

    mapping(uint256 => Deal) internal _escrows;

    /// @dev Reserved slots so future versions can add variables to this contract safely.
    uint256[48] private __gap;

    // ---------------------------------------------------------------- events
    event EscrowCreated(
        uint256 indexed id,
        address indexed buyer,
        address indexed seller,
        address arbitrator,
        uint256 amount
    );
    event Deposited(uint256 indexed id, address indexed buyer, uint256 amount);
    event EscrowAccepted(uint256 indexed id, address indexed seller);
    event FundsReleased(uint256 indexed id, address indexed seller, uint256 amount);
    event DisputeRaised(uint256 indexed id, address indexed by);
    event DisputeResolved(uint256 indexed id, address indexed arbitrator, bool releasedToSeller);
    event Refunded(uint256 indexed id, address indexed buyer, uint256 amount);

    // ---------------------------------------------------------------- errors
    error ZeroAddress();
    error ZeroAmount();
    error InvalidParties();
    error EscrowNotFound(uint256 id);
    error NotAuthorized();
    error InvalidState(State current);
    error IncorrectDeposit(uint256 expected, uint256 sent);
    error TransferFailed();

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// @notice Runs once through the proxy instead of a constructor.
    /// @param initialOwner Account allowed to upgrade the implementation.
    function initialize(address initialOwner) external initializer {
        if (initialOwner == address(0)) revert ZeroAddress();
        __Ownable_init(initialOwner);
        __ReentrancyGuard_init();
        __UUPSUpgradeable_init();
    }

    // ------------------------------------------------------------- modifiers
    modifier exists(uint256 id) {
        if (_escrows[id].state == State.None) revert EscrowNotFound(id);
        _;
    }

    modifier inState(uint256 id, State expected) {
        State current = _escrows[id].state;
        if (current != expected) revert InvalidState(current);
        _;
    }

    // ------------------------------------------------------- core functions

    /// @notice Buyer opens a new escrow. Funds are sent separately with `deposit`.
    function createEscrow(address seller, address arbitrator, uint256 amount)
        external
        returns (uint256 id)
    {
        if (seller == address(0) || arbitrator == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (seller == msg.sender || arbitrator == msg.sender || arbitrator == seller) {
            revert InvalidParties();
        }

        id = ++escrowCount;
        _escrows[id] = Deal({
            buyer: msg.sender,
            seller: seller,
            arbitrator: arbitrator,
            amount: amount,
            state: State.Created
        });

        emit EscrowCreated(id, msg.sender, seller, arbitrator, amount);
    }

    /// @notice Buyer locks the exact agreed amount of ETH in the contract.
    function deposit(uint256 id) external payable exists(id) inState(id, State.Created) {
        Deal storage d = _escrows[id];
        if (msg.sender != d.buyer) revert NotAuthorized();
        if (msg.value != d.amount) revert IncorrectDeposit(d.amount, msg.value);

        d.state = State.Funded;
        emit Deposited(id, msg.sender, msg.value);
    }

    /// @notice Seller confirms the deal once the funds are locked.
    function acceptEscrow(uint256 id) external exists(id) inState(id, State.Funded) {
        Deal storage d = _escrows[id];
        if (msg.sender != d.seller) revert NotAuthorized();

        d.state = State.Accepted;
        emit EscrowAccepted(id, msg.sender);
    }

    /// @notice Buyer is satisfied and releases the funds to the seller.
    function releaseFunds(uint256 id) external nonReentrant exists(id) inState(id, State.Accepted) {
        Deal storage d = _escrows[id];
        if (msg.sender != d.buyer) revert NotAuthorized();

        d.state = State.Released;
        _payoutToSeller(id, d);
    }

    /// @notice Buyer or seller freezes the escrow so only the arbitrator can settle it.
    function raiseDispute(uint256 id) external exists(id) {
        Deal storage d = _escrows[id];
        if (msg.sender != d.buyer && msg.sender != d.seller) revert NotAuthorized();
        if (d.state != State.Funded && d.state != State.Accepted) revert InvalidState(d.state);

        d.state = State.Disputed;
        emit DisputeRaised(id, msg.sender);
    }

    /// @notice Arbitrator settles a dispute: pay the seller or refund the buyer.
    function resolveDispute(uint256 id, bool releaseToSeller)
        external
        nonReentrant
        exists(id)
        inState(id, State.Disputed)
    {
        Deal storage d = _escrows[id];
        if (msg.sender != d.arbitrator) revert NotAuthorized();

        emit DisputeResolved(id, msg.sender, releaseToSeller);
        if (releaseToSeller) {
            d.state = State.Released;
            _payoutToSeller(id, d);
        } else {
            d.state = State.Refunded;
            _refund(id, d);
        }
    }

    /// @notice Return the money to the buyer without a dispute.
    ///         - Seller may refund while Funded or Accepted (e.g. cannot deliver).
    ///         - Buyer may cancel while Funded only (seller has not accepted yet).
    function refundBuyer(uint256 id) external nonReentrant exists(id) {
        Deal storage d = _escrows[id];
        bool sellerCan =
            msg.sender == d.seller && (d.state == State.Funded || d.state == State.Accepted);
        bool buyerCan = msg.sender == d.buyer && d.state == State.Funded;

        if (msg.sender != d.seller && msg.sender != d.buyer) revert NotAuthorized();
        if (!sellerCan && !buyerCan) revert InvalidState(d.state);

        d.state = State.Refunded;
        _refund(id, d);
    }

    // ------------------------------------------------------------------ views

    function getEscrow(uint256 id) external view exists(id) returns (Deal memory) {
        return _escrows[id];
    }

    function version() external pure virtual returns (string memory) {
        return "1.0.0";
    }

    // --------------------------------------------------------------- internal

    /// @dev Pays the seller. Virtual so V2 can take a platform fee.
    function _payoutToSeller(uint256 id, Deal storage d) internal virtual {
        uint256 amount = d.amount;
        emit FundsReleased(id, d.seller, amount);
        _send(d.seller, amount);
    }

    function _refund(uint256 id, Deal storage d) internal {
        uint256 amount = d.amount;
        emit Refunded(id, d.buyer, amount);
        _send(d.buyer, amount);
    }

    function _send(address to, uint256 amount) internal {
        (bool ok,) = payable(to).call{ value: amount }("");
        if (!ok) revert TransferFailed();
    }

    /// @dev UUPS hook: only the owner may point the proxy at a new implementation.
    function _authorizeUpgrade(address) internal override onlyOwner { }
}
