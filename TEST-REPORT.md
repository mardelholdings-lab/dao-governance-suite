# Test Report — DAO Governance Suite

Run: Dec 19, 2026 · `npm install && npm test`
Toolchain: solc 0.8.20 (optimizer enabled, 200 runs), Ganache (local chain), ethers v6
**Result: 46 passed, 0 failed**

## Compiled
GovToken, Governor, Timelock, Treasury — clean, no errors.

## Setup (4/4)
- PASS total supply is 1,000,000
- PASS treasury funded with 10 ETH
- PASS timelock governor wired
- PASS treasury owner is the timelock

## GovToken — delegation & checkpoints (11/11)
- PASS undelegated alice balance gives 0 votes
- PASS undelegated deployer balance gives 0 votes
- PASS self-delegation gives alice 600,000 votes
- PASS carol delegating to bob gives bob 50,000 votes
- PASS carol keeps 0 votes of her own
- PASS transfer moves delegated power: bob drops to 30,000
- PASS dave received tokens but (undelegated) still 0 votes
- PASS getPastVotes at alice's delegation block = 600,000
- PASS getPastVotes for current block (reverts)
- PASS bob self-delegation stacks to 130,000 votes
- PASS dave self-delegation gives 30,000 votes

## Governor — happy path: pass, queue, wait, execute a Treasury payment (16/16)
- PASS proposal created by alice (above threshold)
- PASS state is Pending during voting delay
- PASS vote while Pending (reverts)
- PASS state is Active after voting delay
- PASS alice's For weight = 600,000 (snapshot)
- PASS quorum snapshotted at 100,000 (10% of supply)
- PASS double voting (reverts)
- PASS against = 130,000 / abstain = 30,000 tallied
- PASS vote after voting period ends (reverts)
- PASS state is Succeeded (quorum + majority For)
- PASS execute before queue (reverts)
- PASS state is Queued after queue()
- PASS execute before timelock delay elapses (reverts)
- PASS state is Executed
- PASS carol received exactly 3 ETH from the treasury
- PASS treasury balance down to 7 ETH

## Governor — below quorum defeats (2/2)
- PASS state is Defeated below quorum
- PASS queue a defeated proposal (reverts)

## Governor — majority Against defeats even with quorum (1/1)
- PASS state is Defeated (Against > For, quorum met)

## Governor — proposal threshold & cancel (4/4)
- PASS propose with 0 votes (below 1,000 threshold) (reverts)
- PASS cancel by non-proposer (reverts)
- PASS state is Canceled after proposer cancel
- PASS vote on a canceled proposal (reverts)

## Timelock & Treasury — direct access is locked down (3/3)
- PASS timelock.queue called directly by a user (reverts)
- PASS treasury.release called directly by deployer (reverts)
- PASS second setGovernor call (reverts)

## Timelock — guardian cancel blocks execution (5/5)
- PASS proposal Succeeded
- PASS operation is queued in the timelock
- PASS guardian cancel removes the operation
- PASS execute after guardian cancel (reverts)
- PASS treasury still holds 7 ETH (nothing leaked)

## Notes
- Test parameters: voting delay 1 block, voting period 10 blocks, quorum
  10% of a 1,000,000-token supply (For + Abstain), proposal threshold
  1,000 votes, timelock minimum delay 100 seconds.
- Voting weight is always read from GovToken checkpoints at each
  proposal's snapshot block; the tallies above assert the exact
  checkpointed amounts (600,000 / 130,000 / 30,000).
- Functional + access-control tests only. This is not an audit: no
  fuzzing, invariant testing, or formal verification was performed.
