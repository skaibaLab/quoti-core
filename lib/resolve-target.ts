import * as readline from "node:readline/promises";

import { ethers } from "ethers";

/**
 * Addresses that only ever existed on a test network. Granting one of these a role on
 * mainnet is always a mistake — most often a copy-paste from a testnet runbook — so it is
 * refused outright rather than merely warned about.
 */
const KNOWN_TESTNET_ADDRESSES: Record<string, string> = {
  "0x8edc91994c313592820d5ac8236ebddc5f618a43": "a known testnet address",
  "0x66feb805caa6adc5537a862e22978bd06b90cff5": "a known testnet address",
  "0xeb27eacab484315896bb006f19eebe4d041d8b54": "an inherited template committee address",
  "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266": "the hardhat default test account",
};

/** Networks where an address grant is real and irreversible. */
const LIVE_NETWORKS = new Set(["mainnet"]);

export interface ResolveTargetOptions {
  /** Value supplied by the operator, e.g. from --target or an environment variable. */
  provided?: string;
  /** hre.network.name */
  network: string;
  /**
   * What this address will be able to do, as a sentence fragment, e.g.
   * "an oracle committee seat on both HashConsensus contracts". Shown in the prompt and
   * in the error raised when the value is missing, so the operator can see the stakes.
   */
  grants: string;
  /** How the value can be supplied non-interactively, e.g. "--target" or "GRANTEE=". */
  flag?: string;
}

/**
 * Resolves the address that a role-granting task is about to privilege.
 *
 * There is deliberately no default. These tasks previously hardcoded a Hoodi testnet
 * account, and none of them checked the network, so running one against mainnet would
 * have granted a testnet key a live role with no warning.
 *
 * Behaviour:
 *   - a supplied address is checksum-validated, and refused if it is a known testnet
 *     address while targeting a live network;
 *   - a missing address is prompted for interactively, then echoed back for confirmation;
 *   - with no terminal available (CI, piped input) a missing address is a hard error, so
 *     the failure is loud rather than silently defaulted.
 */
export async function resolveTargetAddress(options: ResolveTargetOptions): Promise<string> {
  const { provided, network, grants, flag = "--target" } = options;
  const isLive = LIVE_NETWORKS.has(network);

  if (provided !== undefined && provided.trim() !== "") {
    return validate(provided.trim(), network, isLive);
  }

  if (!process.stdin.isTTY) {
    throw new Error(
      `No address supplied. This grants ${grants} on network "${network}". ` +
        `There is no default — pass ${flag} explicitly.`,
    );
  }

  console.log("");
  console.log(`No address supplied. This grants ${grants}`);
  console.log(`on network: ${network}${isLive ? "  ***  LIVE NETWORK  ***" : ""}`);
  console.log("");

  const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
  try {
    const answer = await rl.question("Enter the address: ");
    const address = validate(answer.trim(), network, isLive);
    const confirm = await rl.question(`Confirm ${address} for ${grants}? [y/N] `);
    if (!/^y(es)?$/i.test(confirm.trim())) {
      throw new Error("Aborted by operator — no transaction was sent.");
    }
    return address;
  } finally {
    rl.close();
  }
}

function validate(candidate: string, network: string, isLive: boolean): string {
  if (!ethers.isAddress(candidate)) {
    throw new Error(`"${candidate}" is not a valid Ethereum address.`);
  }
  const known = KNOWN_TESTNET_ADDRESSES[candidate.toLowerCase()];
  if (isLive && known !== undefined) {
    throw new Error(
      `${ethers.getAddress(candidate)} is ${known} and cannot be used on "${network}". ` +
        `Supply an address that belongs to this network.`,
    );
  }
  return ethers.getAddress(candidate);
}
