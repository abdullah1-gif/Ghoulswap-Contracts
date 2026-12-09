
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/math/Math.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";

interface IFeeControllerBurn {
    function collectFee(
        address token,
        uint256 amount
    ) external returns (uint256 treasuryShare, uint256 rewardsShare);
}

interface IHRC719Burn {
    function associate() external returns (int64 responseCode);
}

interface IHederaTokenServiceBurn {
    function burnToken(
        address token,
        int64 amount,
        int64[] memory serialNumbers
    ) external returns (
        int64 responseCode,
        int64 newTotalSupply
    );
}

contract GhoulswapBurn is Ownable, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    uint256 public constant BURN_FEE_BPS = 150;
    uint256 public constant BPS_DENOMINATOR = 10_000;

    int64 private constant HTS_SUCCESS = 22;

    address public immutable feeController;
    address public immutable treasury;

    address private constant HTS_PRECOMPILE =
        address(0x0000000000000000000000000000000000000167);

    mapping(address => bool) public supportedTokens;

    event TokenSupportUpdated(address indexed token, bool supported);
    event TokenAssociated(address indexed token, int64 responseCode);

    event TokensBurned(
        address indexed user,
        address indexed token,
        uint256 burnAmount,
        uint256 feeAmount,
        int64 newTotalSupply
    );

    constructor(
        address initialOwner,
        address feeControllerAddress,
        address treasuryAddress
    ) Ownable(initialOwner) {
        require(initialOwner != address(0), "Invalid owner");
        require(feeControllerAddress != address(0), "Invalid fee controller");
        require(treasuryAddress != address(0), "Invalid treasury");

        feeController = feeControllerAddress;
        treasury = treasuryAddress;
    }

    function setSupportedToken(
        address token,
        bool supported
    ) external onlyOwner {
        require(token != address(0), "Invalid token");

        supportedTokens[token] = supported;

        emit TokenSupportUpdated(token, supported);
    }

    function associateToken(
    address token
) external onlyOwner returns (int64 responseCode) {
    require(supportedTokens[token], "Token not supported");

    responseCode = IHRC719Burn(token).associate();

    require(
        responseCode == HTS_SUCCESS,
        "HTS association failed"
    );

    emit TokenAssociated(token, responseCode);
}

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    function calculateBurnFee(
        uint256 amount
    ) public pure returns (uint256) {
        return Math.mulDiv(
            amount,
            BURN_FEE_BPS,
            BPS_DENOMINATOR,
            Math.Rounding.Ceil
        );
    }

    function calculateAvailableBurn(
    address token,
    address user,
    uint256 requestedAmount
)
    public
    view
    returns (
        uint256 actualBurnAmount,
        uint256 feeAmount,
        uint256 totalRequired
    )
{
    IERC20 tokenContract = IERC20(token);

    uint256 balance = tokenContract.balanceOf(user);
    uint256 allowance = tokenContract.allowance(
        user,
        address(this)
    );

    uint256 available = balance < allowance
        ? balance
        : allowance;

    uint256 maxBurn = Math.mulDiv(
        available,
        BPS_DENOMINATOR,
        BPS_DENOMINATOR + BURN_FEE_BPS
    );

    uint256 maxFee = calculateBurnFee(maxBurn);

    // Account for rounding up the fee.
    if (maxBurn + maxFee > available) {
        maxBurn -= 1;
    }

    actualBurnAmount = requestedAmount < maxBurn
        ? requestedAmount
        : maxBurn;

    feeAmount = calculateBurnFee(actualBurnAmount);

    totalRequired = actualBurnAmount + feeAmount;
}

   function burn(
    address token,
    uint256 amount,
    uint256 minBurnAmount
)
    external
    nonReentrant
    whenNotPaused
    returns (int64 newTotalSupply)
{
    require(supportedTokens[token], "Token not supported");
    require(amount > 0, "Amount is zero");
    require(
        amount <= uint256(uint64(type(int64).max)),
        "Amount too large"
    );

    (
        uint256 actualBurnAmount,
        uint256 fee,
        uint256 totalRequired
    ) = calculateAvailableBurn(
        token,
        msg.sender,
        amount
    );

    require(
        actualBurnAmount >= minBurnAmount,
        "Below minimum burn amount"
    );

    require(actualBurnAmount > 0, "Insufficient balance");
    require(totalRequired > 0, "Invalid total");

    IERC20 tokenContract = IERC20(token);

    // Send actual burn amount to Treasury.
    tokenContract.safeTransferFrom(
        msg.sender,
        treasury,
        actualBurnAmount
    );

    // Collect the fee separately.
    if (fee > 0) {
        tokenContract.safeTransferFrom(
            msg.sender,
            address(this),
            fee
        );

        tokenContract.forceApprove(
            feeController,
            fee
        );

        IFeeControllerBurn(feeController).collectFee(
            token,
            fee
        );

        tokenContract.forceApprove(
            feeController,
            0
        );
    }

    int64[] memory serialNumbers = new int64[](0);

    (
        int64 responseCode,
        int64 supplyAfterBurn
    ) = IHederaTokenServiceBurn(HTS_PRECOMPILE).burnToken(
        token,
        int64(uint64(actualBurnAmount)),
        serialNumbers
    );

    require(
        responseCode == HTS_SUCCESS,
        "HTS burn failed"
    );

    require(
    supplyAfterBurn >= 0,
    "Invalid total supply"
    );

    newTotalSupply = supplyAfterBurn;

    emit TokensBurned(
        msg.sender,
        token,
        actualBurnAmount,
        fee,
        newTotalSupply
    );
}
}
