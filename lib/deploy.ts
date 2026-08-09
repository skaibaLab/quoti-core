import { ContractFactory, ContractTransactionReceipt, Signer } from "ethers";
import { ethers } from "hardhat";
import { FactoryOptions } from "hardhat/types";

import { QuotiLocator } from "typechain-types";

import { addContractHelperFields, DeployedContract, getContractPath, loadContract, LoadedContract } from "lib/contract";
import { formatGasUsed } from "lib/gas";
import { ConvertibleToString, cy, log, yl } from "lib/log";
import { incrementGasUsed, readNetworkState, Sk, updateObjectInState } from "lib/state-file";

const GAS_PRIORITY_FEE = process.env.GAS_PRIORITY_FEE || null;
const GAS_MAX_FEE = process.env.GAS_MAX_FEE || null;
const MAX_GAS_PRICE_GWEI = process.env.MAX_GAS_PRICE_GWEI || null;

const PROXY_CONTRACT_NAME = "OssifiableProxy";

// Per-tx fail-closed gas-price ceiling. No-op if MAX_GAS_PRICE_GWEI is unset.
// Reads the live provider fee and throws if it exceeds the ceiling, so a
// mid-deploy spike halts cleanly (resume to continue once gas drops).
async function assertGasCeiling(): Promise<void> {
  if (MAX_GAS_PRICE_GWEI === null) return;
  // In a dry-run/fork gas rehearsal we are not spending real ETH, so a live gas
  // spike must not abort the rehearsal.
  if (process.env.MODE === "forking" || process.env.DRY_RUN === "1") return;
  const fee = await ethers.provider.getFeeData();
  const effective = fee.maxFeePerGas ?? fee.gasPrice;
  if (effective === null) {
    throw new Error("MAX_GAS_PRICE_GWEI set but provider returned no fee data (failing closed)");
  }
  const curGwei = Number(ethers.formatUnits(effective, "gwei"));
  if (curGwei > Number(MAX_GAS_PRICE_GWEI)) {
    throw new Error(
      `Gas price ${curGwei} gwei exceeds MAX_GAS_PRICE_GWEI=${MAX_GAS_PRICE_GWEI}; aborting (resume to continue)`,
    );
  }
}

function eip1559Fees() {
  if (GAS_PRIORITY_FEE === null || GAS_MAX_FEE === null) {
    throw new Error('Must specify gas ENV vars: "GAS_PRIORITY_FEE" and "GAS_MAX_FEE" in gwei (like just "3")');
  }
  return {
    type: 2 as const,
    maxPriorityFeePerGas: ethers.parseUnits(String(GAS_PRIORITY_FEE), "gwei"),
    maxFeePerGas: ethers.parseUnits(String(GAS_MAX_FEE), "gwei"),
  };
}

type TxParams = {
  from: string;
  value?: bigint | string;
};

function logWithConstructorArgs(message: string, constructorArgs: ConvertibleToString[] = []) {
  if (constructorArgs.length > 0) {
    log.withArguments(`${message} with constructor args `, constructorArgs);
  } else {
    log(message);
  }
}

// Resume idempotency: returns true if `address` is a real, already-deployed
// address (non-empty, non-zero, well-formed). Used by the deploy helpers to skip
// re-deploying a contract whose address is already recorded in state — so a
// resumed step does not waste real ETH and does not orphan a fresh deployment.
function isDeployedAddress(address: unknown): address is string {
  if (typeof address !== "string" || address === "") return false;
  if (!ethers.isAddress(address)) return false;
  return address.toLowerCase() !== ethers.ZeroAddress.toLowerCase();
}

// Loads an already-deployed contract as a DeployedContract. The deployment-tx
// fields are not recoverable from state (the helpers never persisted them), so
// they are stamped empty; the single consumer (0030 deployBlock) tolerates this.
async function loadDeployed(artifactName: string, address: string): Promise<DeployedContract> {
  const contract = (await loadContract(artifactName, address)) as DeployedContract;
  contract.deploymentTx = "";
  contract.deploymentGasUsed = 0n;
  log(`Reusing already-deployed ${yl(artifactName)} at ${cy(address)} (resume: skipping deploy)`);
  return contract;
}

export async function makeTx(
  contract: LoadedContract,
  funcName: string,
  args: ConvertibleToString[],
  txParams: TxParams,
  withStateFile = true,
): Promise<ContractTransactionReceipt> {
  log.withArguments(`Call: ${yl(contract.name)}[${cy(contract.address)}].${yl(funcName)}`, args);

  await assertGasCeiling();
  const tx = await contract.getFunction(funcName)(...args, { ...txParams, ...eip1559Fees() });

  const receipt = await tx.wait();
  const gasUsed = receipt.gasUsed;
  incrementGasUsed(gasUsed, withStateFile);
  log(`  Gas used: ${formatGasUsed(gasUsed)}`);

  return receipt;
}

