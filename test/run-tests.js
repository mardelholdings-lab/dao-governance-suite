// DAO Governance Suite — executable test suite
// Compiles all four contracts with solc 0.8.20, deploys them to a local
// Ganache chain, and walks the full governance lifecycle: delegation and
// checkpoints, propose -> vote -> quorum -> timelock queue -> delayed
// execution of a Treasury payment, plus the defeat / access-control paths.
// Run: npm install && npm test
const fs = require("fs");
const path = require("path");
const solc = require("solc");
const ganache = require("ganache");
const { ethers } = require("ethers");

const ROOT = path.join(__dirname, "..");
let passed = 0, failed = 0;
function check(name, cond) {
  if (cond) { passed++; console.log("  PASS", name); }
  else { failed++; console.log("  FAIL", name); }
}
async function expectRevert(name, promise) {
  try { await promise; check(name + " (reverts)", false); }
  catch { check(name + " (reverts)", true); }
}

function compile() {
  const files = ["GovToken.sol", "Governor.sol", "Timelock.sol", "Treasury.sol"];
  const sources = {};
  for (const f of files) sources[f] = { content: fs.readFileSync(path.join(ROOT, "contracts", f), "utf8") };
  const input = { language: "Solidity", sources,
    settings: { optimizer: { enabled: true, runs: 200 },
      outputSelection: { "*": { "*": ["abi", "evm.bytecode"] } } } };
  const out = JSON.parse(solc.compile(JSON.stringify(input)));
  const errors = (out.errors || []).filter(e => e.severity === "error");
  if (errors.length) throw new Error(errors.map(e => e.formattedMessage).join("\n"));
  const artifacts = {};
  for (const f in out.contracts) for (const c in out.contracts[f])
    if (out.contracts[f][c].evm.bytecode.object) artifacts[c] = out.contracts[f][c];
  return artifacts;
}

// ProposalState enum order in Governor.sol
const ST = { Pending: 0n, Active: 1n, Canceled: 2n, Defeated: 3n, Succeeded: 4n, Queued: 5n, Executed: 6n };
const AGAINST = 0, FOR = 1, ABSTAIN = 2;

