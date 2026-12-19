// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title Timelock — delayed execution authority for the DAO
/// @notice The Governor can queue an operation; it becomes executable only
///         after `minDelay` seconds have passed. The delay is the community's
///         window to review (and, if needed, exit) before a passed proposal
///         touches any funds. The Timelock — not any human — is meant to own
///         the Treasury.
/// @dev Educational model inspired by OpenZeppelin's TimelockController.
///      NOT audited. Do not use with real funds.
contract Timelock {
    uint256 public immutable minDelay;
    /// Set once by the admin (deployer) right after the Governor is deployed.
    address public governor;
    address public admin;
    /// Optional guardian that may cancel queued operations (e.g. a security
    /// council multisig). address(0) = no guardian.
    address public guardian;

    /// operation id => timestamp when it becomes executable (0 = not queued)
    mapping(bytes32 => uint256) private _timestamps;

    event CallQueued(bytes32 indexed id, address indexed target, uint256 value, bytes data, uint256 eta);
    event CallExecuted(bytes32 indexed id, address indexed target, uint256 value, bytes data);
    event CallCancelled(bytes32 indexed id);
    event GovernorSet(address indexed governor);

    modifier onlyGovernor() {
        require(msg.sender == governor, "Timelock: not governor");
        _;
    }

    constructor(uint256 _minDelay, address _guardian) {
        minDelay = _minDelay;
        admin = msg.sender;
        guardian = _guardian;
    }

    /// One-time wiring: the deployer points the Timelock at its Governor,
    /// then should renounce/transfer admin. After that only the Governor
    /// can queue or execute.
    function setGovernor(address _governor) external {
        require(msg.sender == admin, "Timelock: not admin");
        require(governor == address(0), "Timelock: governor already set");
        require(_governor != address(0), "Timelock: zero governor");
        governor = _governor;
        emit GovernorSet(_governor);
    }

    function hashOperation(address target, uint256 value, bytes calldata data, bytes32 salt)
        public
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(target, value, data, salt));
    }

    function getTimestamp(bytes32 id) external view returns (uint256) {
        return _timestamps[id];
    }

    function isQueued(bytes32 id) external view returns (bool) {
        return _timestamps[id] > 0;
    }

    function isReady(bytes32 id) external view returns (bool) {
        uint256 ts = _timestamps[id];
        return ts > 0 && ts <= block.timestamp;
    }

    /// Queue an operation. `delay` must be at least minDelay.
    function queue(address target, uint256 value, bytes calldata data, bytes32 salt, uint256 delay)
        external
        onlyGovernor
        returns (bytes32 id)
    {
        require(delay >= minDelay, "Timelock: delay below minimum");
        id = hashOperation(target, value, data, salt);
        require(_timestamps[id] == 0, "Timelock: already queued");
        uint256 eta = block.timestamp + delay;
        _timestamps[id] = eta;
        emit CallQueued(id, target, value, data, eta);
    }

    /// Execute a queued operation whose delay has elapsed. The call is made
    /// from this contract, so targets see the Timelock as msg.sender.
    function execute(address target, uint256 value, bytes calldata data, bytes32 salt) external payable onlyGovernor {
        bytes32 id = hashOperation(target, value, data, salt);
        uint256 eta = _timestamps[id];
        require(eta > 0, "Timelock: not queued");
        require(eta <= block.timestamp, "Timelock: too early");
        delete _timestamps[id];
        (bool success, bytes memory ret) = target.call{value: value}(data);
        if (!success) {
            // Bubble up the target's revert reason where possible.
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
        emit CallExecuted(id, target, value, data);
    }

    /// Cancel a queued operation — Governor or guardian only.
    function cancel(bytes32 id) external {
        require(msg.sender == governor || msg.sender == guardian, "Timelock: cannot cancel");
        require(_timestamps[id] > 0, "Timelock: not queued");
        delete _timestamps[id];
        emit CallCancelled(id);
    }

    receive() external payable {}
}
