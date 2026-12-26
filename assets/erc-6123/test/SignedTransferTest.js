const { ethers, artifacts, waffle } = require("hardhat");
const { expect } = require("chai");

describe("ERC-6123 signed transfers", () => {
  const hash = ethers.utils.solidityKeccak256;
  const batchID = (from, to, amounts) => hash(["address[]", "address[]", "uint256[]"], [from, to, amounts]);

  async function trade(position, upfront = 0, buffer = 100) {
    const [a, b, oracle, delegate] = await ethers.getSigners();
    const token = await (await ethers.getContractFactory("ERC20Settlement")).deploy();
    const sdc = await (await ethers.getContractFactory("SDCSingleTradePledgedBalance"))
      .deploy(a.address, b.address, token.address, buffer, 10, oracle.address);
    await token.setSDCAddress(sdc.address);
    await token.mint(a.address, 310);
    await token.mint(b.address, 410);
    const terms = [a.address, b.address, "trade", position, upfront, "initial"];
    await sdc.connect(a).inceptTrade(...terms);
    const id = await sdc.getTradeID();
    const confirmation = await sdc.connect(b).confirmTrade(id, ...terms);
    return { a, b, oracle, delegate, token, sdc, id, confirmation };
  }

  for (const position of [1, -1]) {
    it(`keeps endpoints fixed across signs, zero and caps (position ${position})`, async () => {
      const { a, b, oracle, token, sdc } = await trade(position);
      const [from, to] = position === 1 ? [b.address, a.address] : [a.address, b.address];
      let net = 0, previous = "initial";
      for (const [valuation, payment] of [
        [25, 25], [-25, -25], [0, 0],
        [ethers.constants.MaxInt256, 100], [ethers.constants.MinInt256, -100],
      ]) {
        await expect(sdc.connect(a).initiateSettlement(a.address))
          .to.emit(sdc, "SettlementRequested").withArgs(a.address, "trade", previous);
        previous = String(valuation);
        const tx = await sdc.connect(oracle).performSettlement(valuation, previous);
        const { timestamp } = await ethers.provider.getBlock(tx.blockNumber);
        const [payer, payee] = ethers.BigNumber.from(valuation).gt(0) ? [from, to] : [to, from];
        const id = hash(["address", "address", "uint256", "uint256"], [payer, payee, Math.abs(payment), timestamp]);
        await expect(tx).to.emit(token, "TransferBatchRequested")
          .withArgs([from], [to], [payment], id, sdc.address);
        await expect(tx).to.emit(sdc, "SettlementTransferred").withArgs(id, ethers.BigNumber.from(id).toString());
        await expect(tx).to.emit(sdc, "SettlementAwaitingInitiation");
        if (!payment) await expect(tx).to.emit(token, "Transfer").withArgs(from, to, 0);
        net += position * payment;
        expect(await token.balanceOf(a.address)).to.equal(200 + net);
        expect(await token.balanceOf(b.address)).to.equal(300 - net);
      }
    });
  }

  it("keeps the original payer in the ID when a positive valuation is capped at zero", async () => {
    const { a, b, oracle, token, sdc } = await trade(1, 0, 0);
    await sdc.connect(a).initiateSettlement(a.address);
    const tx = await sdc.connect(oracle).performSettlement(7, "market");
    const { timestamp } = await ethers.provider.getBlock(tx.blockNumber);
    const id = hash(["address", "address", "uint256", "uint256"], [b.address, a.address, 0, timestamp]);
    await expect(tx).to.emit(token, "TransferBatchRequested").withArgs([b.address], [a.address], [0], id, sdc.address);
  });

  it("checks the effective payer's combined debit before moving any funds", async () => {
    // A owes 110 in pledge and 201 on the reversed upfront leg. Only B can cover 311.
    const { a, b, sdc, token, confirmation } = await trade(1, -201);
    await expect(confirmation).to.emit(sdc, "TradeTerminated");
    const [batch] = await token.queryFilter(token.filters.TransferBatchRequested());
    expect(batch.args[0]).to.deep.equal([a.address, b.address, b.address]);
    expect(batch.args[1]).to.deep.equal([sdc.address, sdc.address, a.address]);
    expect(batch.args[2].map(n => n.toNumber())).to.deep.equal([110, 110, -201]);
    expect(batch.args.transactionID).to.equal(batchID([a.address, b.address, a.address],
      [sdc.address, sdc.address, b.address], [110, 110, 201]));
    await expect(confirmation).not.to.emit(token, "Transfer");
    expect(await token.balanceOf(a.address)).to.equal(310);
    expect(await token.balanceOf(b.address)).to.equal(410);
    expect(await token.balanceOf(sdc.address)).to.equal(0);
  });

  it("authenticates delegates and reports the principal throughout settlement and termination", async () => {
    const { a, b, oracle, delegate, token, sdc, id } = await trade(1);
    const agent = sdc.connect(delegate);
    await expect(token.connect(delegate).setSDCAddress(delegate.address)).to.be.reverted;
    await expect(token.setSDCAddress(delegate.address)).to.be.reverted;
    await expect(token.connect(delegate).transferFromAndCallback(a.address, b.address, -7, 1, sdc.address)).to.be.reverted;
    await expect(agent.setTradeDelegate(a.address, delegate.address)).to.be.reverted;
    await sdc.connect(a).setTradeDelegate(a.address, delegate.address);
    await expect(agent.initiateSettlement(b.address)).to.be.reverted;
    await expect(agent.initiateSettlement(a.address))
      .to.emit(sdc, "SettlementRequested").withArgs(a.address, "trade", "initial");
    await expect(agent.performSettlement(-7, "market")).to.be.reverted;
    await expect(sdc.connect(oracle).performSettlement(-7, "market"))
      .to.emit(sdc, "SettlementDetermined").withArgs(a.address, -7, "market");
    await sdc.connect(a).setTradeDelegate(a.address, ethers.constants.AddressZero);
    await expect(agent.initiateSettlement(a.address)).to.be.reverted;

    const terms = [id, a.address, 10, "close"];
    await sdc.connect(a).requestTradeTermination(...terms);
    await sdc.connect(b).setTradeDelegate(b.address, delegate.address);
    const close = await agent.confirmTradeTermination(...terms);
    await expect(close)
      .to.emit(sdc, "TradeTerminationConfirmed").withArgs(b.address, id, 10, "close");
    const releaseID = batchID([sdc.address, sdc.address, b.address], [a.address, b.address, a.address], [110, 110, 10]);
    await expect(close).to.emit(sdc, "TransferSucceeded").withArgs(releaseID, ethers.BigNumber.from(releaseID).toString());
    expect(await token.balanceOf(a.address)).to.equal(313);
    expect(await token.balanceOf(b.address)).to.equal(407);
    expect(await token.balanceOf(delegate.address)).to.equal(0);
  });

  it("uses the registered SDC as the first endpoint for both short forms", async () => {
    const [sdc, a, b] = await ethers.getSigners();
    const token = await (await ethers.getContractFactory("ERC20Settlement")).deploy();
    const callback = await waffle.deployMockContract(sdc, (await artifacts.readArtifact("IAsyncTransferCallback")).abi);
    await token.setSDCAddress(sdc.address);
    await token.mint(a.address, 9);
    await callback.mock.afterTransfer.withArgs(true, 1, "1").returns();
    await callback.mock.afterTransfer.withArgs(true, 2, "2").returns();
    const unauthorized = "Only allowed to be called from SDC Address";
    await expect(token.connect(b).transferAndCallback(a.address, -7, 1, callback.address)).to.be.revertedWith(unauthorized);
    await expect(token.connect(b).transferBatchAndCallback([a.address], [-7], 1, callback.address)).to.be.revertedWith(unauthorized);
    await expect(token.transferAndCallback(a.address, -7, 1, callback.address))
      .to.emit(token, "TransferRequested").withArgs(sdc.address, a.address, -7, 1, callback.address);
    await expect(token.transferBatchAndCallback([b.address, a.address], [4, -2], 2, callback.address))
      .to.emit(token, "TransferBatchRequested")
      .withArgs([sdc.address, sdc.address], [b.address, a.address], [4, -2], 2, callback.address);
    expect(await token.balanceOf(sdc.address)).to.equal(5);
    expect(await token.balanceOf(a.address)).to.equal(0);
    expect(await token.balanceOf(b.address)).to.equal(4);
  });

  it("handles the full signed range and rejects an unfundable batch without partial transfers", async () => {
    const [manager, a, b] = await ethers.getSigners();
    const token = await (await ethers.getContractFactory("ERC20Settlement")).deploy();
    const callback = await waffle.deployMockContract(manager, (await artifacts.readArtifact("IAsyncTransferCallback")).abi);
    const { MinInt256, MaxUint256 } = ethers.constants;
    await token.setSDCAddress(manager.address);
    await token.mint(b.address, MaxUint256);
    await callback.mock.afterTransfer.withArgs(false, 1, "1").returns();
    await callback.mock.afterTransfer.withArgs(true, 2, "2").returns();
    await expect(token.transferBatchFromAndCallback([a.address, a.address], [b.address, b.address],
      [MinInt256, MinInt256], 1, callback.address)).not.to.emit(token, "Transfer");
    await token.transferFromAndCallback(a.address, b.address, MinInt256, 2, callback.address);
    expect(await token.balanceOf(a.address)).to.equal(MinInt256.abs());
  });

  it("checks the original IDs and automatically repeats the same failed pledge payout", async () => {
    const [a, b, oracle] = await ethers.getSigners();
    const token = await waffle.deployMockContract(a, (await artifacts.readArtifact("IAsyncTransfer")).abi);
    await token.mock.transferBatchFromAndCallback.returns();
    const sdc = await (await ethers.getContractFactory("SDCSingleTradePledgedBalance"))
      .deploy(a.address, b.address, token.address, 100, 10, oracle.address);
    const terms = [a.address, b.address, "trade", 1, 0, "initial"];
    await sdc.connect(a).inceptTrade(...terms);
    await sdc.connect(b).confirmTrade("1", ...terms);
    const funding = batchID([a.address, b.address, a.address], [sdc.address, sdc.address, b.address], [110, 110, 0]);
    const reply = (id, success = true) => token.call(sdc, "afterTransfer", success, id, "result");
    await expect(sdc.afterTransfer(true, funding, "result")).to.be.reverted;
    await expect(reply(2)).to.be.revertedWith(/Unexpected transfer ID/);
    await reply(funding);
    await sdc.connect(b).initiateSettlement(b.address);
    const tx = await sdc.connect(oracle).performSettlement(-75, "market");
    const { timestamp } = await ethers.provider.getBlock(tx.blockNumber);
    const settlement = hash(["address", "address", "uint256", "uint256"], [a.address, b.address, 75, timestamp]);
    const pledge = hash(["address[]", "uint256[]"], [[b.address, b.address, a.address], [85, 110, 25]]);
    await token.mock.transferBatchFromAndCallback.revertsWithReason("Unexpected pledge instructions");
    await token.mock.transferBatchFromAndCallback.withArgs(
      [sdc.address, sdc.address, sdc.address], [b.address, b.address, a.address], [85, 110, 25], pledge, sdc.address
    ).returns();
    await expect(reply(settlement, false)).not.to.emit(sdc, "SettlementAwaitingInitiation");
    await expect(reply(settlement)).to.be.revertedWith(/Unexpected transfer ID/);
    await expect(reply(pledge, false)).to.emit(sdc, "TransferFailed").withArgs(pledge, "result");
    expect(await sdc.inStateTermination()).to.equal(true);
    await expect(reply(pledge)).to.emit(sdc, "TradeTerminated");
    await expect(reply(pledge)).to.be.revertedWith(/Unexpected transfer ID/);
    expect(await sdc.inStateTerminated()).to.equal(true);
  });
});
