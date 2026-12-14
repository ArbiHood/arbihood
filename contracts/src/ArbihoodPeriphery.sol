// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

interface IArbihoodEngine {
    function arb(
        address[] calldata pools,
        address start,
        uint256 amountIn,
        uint256 minProfit,
        address to,
        uint256 deadline
    ) external returns (uint256 profit, uint256 fee);
}

/// @title Arbihood Runner
/// @notice Tries up to 16 candidate cycles, best first, each under its own gas cap, and keeps the
///         first one that pays. The engine pays `to` directly, so the runner never holds funds.
contract ArbihoodRunner {
    IArbihoodEngine public immutable engine;
    uint256 public constant MAX_CANDIDATES = 16;

    event Ran(address indexed caller, address indexed to, uint256 index, uint256 profit, uint256 fee);

    error LengthMismatch();
    error BadCandidates();
    error NotEnoughGas(uint256 tried);
    error NoneProfitable(uint256 tried, uint256 outOfGas);

    constructor(address engine_) {
        engine = IArbihoodEngine(engine_);
    }

    function runFirstProfitable(
        address[][] calldata routes,
        address[] calldata starts,
        uint256[] calldata amounts,
        uint256[] calldata minProfits,
        address to,
        uint256 deadline,
        uint256 gasPerCandidate
    ) external returns (uint256 index, uint256 profit, uint256 fee) {
        uint256 n = routes.length;
        if (n == 0 || n > MAX_CANDIDATES) revert BadCandidates();
        if (starts.length != n || amounts.length != n || minProfits.length != n) revert LengthMismatch();
        uint256 outOfGas;
        for (uint256 i; i < n; ++i) {
            uint256 left = gasleft();
            if (left - left / 64 < gasPerCandidate + 40_000) revert NotEnoughGas(i);
            try engine.arb{gas: gasPerCandidate}(routes[i], starts[i], amounts[i], minProfits[i], to, deadline)
            returns (uint256 p, uint256 f) {
                emit Ran(msg.sender, to, i, p, f);
                return (i, p, f);
            } catch (bytes memory reason) {
                if (reason.length == 0) ++outOfGas; // out of gas leaves no revert data
            }
        }
        revert NoneProfitable(n, outOfGas);
    }
}

/// @title Arbihood Desk
/// @notice A keeper desk: keepers the owner allows run cycles with the desk as recipient. Each
///         profit is booked as a bounty share for the keeper who ran it and the rest for the owner;
///         each side withdraws with claim(token). Anyone can call the engine directly instead.
contract ArbihoodDesk {
    IArbihoodEngine public immutable engine;
    uint16 public constant MAX_BOUNTY_BPS = 10_000;

    address public owner;
    address public pendingOwner;
    uint16 public bountyBps;
    bool internal transient _locked;

    mapping(address account => bool allowed) public keeper;
    mapping(address token => mapping(address account => uint256 amount)) public credit;
    mapping(address token => uint256 amount) public booked;

    event KeeperSet(address indexed keeper, bool allowed);
    event BountySet(uint16 bountyBps);
    event Booked(address indexed keeper, address indexed token, uint256 received, uint256 bounty, uint256 ownerShare);
    event Claimed(address indexed account, address indexed token, uint256 amount);
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    error NotOwner();
    error NotPendingOwner();
    error NotKeeper();
    error BountyTooHigh();
    error NothingToClaim();
    error TransferFailed(address token);
    error ZeroAddress();
    error Reentrancy();

    constructor(address engine_, address owner_, uint16 bountyBps_) {
        if (engine_ == address(0) || owner_ == address(0)) revert ZeroAddress();
        if (bountyBps_ > MAX_BOUNTY_BPS) revert BountyTooHigh();
        engine = IArbihoodEngine(engine_);
        owner = owner_;
        bountyBps = bountyBps_;
        emit OwnershipTransferred(address(0), owner_);
        emit BountySet(bountyBps_);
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

    function run(address[] calldata pools, address start, uint256 amountIn, uint256 minProfit, uint256 deadline)
        external
        lock
        returns (uint256 profit, uint256 fee, uint256 bounty)
    {
        if (!keeper[msg.sender]) revert NotKeeper();
        (profit, fee) = engine.arb(pools, start, amountIn, minProfit, address(this), deadline);
        uint256 received = profit - fee;
        bounty = (received * bountyBps) / 10_000;
        uint256 ownerShare = received - bounty;
        credit[start][msg.sender] += bounty;
        credit[start][owner] += ownerShare;
        booked[start] += received;
        emit Booked(msg.sender, start, received, bounty, ownerShare);
    }

    function claim(address token) external lock returns (uint256 amount) {
        amount = credit[token][msg.sender];
        if (amount == 0) revert NothingToClaim();
        credit[token][msg.sender] = 0;
        booked[token] -= amount;
        (bool ok, bytes memory ret) = token.call(abi.encodeWithSelector(0xa9059cbb, msg.sender, amount));
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TransferFailed(token);
        emit Claimed(msg.sender, token, amount);
    }

    function setKeeper(address account, bool allowed) external onlyOwner {
        keeper[account] = allowed;
        emit KeeperSet(account, allowed);
    }

    function setBounty(uint16 newBountyBps) external onlyOwner {
        if (newBountyBps > MAX_BOUNTY_BPS) revert BountyTooHigh();
        bountyBps = newBountyBps;
        emit BountySet(newBountyBps);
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
}
