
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

/// @title Ghoulswap FeeController
/// @notice Collects fees and manages Treasury and Rewards allocations.
contract FeeController is Ownable, ReentrancyGuard, Pausable, IFeeController {
    using SafeERC20 for IERC20;

    uint256 public constant REWARDS_BPS = 2_000;
    uint256 public constant BPS_DENOMINATOR = 10_000;

    mapping(address => bool) public authorizedCollectors;

    mapping(address => uint256) public totalCollected;
    mapping(address => uint256) public treasuryAccrued;
    mapping(address => uint256) public rewardsAccrued;

    address public treasuryRecipient;
    address public rewardsRecipient;

    event CollectorUpdated(address indexed collector, bool authorized);

    event RecipientsUpdated(
        address indexed treasury,
        address indexed rewards
    );

    event FeeCollected(
        address indexed collector,
        address indexed token,
        uint256 amount,
        uint256 treasuryShare,
        uint256 rewardsShare
    );

    event TreasuryWithdrawn(
        address indexed token,
        address indexed recipient,
        uint256 amount
    );

    event RewardsWithdrawn(
        address indexed token,
        address indexed recipient,
        uint256 amount
    );

    constructor(address initialOwner) Ownable(initialOwner) {
        require(initialOwner != address(0), "Invalid owner");
    }

    event TokenAssociated(
    address indexed token,
    int64 responseCode
);

function associateToken(
    address token
) external onlyOwner returns (int64) {
    require(token != address(0), "Invalid token");

    int64 responseCode =
    IHRC719Association(token).associate();

    emit TokenAssociated(token, responseCode);

    return responseCode;
}

    // Emergency controls

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    // Collector management

    function setCollector(
        address collector,
        bool authorized
    ) external onlyOwner {
        require(collector != address(0), "Invalid collector");

        authorizedCollectors[collector] = authorized;

        emit CollectorUpdated(collector, authorized);
    }

    // Recipient management

    function setRecipients(
        address treasury,
        address rewards
    ) external onlyOwner {
        require(treasury != address(0), "Invalid treasury");
        require(rewards != address(0), "Invalid rewards");

        treasuryRecipient = treasury;
        rewardsRecipient = rewards;

        emit RecipientsUpdated(treasury, rewards);
    }

    // Fee collection

    function collectFee(
        address token,
        uint256 amount
    )
        external
        override
        nonReentrant
        whenNotPaused
        returns (uint256 treasuryShare, uint256 rewardsShare)
    {
        require(authorizedCollectors[msg.sender], "Not authorized");
        require(token != address(0), "Invalid token");
        require(amount > 0, "Amount is zero");

        IERC20 feeToken = IERC20(token);

        uint256 balanceBefore = feeToken.balanceOf(address(this));

        feeToken.safeTransferFrom(msg.sender, address(this), amount);

        uint256 balanceAfter = feeToken.balanceOf(address(this));

        require(
            balanceAfter >= balanceBefore &&
            balanceAfter - balanceBefore == amount,
            "Unexpected received amount"
        );

        rewardsShare = Math.mulDiv(
            amount,
            REWARDS_BPS,
            BPS_DENOMINATOR
        );

        treasuryShare = amount - rewardsShare;

        totalCollected[token] += amount;
        treasuryAccrued[token] += treasuryShare;
        rewardsAccrued[token] += rewardsShare;

        emit FeeCollected(
            msg.sender,
            token,
            amount,
            treasuryShare,
            rewardsShare
        );
    }

    // Treasury withdrawals remain available while paused.

    function withdrawTreasury(
        address token,
        uint256 amount
    ) external onlyOwner nonReentrant {
        require(treasuryRecipient != address(0), "Treasury not configured");
        require(token != address(0), "Invalid token");
        require(amount > 0, "Amount is zero");
        require(amount <= treasuryAccrued[token], "Insufficient treasury");

        treasuryAccrued[token] -= amount;

        IERC20(token).safeTransfer(treasuryRecipient, amount);

        emit TreasuryWithdrawn(token, treasuryRecipient, amount);
    }

    // Rewards withdrawals remain available while paused.

    function withdrawRewards(
        address token,
        uint256 amount
    ) external onlyOwner nonReentrant {
        require(rewardsRecipient != address(0), "Rewards not configured");
        require(token != address(0), "Invalid token");
        require(amount > 0, "Amount is zero");
        require(amount <= rewardsAccrued[token], "Insufficient rewards");

        rewardsAccrued[token] -= amount;

        IERC20(token).safeTransfer(rewardsRecipient, amount);

        emit RewardsWithdrawn(token, rewardsRecipient, amount);
    }
}
