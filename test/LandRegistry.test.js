const { expect } = require("chai");
const { ethers } = require("hardhat");

describe("LandRegistry complete workflow", function () {
  async function deploy() {
    const [admin, registrar, revenue, bank, court, owner, buyer, outsider] = await ethers.getSigners();
    const Factory = await ethers.getContractFactory("LandRegistry");
    const registry = await Factory.deploy();
    await registry.waitForDeployment();
    await registry.connect(admin).assignRole(registrar.address, 1);
    await registry.connect(admin).assignRole(revenue.address, 2);
    await registry.connect(admin).assignRole(bank.address, 3);
    await registry.connect(admin).assignRole(court.address, 4);
    const ownerRef = ethers.keccak256(ethers.toUtf8Bytes("owner-ref-demo-salt"));
    const buyerRef = ethers.keccak256(ethers.toUtf8Bytes("buyer-ref-demo-salt"));
    await registry.connect(registrar).registerLand("LL-001", "0xrecordhash", ownerRef, owner.address);
    return { registry, admin, registrar, revenue, bank, court, owner, buyer, outsider, ownerRef, buyerRef };
  }

  it("assigns distinct staff roles and restricts role operations", async function () {
    const { registry, registrar, revenue, bank, court, outsider } = await deploy();
    expect(await registry.roles(registrar.address)).to.equal(1n);
    expect(await registry.roles(revenue.address)).to.equal(2n);
    expect(await registry.roles(bank.address)).to.equal(3n);
    expect(await registry.roles(court.address)).to.equal(4n);
    await expect(registry.connect(outsider).setLien("LL-001", true)).to.be.revertedWith("Not authorized for role");
  });

  it("completes owner -> buyer -> owner consent -> revenue -> registrar transfer", async function () {
    const { registry, registrar, revenue, owner, buyer, ownerRef, buyerRef } = await deploy();
    await registry.connect(owner).initiateSale("LL-001", buyerRef, buyer.address);
    await registry.connect(buyer).acceptSale("LL-001", buyerRef);
    await registry.connect(owner).consentToSale("LL-001");
    await registry.connect(revenue).confirmRevenue("LL-001", ethers.keccak256(ethers.toUtf8Bytes("payment-ref")));
    await registry.connect(registrar).finalizeSale("LL-001");
    const land = await registry.getLand("LL-001");
    expect(land.ownerRefHash).to.equal(buyerRef);
    expect(land.status).to.equal(1n);
    const sale = await registry.getSale("LL-001");
    expect(sale.status).to.equal(5n);
    expect(sale.revenueConfirmed).to.equal(true);
    expect(await registry.getAuditCount("LL-001")).to.be.greaterThan(3n);
    await expect(registry.connect(owner).initiateSale("LL-001", ownerRef, owner.address)).to.be.revertedWith("Caller is not current owner");
  });

  it("blocks sale initiation when bank lien is active", async function () {
    const { registry, bank, owner, buyer, buyerRef } = await deploy();
    await registry.connect(bank).setLien("LL-001", true);
    await expect(registry.connect(owner).initiateSale("LL-001", buyerRef, buyer.address)).to.be.revertedWith("Active lien blocks transfer");
  });

  it("blocks transfer during court dispute and cancels pending sale", async function () {
    const { registry, court, owner, buyer, buyerRef } = await deploy();
    await registry.connect(owner).initiateSale("LL-001", buyerRef, buyer.address);
    await registry.connect(buyer).acceptSale("LL-001", buyerRef);
    await registry.connect(court).setDispute("LL-001", true);
    const sale = await registry.getSale("LL-001");
    expect(sale.status).to.equal(6n);
    await expect(registry.connect(owner).consentToSale("LL-001")).to.be.revertedWith("Buyer must accept first");
  });

  it("allows the court to freeze and unfreeze land", async function () {
    const { registry, court } = await deploy();
    await registry.connect(court).setFrozen("LL-001", true);
    expect((await registry.getLand("LL-001")).status).to.equal(5n);
    await registry.connect(court).setFrozen("LL-001", false);
    expect((await registry.getLand("LL-001")).status).to.equal(1n);
  });

  it("prevents non-admin role assignment", async function () {
    const { registry, registrar, outsider } = await deploy();
    await expect(registry.connect(registrar).assignRole(outsider.address, 5)).to.be.revertedWith("Not authorized for role");
  });
});
