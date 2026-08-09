import * as process from "node:process";

import "@nomicfoundation/hardhat-chai-matchers";
import "@nomicfoundation/ethereumjs-util";
// Registers the `verify` / `verify:verify` tasks that tasks/verify-contracts.ts drives.
// Must stay on the 2.x line: hardhat-verify 3.x targets Hardhat 3's plugin API
// (peerDependencies "hardhat": "^3.4.0") and registers no tasks under Hardhat 2,
// which is what produced "HH303: Unrecognized task 'verify:verify'".
import "@nomicfoundation/hardhat-verify";
import "@typechain/hardhat";

import "dotenv/config";
import "solidity-coverage";
import "tsconfig-paths/register";
import "hardhat-tracer";
import "hardhat-watcher";
import "hardhat-ignore-warnings";
import "hardhat-contract-sizer";
import "hardhat-gas-reporter";
import { HardhatUserConfig } from "hardhat/config";

import { getHardhatForkingConfig, loadAccounts } from "./hardhat.helpers";

const RPC_URL: string = process.env.RPC_URL || "";

export const ZERO_PK = "0x0000000000000000000000000000000000000000000000000000000000000000";

const config: HardhatUserConfig = {
  defaultNetwork: "hardhat",
  gasReporter: {
    enabled: !process.env.SKIP_GAS_REPORT,
  },
  networks: {
    "hardhat": {
      // setting base fee to 0 to avoid extra calculations doesn't work :(
      // minimal base fee is 1 for EIP-1559
      // gasPrice: 0,
      // initialBaseFeePerGas: 0,
      blockGasLimit: 30000000,
      allowUnlimitedContractSize: true,
      accounts: {
        // default hardhat's node mnemonic
        mnemonic: "test test test test test test test test test test test junk",
        count: 30,
        accountsBalance: "100000000000000000000000",
      },
      forking: getHardhatForkingConfig(),
    },
    "custom": {
      url: RPC_URL,
      timeout: 120_000,
    },
    "local": {
      url: process.env.LOCAL_RPC_URL || RPC_URL,
      // Bumped 2 min → 20 min: under the full local-deploy gate, the bonding-curve
      // mint-burn `before all` hook hit undici HeadersTimeoutError because the
      // hardhat node is busy with accumulated state from prior test suites.
      // Same setting `mainnet-fork` already uses below.
      timeout: 20 * 60 * 1000,
    },
    "local-devnet": {
      url: process.env.LOCAL_RPC_URL || RPC_URL,
      accounts: [process.env.LOCAL_DEVNET_PK || ZERO_PK],
    },
    "mainnet-fork": {
      url: process.env.MAINNET_RPC_URL || RPC_URL,
      timeout: 20 * 60 * 1000, // 20 minutes
    },
    "holesky": {
      url: process.env.HOLESKY_RPC_URL || RPC_URL,
      chainId: 17000,
      accounts: loadAccounts("holesky"),
    },
    "hoodi": {
      url: RPC_URL,
      chainId: 560048,
      accounts: loadAccounts("hoodi"),
    },
    "sepolia": {
      url: process.env.SEPOLIA_RPC_URL || RPC_URL,
      chainId: 11155111,
      accounts: loadAccounts("sepolia"),
    },
    "sepolia-fork": {
      url: process.env.SEPOLIA_RPC_URL || RPC_URL,
      chainId: 11155111,
    },
    "mainnet": {
      url: RPC_URL,
      chainId: 1,
      accounts: loadAccounts("mainnet"),
    },
  },
  etherscan: {
    customChains: [
      {
        network: "local-devnet",
        chainId: parseInt(process.env.LOCAL_DEVNET_CHAIN_ID ?? "32382", 10),
        urls: {
          apiURL: process.env.LOCAL_DEVNET_EXPLORER_API_URL ?? "",
          browserURL: process.env.LOCAL_DEVNET_EXPLORER_URL ?? "",
        },
      },
      {
        network: "holesky",
        chainId: 17000,
        urls: {
          apiURL: "https://api-holesky.etherscan.io/api",
          browserURL: "https://holesky.etherscan.io/",
        },
      },
      {
        network: "sepolia",
        chainId: 11155111,
        urls: {
          apiURL: "https://api-sepolia.etherscan.io/api",
          browserURL: "https://sepolia.etherscan.io/",
        },
      },
      {
        network: "hoodi",
        chainId: 560048,
        urls: {
          apiURL: "https://api.etherscan.io/v2/api?chainid=560048",
          browserURL: "https://hoodi.etherscan.io/",
        },
      },
    ],
    // A single string key selects Etherscan's v2 unified API. The plugin then ignores
    // each chain's apiURL, posts to https://api.etherscan.io/v2/api, and injects
    // `chainid` from the chain config. The per-network OBJECT form keeps it on the
    // retired v1 API and sends our apiURL verbatim, which Etherscan rejects with
    // "Missing chainid parameter (required for v2 api)".
    // Trade-off: v2 mode routes every network to etherscan.io, so verifying against a
    // self-hosted local-devnet explorer is not available while this form is used.
    apiKey: process.env.ETHERSCAN_API_KEY || "",
  },
  // Disabled deliberately: this plugin version speaks only Sourcify's v1 API, which is
  // in a scheduled brownout until 2027-01-08 and answers 503. Leaving it enabled made
  // every verification run report a Sourcify failure next to a successful Etherscan one.
  sourcify: {
    enabled: false,
  },
  solidity: {
    compilers: [
      {
        version: "0.4.24",
        settings: {
          optimizer: {
            enabled: true,
            runs: 200,
          },
          evmVersion: "constantinople",
        },
      },
      {
        version: "0.6.11",
        settings: {
          optimizer: {
            enabled: true,
            runs: 200,
          },
          evmVersion: "istanbul",
        },
      },
      {
        version: "0.6.12",
        settings: {
          optimizer: {
            enabled: true,
            runs: 200,
          },
          evmVersion: "istanbul",
        },
      },
      {
        version: "0.8.4",
        settings: {
          optimizer: {
            enabled: true,
            runs: 200,
          },
          evmVersion: "istanbul",
        },
      },
      {
        // Phase D Task 1B: runs=200 restored. WQERC721 fit achieved via
        // WithdrawalQueueLaunchGateLib (DELEGATECALL) + wstETH dead-code removal.
        version: "0.8.9",
        settings: {
          optimizer: {
            enabled: true,
            runs: 200,
          },
          evmVersion: "istanbul",
        },
      },
      {
        version: "0.8.25",
        settings: {
          optimizer: {
            enabled: true,
            runs: 200,
          },
          viaIR: true,
          evmVersion: "cancun",
        },
      },
      {
        // Vendored CircuitBreaker (contracts/0.8.34/README.md). Settings mirror
        // upstream foundry.toml; `transient` storage requires cancun or later.
        version: "0.8.34",
        settings: {
          optimizer: {
            enabled: true,
            runs: 10000,
          },
          evmVersion: "cancun",
        },
      },
    ],
  },
  tracer: {
    tasks: ["watch"],
  },
  typechain: {
    outDir: "typechain-types",
    target: "ethers-v6",
    alwaysGenerateOverloads: false,
    externalArtifacts: ["externalArtifacts/*.json"],
    dontOverrideCompile: false,
  },
  watcher: {
    test: {
      tasks: [
        { command: "compile", params: { quiet: true } },
        { command: "test", params: { noCompile: true, testFiles: ["{path}"] } },
      ],
      files: ["./test/**/*"],
      clearOnStart: true,
      start: "echo Running tests...",
    },
  },
  mocha: {
    timeout: 20 * 60 * 1000, // 20 minutes
  },
  warnings: {
    "@aragon/**/*": {
      default: "off",
    },
    "contracts/0.4.24/template/aragon/**/*": {
      default: "off",
    },
    "contracts/*/mocks/**/*": {
      default: "off",
    },
    "test/*/contracts/**/*": {
      default: "off",
    },
    "contracts/common/interfaces/IQuotiLocator.sol": {
      default: "off",
    },
  },
  contractSizer: {
    alphaSort: false,
    disambiguatePaths: false,
    runOnCompile: process.env.SKIP_CONTRACT_SIZE ? false : true,
    strict: true,
    except: ["template", "mocks", "@aragon", "openzeppelin", "test"],
  },
};

export default config;
