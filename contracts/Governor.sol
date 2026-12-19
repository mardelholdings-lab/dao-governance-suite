// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IGovToken {
    function getVotes(address account) external view returns (uint256);
    function getPastVotes(address account, uint256 blockNumber) external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

interface ITimelock {
    function minDelay() external view returns (uint256);
    function queue(address target, uint256 value, bytes calldata data, bytes32 salt, uint256 delay) external returns (bytes32);
    function execute(address target, uint256 value, bytes calldata data, bytes32 salt) external payable;
    function cancel(bytes32 id) external;
    function hashOperation(address target, uint256 value, bytes calldata data, bytes32 salt) external pure returns (bytes32);
}

/// @title Governor — proposal lifecycle over a checkpointed governance token
/// @notice Lifecycle: propose -> (voting delay) -> Active voting ->
///         Succeeded / Defeated -> Queued in the Timelock -> Executed after
///         the timelock delay. Voting weight is read from the token's
///         checkpoints AT the proposal snapshot block, so tokens bought or
///         delegated after a proposal exists cannot vote on it.
/// @dev Educational model inspired by OpenZeppelin Governor. One action
///      (target, value, data) per proposal. Quorum is snapshotted from total
///      supply at proposal creation. NOT audited. Do not use with real funds.
contract Governor {
    enum ProposalState { Pending, Active, Canceled, Defeated, Succeeded, Queued, Executed }
    enum VoteType { Against, For, Abstain }

    struct Proposal {
        address proposer;
        address target;
        uint256 value;
        bytes data;
        string description;
        uint256 snapshot; // first block at which votes can be cast (weight read here)
        uint256 deadline; // last block at which votes can be cast
        uint256 quorumVotes; // votes (For + Abstain) required, fixed at creation
        uint256 againstVotes;
        uint256 forVotes;
        uint256 abstainVotes;
        uint256 eta; // timelock execution time, 0 until queued
        bool canceled;
        bool executed;
    }

    IGovToken public immutable token;
    ITimelock public immutable timelock;

    uint256 public immutable votingDelay; // blocks between propose and snapshot
    uint256 public immutable votingPeriod; // blocks the vote stays open
    uint256 public immutable quorumPercent; // % of total supply (For + Abstain)
    uint256 public immutable proposalThreshold; // votes needed to propose

    uint256 public proposalCount;
    mapping(uint256 => Proposal) public proposals;
    mapping(uint256 => mapping(address => bool)) public hasVoted;

    event ProposalCreated(
        uint256 indexed id, address indexed proposer, address target, uint256 value,
        string description, uint256 snapshot, uint256 deadline
    );
    event VoteCast(address indexed voter, uint256 indexed proposalId, uint8 support, uint256 weight);
    event ProposalQueued(uint256 indexed id, uint256 eta);
    event ProposalExecuted(uint256 indexed id);
    event ProposalCanceled(uint256 indexed id);

    constructor(
        address _token,
        address _timelock,
        uint256 _votingDelay,
        uint256 _votingPeriod,
        uint256 _quorumPercent,
        uint256 _proposalThreshold
    ) {
        require(_votingPeriod > 0, "Governor: empty voting period");
        require(_quorumPercent <= 100, "Governor: quorum > 100%");
        token = IGovToken(_token);
        timelock = ITimelock(_timelock);
        votingDelay = _votingDelay;
        votingPeriod = _votingPeriod;
        quorumPercent = _quorumPercent;
        proposalThreshold = _proposalThreshold;
    }

    /// Create a proposal carrying one call (target, value, data) to be
    /// executed by the Timelock if the vote succeeds.
    function propose(address target, uint256 value, bytes calldata data, string calldata description)
        external
        returns (uint256 id)
    {
        if (proposalThreshold > 0) {
            require(block.number > 0, "Governor: too early");
            require(
                token.getPastVotes(msg.sender, block.number - 1) >= proposalThreshold,
                "Governor: proposer below threshold"
            );
        }
        id = ++proposalCount;
        Proposal storage p = proposals[id];
        p.proposer = msg.sender;
        p.target = target;
        p.value = value;
        p.data = data;
        p.description = description;
        p.snapshot = block.number + votingDelay;
        p.deadline = p.snapshot + votingPeriod;
        p.quorumVotes = (token.totalSupply() * quorumPercent) / 100;
        emit ProposalCreated(id, msg.sender, target, value, description, p.snapshot, p.deadline);
    }

    function state(uint256 id) public view returns (ProposalState) {
        Proposal storage p = proposals[id];
        require(p.proposer != address(0), "Governor: unknown proposal");
        if (p.executed) return ProposalState.Executed;
        if (p.canceled) return ProposalState.Canceled;
        if (p.eta != 0) return ProposalState.Queued;
        if (block.number <= p.snapshot) return ProposalState.Pending;
        if (block.number <= p.deadline) return ProposalState.Active;
        bool quorumReached = (p.forVotes + p.abstainVotes) >= p.quorumVotes;
        if (quorumReached && p.forVotes > p.againstVotes) return ProposalState.Succeeded;
        return ProposalState.Defeated;
    }

    /// Cast a vote. support: 0 = Against, 1 = For, 2 = Abstain.
    /// Weight is the voter's checkpointed votes at the snapshot block.
    function castVote(uint256 id, uint8 support) external returns (uint256 weight) {
        require(state(id) == ProposalState.Active, "Governor: voting not active");
        require(!hasVoted[id][msg.sender], "Governor: already voted");
        require(support <= uint8(VoteType.Abstain), "Governor: bad support value");
        Proposal storage p = proposals[id];
        weight = token.getPastVotes(msg.sender, p.snapshot);
        require(weight > 0, "Governor: no voting power at snapshot");
        hasVoted[id][msg.sender] = true;
        if (support == uint8(VoteType.For)) p.forVotes += weight;
        else if (support == uint8(VoteType.Against)) p.againstVotes += weight;
        else p.abstainVotes += weight;
        emit VoteCast(msg.sender, id, support, weight);
    }

    /// Move a succeeded proposal into the Timelock.
    function queue(uint256 id) external {
        require(state(id) == ProposalState.Succeeded, "Governor: not succeeded");
        Proposal storage p = proposals[id];
        uint256 delay = timelock.minDelay();
        bytes32 opId = timelock.queue(p.target, p.value, p.data, bytes32(id), delay);
        p.eta = block.timestamp + delay;
        emit ProposalQueued(id, p.eta);
        // opId is deterministic from (target, value, data, id); kept for clarity.
        opId;
    }

    /// Execute a queued proposal once the timelock delay has elapsed.
    /// The Timelock performs the actual call (it is the msg.sender targets see).
    function execute(uint256 id) external payable {
        require(state(id) == ProposalState.Queued, "Governor: not queued");
        Proposal storage p = proposals[id];
        p.executed = true; // effects before interaction; Timelock also deletes its entry first
        timelock.execute{value: p.value}(p.target, p.value, p.data, bytes32(id));
        emit ProposalExecuted(id);
    }

    /// The proposer can cancel their own proposal any time before execution.
    /// If it was already queued, the timelock operation is cancelled too.
    function cancel(uint256 id) external {
        Proposal storage p = proposals[id];
        require(p.proposer == msg.sender, "Governor: not proposer");
        ProposalState st = state(id);
        require(st != ProposalState.Executed && st != ProposalState.Canceled, "Governor: cannot cancel");
        p.canceled = true;
        if (p.eta != 0) {
            bytes32 opId = timelock.hashOperation(p.target, p.value, p.data, bytes32(id));
            timelock.cancel(opId);
            p.eta = 0;
        }
        emit ProposalCanceled(id);
    }

    function getProposal(uint256 id)
        external
        view
        returns (
            address proposer, address target, uint256 value, string memory description,
            uint256 snapshot, uint256 deadline, uint256 quorumVotes,
            uint256 againstVotes, uint256 forVotes, uint256 abstainVotes, uint256 eta
        )
    {
        Proposal storage p = proposals[id];
        return (
            p.proposer, p.target, p.value, p.description, p.snapshot, p.deadline,
            p.quorumVotes, p.againstVotes, p.forVotes, p.abstainVotes, p.eta
        );
    }
}
