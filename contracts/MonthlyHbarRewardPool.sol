// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

contract MonthlyHbarRewardPool {
    address public owner;
    address public distributor;

    // epochId (e.g. 202612) => user => paid status
    mapping(uint256 => mapping(address => bool)) public epochUserPaid;
    // epochId => total tinybars distributed
    mapping(uint256 => uint256) public epochTotalDistributed;

    event PoolFunded(address indexed sender, uint256 amount);
    event RewardDistributed(uint256 indexed epochId, address indexed user, uint256 amount);
    event EpochBatchCompleted(uint256 indexed epochId, uint256 recipientCount, uint256 totalAmount);

    modifier onlyOwner() {
        require(msg.sender == owner, "Not owner");
        _;
    }

    modifier onlyDistributor() {
        require(msg.sender == distributor || msg.sender == owner, "Not authorized");
        _;
    }

    constructor(address _distributor) {
        owner = msg.sender;
        distributor = _distributor;
    }

    receive() external payable {
        emit PoolFunded(msg.sender, msg.value);
    }

    function fundPool() external payable {
        require(msg.value > 0, "Zero amount");
        emit PoolFunded(msg.sender, msg.value);
    }

    function distributeBatch(
        uint256 epochId,
        address payable[] calldata recipients,
        uint256[] calldata amounts
    ) external onlyDistributor {
        require(recipients.length == amounts.length, "Length mismatch");
        require(recipients.length > 0, "Empty batch");

        uint256 batchTotal = 0;
        for (uint256 i = 0; i < recipients.length; i++) {
            address payable user = recipients[i];
            uint256 amt = amounts[i];

            require(user != address(0), "Invalid recipient");
            require(amt > 0, "Zero reward");
            require(!epochUserPaid[epochId][user], "Already paid");

            epochUserPaid[epochId][user] = true;
            batchTotal += amt;

            (bool sent, ) = user.call{value: amt}("");
            require(sent, "HBAR transfer failed");

            emit RewardDistributed(epochId, user, amt);
        }

        epochTotalDistributed[epochId] += batchTotal;
        emit EpochBatchCompleted(epochId, recipients.length, batchTotal);
    }

    function getPoolBalance() external view returns (uint256) {
        return address(this).balance;
    }
}