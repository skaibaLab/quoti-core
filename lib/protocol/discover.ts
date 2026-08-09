import hre from "hardhat";

import {
  AccountingOracle,
  ICSModule,
  NodeOperatorsRegistry,
  Quoti,
  QuotiLocator,
  StakingRouter,
} from "typechain-types";

import { batch, log } from "lib";

import { getNetworkConfig, ProtocolNetworkConfig } from "./networks";
import {
  AragonContracts,
  ContractName,
  ContractType,
  CoreContracts,
  HashConsensusContracts,
  LoadedContract,
  ProtocolContracts,
  ProtocolSigners,
  StakingModuleContracts,
  WqtETHContracts,
} from "./types";

const guard = (address: string, env: string) => {
  if (!address) throw new Error(`${address} address is not set, please set it in the environment variables: ${env}`);
};

const getDiscoveryConfig = async () => {
  const config = await getNetworkConfig(hre.network.name);
  if (!config) {
    throw new Error(`Network ${hre.network.name} is not supported`);
  }

  const locatorAddress = config.get("locator");
  const agentAddress = config.get("agentAddress");
  const votingAddress = config.get("votingAddress");
  const easyTrackExecutorAddress = config.get("easyTrackAddress");

  guard(locatorAddress, config.env.locator);
  guard(agentAddress, config.env.agentAddress);
  guard(votingAddress, config.env.votingAddress);
  guard(easyTrackExecutorAddress, config.env.easyTrackAddress);

  log.debug("Discovery config", {
    "Network": hre.network.name,
    "Source": config.source,
    "Locator address": locatorAddress,
    "Agent address": agentAddress,
    "Voting address": votingAddress,
    "Easy track executor address": easyTrackExecutorAddress,
  });

  return config;
};

/**
 * Load contract by name and address.
 */
const loadContract = async <Name extends ContractName>(name: Name, address: string) => {
  const contract = (await hre.ethers.getContractAt(name, address)) as unknown as LoadedContract<ContractType<Name>>;
  contract.address = address;
  return contract;
};

/**
 * Load all Quoti protocol foundation contracts.
 */
const getCoreContracts = async (locator: LoadedContract<QuotiLocator>, config: ProtocolNetworkConfig) => {
  return (await batch({
    accountingOracle: loadContract(
      "AccountingOracle",
      config.get("accountingOracle") || (await locator.accountingOracle()),
    ),
    depositSecurityModule: loadContract(
      "DepositSecurityModule",
      config.get("depositSecurityModule") || (await locator.depositSecurityModule()),
    ),
    elRewardsVault: loadContract(
      "QuotiExecutionLayerRewardsVault",
      config.get("elRewardsVault") || (await locator.elRewardsVault()),
    ),
    legacyOracle: loadContract("LegacyOracle", config.get("legacyOracle") || (await locator.legacyOracle())),
    quoti: loadContract("Quoti", config.get("quoti") || (await locator.quoti())),
    oracleReportSanityChecker: loadContract(
      "OracleReportSanityChecker",
      config.get("oracleReportSanityChecker") || (await locator.oracleReportSanityChecker()),
    ),
    burner: loadContract("Burner", config.get("burner") || (await locator.burner())),
    stakingRouter: loadContract("StakingRouter", config.get("stakingRouter") || (await locator.stakingRouter())),
    validatorExitDelayVerifier: loadContract(
      "ValidatorExitDelayVerifier",
      config.get("validatorExitDelayVerifier") || (await locator.validatorExitDelayVerifier()),
    ),
    validatorsExitBusOracle: loadContract(
      "ValidatorsExitBusOracle",
      config.get("validatorsExitBusOracle") || (await locator.validatorsExitBusOracle()),
    ),
    triggerableWithdrawalsGateway: loadContract(
      "TriggerableWithdrawalsGateway",
      config.get("triggerableWithdrawalsGateway") || (await locator.triggerableWithdrawalsGateway()),
    ),
    withdrawalQueue: loadContract(
      "WithdrawalQueueERC721",
      config.get("withdrawalQueue") || (await locator.withdrawalQueue()),
    ),
    withdrawalVault: loadContract(
      "WithdrawalVault",
      config.get("withdrawalVault") || (await locator.withdrawalVault()),
    ),
    oracleDaemonConfig: loadContract(
      "OracleDaemonConfig",
      config.get("oracleDaemonConfig") || (await locator.oracleDaemonConfig()),
    ),
  })) as CoreContracts;
};

/**
 * Load Aragon contracts required for protocol.
 */
