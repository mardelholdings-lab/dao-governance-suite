# DAO Governance Suite — Checkpointed Voting, Governor, Timelock, Treasury

A complete, self-contained DAO governance stack in Solidity ^0.8.20, modeled
on the OpenZeppelin Governor pattern but written from scratch with **no
external imports**: a voting token with delegation and block checkpoints, a
Governor that runs the full proposal lifecycle, a Timelock that delays
execution, and a Treasury that only governance can spend from.

**This is a teaching model, NOT audited production code.** See
[Limitations](#limitations) before even thinking about real funds.

## Contracts

| Contract | What it does |
|---|---|
| `contracts/GovToken.sol` | ERC-20 governance token. Holding is not voting: power must be **delegated** (self-delegation counts). Every power change is written to per-account **checkpoints** keyed by block number; `getVotes` reads the latest, `getPastVotes(account, block)` binary-searches history. Transfers, mints, and burns all move delegated power automatically. |
| `contracts/Governor.sol` | Proposal lifecycle: `propose` → Pending → Active → Succeeded / Defeated → Queued → Executed (plus Canceled). Vote weight is read from the token's checkpoints **at the proposal snapshot block**. Quorum (% of total supply, For + Abstain) is snapshotted at creation. A proposer threshold gates who can propose. |
| `contracts/Timelock.sol` | Execution authority. Only the Governor can queue/execute; an operation runs no earlier than `minDelay` after queueing. A guardian can cancel queued operations. One-time `setGovernor` wiring by the deployer. |
| `contracts/Treasury.sol` | Sample governed target. Holds ETH and ERC-20s; `release` / `releaseToken` are callable **only by the Timelock** — i.e. only as the payload of a passed, delayed proposal. Anyone can fund it. |

## How a proposal flows

1. **Delegate first.** Token holders delegate to themselves (or a
   representative). Undelegated balances have **0 votes**.
2. **Propose.** A holder with at least `proposalThreshold` votes at the
   previous block creates a proposal carrying one call `(target, value,
   data)`. The snapshot block (`block.number + votingDelay`) and deadline
   (`snapshot + votingPeriod`) are fixed, and quorum is computed from total
   supply at that moment.
3. **Vote.** During the Active window, each account votes once —
   For / Against / Abstain — with weight equal to its checkpointed votes at
   the snapshot block. Tokens acquired or delegated after the snapshot do
   not count for this proposal.
4. **Resolve.** After the deadline: Succeeded iff
   `For + Abstain >= quorum` **and** `For > Against`; otherwise Defeated.
5. **Queue & wait.** A succeeded proposal is queued in the Timelock. The
   `minDelay` is the community's review/exit window. The guardian can
   cancel during it.
6. **Execute.** After the delay, anyone can trigger `Governor.execute`;
   the Timelock performs the call, so targets (like the Treasury) see the
   Timelock as `msg.sender`.

Worked example from the test suite: 1,000,000-token supply, quorum 10%.
Alice (600k, self-delegated) proposes paying 3 ETH out of a 10 ETH Treasury
to Carol; Bob votes 130k Against, Dave 30k Abstain. The proposal succeeds
(630k ≥ 100k quorum, 600k For > 130k Against), queues, refuses to execute
one second early, and after the 100-second delay executes — Carol's balance
increases by exactly 3 ETH and the Treasury drops to 7 ETH.

## Run the tests

```bash
npm install
npm test
```

Compiles with solc 0.8.20 (optimizer on) and runs against a local Ganache
chain (ethers v6). **46/46 checks pass** — see `TEST-REPORT.md`.

Covered: undelegated balances carrying 0 votes; delegation and
re-delegation moving power; transfers moving delegated power; historical
`getPastVotes` reads and the current-block revert; the full happy path
(Pending → Active → Succeeded → Queued → Executed) with exact ETH amounts;
double-voting, early-voting, and late-voting reverts; execution before
queueing and before the timelock delay reverting; below-quorum defeat;
majority-Against defeat with quorum reached via Abstain; the proposer
threshold; proposer cancel and non-proposer cancel reverting; direct calls
to `Timelock.queue` and `Treasury.release` reverting; and a guardian cancel
that makes a queued proposal unexecutable with no funds leaked.

## Parameters used in the tests

| Parameter | Value |
|---|---|
| Total supply | 1,000,000 MGOV |
| Voting delay | 1 block |
| Voting period | 10 blocks |
| Quorum | 10% of supply (For + Abstain) |
| Proposal threshold | 1,000 votes |
| Timelock min delay | 100 seconds |

## Limitations

- **Not audited.** Educational model only — no independent security review,
  no fuzzing or formal verification.
- **One action per proposal.** Production governors (e.g. OpenZeppelin)
  support batches of calls per proposal; this model carries a single
  `(target, value, data)`.
- **Quorum is snapshotted from `totalSupply` at proposal creation**, not
  from checkpointed supply at the snapshot block. Simpler, but a large
  mint between creation and snapshot would not move the quorum.
- **Cancel is proposer-only** (plus the timelock guardian). OpenZeppelin's
  rule — anyone may cancel if the proposer falls below threshold — is not
  implemented.
- **The Governor does not relay ETH value well by design here**: proposals
  in the tests carry `value = 0` and spend from the Treasury's own balance.
  An ETH-carrying proposal would need the Governor/Timelock funded.
- **Token is a plain checkpointed ERC-20** — no permit (EIP-2612), no
  delegation by signature (EIP-712), no supply checkpoints.
- `Timelock.setGovernor` is a one-time deployer action; a production
  deployment should hand admin to the Timelock itself / a multisig and
  renounce deployer control after wiring.

## Status

- [x] Written, self-contained (no external imports)
- [x] Compiles clean, solc 0.8.20
- [x] Tested Dec 19, 2026 — 46/46 pass
- [x] Published to GitHub Dec 19, 2026
- [ ] Testnet deployment — owner's wallet step
