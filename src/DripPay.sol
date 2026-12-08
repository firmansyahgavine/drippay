// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Minimal ERC-20 surface used by DripPay (tUSD8 is a standard ERC-20).
interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

/// @title DripPay — subscriptions that settle by the second
/// @notice A subscriber deposits tUSD8 once into a stream to a merchant. The
///         merchant earns the deposit continuously, second by second, and can
///         withdraw whatever has accrued at any moment. The subscriber can
///         cancel at any moment: the merchant keeps exactly the amount accrued
///         up to that second, and every un-accrued unit is refunded to the
///         subscriber instantly.
///
///         Why streaming instead of a monthly charge? A normal subscription
///         forces one side to trust the other for a whole billing period:
///         the subscriber prepays and fights for refunds, or the merchant
///         delivers first and chases payment. A stream removes the trust
///         window entirely — at any second, the split between "earned" and
///         "refundable" is exact, public, and enforceable by the contract.
///
/// @dev Safety posture: no owner, no admin keys, no upgrade path, no fee.
///      The contract can only ever move a stream's deposit to its own
///      merchant (the accrued part) or back to its own subscriber (the
///      un-accrued part). Checks-effects-interactions everywhere, transfers
///      are return-value checked (including tokens that return no data),
///      and a reentrancy lock guards every value-moving entry point. Every
///      transition emits an event: a complete on-chain audit trail.
contract DripPay {
    struct Stream {
        address subscriber; // who funds the stream
        address merchant; // who earns it, second by second
        uint256 ratePerSecond; // tUSD8 base units (6 decimals) earned per second
        uint256 deposit; // total funded, including top-ups
        uint256 withdrawn; // total already withdrawn by the merchant
        uint256 settledAccrued; // accrual frozen at close (0 while active)
        uint64 startedAt;
        uint64 closedAt; // 0 while active
        bool closed;
        string memo; // what the subscription is for
    }

    /// @notice A stream must fund at least this many seconds, so a stream is
    ///         never born already dry.
    uint256 public constant MIN_STREAM_SECONDS = 60;

    /// @notice The ERC-20 streams settle in (tUSD8 on Aevum Testnet).
    IERC20 public immutable token;

    Stream[] private _streams;
    uint256 private _lock = 1;

    event StreamCreated(
        uint256 indexed id,
        address indexed subscriber,
        address indexed merchant,
        uint256 ratePerSecond,
        uint256 deposit,
        string memo
    );
    event StreamToppedUp(uint256 indexed id, uint256 amount, uint256 newDeposit);
    event Withdrawn(uint256 indexed id, address indexed merchant, uint256 amount);
    event StreamClosed(uint256 indexed id, uint256 merchantPaid, uint256 subscriberRefunded);

    error StreamNotFound(uint256 id);
    error StreamIsClosed(uint256 id);
    error NotSubscriber(uint256 id, address caller);
    error NotMerchant(uint256 id, address caller);
    error InvalidMerchant();
    error InvalidRate();
    error InvalidDeposit();
    error DepositTooSmall(uint256 deposit, uint256 ratePerSecond);
    error NothingToWithdraw(uint256 id);
    error TransferFailed();
    error ReentrantCall();

    modifier nonReentrant() {
        if (_lock != 1) revert ReentrantCall();
        _lock = 2;
        _;
        _lock = 1;
    }

    constructor(address token_) {
        require(token_ != address(0), "token is zero address");
        token = IERC20(token_);
    }

    // ------------------------------------------------------------------ create

    /// @notice Open a stream: deposits `depositAmount` of tUSD8 (pulled from
    ///         the caller, who must approve first) and starts paying
    ///         `merchant` at `ratePerSecond` immediately.
    /// @return id The new stream id.
    function createStream(address merchant, uint256 ratePerSecond, uint256 depositAmount, string calldata memo)
        external
        nonReentrant
        returns (uint256 id)
    {
        if (merchant == address(0) || merchant == msg.sender) revert InvalidMerchant();
        if (ratePerSecond == 0) revert InvalidRate();
        if (depositAmount == 0) revert InvalidDeposit();
        if (depositAmount < ratePerSecond * MIN_STREAM_SECONDS) {
            revert DepositTooSmall(depositAmount, ratePerSecond);
        }

        id = _streams.length;
        _streams.push(
            Stream({
                subscriber: msg.sender,
                merchant: merchant,
                ratePerSecond: ratePerSecond,
                deposit: depositAmount,
                withdrawn: 0,
                settledAccrued: 0,
                startedAt: uint64(block.timestamp),
                closedAt: 0,
                closed: false,
                memo: memo
            })
        );

        _pull(msg.sender, depositAmount);
        emit StreamCreated(id, msg.sender, merchant, ratePerSecond, depositAmount, memo);
    }

    /// @notice Add funds to an active stream, extending how long it runs.
    function topUp(uint256 id, uint256 amount) external nonReentrant {
        Stream storage s = _stream(id);
        if (s.closed) revert StreamIsClosed(id);
        if (msg.sender != s.subscriber) revert NotSubscriber(id, msg.sender);
        if (amount == 0) revert InvalidDeposit();

        s.deposit += amount;
        _pull(msg.sender, amount);
        emit StreamToppedUp(id, amount, s.deposit);
    }

    // ------------------------------------------------------------------ settle

    /// @notice Merchant withdraws everything accrued so far. Can be called
    ///         as often as liked; each call pays only the new accrual.
    function withdraw(uint256 id) external nonReentrant {
        Stream storage s = _stream(id);
        if (s.closed) revert StreamIsClosed(id);
        if (msg.sender != s.merchant) revert NotMerchant(id, msg.sender);

        uint256 due = _accrued(s) - s.withdrawn;
        if (due == 0) revert NothingToWithdraw(id);

        s.withdrawn += due;
        _push(s.merchant, due);
        emit Withdrawn(id, s.merchant, due);
    }

    /// @notice Subscriber cancels: the merchant is paid the amount accrued up
    ///         to this second (minus prior withdrawals) and the subscriber is
    ///         refunded every un-accrued unit. Final and instant.
    function cancel(uint256 id) external nonReentrant {
        Stream storage s = _stream(id);
        if (s.closed) revert StreamIsClosed(id);
        if (msg.sender != s.subscriber) revert NotSubscriber(id, msg.sender);

        uint256 accrued = _accrued(s);
        uint256 merchantDue = accrued - s.withdrawn;
        uint256 refund = s.deposit - accrued;

        s.closed = true;
        s.closedAt = uint64(block.timestamp);
        s.settledAccrued = accrued;
        s.withdrawn = accrued;

        if (merchantDue > 0) _push(s.merchant, merchantDue);
        if (refund > 0) _push(s.subscriber, refund);
        emit StreamClosed(id, merchantDue, refund);
    }

    // ------------------------------------------------------------------- views

    function streamCount() external view returns (uint256) {
        return _streams.length;
    }

    function getStream(uint256 id) external view returns (Stream memory) {
        return _stream(id);
    }

    /// @notice Total earned by the merchant so far (capped at the deposit).
    function accruedOf(uint256 id) external view returns (uint256) {
        return _accrued(_stream(id));
    }

    /// @notice Accrued but not yet withdrawn — what `withdraw` would pay now.
    function withdrawableOf(uint256 id) external view returns (uint256) {
        Stream storage s = _stream(id);
        return _accrued(s) - s.withdrawn;
    }

    /// @notice What the subscriber would get back if they cancelled now.
    function refundableOf(uint256 id) external view returns (uint256) {
        Stream storage s = _stream(id);
        return s.deposit - _accrued(s);
    }

    /// @notice Timestamp at which the stream runs dry at the current deposit.
    function endTimeOf(uint256 id) external view returns (uint256) {
        Stream storage s = _stream(id);
        return uint256(s.startedAt) + s.deposit / s.ratePerSecond;
    }

    // --------------------------------------------------------------- internals

    function _stream(uint256 id) internal view returns (Stream storage s) {
        if (id >= _streams.length) revert StreamNotFound(id);
        s = _streams[id];
    }

    function _accrued(Stream storage s) internal view returns (uint256) {
        if (s.closed) return s.settledAccrued;
        uint256 elapsed = block.timestamp - uint256(s.startedAt);
        uint256 accrued = elapsed * s.ratePerSecond;
        return accrued > s.deposit ? s.deposit : accrued;
    }

    function _pull(address from, uint256 amount) internal {
        if (!_callTransferFrom(from, amount)) revert TransferFailed();
    }

    function _push(address to, uint256 amount) internal {
        if (!_callTransfer(to, amount)) revert TransferFailed();
    }

    /// @dev Return-value-checked transfer that also tolerates tokens which
    ///      return no data (USDT-style), by inspecting the raw call result.
    function _callTransfer(address to, uint256 amount) internal returns (bool ok) {
        (bool success, bytes memory data) =
            address(token).call(abi.encodeWithSelector(IERC20.transfer.selector, to, amount));
        return success && (data.length == 0 || abi.decode(data, (bool)));
    }

    function _callTransferFrom(address from, uint256 amount) internal returns (bool ok) {
        (bool success, bytes memory data) =
            address(token).call(abi.encodeWithSelector(IERC20.transferFrom.selector, from, address(this), amount));
        return success && (data.length == 0 || abi.decode(data, (bool)));
    }
}
