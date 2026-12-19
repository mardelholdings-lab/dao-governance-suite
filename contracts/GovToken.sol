// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title GovToken — ERC-20 governance token with delegation and vote checkpoints
/// @notice Self-contained educational model in the style of OpenZeppelin's
///         ERC20Votes: holding tokens is NOT the same as having votes. A holder
///         must delegate (to themselves or someone else) before their balance
///         counts, and every change of voting power is checkpointed by block
///         number so a Governor can read historical voting power at a
///         proposal's snapshot block.
/// @dev NOT audited. Do not use with real funds.
contract GovToken {
    string public name;
    string public symbol;
    uint8 public constant decimals = 18;
    uint256 public totalSupply;
    address public owner;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    // --- Voting power -------------------------------------------------------
    struct Checkpoint {
        uint256 fromBlock;
        uint256 votes;
    }

    /// Who each account's voting power is assigned to (address(0) = nobody).
    mapping(address => address) public delegates;
    /// Voting-power history per delegate account, keyed by block number.
    mapping(address => Checkpoint[]) private _checkpoints;

    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Approval(address indexed owner, address indexed spender, uint256 amount);
    event DelegateChanged(address indexed delegator, address indexed fromDelegate, address indexed toDelegate);
    event DelegateVotesChanged(address indexed delegate, uint256 previousVotes, uint256 newVotes);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    modifier onlyOwner() {
        require(msg.sender == owner, "GovToken: not owner");
        _;
    }

    constructor(string memory _name, string memory _symbol, uint256 initialSupply, address recipient) {
        name = _name;
        symbol = _symbol;
        owner = msg.sender;
        _mint(recipient, initialSupply);
    }

    // --- ERC-20 -------------------------------------------------------------
    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        require(allowed >= amount, "GovToken: allowance too low");
        if (allowed != type(uint256).max) allowance[from][msg.sender] = allowed - amount;
        _transfer(from, to, amount);
        return true;
    }

    /// Owner-only mint (kept for test setups / controlled issuance demos).
    function mint(address to, uint256 amount) external onlyOwner {
        _mint(to, amount);
    }

    function burn(uint256 amount) external {
        require(balanceOf[msg.sender] >= amount, "GovToken: balance too low");
        balanceOf[msg.sender] -= amount;
        totalSupply -= amount;
        emit Transfer(msg.sender, address(0), amount);
        _moveVotingPower(delegates[msg.sender], address(0), amount);
    }

    function _transfer(address from, address to, uint256 amount) internal {
        require(to != address(0), "GovToken: transfer to zero");
        require(balanceOf[from] >= amount, "GovToken: balance too low");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
        _moveVotingPower(delegates[from], delegates[to], amount);
    }

    function _mint(address to, uint256 amount) internal {
        require(to != address(0), "GovToken: mint to zero");
        balanceOf[to] += amount;
        totalSupply += amount;
        emit Transfer(address(0), to, amount);
        _moveVotingPower(address(0), delegates[to], amount);
    }

    // --- Delegation ---------------------------------------------------------
    /// Assign your voting power to `delegatee` (use your own address to
    /// self-delegate; address(0) undelegates). Tokens do not move.
    function delegate(address delegatee) external {
        address current = delegates[msg.sender];
        delegates[msg.sender] = delegatee;
        emit DelegateChanged(msg.sender, current, delegatee);
        _moveVotingPower(current, delegatee, balanceOf[msg.sender]);
    }

    /// Current voting power of an account (its latest checkpoint).
    function getVotes(address account) external view returns (uint256) {
        Checkpoint[] storage ckpts = _checkpoints[account];
        return ckpts.length == 0 ? 0 : ckpts[ckpts.length - 1].votes;
    }

    /// Voting power of an account at a past block. Reverts for the current
    /// block — history is only final once the block closes.
    function getPastVotes(address account, uint256 blockNumber) external view returns (uint256) {
        require(blockNumber < block.number, "GovToken: block not yet mined");
        Checkpoint[] storage ckpts = _checkpoints[account];
        if (ckpts.length == 0) return 0;
        if (ckpts[ckpts.length - 1].fromBlock <= blockNumber) {
            return ckpts[ckpts.length - 1].votes;
        }
        if (ckpts[0].fromBlock > blockNumber) return 0;
        // Binary search for the last checkpoint at or before blockNumber.
        uint256 low = 0;
        uint256 high = ckpts.length - 1;
        while (low < high) {
            uint256 mid = (low + high + 1) / 2;
            if (ckpts[mid].fromBlock <= blockNumber) low = mid;
            else high = mid - 1;
        }
        return ckpts[low].votes;
    }

    function numCheckpoints(address account) external view returns (uint256) {
        return _checkpoints[account].length;
    }

    function getCheckpoint(address account, uint256 i) external view returns (uint256 fromBlock, uint256 votes) {
        Checkpoint storage c = _checkpoints[account][i];
        return (c.fromBlock, c.votes);
    }

    function _moveVotingPower(address from, address to, uint256 amount) internal {
        if (from == to || amount == 0) return;
        if (from != address(0)) {
            uint256 oldVotes = _latestVotes(from);
            _writeCheckpoint(from, oldVotes - amount);
            emit DelegateVotesChanged(from, oldVotes, oldVotes - amount);
        }
        if (to != address(0)) {
            uint256 oldVotes = _latestVotes(to);
            _writeCheckpoint(to, oldVotes + amount);
            emit DelegateVotesChanged(to, oldVotes, oldVotes + amount);
        }
    }

    function _latestVotes(address account) internal view returns (uint256) {
        Checkpoint[] storage ckpts = _checkpoints[account];
        return ckpts.length == 0 ? 0 : ckpts[ckpts.length - 1].votes;
    }

    function _writeCheckpoint(address account, uint256 newVotes) internal {
        Checkpoint[] storage ckpts = _checkpoints[account];
        if (ckpts.length > 0 && ckpts[ckpts.length - 1].fromBlock == block.number) {
            ckpts[ckpts.length - 1].votes = newVotes;
        } else {
            ckpts.push(Checkpoint({fromBlock: block.number, votes: newVotes}));
        }
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "GovToken: zero owner");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }
}
