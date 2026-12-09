// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IHederaTokenService {
    function associateToken(address account, address token) external returns (int64 responseCode);
}

/// @notice V2-style router interface (SaucerSwap V1)
interface IUniswapV2RouterLike {
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);
}

/// @notice V3-style single-hop router interface (SaucerSwap V2)
interface ISaucerSwapV2Router {
    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 deadline;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }

    function exactInputSingle(
        ExactInputSingleParams calldata params
    ) external payable returns (uint256 amountOut);
}

contract GhoulswapRouterV1 {
    address constant HTS_PRECOMPILE = address(0x167);
    int64 constant HTS_SUCCESS = 22;
    int64 constant TOKEN_ALREADY_ASSOCIATED = 194;

    uint256 public constant FEE_BPS = 30; // 0.30% interface fee on output token
    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint256 public constant TREASURY_SHARE_BPS = 8_000; // 80% of interface fee

    address public owner;
    address public treasuryWallet;
    address public rewardPool;

    // dexId: 1 = SaucerSwap V1, 2 = SaucerSwap V2, 3 = SilkSwap (optional later)
    mapping(uint8 => address) public dexRouters;
    mapping(uint8 => bool) public isV3StyleRouter;
    mapping(address => bool) public isAssociated;

    uint256 private unlocked = 1;

    event SwapExecuted(
        address indexed user,
        uint8 indexed dexId,
        address indexed tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 grossAmountOut,
        uint256 userAmountOut,
        uint256 treasuryFee,
        uint256 rewardFee,
        uint256 timestamp
    );

    event DexRouterUpdated(uint8 indexed dexId, address indexed router, bool isV3Style);
    event FeeReceiversUpdated(address indexed treasuryWallet, address indexed rewardPool);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    modifier onlyOwner() {
        require(msg.sender == owner, "Not owner");
        _;
    }

    modifier nonReentrant() {
        require(unlocked == 1, "Reentrancy");
        unlocked = 0;
        _;
        unlocked = 1;
    }

    constructor(
        address _treasuryWallet,
        address _rewardPool,
        address _saucerSwapV1Router,
        address _saucerSwapV2Router,
        address _silkSwapRouter
    ) {
        require(_treasuryWallet != address(0), "Invalid treasury");
        require(_rewardPool != address(0), "Invalid reward pool");

        owner = msg.sender;
        treasuryWallet = _treasuryWallet;
        rewardPool = _rewardPool;

        if (_saucerSwapV1Router != address(0)) {
            dexRouters[1] = _saucerSwapV1Router;
            isV3StyleRouter[1] = false;
            emit DexRouterUpdated(1, _saucerSwapV1Router, false);
        }

        if (_saucerSwapV2Router != address(0)) {
            dexRouters[2] = _saucerSwapV2Router;
            isV3StyleRouter[2] = true;
            emit DexRouterUpdated(2, _saucerSwapV2Router, true);
        }

        if (_silkSwapRouter != address(0)) {
            dexRouters[3] = _silkSwapRouter;
            isV3StyleRouter[3] = false;
            emit DexRouterUpdated(3, _silkSwapRouter, false);
        }
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "Zero address");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function setDexRouter(
        uint8 dexId,
        address router,
        bool _isV3Style
    ) external onlyOwner {
        require(router != address(0), "Zero router");
        dexRouters[dexId] = router;
        isV3StyleRouter[dexId] = _isV3Style;
        emit DexRouterUpdated(dexId, router, _isV3Style);
    }

    function setFeeReceivers(
        address _treasuryWallet,
        address _rewardPool
    ) external onlyOwner {
        require(_treasuryWallet != address(0), "Invalid treasury");
        require(_rewardPool != address(0), "Invalid reward pool");
        treasuryWallet = _treasuryWallet;
        rewardPool = _rewardPool;
        emit FeeReceiversUpdated(_treasuryWallet, _rewardPool);
    }

    function associateToken(address token) public {
        if (isAssociated[token]) return;
        int64 rc = IHederaTokenService(HTS_PRECOMPILE).associateToken(address(this), token);
        require(
            rc == HTS_SUCCESS || rc == TOKEN_ALREADY_ASSOCIATED,
            "HTS associate failed"
        );
        isAssociated[token] = true;
    }

    /// @notice Swap via V2-style router (SaucerSwap V1 -> dexId = 1)
    function swapV2(
        uint8 dexId,
        uint256 amountIn,
        uint256 minNetAmountOut,
        address[] calldata path,
        uint256 deadline
    ) external nonReentrant returns (uint256 userAmountOut) {
        address router = dexRouters[dexId];
        require(router != address(0) && !isV3StyleRouter[dexId], "Invalid V2 router");
        require(path.length >= 2, "Invalid path");
        require(amountIn > 0, "Zero amountIn");

        address tokenIn = path[0];
        address tokenOut = path[path.length - 1];

        associateToken(tokenIn);
        associateToken(tokenOut);

        require(IERC20(tokenIn).transferFrom(msg.sender, address(this), amountIn), "Pull tokenIn failed");
        require(IERC20(tokenIn).approve(router, amountIn), "Approve router failed");

        uint256 balanceBefore = IERC20(tokenOut).balanceOf(address(this));

        IUniswapV2RouterLike(router).swapExactTokensForTokens(
            amountIn,
            0,
            path,
            address(this),
            deadline
        );

        uint256 grossOut = IERC20(tokenOut).balanceOf(address(this)) - balanceBefore;
        require(grossOut > 0, "Zero output");

        userAmountOut = _settleOutputAndFees(
            dexId,
            tokenIn,
            tokenOut,
            amountIn,
            grossOut,
            minNetAmountOut
        );
    }

    /// @notice Swap via V3-style single-hop router (SaucerSwap V2 -> dexId = 2)
    function swapV3Single(
        uint8 dexId,
        address tokenIn,
        address tokenOut,
        uint24 poolFee,
        uint256 amountIn,
        uint256 minNetAmountOut,
        uint256 deadline
    ) external nonReentrant returns (uint256 userAmountOut) {
        address router = dexRouters[dexId];
        require(router != address(0) && isV3StyleRouter[dexId], "Invalid V3 router");
        require(amountIn > 0, "Zero amountIn");

        associateToken(tokenIn);
        associateToken(tokenOut);

        require(IERC20(tokenIn).transferFrom(msg.sender, address(this), amountIn), "Pull tokenIn failed");
        require(IERC20(tokenIn).approve(router, amountIn), "Approve router failed");

        uint256 balanceBefore = IERC20(tokenOut).balanceOf(address(this));

        ISaucerSwapV2Router(router).exactInputSingle(
            ISaucerSwapV2Router.ExactInputSingleParams({
                tokenIn: tokenIn,
                tokenOut: tokenOut,
                fee: poolFee,
                recipient: address(this),
                deadline: deadline,
                amountIn: amountIn,
                amountOutMinimum: 0,
                sqrtPriceLimitX96: 0
            })
        );

        uint256 grossOut = IERC20(tokenOut).balanceOf(address(this)) - balanceBefore;
        require(grossOut > 0, "Zero output");

        userAmountOut = _settleOutputAndFees(
            dexId,
            tokenIn,
            tokenOut,
            amountIn,
            grossOut,
            minNetAmountOut
        );
    }

    function _settleOutputAndFees(
        uint8 dexId,
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 grossOut,
        uint256 minNetAmountOut
    ) internal returns (uint256 userAmountOut) {
        uint256 totalFee = (grossOut * FEE_BPS + (BPS_DENOMINATOR - 1)) / BPS_DENOMINATOR;
        uint256 treasuryFee = (totalFee * TREASURY_SHARE_BPS) / BPS_DENOMINATOR;
        uint256 rewardFee = totalFee - treasuryFee;
        userAmountOut = grossOut - totalFee;

        require(userAmountOut >= minNetAmountOut, "Slippage: net output too low");

        if (treasuryFee > 0) {
            require(IERC20(tokenOut).transfer(treasuryWallet, treasuryFee), "Treasury fee transfer failed");
        }
        if (rewardFee > 0) {
            require(IERC20(tokenOut).transfer(rewardPool, rewardFee), "Reward fee transfer failed");
        }
        require(IERC20(tokenOut).transfer(msg.sender, userAmountOut), "User payout failed");

        emit SwapExecuted(
            msg.sender,
            dexId,
            tokenIn,
            tokenOut,
            amountIn,
            grossOut,
            userAmountOut,
            treasuryFee,
            rewardFee,
            block.timestamp
        );
    }
}