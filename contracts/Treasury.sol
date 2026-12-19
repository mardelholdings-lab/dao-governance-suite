// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IERC20Minimal {
    function transfer(address to, uint256 amount) external returns (bool);
}

/// @title Treasury — funds releasable only through governance execution
/// @notice Owned by the Timelock. Nobody — not the deployer, not the
///         Governor contract directly — can move funds out except the
///         Timelock executing a proposal that passed a vote and waited out
///         the delay. Anyone can fund it.
/// @dev Educational model. NOT audited. Do not use with real funds.
contract Treasury {
    address public owner; // the Timelock

    event Released(address indexed to, uint256 amount);
    event TokenReleased(address indexed token, address indexed to, uint256 amount);
    event Funded(address indexed from, uint256 amount);

    modifier onlyOwner() {
        require(msg.sender == owner, "Treasury: not timelock");
        _;
    }

    constructor(address _timelock) {
        require(_timelock != address(0), "Treasury: zero timelock");
        owner = _timelock;
    }

    /// Release ETH to a recipient. Only callable by the Timelock, i.e. only
    /// as the executed payload of a passed proposal.
    function release(address payable to, uint256 amount) external onlyOwner {
        require(to != address(0), "Treasury: zero recipient");
        require(address(this).balance >= amount, "Treasury: insufficient ETH");
        (bool success, ) = to.call{value: amount}("");
        require(success, "Treasury: ETH transfer failed");
        emit Released(to, amount);
    }

    /// Release an ERC-20 held by the Treasury. Timelock only.
    function releaseToken(address token, address to, uint256 amount) external onlyOwner {
        require(to != address(0), "Treasury: zero recipient");
        require(IERC20Minimal(token).transfer(to, amount), "Treasury: token transfer failed");
        emit TokenReleased(token, to, amount);
    }

    receive() external payable {
        emit Funded(msg.sender, msg.value);
    }
}
