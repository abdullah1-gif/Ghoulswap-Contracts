// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

interface IFeeController {
    function collectFee(
        address token,
        uint256 amount
    ) external returns (uint256 treasuryShare, uint256 rewardsShare);
}