async function getDeployTxParams(deployer: string) {
  const deployerSigner = await ethers.provider.getSigner();
  if (deployer !== deployerSigner.address) {
    throw new Error("DEPLOYER set in ENV must correspond to the first signer of hardhat");
  }

  await assertGasCeiling();
  return eip1559Fees();
}

async function deployContractType2(
  artifactName: string,
  constructorArgs: unknown[],
  deployer: string,
  withStateFile = true,
  signerOrOptions?: Signer | FactoryOptions,
): Promise<DeployedContract> {
  const txParams = await getDeployTxParams(deployer);
  const factory = (await ethers.getContractFactory(artifactName, signerOrOptions)) as ContractFactory;
  const contract = await factory.deploy(...constructorArgs, txParams);
  const tx = contract.deploymentTransaction();
  if (!tx) {
    throw new Error(`Failed to send the deployment transaction for ${artifactName}`);
  }

  const receipt = await tx.wait();
  if (!receipt) {
    throw new Error(`Failed to wait till the transaction ${tx.hash} execution!`);
  }

  const gasUsed = receipt.gasUsed;
  incrementGasUsed(gasUsed, withStateFile);
  log(`  Gas used: ${formatGasUsed(gasUsed)}`);
  (contract as DeployedContract).deploymentGasUsed = gasUsed;
  (contract as DeployedContract).deploymentTx = tx.hash;

  await addContractHelperFields(contract, artifactName);

  return contract as DeployedContract;
}

export async function deployContract(
  artifactName: string,
  constructorArgs: unknown[],
  deployer: string,
  withStateFile = true,
  signerOrOptions?: Signer | FactoryOptions,
): Promise<DeployedContract> {
  const txParams = await getDeployTxParams(deployer);
  if (txParams.type !== 2) {
    throw new Error("Only EIP-1559 transactions (type 2) are supported");
  }

  return await deployContractType2(artifactName, constructorArgs, deployer, withStateFile, signerOrOptions);
}

export async function deployWithoutProxy(
  nameInState: Sk,
  artifactName: string,
  deployer: string,
  constructorArgs: ConvertibleToString[] = [],
  addressFieldName = "address",
  withStateFile = true,
): Promise<DeployedContract> {
  // Resume idempotency: skip if already deployed and recorded in state.
  if (withStateFile) {
    const existing = readNetworkState()[nameInState]?.[addressFieldName];
    if (isDeployedAddress(existing)) {
      return loadDeployed(artifactName, existing);
    }
  }

  logWithConstructorArgs(`Deploying: ${yl(artifactName)} (without proxy)`, constructorArgs);

  const contract = await deployContract(artifactName, constructorArgs, deployer, withStateFile);

  if (withStateFile) {
    const contractPath = await getContractPath(artifactName);
    updateObjectInState(nameInState, {
      contract: contractPath,
      [addressFieldName]: contract.address,
      constructorArgs,
    });
  }

  return contract;
}

export async function deployImplementation(
  nameInState: Sk,
  artifactName: string,
  deployer: string,
  constructorArgs: ConvertibleToString[] = [],
  signerOrOptions?: Signer | FactoryOptions,
  withStateFile = true,
): Promise<DeployedContract> {
  // Resume idempotency: skip if this implementation is already deployed.
  if (withStateFile) {
    const existing = readNetworkState()[nameInState]?.implementation?.address;
    if (isDeployedAddress(existing)) {
      return loadDeployed(artifactName, existing);
    }
  }

  logWithConstructorArgs(`Deploying implementation: ${yl(artifactName)}`, constructorArgs);

  const contract = await deployContract(artifactName, constructorArgs, deployer, withStateFile, signerOrOptions);

  if (withStateFile) {
    updateObjectInState(nameInState, {
      implementation: {
        contract: contract.contractPath,
        address: contract.address,
        constructorArgs: constructorArgs,
      },
    });
  }

  return contract;
}

