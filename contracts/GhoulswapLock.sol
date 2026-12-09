// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";
import "@openzeppelin/contracts/utils/math/Math.sol";
import "./interfaces/IHRC719.sol";
import "./interfaces/IFeeController.sol";

/// @title GhoulswapLock
/// @notice Allows users to lock approved ERC20-compatible tokens.
contract GhoulswapLock is Ownable, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    uint256 public constant LOCK_FEE_BPS = 150;
    uint256 public constant BPS_DENOMINATOR = 10_000;

    uint256 public constant MIN_LOCK_DURATION = 1 days;
    uint256 public constant MAX_LOCK_DURATION = 730 days;

    IFeeController public immutable feeController;

    uint256 public nextLockId = 1;

    mapping(address => bool) public supportedTokens;

    struct LockPosition {
        address owner;
        address token;
        uint256 amount;
        uint256 fee;
        uint256 startTime;
        uint256 unlockTime;
        bool withdrawn;
    }

    mapping(uint256 => LockPosition) public locks;
    mapping(address => uint256[]) private userLockIds;

    event TokenSupportUpdated(address indexed token, bool supported);
    event LockingPaused(address indexed account);
    event LockingUnpaused(address indexed account);

    event TokensLocked(
        uint256 indexed lockId,
        address indexed user,
        address indexed token,
        uint256 amount,
        uint256 fee,
        uint256 unlockTime
    );

    event TokensWithdrawn(
        uint256 indexed lockId,
        address indexed user,
        address indexed token,
        uint256 amount
    );

    constructor(address feeControllerAddress) Ownable(msg.sender) {
        require(
            feeControllerAddress != address(0),
            "Invalid fee controller"
        );

        feeController = IFeeController(feeControllerAddress);
    }

    event TokenAssociated(
    address indexed token,
    int64 responseCode
);

function associateToken(address token) external returns (int64) {
    require(token != address(0), "Invalid token");

    int64 responseCode =
    IHRC719Association(token).associate();

    emit TokenAssociated(token, responseCode);

    return responseCode;
}

    /// @notice Owner approves or disables a token for new locks.
    function setSupportedToken(
        address token,
        bool supported
    ) external onlyOwner {
        require(token != address(0), "Invalid token");

        supportedTokens[token] = supported;

        emit TokenSupportUpdated(token, supported);
    }

    /// @notice Emergency stop for new locks.
    function pauseLocking() external onlyOwner {
        _pause();
        emit LockingPaused(msg.sender);
    }

    /// @notice Resume new locks.
    function unpauseLocking() external onlyOwner {
        _unpause();
        emit LockingUnpaused(msg.sender);
    }

    /// @notice Lock approved tokens for a selected duration.
    function lock(
        address token,
        uint256 amount,
        uint256 duration
    ) external nonReentrant whenNotPaused returns (uint256 lockId) {
        require(token != address(0), "Invalid token");
        require(supportedTokens[token], "Token not supported");
        require(amount > 0, "Amount is zero");

        require(
            duration >= MIN_LOCK_DURATION &&
            duration <= MAX_LOCK_DURATION,
            "Invalid duration"
        );

        IERC20 lockToken = IERC20(token);

        // Calculate 1.5% fee with overflow-safe rounding up.
        uint256 fee = Math.mulDiv(
            amount,
            LOCK_FEE_BPS,
            BPS_DENOMINATOR,
            Math.Rounding.Ceil
        );

        uint256 totalRequired = amount + fee;

        uint256 balanceBefore = lockToken.balanceOf(address(this));

        lockToken.safeTransferFrom(
            msg.sender,
            address(this),
            totalRequired
        );

        uint256 balanceAfter = lockToken.balanceOf(address(this));

        require(
            balanceAfter >= balanceBefore &&
            balanceAfter - balanceBefore == totalRequired,
            "Unexpected received amount"
        );

        // FeeController pulls the exact fee from this contract.
        lockToken.forceApprove(address(feeController), fee);

        feeController.collectFee(token, fee);

        lockToken.forceApprove(address(feeController), 0);

        lockId = nextLockId++;

        uint256 unlockTime = block.timestamp + duration;

        locks[lockId] = LockPosition({
            owner: msg.sender,
            token: token,
            amount: amount,
            fee: fee,
            startTime: block.timestamp,
            unlockTime: unlockTime,
            withdrawn: false
        });

        userLockIds[msg.sender].push(lockId);

        emit TokensLocked(
            lockId,
            msg.sender,
            token,
            amount,
            fee,
            unlockTime
        );
    }

    /// @notice Withdraw after expiry. Remains available while paused.
    function withdraw(uint256 lockId) external nonReentrant {
        LockPosition storage position = locks[lockId];

        require(position.owner == msg.sender, "Not lock owner");
        require(!position.withdrawn, "Already withdrawn");
        require(block.timestamp >= position.unlockTime, "Still locked");

        position.withdrawn = true;

        IERC20(position.token).safeTransfer(
            msg.sender,
            position.amount
        );

        emit TokensWithdrawn(
            lockId,
            msg.sender,
            position.token,
            position.amount
        );
    }

    function getUserLockIds(
        address user
    ) external view returns (uint256[] memory) {
        return userLockIds[user];
    }
}