async function main() {
  const art = compile();
  console.log("Compiled:", Object.keys(art).join(", "));
  const server = ganache.server({ logging: { quiet: true } });
  await server.listen(0);
  const port = server.address().port;
  // cacheTimeout -1: ethers otherwise serves stale results against an
  // instant-mining local chain, which breaks balance assertions.
  const provider = new ethers.JsonRpcProvider(`http://127.0.0.1:${port}`, undefined, { cacheTimeout: -1 });
  const [deployer, alice, bob, carol, dave, guardian, erin] = await Promise.all(
    [0, 1, 2, 3, 4, 5, 6].map(i => provider.getSigner(i)));
  const addr = async s => s.getAddress();
  const ETH = n => ethers.parseEther(String(n));
  const TOK = n => ethers.parseEther(String(n)); // 18-dec token amounts
  const bal = async a => BigInt(await provider.send("eth_getBalance", [await a.getAddress(), "latest"]));
  const mine = async (n = 1) => { for (let i = 0; i < n; i++) await provider.send("evm_mine", []); };
  const increaseTime = async secs => { await provider.send("evm_increaseTime", [secs]); await provider.send("evm_mine", []); };

  async function deploy(name, signer, args = []) {
    const f = new ethers.ContractFactory(art[name].abi, art[name].evm.bytecode.object, signer);
    const c = await f.deploy(...args); await c.waitForDeployment(); return c;
  }

  // --- Setup ---------------------------------------------------------------
  const TOTAL = 1_000_000;
  const token = await deploy("GovToken", deployer, ["Mardel Governance", "MGOV", TOK(TOTAL), await addr(deployer)]);
  await (await token.transfer(await addr(alice), TOK(600_000))).wait();
  await (await token.transfer(await addr(bob), TOK(100_000))).wait();
  await (await token.transfer(await addr(carol), TOK(50_000))).wait();
  await (await token.transfer(await addr(dave), TOK(10_000))).wait();
  // deployer keeps 240,000

  const MIN_DELAY = 100; // seconds
  const timelock = await deploy("Timelock", deployer, [MIN_DELAY, await addr(guardian)]);
  // votingDelay 1 block, votingPeriod 10 blocks, quorum 10% of supply,
  // proposal threshold 1,000 votes
  const governor = await deploy("Governor", deployer,
    [await token.getAddress(), await timelock.getAddress(), 1, 10, 10, TOK(1_000)]);
  await (await timelock.setGovernor(await governor.getAddress())).wait();
  const treasury = await deploy("Treasury", deployer, [await timelock.getAddress()]);
  await (await deployer.sendTransaction({ to: await treasury.getAddress(), value: ETH(10) })).wait();

  console.log("\nSetup");
  check("total supply is 1,000,000", (await token.totalSupply()) === TOK(TOTAL));
  check("treasury funded with 10 ETH", (await bal(treasury)) === ETH(10));
  check("timelock governor wired", (await timelock.governor()) === (await governor.getAddress()));
  check("treasury owner is the timelock", (await treasury.owner()) === (await timelock.getAddress()));

  console.log("\nGovToken — delegation & checkpoints");
  check("undelegated alice balance gives 0 votes", (await token.getVotes(await addr(alice))) === 0n);
  check("undelegated deployer balance gives 0 votes", (await token.getVotes(await addr(deployer))) === 0n);
  await (await token.connect(alice).delegate(await addr(alice))).wait();
  check("self-delegation gives alice 600,000 votes", (await token.getVotes(await addr(alice))) === TOK(600_000));
  const aliceCkptBlock = await provider.getBlockNumber();
  await (await token.connect(carol).delegate(await addr(bob))).wait();
  check("carol delegating to bob gives bob 50,000 votes", (await token.getVotes(await addr(bob))) === TOK(50_000));
  check("carol keeps 0 votes of her own", (await token.getVotes(await addr(carol))) === 0n);
  await (await token.connect(carol).transfer(await addr(dave), TOK(20_000))).wait();
  check("transfer moves delegated power: bob drops to 30,000", (await token.getVotes(await addr(bob))) === TOK(30_000));
  check("dave received tokens but (undelegated) still 0 votes", (await token.getVotes(await addr(dave))) === 0n);
  await mine(1);
  check("getPastVotes at alice's delegation block = 600,000",
    (await token.getPastVotes(await addr(alice), aliceCkptBlock)) === TOK(600_000));
  await expectRevert("getPastVotes for current block",
    token.getPastVotes(await addr(alice), await provider.getBlockNumber()));
  // Final voting setup: bob self-delegates (30k from carol + own 100k = 130k),
  // dave self-delegates his 30k.
  await (await token.connect(bob).delegate(await addr(bob))).wait();
  check("bob self-delegation stacks to 130,000 votes", (await token.getVotes(await addr(bob))) === TOK(130_000));
  await (await token.connect(dave).delegate(await addr(dave))).wait();
  check("dave self-delegation gives 30,000 votes", (await token.getVotes(await addr(dave))) === TOK(30_000));

  const payData = (to, amt) => {
    const iface = new ethers.Interface(["function release(address to, uint256 amount)"]);
    return iface.encodeFunctionData("release", [to, amt]);
  };

  console.log("\nGovernor — happy path: pass, queue, wait, execute a Treasury payment");
  let p1;
  {
    const data = payData(await addr(carol), ETH(3));
    const tx = await governor.connect(alice).propose(await treasury.getAddress(), 0, data, "Pay carol 3 ETH");
    await tx.wait();
    p1 = await governor.proposalCount();
    check("proposal created by alice (above threshold)", p1 === 1n);
    check("state is Pending during voting delay", (await governor.state(p1)) === ST.Pending);
    await expectRevert("vote while Pending", governor.connect(alice).castVote(p1, FOR));
    await mine(2);
    check("state is Active after voting delay", (await governor.state(p1)) === ST.Active);
    const w = await governor.connect(alice).castVote(p1, FOR);
    await w.wait();
    const prop = await governor.getProposal(p1);
    check("alice's For weight = 600,000 (snapshot)", prop.forVotes === TOK(600_000));
    check("quorum snapshotted at 100,000 (10% of supply)", prop.quorumVotes === TOK(100_000));
    await expectRevert("double voting", governor.connect(alice).castVote(p1, FOR));
    await (await governor.connect(bob).castVote(p1, AGAINST)).wait();
    await (await governor.connect(dave).castVote(p1, ABSTAIN)).wait();
    const prop2 = await governor.getProposal(p1);
    check("against = 130,000 / abstain = 30,000 tallied",
      prop2.againstVotes === TOK(130_000) && prop2.abstainVotes === TOK(30_000));
    await mine(12);
    await expectRevert("vote after voting period ends", governor.connect(bob).castVote(p1, FOR));
    check("state is Succeeded (quorum + majority For)", (await governor.state(p1)) === ST.Succeeded);
    await expectRevert("execute before queue", governor.execute(p1));
    await (await governor.queue(p1)).wait();
    check("state is Queued after queue()", (await governor.state(p1)) === ST.Queued);
    await expectRevert("execute before timelock delay elapses", governor.execute(p1));
    const carolBefore = await bal(carol);
    await increaseTime(MIN_DELAY + 10);
    await (await governor.execute(p1)).wait();
    check("state is Executed", (await governor.state(p1)) === ST.Executed);
    check("carol received exactly 3 ETH from the treasury", (await bal(carol)) - carolBefore === ETH(3));
    check("treasury balance down to 7 ETH", (await bal(treasury)) === ETH(7));
  }

  console.log("\nGovernor — below quorum defeats");
  {
    const data = payData(await addr(dave), ETH(1));
    await (await governor.connect(dave).propose(await treasury.getAddress(), 0, data, "Pay dave 1 ETH")).wait();
    const id = await governor.proposalCount();
    await mine(2);
    await (await governor.connect(dave).castVote(id, FOR)).wait(); // only 30k of 100k quorum
    await mine(12);
    check("state is Defeated below quorum", (await governor.state(id)) === ST.Defeated);
    await expectRevert("queue a defeated proposal", governor.queue(id));
  }

  console.log("\nGovernor — majority Against defeats even with quorum");
  {
    const data = payData(await addr(dave), ETH(1));
    await (await governor.connect(dave).propose(await treasury.getAddress(), 0, data, "Pay dave 1 ETH (again)")).wait();
    const id = await governor.proposalCount();
    await mine(2);
    await (await governor.connect(alice).castVote(id, ABSTAIN)).wait(); // 600k abstain reaches quorum
    await (await governor.connect(bob).castVote(id, AGAINST)).wait(); // 130k against
    await (await governor.connect(dave).castVote(id, FOR)).wait(); // 30k for
    await mine(12);
    check("state is Defeated (Against > For, quorum met)", (await governor.state(id)) === ST.Defeated);
  }

  console.log("\nGovernor — proposal threshold & cancel");
  {
    const data = payData(await addr(erin), ETH(1));
    await expectRevert("propose with 0 votes (below 1,000 threshold)",
      governor.connect(erin).propose(await treasury.getAddress(), 0, data, "Erin tries"));
    await (await governor.connect(dave).propose(await treasury.getAddress(), 0, data, "Dave's cancellable proposal")).wait();
    const id = await governor.proposalCount();
    await expectRevert("cancel by non-proposer", governor.connect(alice).cancel(id));
    await (await governor.connect(dave).cancel(id)).wait();
    check("state is Canceled after proposer cancel", (await governor.state(id)) === ST.Canceled);
    await mine(2);
    await expectRevert("vote on a canceled proposal", governor.connect(alice).castVote(id, FOR));
  }

  console.log("\nTimelock & Treasury — direct access is locked down");
  {
    const data = payData(await addr(alice), ETH(1));
    await expectRevert("timelock.queue called directly by a user",
      timelock.connect(alice).queue(await treasury.getAddress(), 0, data, ethers.ZeroHash, MIN_DELAY));
    await expectRevert("treasury.release called directly by deployer",
      treasury.connect(deployer).release(await addr(deployer), ETH(1)));
    await expectRevert("second setGovernor call",
      timelock.connect(deployer).setGovernor(await addr(alice)));
  }

  console.log("\nTimelock — guardian cancel blocks execution");
  {
    const data = payData(await addr(bob), ETH(2));
    await (await governor.connect(alice).propose(await treasury.getAddress(), 0, data, "Pay bob 2 ETH")).wait();
    const id = await governor.proposalCount();
    await mine(2);
    await (await governor.connect(alice).castVote(id, FOR)).wait();
    await mine(12);
    check("proposal Succeeded", (await governor.state(id)) === ST.Succeeded);
    await (await governor.queue(id)).wait();
    const opId = await timelock.hashOperation(
      await treasury.getAddress(), 0, data, ethers.zeroPadValue(ethers.toBeHex(id), 32));
    check("operation is queued in the timelock", await timelock.isQueued(opId));
    await (await timelock.connect(guardian).cancel(opId)).wait();
    check("guardian cancel removes the operation", !(await timelock.isQueued(opId)));
    await increaseTime(MIN_DELAY + 10);
    await expectRevert("execute after guardian cancel", governor.execute(id));
    check("treasury still holds 7 ETH (nothing leaked)", (await bal(treasury)) === ETH(7));
  }

  await server.close();
  console.log(`\nRESULT: ${passed} passed, ${failed} failed`);
  process.exit(failed ? 1 : 0);
}
main().catch(e => { console.error(e); process.exit(1); });
