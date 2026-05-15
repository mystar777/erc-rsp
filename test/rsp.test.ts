import { expect } from "chai";
import { ethers } from "hardhat";
import { time } from "@nomicfoundation/hardhat-network-helpers";

const ZERO_BYTES32 = ethers.ZeroHash;

describe("ERC-RSP reference implementation", function () {
  async function deployRegistryFixture() {
    const [admin, auditor] = await ethers.getSigners();
    const Registry = await ethers.getContractFactory("RSPPassportRegistry");
    const registry = await Registry.deploy(admin.address);
    await registry.waitForDeployment();

    await registry.grantRole(await registry.ATTESTER_ROLE(), auditor.address);

    return { admin, auditor, registry };
  }

  it("registers assets, finalizes servicing evidence by quorum, and updates state", async function () {
    const { auditor, registry } = await deployRegistryFixture();
    const assetId = ethers.id("asset:real-estate-debt:1");
    const evidenceHash = ethers.id("ipfs://registration-report");

    await expect(
      registry.registerAsset(
        assetId,
        {
          chainId: 31337,
          tokenContract: ethers.ZeroAddress,
          tokenId: 0,
          lotId: ethers.id("loan-1"),
        },
        evidenceHash,
      ),
    )
      .to.emit(registry, "AssetRegistered")
      .withArgs(assetId, [31337, ethers.ZeroAddress, 0, ethers.id("loan-1")]);

    await registry.setRequiredEventApprovals(2);

    const eventType = ethers.id("APPRAISAL_REPORT");
    const payloadHash = ethers.id("appraisal-payload");
    const eventId = await registry.submitServicingEvent.staticCall(assetId, eventType, payloadHash, "0x1234");
    await registry.submitServicingEvent(assetId, eventType, payloadHash, "0x1234");

    await expect(registry.setAssetState(assetId, 1, eventId)).to.be.revertedWithCustomError(
      registry,
      "EventNotFinalized",
    );

    await registry.connect(auditor).approveServicingEvent(eventId);
    await registry.setAssetState(assetId, 1, eventId);

    const state = await registry.assetState(assetId);
    expect(state.state).to.equal(1);
    expect(state.reasonEventId).to.equal(eventId);
  });

  it("reports metrics, schedules obligations, records payments, and exposes unpaid amount", async function () {
    const { registry } = await deployRegistryFixture();
    const assetId = ethers.id("asset:private-credit:1");
    const obligationId = ethers.id("coupon:2026-06");
    const couponType = ethers.id("COUPON");
    const now = await time.latest();

    await registry.registerAsset(
      assetId,
      {
        chainId: 31337,
        tokenContract: ethers.ZeroAddress,
        tokenId: 0,
        lotId: ethers.id("credit-facility-1"),
      },
      ZERO_BYTES32,
    );

    await registry.reportMetric(assetId, ethers.id("NAV"), {
      value: ethers.parseUnits("1000000", 6),
      decimals: 6,
      observedAt: now,
      validUntil: now + 30 * 24 * 60 * 60,
      attester: ethers.ZeroAddress,
      evidenceHash: ethers.id("nav-report"),
    });

    await registry.scheduleObligation(assetId, {
      obligationId,
      obligationType: couponType,
      dueDate: now + 7 * 24 * 60 * 60,
      gracePeriodEnd: now + 10 * 24 * 60 * 60,
      paymentAsset: ethers.ZeroAddress,
      amountDue: ethers.parseUnits("25000", 6),
      waterfallId: ethers.id("SENIOR_FIRST"),
    });
    await registry.setNextObligation(assetId, couponType, obligationId);

    await registry.recordCashflow(assetId, obligationId, ethers.ZeroAddress, ethers.parseUnits("10000", 6), ethers.id("bank-statement"));

    expect(await registry.unpaidAmount(assetId, obligationId)).to.equal(ethers.parseUnits("15000", 6));

    const metric = await registry.latestMetric(assetId, ethers.id("NAV"));
    expect(metric.attester).to.equal((await ethers.getSigners())[0].address);
  });
});

describe("Invoice RSP-Lite and DeFi risk engine", function () {
  it("lets a lending adapter accept verified current invoices and reject delinquent ones", async function () {
    const [admin] = await ethers.getSigners();
    const InvoicePassport = await ethers.getContractFactory("InvoiceRSPPassport");
    const passport = await InvoicePassport.deploy(admin.address);
    await passport.waitForDeployment();

    const RiskEngine = await ethers.getContractFactory("RSPRiskEngine");
    const riskEngine = await RiskEngine.deploy();
    await riskEngine.waitForDeployment();

    const now = await time.latest();
    const dueDate = now + 7 * 24 * 60 * 60;
    const gracePeriodEnd = now + 10 * 24 * 60 * 60;
    const ref = {
      chainId: 31337,
      tokenContract: ethers.ZeroAddress,
      tokenId: 0,
      lotId: ethers.id("invoice-001"),
    };

    const assetId = await passport.registerInvoice.staticCall(
      ref,
      ethers.id("debtor:a"),
      ethers.parseUnits("50000", 6),
      dueDate,
      gracePeriodEnd,
      ethers.ZeroAddress,
      ethers.id("invoice-pdf"),
    );
    await passport.registerInvoice(
      ref,
      ethers.id("debtor:a"),
      ethers.parseUnits("50000", 6),
      dueDate,
      gracePeriodEnd,
      ethers.ZeroAddress,
      ethers.id("invoice-pdf"),
    );

    await passport.updateInvoiceVerification(assetId, 2, ethers.id("verified-by-trustee"));

    const covenantId = await passport.COVENANT_INVOICE_CURRENT();
    const navMetricId = await passport.METRIC_AMOUNT_DUE();
    const [value, decimals] = await riskEngine.collateralValue(
      passport,
      assetId,
      navMetricId,
      [covenantId],
      1_000,
    );

    expect(value).to.equal(ethers.parseUnits("45000", 6));
    expect(decimals).to.equal(0);

    await time.increaseTo(gracePeriodEnd + 1);
    await passport.refreshInvoiceAging(assetId, ethers.id("aging-report"));

    await expect(
      riskEngine.collateralValue(passport, assetId, navMetricId, [covenantId], 1_000),
    ).to.be.revertedWithCustomError(riskEngine, "UnsupportedAssetState");
  });
});