export async function deployBehindOssifiableProxy(
  nameInState: Sk,
  artifactName: string,
  proxyOwner: string,
  deployer: string,
  constructorArgs: ConvertibleToString[] = [],
  implementation: null | string = null,
  withStateFile = true,
  signerOrOptions?: Signer | FactoryOptions,
) {
  // Resume idempotency: if the proxy is already deployed, skip impl + proxy
  // entirely and return the existing proxy instance.
  if (withStateFile) {
    const existingProxy = readNetworkState()[nameInState]?.proxy?.address;
    if (isDeployedAddress(existingProxy)) {
      return loadDeployed(PROXY_CONTRACT_NAME, existingProxy);
    }
  }

  if (implementation !== null) {
    log(`Using pre-deployed implementation of ${yl(artifactName)}: ${cy(implementation)}`);
  } else if (withStateFile && isDeployedAddress(readNetworkState()[nameInState]?.implementation?.address)) {
    // Resume idempotency: impl already deployed (and persisted below) but the
    // proxy deploy had not completed — reuse the impl, only (re)deploy the proxy.
    implementation = readNetworkState()[nameInState].implementation.address as string;
    log(`Reusing already-deployed implementation of ${yl(artifactName)}: ${cy(implementation)} (resume)`);
  } else {
    logWithConstructorArgs(`Deploying implementation: ${yl(artifactName)} (with proxy)`, constructorArgs);
    const contract = await deployContract(artifactName, constructorArgs, deployer, withStateFile, signerOrOptions);
    implementation = contract.address;
    // Persist the impl BEFORE deploying the proxy, so a crash between the two
    // deploys is resumable (impl reused above instead of re-deployed/orphaned).
    if (withStateFile) {
      updateObjectInState(nameInState, {
        implementation: {
          contract: await getContractPath(artifactName),
          address: implementation,
          constructorArgs: constructorArgs,
        },
      });
    }
  }

  const proxyConstructorArgs = [implementation, proxyOwner, "0x"];
  log.withArguments(
    `Deploying ${yl(PROXY_CONTRACT_NAME)} for ${yl(artifactName)} with constructor args `,
    proxyConstructorArgs,
  );

  const proxy = await deployContract(PROXY_CONTRACT_NAME, proxyConstructorArgs, deployer, withStateFile);

  if (withStateFile) {
    updateObjectInState(nameInState, {
      proxy: {
        contract: await getContractPath(PROXY_CONTRACT_NAME),
        address: proxy.address,
        constructorArgs: proxyConstructorArgs,
      },
      implementation: {
        contract: await getContractPath(artifactName),
        address: implementation,
        constructorArgs: constructorArgs,
      },
    });
  }

  return proxy;
}

export async function updateProxyImplementation(
  nameInState: Sk,
  artifactName: string,
  proxyAddress: string,
  proxyOwner: string,
  constructorArgs: unknown[],
  withStateFile = true,
) {
  logWithConstructorArgs(
    `Upgrading proxy ${cy(proxyAddress)} to new implementation: ${yl(artifactName)}`,
    constructorArgs as ConvertibleToString[],
  );

  const implementation = await deployContract(artifactName, constructorArgs, proxyOwner, withStateFile);

  const proxy = await loadContract(PROXY_CONTRACT_NAME, proxyAddress);
  await makeTx(proxy, "proxy__upgradeTo", [implementation.address], { from: proxyOwner });

  if (withStateFile) {
    updateObjectInState(nameInState, {
      implementation: {
        contract: implementation.contractPath,
        address: implementation.address,
        constructorArgs: constructorArgs,
      },
    });
  }
}

async function getLocatorConfig(locatorAddress: string) {
  const locator = await ethers.getContractAt("QuotiLocator", locatorAddress);

  const addresses = [
    "accountingOracle",
    "depositSecurityModule",
    "elRewardsVault",
    "legacyOracle",
    "quoti",
    "oracleReportSanityChecker",
    "postTokenRebaseReceiver",
    "burner",
    "stakingRouter",
    "treasury",
    "validatorsExitBusOracle",
    "withdrawalQueue",
    "withdrawalVault",
    "oracleDaemonConfig",
    "validatorExitDelayVerifier",
    "triggerableWithdrawalsGateway",
  ] as (keyof QuotiLocator.ConfigStruct)[];

  const configPromises = addresses.map((name) => locator[name]());

  const config = await Promise.all(configPromises);

  return Object.fromEntries(addresses.map((n, i) => [n, config[i]])) as QuotiLocator.ConfigStruct;
}

export async function deployQuotiLocatorImplementation(
  locatorAddress: string,
  configUpdate = {},
  proxyOwner: string,
  withStateFile = true,
) {
  const config = await getLocatorConfig(locatorAddress);
  const updated = { ...config, ...configUpdate };

  await updateProxyImplementation(
    Sk.quotiLocator,
    "QuotiLocator",
    locatorAddress,
    proxyOwner,
    [updated],
    withStateFile,
  );
}
