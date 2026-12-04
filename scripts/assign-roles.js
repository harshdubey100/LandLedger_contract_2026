require("dotenv").config();
const hre = require("hardhat");
const { ethers } = hre;
const artifact = require("../artifacts/contracts/LandRegistry.sol/LandRegistry.json");

const ROLE = { REGISTRAR: 1n, REVENUE: 2n, BANK: 3n, COURT: 4n, ADMIN: 5n };

async function main() {
  const required = ["LAND_REGISTRY_ADDRESS", "ADMIN_WALLET_ADDRESS", "REGISTRAR_WALLET_ADDRESS",
    "REVENUE_WALLET_ADDRESS", "BANK_WALLET_ADDRESS", "COURT_WALLET_ADDRESS", "SEPOLIA_RPC_URL", "ADMIN_PRIVATE_KEY"];
  const missing = required.filter((key) => !process.env[key] || !process.env[key].trim());
  if (missing.length) throw new Error(`Missing contract/.env values: ${missing.join(", ")}`);

  const addresses = {
    REGISTRAR: process.env.REGISTRAR_WALLET_ADDRESS,
    REVENUE: process.env.REVENUE_WALLET_ADDRESS,
    BANK: process.env.BANK_WALLET_ADDRESS,
    COURT: process.env.COURT_WALLET_ADDRESS,
    ADMIN: process.env.ADMIN_WALLET_ADDRESS
  };
  for (const [role, address] of Object.entries(addresses)) {
    if (!ethers.isAddress(address)) throw new Error(`${role}_WALLET_ADDRESS is not a valid Ethereum address`);
    addresses[role] = ethers.getAddress(address);
  }
  if (new Set(Object.values(addresses).map((a) => a.toLowerCase())).size !== 5) {
    throw new Error("The five role addresses must be different. Duplicate address detected.");
  }
  if (!ethers.isAddress(process.env.LAND_REGISTRY_ADDRESS)) throw new Error("LAND_REGISTRY_ADDRESS is invalid");

  const provider = new ethers.JsonRpcProvider(process.env.SEPOLIA_RPC_URL);
  const network = await provider.getNetwork();
  if (network.chainId !== 11155111n) throw new Error(`Wrong network: expected Sepolia (11155111), got ${network.chainId}`);
  const contractAddress = ethers.getAddress(process.env.LAND_REGISTRY_ADDRESS);
  const code = await provider.getCode(contractAddress);
  if (code === "0x") throw new Error(`No contract deployed at ${contractAddress} on Sepolia`);

  const adminSigner = new ethers.Wallet(process.env.ADMIN_PRIVATE_KEY, provider);
  const registry = new ethers.Contract(contractAddress, artifact.abi, adminSigner);
  const signerRole = await registry.roles(adminSigner.address);
  if (BigInt(signerRole) !== ROLE.ADMIN) {
    throw new Error(`Signer ${adminSigner.address} does not currently have ADMIN role (on-chain role=${signerRole}). Use the existing contract administrator wallet.`);
  }

  console.log(`Sepolia connected. Contract: ${contractAddress}`);
  console.log(`Authorized current administrator: ${adminSigner.address}`);
  for (const [role, address] of Object.entries(addresses)) {
    const expectedRole = ROLE[role];
    const currentRole = BigInt(await registry.roles(address));
    if (currentRole === expectedRole) {
      console.log(`${role}: already assigned to ${address}; skipping`);
      continue;
    }
    const tx = await registry.assignRole(address, expectedRole);
    console.log(`${role}: submitted ${tx.hash}`);
    const receipt = await tx.wait();
    if (!receipt || receipt.status !== 1) throw new Error(`${role} assignment transaction failed: ${tx.hash}`);
    const confirmedRole = BigInt(await registry.roles(address));
    if (confirmedRole !== expectedRole) throw new Error(`${role} assignment could not be verified on-chain for ${address}`);
    console.log(`${role}: confirmed for ${address} (block ${receipt.blockNumber})`);
  }
  console.log("All five role assignments are verified on Sepolia.");
}

main().catch((error) => { console.error(error.shortMessage || error.message || error); process.exitCode = 1; });
