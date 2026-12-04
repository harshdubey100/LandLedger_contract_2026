require("dotenv").config();
const hre = require("hardhat");
const { ethers } = hre;
const artifact = require("../artifacts/contracts/LandRegistry.sol/LandRegistry.json");

async function main() {
  const contractAddress = process.env.LAND_REGISTRY_ADDRESS;
  if (!contractAddress || !ethers.isAddress(contractAddress)) throw new Error("Set a valid LAND_REGISTRY_ADDRESS in contract/.env");
  const provider = new ethers.JsonRpcProvider(process.env.SEPOLIA_RPC_URL);
  const network = await provider.getNetwork();
  if (network.chainId !== 11155111n) throw new Error(`Expected Sepolia, got chain ${network.chainId}`);
  const registry = new ethers.Contract(contractAddress, artifact.abi, provider);
  const entries = [
    ["REGISTRAR", process.env.REGISTRAR_WALLET_ADDRESS, 1n],
    ["REVENUE", process.env.REVENUE_WALLET_ADDRESS, 2n],
    ["BANK", process.env.BANK_WALLET_ADDRESS, 3n],
    ["COURT", process.env.COURT_WALLET_ADDRESS, 4n],
    ["ADMIN", process.env.ADMIN_WALLET_ADDRESS, 5n]
  ];
  for (const [role, address, expected] of entries) {
    if (!address || !ethers.isAddress(address)) throw new Error(`Set a valid ${role}_WALLET_ADDRESS`);
    const actual = BigInt(await registry.roles(address));
    console.log(`${role.padEnd(9)} ${ethers.getAddress(address)}  on-chain role=${actual}  ${actual === expected ? "OK" : `EXPECTED ${expected}`}`);
  }
}
main().catch((error) => { console.error(error.shortMessage || error.message || error); process.exitCode = 1; });