const getAragonContracts = async (quoti: LoadedContract<Quoti>, config: ProtocolNetworkConfig) => {
  const kernelAddress = config.get("kernel") || (await quoti.kernel());
  const kernel = await loadContract("Kernel", kernelAddress);
  return (await batch({
    kernel: new Promise((resolve) => resolve(kernel)), // Avoiding double loading
    acl: loadContract("ACL", config.get("acl") || (await kernel.acl())),
  })) as AragonContracts;
};

/**
 * Load staking modules contracts registered in the staking router.
 */
const getStakingModules = async (stakingRouter: LoadedContract<StakingRouter>, config: ProtocolNetworkConfig) => {
  const modules = await stakingRouter.getStakingModules();
  const [nor, sdvt, csm] = modules;

  const promises: { [key: string]: Promise<LoadedContract<NodeOperatorsRegistry | ICSModule>> } = {
    nor: loadContract("NodeOperatorsRegistry", config.get("nor") || nor.stakingModuleAddress),
  };

  if (sdvt) {
    promises.sdvt = loadContract("NodeOperatorsRegistry", config.get("sdvt") || sdvt.stakingModuleAddress);
  }

  if (csm) {
    promises.csm = loadContract("ICSModule", config.get("csm") || csm.stakingModuleAddress);
  }

  return (await batch(promises)) as StakingModuleContracts;
};

/**
 * Load HashConsensus contract for accounting oracle.
 */
const getHashConsensusContract = async (
  accountingOracle: LoadedContract<AccountingOracle>,
  config: ProtocolNetworkConfig,
) => {
  const hashConsensusAddress = config.get("hashConsensus") || (await accountingOracle.getConsensusContract());
  return (await batch({
    hashConsensus: loadContract("HashConsensus", hashConsensusAddress),
  })) as HashConsensusContracts;
};

/**
 * Load wqtETH contracts.
 * @notice wqtETH contract should be a part of the CoreContracts
 */
const getWqtEthContract = async (quotiAddress: string, config: ProtocolNetworkConfig) => {
  // FIX B / F-3: the soulbound fork does NOT deploy a WqtETH wrapper (it is a fund-loss trap, wired to
  // nothing). When the address is absent, point the (never-consumed) discovery entry at the qtETH
  // address so discovery does not revert — the fork WQ exposes no WSTETH() to fall back to.
  const wqtETHAddress = config.get("wqtETH") || quotiAddress;
  return (await batch({
    wqtETH: loadContract("WqtETH", wqtETHAddress),
  })) as WqtETHContracts;
};

export async function discover() {
  const networkConfig = await getDiscoveryConfig();
  const locator = await loadContract("QuotiLocator", networkConfig.get("locator"));
  const foundationContracts = await getCoreContracts(locator, networkConfig);

  const contracts = {
    locator,
    ...foundationContracts,
    ...(await getAragonContracts(foundationContracts.quoti, networkConfig)),
    ...(await getStakingModules(foundationContracts.stakingRouter, networkConfig)),
    ...(await getHashConsensusContract(foundationContracts.accountingOracle, networkConfig)),
    ...(await getWqtEthContract(foundationContracts.quoti.address, networkConfig)),
  } as ProtocolContracts;

  log.debug("Contracts discovered", {
    "Locator": locator.address,
    "Quoti": foundationContracts.quoti.address,
    "Accounting Oracle": foundationContracts.accountingOracle.address,
    "Hash Consensus": contracts.hashConsensus.address,
    "Execution Layer Rewards Vault": foundationContracts.elRewardsVault.address,
    "Withdrawal Queue": foundationContracts.withdrawalQueue.address,
    "Withdrawal Vault": foundationContracts.withdrawalVault.address,
    "Validator Exit Delay Verifier": foundationContracts.validatorExitDelayVerifier.address,
    "Validators Exit Bus Oracle": foundationContracts.validatorsExitBusOracle.address,
    "Oracle Daemon Config": foundationContracts.oracleDaemonConfig.address,
    "Oracle Report Sanity Checker": foundationContracts.oracleReportSanityChecker.address,
    "Staking Router": foundationContracts.stakingRouter.address,
    "Deposit Security Module": foundationContracts.depositSecurityModule.address,
    "NOR": contracts.nor.address,
    "sDVT": contracts.sdvt?.address ?? "not deployed",
    "Kernel": contracts.kernel.address,
    "ACL": contracts.acl.address,
    "Burner": foundationContracts.burner.address,
    "Legacy Oracle": foundationContracts.legacyOracle.address,
    "wqtETH": contracts.wqtETH.address,
    "Triggered Withdrawal Gateway": contracts.triggerableWithdrawalsGateway.address,
  });

  const signers = {
    agent: networkConfig.get("agentAddress"),
    voting: networkConfig.get("votingAddress"),
    easyTrack: networkConfig.get("easyTrackAddress"),
  } as ProtocolSigners;

  log.debug("Signers discovered", signers);

  return { contracts, signers };
}
