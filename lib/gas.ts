import { ethers } from "hardhat";

const ETH_PRICE_USD = Number(process.env.ETH_PRICE_USD || "2000");

export function formatGasUsed(gasUsed: bigint): string {
  return Number(gasUsed).toLocaleString();
}

export function gasToEth(gasUsed: bigint, gasPriceGwei: number): string {
  const costWei = gasUsed * BigInt(Math.round(gasPriceGwei * 1e9));
  return ethers.formatEther(costWei);
}

export function gasToUsd(gasUsed: bigint, gasPriceGwei: number): string {
  const costWei = gasUsed * BigInt(Math.round(gasPriceGwei * 1e9));
  const ethCost = Number(ethers.formatEther(costWei));
  return (ethCost * ETH_PRICE_USD).toFixed(2);
}

export function formatGasCost(gasUsed: bigint, gasPriceGwei: number): string {
  const eth = gasToEth(gasUsed, gasPriceGwei);
  const usd = gasToUsd(gasUsed, gasPriceGwei);
  return `${formatGasUsed(gasUsed)} gas (~${eth} ETH, ~$${usd})`;
}

export async function getGasPriceGwei(): Promise<number> {
  const envPrice = process.env.GAS_PRICE_GWEI;
  if (envPrice) return Number(envPrice);

  try {
    const feeData = await ethers.provider.getFeeData();
    if (feeData.gasPrice) {
      return Number(ethers.formatUnits(feeData.gasPrice, "gwei"));
    }
  } catch {
    // Fallback if RPC doesn't support gas price queries
  }
  return 1; // Default 1 gwei
}

// Returns the EIP-1559 fee ceiling in gwei used for the COST PROJECTION.
// The deploy never pays more than min(GAS_MAX_FEE, live maxFeePerGas) per tx, so
// the projection uses that min — a high per-tx cap (GAS_MAX_FEE) alone must not
// spuriously block a well-funded deployer when the live market is far cheaper.
// Fail-closed (throws) only when there is NO basis at all: no GAS_MAX_FEE AND the
// live fee is unreadable. When GAS_MAX_FEE is set, it is a valid conservative
// upper bound, so an unreadable live fee falls back to the cap (never under-estimates).
export async function getCeilingGwei(): Promise<number> {
  const cap = process.env.GAS_MAX_FEE ? Number(process.env.GAS_MAX_FEE) : null;

  let live: number | null = null;
  try {
    const fee = await ethers.provider.getFeeData();
    const effective = fee.maxFeePerGas ?? fee.gasPrice;
    if (effective !== null) {
      live = Number(ethers.formatUnits(effective, "gwei"));
    }
  } catch {
    live = null; // Erigon nodes may not serve fee data; handled below.
  }

  if (cap !== null && live !== null) return Math.min(cap, live);
  if (cap !== null) return cap; // live unreadable, cap is a safe upper bound
  if (live !== null) return live;
  throw new Error("Cannot read EIP-1559 fee for cost estimate (no GAS_MAX_FEE, no provider fee)");
}

export function printGasSummary(
  stepGasData: { name: string; gas: bigint }[],
  totalGas: bigint,
  projectedGas?: bigint,
  estGasPriceGwei?: number,
) {
  const separator = "═".repeat(70);
  const line = "─".repeat(70);

  console.log(`\n${separator}`);
  console.log("DEPLOYMENT GAS REPORT");
  console.log(`${separator}`);
  console.log(`ETH price: $${ETH_PRICE_USD}\n`);

  const maxNameLen = Math.max(...stepGasData.map((s) => s.name.length));

  for (const step of stepGasData) {
    const paddedName = step.name.padEnd(maxNameLen);
    const gasStr = formatGasUsed(step.gas).padStart(15);
    console.log(`  ${paddedName}  ${gasStr} gas`);
  }

  console.log(`${line}`);
  console.log(`  ${"TOTAL".padEnd(maxNameLen)}  ${formatGasUsed(totalGas).padStart(15)} gas`);
  if (projectedGas !== undefined && projectedGas > 0n) {
    const ratio = Number(totalGas) / Number(projectedGas);
    console.log(`  ${"PROJECTED".padEnd(maxNameLen)}  ${formatGasUsed(projectedGas).padStart(15)} gas`);
    console.log(`  ${"ACTUAL/PROJECTED".padEnd(maxNameLen)}  ${ratio.toFixed(3).padStart(15)}`);
  }
  console.log("");

  // Actual estimation price first (GAS_PRICE_GWEI env or live provider fee),
  // then fixed what-if tiers for spike planning.
  if (estGasPriceGwei !== undefined) {
    const eth = gasToEth(totalGas, estGasPriceGwei);
    const usd = gasToUsd(totalGas, estGasPriceGwei);
    console.log(`  @ ${String(estGasPriceGwei).padStart(5)} gwei (est):  ${eth.padStart(10)} ETH  (~$${usd})`);
  }
  const gasPriceLevels = [0.05, 0.1, 0.5, 1, 5, 30];
  for (const gwei of gasPriceLevels) {
    const eth = gasToEth(totalGas, gwei);
    const usd = gasToUsd(totalGas, gwei);
    console.log(`  @ ${String(gwei).padStart(5)} gwei:  ${eth.padStart(10)} ETH  (~$${usd})`);
  }

  console.log(`${separator}\n`);
}
