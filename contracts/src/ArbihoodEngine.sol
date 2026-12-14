// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IUniswapV3PoolMin, IUniswapV3FactoryMin} from "./interfaces/IUniswapV3.sol";

/// @title Arbihood Engine
/// @notice Public flash arbitrage for Robinhood stock tokens on Robinhood Chain.
///         A cycle borrows from the first Uniswap v3 pool through its swap callback, runs
///         every later hop, repays the first pool from the proceeds and splits the profit:
///         `feeBps` of it to the treasury, the rest to the caller's `to`. A cycle that does
///         not end with more than it borrowed reverts. The engine holds nothing between
///         transactions and never grants or asks for an allowance.
contract ArbihoodEngine {
    // ------------------------------------------------------------------ constants

    uint16 public constant MAX_FEE_BPS = 2000; // 20% of profit, hard cap
    uint8 public constant MAX_HOPS = 4;
    uint256 public constant QUOTE_GAS_CAP = 10_000_000; // per quoteMany entry

    uint160 internal constant MIN_SQRT_LIMIT = 4295128739 + 1;
    uint160 internal constant MAX_SQRT_LIMIT = 1461446703485210103287273052203988822378723970342 - 1;

    uint8 internal constant MODE_ARB = 1;
    uint8 internal constant MODE_QUOTE = 2;

    uint8 internal constant STAGE_FIRST = 1; // waiting for the first pool's callback
    uint8 internal constant STAGE_HOP = 2; // inside the first callback, paying later hops
    uint8 internal constant STAGE_DONE = 3; // first pool repaid

    bytes32 internal constant EMPTY_CODEHASH = keccak256("");

    // ------------------------------------------------------------------ immutables (live in code, not storage)

    address public immutable factory;
    address public immutable usdg;
    address public immutable weth;
    bytes32 public immutable STOCK_CODEHASH;

    // ------------------------------------------------------------------ storage

    address public owner;
    address public pendingOwner;
    address public treasury;
    uint16 public feeBps;
    bool public paused;
    mapping(bytes32 codehash => bool allowed) public stockCode;

    // ------------------------------------------------------------------ transient state (one cycle)

    bool internal transient _locked;
    uint8 internal transient _stage;
    address internal transient _expectedPool;
    address internal transient _expectedToken;
    bytes32 internal transient _routeHash;
    uint256 internal transient _amountInUsed;
    uint256 internal transient _amountOut;

    // ------------------------------------------------------------------ events

    event Arb(
        address indexed caller,
        address indexed to,
        address indexed start,
        address[] pools,
        uint256 amountIn,
        uint256 amountOut,
        uint256 profit,
        uint256 fee
    );
    event FeeSet(uint16 feeBps);
    event PausedSet(bool paused);
    event TreasurySet(address indexed treasury);
    event StockCodeSet(bytes32 indexed codehash, bool allowed);
    event Rescued(address indexed token, address indexed to, uint256 amount);
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    // ------------------------------------------------------------------ errors

    error AmountTooLarge();
    error BadCodeHash();
    error BadDeltas();
    error BadRecipient();
    error BadStart();
    error Expired();
    error FeeTooHigh();
    error IsPaused();
    error LengthMismatch();
    error MinProfit(uint256 received, uint256 minProfit);
    error NoCallback();
    error NotCanonical();
    error NotCyclic();
    error NotOnPath();
    error NotOwner();
    error NotPendingOwner();
    error NotQuoted();
    error PartialFill();
    error Quoted(uint256 amountInUsed, uint256 amountOut);
    error Reentrancy();
    error RenounceDisabled();
    error RepeatedPool();
    error RouteLength();
    error TokenNotAllowed();
    error TransferFailed(address token);
    error UnexpectedCallback();
    error Unprofitable(uint256 amountInUsed, uint256 amountOut);
    error ZeroAddress();
    error ZeroAmount();

    // ------------------------------------------------------------------ setup

    constructor(
        address factory_,
        address usdg_,
        address weth_,
        bytes32 stockCodehash_,
        address owner_,
        address treasury_,
        uint16 feeBps_
    ) {
        if (
            factory_ == address(0) || usdg_ == address(0) || weth_ == address(0) || owner_ == address(0)
                || treasury_ == address(0)
        ) revert ZeroAddress();
        if (stockCodehash_ == bytes32(0) || stockCodehash_ == EMPTY_CODEHASH) revert BadCodeHash();
        if (feeBps_ > MAX_FEE_BPS) revert FeeTooHigh();
        factory = factory_;
        usdg = usdg_;
        weth = weth_;
        STOCK_CODEHASH = stockCodehash_;
        owner = owner_;
        treasury = treasury_;
        feeBps = feeBps_;
        emit OwnershipTransferred(address(0), owner_);
        emit TreasurySet(treasury_);
        emit FeeSet(feeBps_);
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier lock() {
        if (_locked) revert Reentrancy();
        _locked = true;
        _;
        _locked = false;
    }

    // ------------------------------------------------------------------ cycles

    /// @notice Run one flash cycle through `pools`, starting and ending in `start` (USDG or WETH).
    /// @param amountIn  exact input of `start` borrowed from the first pool
    /// @param minProfit least the caller accepts to receive after the protocol fee
    /// @return profit   amountOut minus what the first pool took
    /// @return fee      the treasury's share of `profit`
    function arb(
        address[] calldata pools,
        address start,
        uint256 amountIn,
        uint256 minProfit,
        address to,
        uint256 deadline
    ) external lock returns (uint256 profit, uint256 fee) {
        if (paused) revert IsPaused();
        if (block.timestamp > deadline) revert Expired();
        if (to == address(0) || to == address(this)) revert BadRecipient();
        _checkAmount(amountIn);
        address[] memory tokens = _validate(pools, start);

        bytes memory data = abi.encode(MODE_ARB, pools, tokens);
        _arm(pools[0], keccak256(data));
        bool zeroForOne = tokens[0] < tokens[1];
        IUniswapV3PoolMin(pools[0]).swap(
            address(this), zeroForOne, int256(amountIn), zeroForOne ? MIN_SQRT_LIMIT : MAX_SQRT_LIMIT, data
        );
        if (_stage != STAGE_DONE) revert NoCallback();
        return _settle(pools, start, minProfit, to);
    }

    function _settle(address[] calldata pools, address start, uint256 minProfit, address to)
        internal
        returns (uint256 profit, uint256 fee)
    {
        uint256 used = _amountInUsed;
        uint256 out = _amountOut;
        _disarm();

        profit = out - used; // the callback already required out > used
        fee = (profit * feeBps) / 10_000;
        if (profit - fee < minProfit) revert MinProfit(profit - fee, minProfit);

        if (fee != 0) _pay(start, treasury, fee);
        _pay(start, to, profit - fee);
        emit Arb(msg.sender, to, start, pools, used, out, profit, fee);
    }

    /// @notice Exact quote of a cycle against live pool state. Runs the real swaps and reverts
    ///         them; call it with eth_call (staticCall), never in a transaction.
    ///         Unprofitable cycles quote too: amountOut < amountInUsed.
    function quote(address[] calldata pools, address start, uint256 amountIn)
        external
        returns (uint256 amountInUsed, uint256 amountOut)
    {
        // quoteMany holds the lock and calls back into this function on itself
        bool outer = msg.sender != address(this);
        if (outer) {
            if (_locked) revert Reentrancy();
            _locked = true;
        }
        (amountInUsed, amountOut) = _quote(pools, start, amountIn);
        if (outer) _locked = false;
    }

    /// @notice Quote many routes and sizes in one call. A failing entry returns ok = false and
    ///         may burn at most QUOTE_GAS_CAP gas, so one entry cannot starve the rest.
    function quoteMany(address[][] calldata routes, address[] calldata starts, uint256[] calldata amounts)
        external
        lock
        returns (uint256[] memory amountInUsed, uint256[] memory amountOut, bool[] memory ok)
    {
        uint256 n = routes.length;
        if (starts.length != n || amounts.length != n) revert LengthMismatch();
        amountInUsed = new uint256[](n);
        amountOut = new uint256[](n);
        ok = new bool[](n);
        for (uint256 i; i < n; ++i) {
            uint256 left = gasleft();
            if (left < 120_000) break;
            uint256 cap = left - 100_000;
            if (cap > QUOTE_GAS_CAP) cap = QUOTE_GAS_CAP;
            try this.quote{gas: cap}(routes[i], starts[i], amounts[i]) returns (uint256 u, uint256 o) {
                amountInUsed[i] = u;
                amountOut[i] = o;
                ok[i] = true;
            } catch {}
        }
    }

    /// @notice The token path of a route, after every check `arb` runs on it.
    function path(address[] calldata pools, address start) external view returns (address[] memory tokens) {
        return _validate(pools, start);
    }

    // ------------------------------------------------------------------ Uniswap v3 callback

    function uniswapV3SwapCallback(int256 amount0Delta, int256 amount1Delta, bytes calldata data) external {
        if (msg.sender != _expectedPool || msg.sender == address(0)) revert UnexpectedCallback();
        uint8 stage = _stage;

        if (stage == STAGE_HOP) {
            // a later hop: pay what it asks, in the token we sent it, from what we hold
            uint256 owed;
            if (amount0Delta > 0) owed = uint256(amount0Delta);
            else if (amount1Delta > 0) owed = uint256(amount1Delta);
            else revert BadDeltas();
            _expectedPool = address(0);
            _pay(_expectedToken, msg.sender, owed);
            return;
        }

        if (stage != STAGE_FIRST || keccak256(data) != _routeHash) revert UnexpectedCallback();
        _stage = STAGE_HOP;
        _expectedPool = address(0);

        (uint8 mode, address[] memory pools, address[] memory tokens) =
            abi.decode(data, (uint8, address[], address[]));
        (uint256 used, uint256 amount) = _deltas(amount0Delta, amount1Delta, tokens[0] < tokens[1]);

        uint256 n = pools.length;
        for (uint256 i = 1; i < n; ++i) {
            address tokenIn = tokens[i];
            bool zeroForOne = tokenIn < tokens[i + 1];
            _expectedPool = pools[i];
            _expectedToken = tokenIn;
            (int256 d0, int256 d1) = IUniswapV3PoolMin(pools[i]).swap(
                address(this), zeroForOne, int256(amount), zeroForOne ? MIN_SQRT_LIMIT : MAX_SQRT_LIMIT, ""
            );
            (uint256 paid, uint256 got) = _deltas(d0, d1, zeroForOne);
            if (paid != amount) revert PartialFill();
            amount = got;
        }
        _expectedPool = address(0);
        _expectedToken = address(0);

        if (mode == MODE_QUOTE) revert Quoted(used, amount);
        if (amount <= used) revert Unprofitable(used, amount);

        _pay(tokens[0], msg.sender, used); // repay the first pool exactly
        _amountInUsed = used;
        _amountOut = amount;
        _stage = STAGE_DONE;
    }

    // ------------------------------------------------------------------ owner

    function setFee(uint16 newFeeBps) external onlyOwner {
        if (newFeeBps > MAX_FEE_BPS) revert FeeTooHigh();
        feeBps = newFeeBps;
        emit FeeSet(newFeeBps);
    }

    function setPaused(bool isPaused) external onlyOwner {
        paused = isPaused;
        emit PausedSet(isPaused);
    }

    function setTreasury(address newTreasury) external onlyOwner {
        if (newTreasury == address(0)) revert ZeroAddress();
        treasury = newTreasury;
        emit TreasurySet(newTreasury);
    }

    /// @notice Allow another runtime code hash as a stock token (for a future Robinhood token implementation).
    function setStockCode(bytes32 codehash, bool allowed) external onlyOwner {
        if (codehash == bytes32(0) || codehash == EMPTY_CODEHASH) revert BadCodeHash();
        stockCode[codehash] = allowed;
        emit StockCodeSet(codehash, allowed);
    }

    /// @notice Return tokens sent to the engine by mistake. Cycles never leave funds here.
    function rescue(address token, address to, uint256 amount) external onlyOwner {
        if (to == address(0)) revert ZeroAddress();
        _pay(token, to, amount);
        emit Rescued(token, to, amount);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner, newOwner);
    }

    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert NotPendingOwner();
        emit OwnershipTransferred(owner, msg.sender);
        owner = msg.sender;
        pendingOwner = address(0);
    }

    function renounceOwnership() external pure {
        revert RenounceDisabled();
    }

    // ------------------------------------------------------------------ internals

    function _quote(address[] calldata pools, address start, uint256 amountIn)
        internal
        returns (uint256 amountInUsed, uint256 amountOut)
    {
        _checkAmount(amountIn);
        address[] memory tokens = _validate(pools, start);
        bytes memory data = abi.encode(MODE_QUOTE, pools, tokens);
        _arm(pools[0], keccak256(data));
        bool zeroForOne = tokens[0] < tokens[1];
        (bool ok, bytes memory ret) = pools[0].call(
            abi.encodeCall(
                IUniswapV3PoolMin.swap,
                (address(this), zeroForOne, int256(amountIn), zeroForOne ? MIN_SQRT_LIMIT : MAX_SQRT_LIMIT, data)
            )
        );
        _disarm();
        if (ok) revert NotQuoted();
        if (ret.length == 68 && bytes4(ret) == Quoted.selector) {
            assembly {
                amountInUsed := mload(add(ret, 36))
                amountOut := mload(add(ret, 68))
            }
            return (amountInUsed, amountOut);
        }
        assembly {
            revert(add(ret, 32), mload(ret))
        }
    }

    function _validate(address[] calldata pools, address start) internal view returns (address[] memory tokens) {
        uint256 n = pools.length;
        if (n < 2 || n > MAX_HOPS) revert RouteLength();
        if (start != usdg && start != weth) revert BadStart();
        tokens = new address[](n + 1);
        tokens[0] = start;
        address current = start;
        for (uint256 i; i < n; ++i) {
            address pool = pools[i];
            for (uint256 j; j < i; ++j) {
                if (pools[j] == pool) revert RepeatedPool();
            }
            if (pool.code.length == 0) revert NotCanonical();
            address t0 = IUniswapV3PoolMin(pool).token0();
            address t1 = IUniswapV3PoolMin(pool).token1();
            uint24 fee = IUniswapV3PoolMin(pool).fee();
            if (IUniswapV3FactoryMin(factory).getPool(t0, t1, fee) != pool) revert NotCanonical();
            address next;
            if (current == t0) next = t1;
            else if (current == t1) next = t0;
            else revert NotOnPath();
            if (!_allowed(next)) revert TokenNotAllowed();
            tokens[i + 1] = next;
            current = next;
        }
        if (current != start) revert NotCyclic();
    }

    function _allowed(address token) internal view returns (bool) {
        if (token == usdg || token == weth) return true;
        bytes32 h = token.codehash;
        return h == STOCK_CODEHASH || stockCode[h];
    }

    function _checkAmount(uint256 amountIn) internal pure {
        if (amountIn == 0) revert ZeroAmount();
        if (amountIn > uint256(type(int256).max)) revert AmountTooLarge();
    }

    function _deltas(int256 d0, int256 d1, bool zeroForOne) internal pure returns (uint256 paid, uint256 got) {
        (int256 p, int256 g) = zeroForOne ? (d0, d1) : (d1, d0);
        if (p <= 0 || g >= 0) revert BadDeltas();
        paid = uint256(p);
        got = uint256(-g);
    }

    function _arm(address firstPool, bytes32 routeHash) internal {
        _expectedPool = firstPool;
        _stage = STAGE_FIRST;
        _routeHash = routeHash;
    }

    function _disarm() internal {
        _expectedPool = address(0);
        _expectedToken = address(0);
        _stage = 0;
        _routeHash = bytes32(0);
        _amountInUsed = 0;
        _amountOut = 0;
    }

    function _pay(address token, address to, uint256 amount) internal {
        (bool ok, bytes memory ret) = token.call(abi.encodeWithSelector(0xa9059cbb, to, amount));
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TransferFailed(token);
    }
}
