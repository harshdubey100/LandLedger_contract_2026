const hre = require("hardhat");

async function main() {
  const required = ["REGISTRAR_WALLET_ADDRESS", "REVENUE_WALLET_ADDRESS", "BANK_WALLET_ADDRESS", "COURT_WALLET_ADDRESS"];
  for (const key of required) {
    if (!process.env[key] || !hre.ethers.isAddress(process.env[key])) throw new Error(`Set a valid ${key} in contract/.env`);
  }
  const wallets = required.map(k => process.env[k].toLowerCase());
  if (new Set(wallets).size !== wallets.length) throw new Error("Staff role wallets must be distinct");
  if (process.env.ADMIN_WALLET_ADDRESS) {
    if (!hre.ethers.isAddress(process.env.ADMIN_WALLET_ADDRESS)) throw new Error("ADMIN_WALLET_ADDRESS is invalid");
    if (wallets.includes(process.env.ADMIN_WALLET_ADDRESS.toLowerCase())) throw new Error("ADMIN wallet must be different from the four staff wallets");
  }

  const [deployer] = await hre.ethers.getSigners();
  if (!deployer) throw new Error("No deployer configured. Set DEPLOYER_PRIVATE_KEY in contract/.env");
  const network = await hre.ethers.provider.getNetwork();
  if (network.chainId !== 11155111n) throw new Error(`Expected Sepolia (11155111), connected to ${network.chainId}`);

  const Factory = await hre.ethers.getContractFactory("LandRegistry");
  const registry = await Factory.deploy();
  await registry.waitForDeployment();
  const address = await registry.getAddress();
  console.log(`LandRegistry deployed: ${address}`);
  console.log(`Temporary deployer ADMIN: ${deployer.address}`);

  const roles = [
    ["REGISTRAR_WALLET_ADDRESS", 1, "REGISTRAR"],
    ["REVENUE_WALLET_ADDRESS", 2, "REVENUE"],
    ["BANK_WALLET_ADDRESS", 3, "BANK"],
    ["COURT_WALLET_ADDRESS", 4, "COURT"]
  ];
  for (const [key, role, label] of roles) {
    const tx = await registry.assignRole(process.env[key], role);
    await tx.wait();
    if (Number(await registry.roles(process.env[key])) !== role) throw new Error(`${label} role verification failed`);
    console.log(`${label}: ${process.env[key]} (verified)`);
  }
  const adminAddress = process.env.ADMIN_WALLET_ADDRESS || deployer.address;
  if (!hre.ethers.isAddress(adminAddress)) throw new Error("ADMIN_WALLET_ADDRESS is invalid");
  if (adminAddress.toLowerCase() !== deployer.address.toLowerCase()) {
    const adminTx = await registry.assignRole(adminAddress, 5);
    await adminTx.wait();
    if (Number(await registry.roles(adminAddress)) !== 5) throw new Error("New ADMIN role verification failed");
    const revokeTx = await registry.assignRole(deployer.address, 0);
    await revokeTx.wait();
    console.log(`ADMIN transferred to ${adminAddress}; deployer role revoked.`);
  } else {
    console.log(`ADMIN remains with deployer: ${deployer.address}`);
  }
  console.log("Save this address as LAND_REGISTRY_ADDRESS and set ADMIN_WALLET_ADDRESS in backend/frontend documentation.");
}

main().catch(error => { console.error(error); process.exitCode = 1; });
