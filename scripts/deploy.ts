import { ethers } from "hardhat";

async function main() {
  const [deployer] = await ethers.getSigners();

  const Registry = await ethers.getContractFactory("RSPPassportRegistry");
  const registry = await Registry.deploy(deployer.address);
  await registry.waitForDeployment();

  const InvoicePassport = await ethers.getContractFactory("InvoiceRSPPassport");
  const invoicePassport = await InvoicePassport.deploy(deployer.address);
  await invoicePassport.waitForDeployment();

  const RiskEngine = await ethers.getContractFactory("RSPRiskEngine");
  const riskEngine = await RiskEngine.deploy();
  await riskEngine.waitForDeployment();

  console.log("RSPPassportRegistry:", await registry.getAddress());
  console.log("InvoiceRSPPassport:", await invoicePassport.getAddress());
  console.log("RSPRiskEngine:", await riskEngine.getAddress());
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
