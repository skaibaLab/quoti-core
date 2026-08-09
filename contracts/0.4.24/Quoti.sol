// SPDX-FileCopyrightText: 2026 Quoti <info@quoti.org>
// SPDX-License-Identifier: GPL-3.0

/* See contracts/COMPILERS.md */
pragma solidity 0.4.24;

import "@aragon/os/contracts/apps/AragonApp.sol";
import "@aragon/os/contracts/lib/math/SafeMath.sol";

import "../common/interfaces/IQuotiLocator.sol";
import "../common/interfaces/IBurner.sol";

import "./lib/StakeLimitUtils.sol";
import "./lib/QuotiOracleReportLib.sol";
import "../common/lib/Math256.sol";

import "./QtETHPermit.sol";

import "./utils/Versioned.sol";

interface IPostTokenRebaseReceiver {
    function handlePostTokenRebase(
        uint256 _reportTimestamp,
        uint256 _timeElapsed,
        uint256 _preTotalShares,
        uint256 _preTotalEther,
        uint256 _postTotalShares,
        uint256 _postTotalEther,
        uint256 _sharesMintedAsFees
    ) external;
}

interface IOracleReportSanityChecker {
    function checkAccountingOracleReport(
        uint256 _timeElapsed,
        uint256 _preCLBalance,
        uint256 _postCLBalance,
        uint256 _withdrawalVaultBalance,
        uint256 _elRewardsVaultBalance,
        uint256 _sharesRequestedToBurn,
        uint256 _preCLValidators,
        uint256 _postCLValidators
    ) external view;

    function smoothenTokenRebase(
        uint256 _preTotalPooledEther,
        uint256 _preTotalShares,
        uint256 _preCLBalance,
        uint256 _postCLBalance,
        uint256 _withdrawalVaultBalance,
        uint256 _elRewardsVaultBalance,
        uint256 _sharesRequestedToBurn,
        uint256 _etherToLockForWithdrawals,
        uint256 _newSharesToBurnForWithdrawals
    ) external view returns (
        uint256 withdrawals,
        uint256 elRewards,
        uint256 simulatedSharesToBurn,
        uint256 sharesToBurn
    );

    function checkWithdrawalQueueOracleReport(
        uint256 _lastFinalizableRequestId,
        uint256 _reportTimestamp
    ) external view;

    function checkSimulatedShareRate(
        uint256 _postTotalPooledEther,
        uint256 _postTotalShares,
        uint256 _etherLockedOnWithdrawalQueue,
        uint256 _sharesBurntDueToWithdrawals,
        uint256 _simulatedShareRate
    ) external view;
}

interface IQuotiExecutionLayerRewardsVault {
    function withdrawRewards(uint256 _maxAmount) external returns (uint256 amount);
}

interface IWithdrawalVault {
    function withdrawWithdrawals(uint256 _amount) external;
}

interface IStakingRouter {
    function deposit(
        uint256 _depositsCount,
        uint256 _stakingModuleId,
        bytes _depositCalldata
    ) external payable;

    function getStakingRewardsDistribution()
        external
        view
        returns (
            address[] memory recipients,
            uint256[] memory stakingModuleIds,
            uint96[] memory stakingModuleFees,
            uint96 totalFee,
            uint256 precisionPoints
        );

    function getWithdrawalCredentials() external view returns (bytes32);

    function reportRewardsMinted(uint256[] _stakingModuleIds, uint256[] _totalShares) external;

    function getTotalFeeE4Precision() external view returns (uint16 totalFee);

    function getStakingFeeAggregateDistributionE4Precision() external view returns (
        uint16 modulesFee, uint16 treasuryFee
    );

    function getStakingModuleMaxDepositsCount(uint256 _stakingModuleId, uint256 _maxDepositsValue)
        external
        view
        returns (uint256);

    function TOTAL_BASIS_POINTS() external view returns (uint256);
}

interface IWithdrawalQueue {
    // This interface intentionally exposes only view methods: unfinalizedQtETH()
    // and isBunkerModeActive(), consulted by canDeposit() and getDepositableEther().
    function unfinalizedQtETH() external view returns (uint256);

    function isBunkerModeActive() external view returns (bool);
}




/**
* @title Liquid staking pool implementation
*
* Quoti is an Ethereum liquid staking protocol solving the problem of frozen staked ether on Consensus Layer
* being unavailable for transfers and DeFi on Execution Layer.
*
* Since balances of all token holders change when the amount of total pooled Ether
* changes, this token cannot fully implement ERC20 standard: it only emits `Transfer`
* events upon explicit transfer between holders. In contrast, when Quoti oracle reports
* rewards, no Transfer events are generated: doing so would require emitting an event
* for each token holder and thus running an unbounded loop.
*
* ---
* NB: Order of inheritance must preserve the structured storage layout of the previous versions.
*
* @dev Quoti is derived from `QtETHPermit` that has a structured storage:
* SLOT 0: mapping (address => uint256) private shares (`QtETH`)
* SLOT 1: mapping (address => mapping (address => uint256)) private allowances (`QtETH`)
* SLOT 2: mapping(address => uint256) internal noncesByAddress (`QtETHPermit`)
*
* `Versioned` and `AragonApp` both don't have the pre-allocated structured storage.
*/
contract Quoti is Versioned, QtETHPermit, AragonApp {
    using SafeMath for uint256;
    using UnstructuredStorage for bytes32;
    using StakeLimitUnstructuredStorage for bytes32;
    using StakeLimitUtils for StakeLimitState.Data;

    /// ACL
    bytes32 public constant PAUSE_ROLE =
        0x139c2898040ef16910dc9f44dc697df79363da767d8bc92f2e310312b816e46d; // keccak256("PAUSE_ROLE");
    bytes32 public constant RESUME_ROLE =
        0x2fc10cc8ae19568712f7a176fb4978616a610650813c9d05326c34abb62749c7; // keccak256("RESUME_ROLE");
    bytes32 public constant STAKING_PAUSE_ROLE =
        0x84ea57490227bc2be925c684e2a367071d69890b629590198f4125a018eb1de8; // keccak256("STAKING_PAUSE_ROLE")
    bytes32 public constant STAKING_CONTROL_ROLE =
        0xa42eee1333c0758ba72be38e728b6dadb32ea767de5b4ddbaea1dae85b1b051f; // keccak256("STAKING_CONTROL_ROLE")
    bytes32 public constant UNSAFE_CHANGE_DEPOSITED_VALIDATORS_ROLE =
        0xe6dc5d79630c61871e99d341ad72c5a052bed2fc8c79e5a4480a7cd31117576c; // keccak256("UNSAFE_CHANGE_DEPOSITED_VALIDATORS_ROLE")
    // Role gating the buffer-withdrawal-portion admin setter.
    bytes32 public constant SET_BUFFER_WITHDRAWAL_PORTION_ROLE =
        0x1dade6567ace4df885c82cb6fd537adac5da13c7c50cc5603e44fa14c04686f8; // keccak256("SET_BUFFER_WITHDRAWAL_PORTION_ROLE")
    // Role gating module-reward share forwarding (soulbound-preserving; debit is
    // hard-wired to msg.sender). Held by staking modules (e.g. NOR) only.
    bytes32 public constant DISTRIBUTE_MODULE_REWARDS_ROLE =
        0xae0ef42f577160024452e2d9192feb4806bfd768b4fbfbec05f79983a02ebc24; // keccak256("DISTRIBUTE_MODULE_REWARDS_ROLE")
    uint256 private constant DEPOSIT_SIZE = 32 ether;

    /// Basis-point denominator for BUFFER_WITHDRAWAL_PORTION_BPS.
    uint256 internal constant BUFFER_PORTION_BPS_BASE = 10000;

    /// @dev storage slot position for the Quoti protocol contracts locator
    bytes32 internal constant QUOTI_LOCATOR_POSITION =
        0xc685365bdacb5b9942437e0749f84d5228c9aa3c79c5dc39f0a8640860f9a893; // keccak256("quoti.Quoti.quotiLocator")
    /// @dev storage slot position of the staking rate limit structure
    bytes32 internal constant STAKING_STATE_POSITION =
        0xc267fa4c75140be83d65cfa18d3360efe62063841c109675a9eb180c0fdbec96; // keccak256("quoti.Quoti.stakeLimit");
    /// @dev amount of Ether (on the current Ethereum side) buffered on this smart contract balance
    bytes32 internal constant BUFFERED_ETHER_POSITION =
        0xebcd5ad6503debde6f66176f91c93481347db4f2327633056fe2a941e3d3ed48; // keccak256("quoti.Quoti.bufferedEther");
    /// @dev number of deposited validators (incrementing counter of deposit operations).
    bytes32 internal constant DEPOSITED_VALIDATORS_POSITION =
        0x80ed16bc9d09379c14731d1702b49c90e568f3e51f12d3588cbd159c7f8ca41d; // keccak256("quoti.Quoti.depositedValidators");
    /// @dev total amount of ether on Consensus Layer (sum of all the balances of Quoti validators)
    // "beacon" in the `keccak256()` parameter is staying here for compatibility reason
    bytes32 internal constant CL_BALANCE_POSITION =
        0xbd433696ab520e0984e46b400f56b9e1bda01b2cd125caaed281e5b99826f409; // keccak256("quoti.Quoti.beaconBalance");
    /// @dev number of Quoti's validators available in the Consensus Layer state
    // "beacon" in the `keccak256()` parameter is staying here for compatibility reason
    bytes32 internal constant CL_VALIDATORS_POSITION =
        0x3c52e896aefafa6f53a4ddcca5b7c82f795857f19206049c8c0436516edf1eb9; // keccak256("quoti.Quoti.beaconValidators");
    /// @dev Cumulative total of execution layer rewards received by the Quoti contract. Exposed for reporting only; not consumed by any protocol calculation.
    bytes32 internal constant TOTAL_EL_REWARDS_COLLECTED_POSITION =
        0x85c38ac796ea90a0aa31f013d5abacdd0093383b65ea9d1c6178c990d6494102; // keccak256("quoti.Quoti.totalELRewardsCollected");

    /// @dev Basis points of `_getBufferedEther()` that
    /// `_collectRewardsAndProcessWithdrawals` may spend on withdrawal-queue
    /// finalisation in addition to the ether freshly collected during the report
    /// (withdrawals and execution layer rewards). Defaults to 0 (collected ether
    /// only). Admin-tunable up to BUFFER_PORTION_BPS_BASE via
    /// setBufferWithdrawalPortionBps.
    bytes32 internal constant BUFFER_WITHDRAWAL_PORTION_BPS_POSITION =
        0x5ed93bf946a453365e894a135cfd0e9de549dd5683678cc2dea82ec20ad37fd1;

    // Staking was paused (don't accept user's ether submits)
    event StakingPaused();
    // Staking was resumed (accept user's ether submits)
    event StakingResumed();

    // InsolvencyPauseSet is declared and emitted in QuotiOracleReportLib; under
    // DELEGATECALL it surfaces as a Quoti event. The pause itself reuses the
    // staking-pause primitive.
    // Staking limit was set (rate limits user's submits)
    event StakingLimitSet(uint256 maxStakeLimit, uint256 stakeLimitIncreasePerBlock);
    // Staking limit was removed
    event StakingLimitRemoved();

    // Emits when validators number delivered by the oracle
    event CLValidatorsUpdated(
        uint256 indexed reportTimestamp,
        uint256 preCLValidators,
        uint256 postCLValidators
    );

    // Emits when var at `DEPOSITED_VALIDATORS_POSITION` changed
    event DepositedValidatorsChanged(
        uint256 depositedValidators
    );

    // Emits when oracle accounting report processed
    event ETHDistributed(
        uint256 indexed reportTimestamp,
        uint256 preCLBalance,
        uint256 postCLBalance,
        uint256 withdrawalsWithdrawn,
        uint256 executionLayerRewardsWithdrawn,
        uint256 postBufferedEther
    );

    // Emits when token rebased (total supply and/or total shares were changed)
    event TokenRebased(
        uint256 indexed reportTimestamp,
        uint256 timeElapsed,
        uint256 preTotalShares,
        uint256 preTotalEther,
        uint256 postTotalShares,
        uint256 postTotalEther,
        uint256 sharesMintedAsFees
    );

    // Quoti locator set
    event QuotiLocatorSet(address quotiLocator);

    // The amount of ETH withdrawn from QuotiExecutionLayerRewardsVault to Quoti
    event ELRewardsReceived(uint256 amount);

    // The amount of ETH withdrawn from WithdrawalVault to Quoti
    event WithdrawalsReceived(uint256 amount);

    // Records a deposit made by a user
    event Submitted(address indexed sender, uint256 amount, address referral);

    // The `amount` of ether was sent to the deposit_contract.deposit function
    event Unbuffered(uint256 amount);

    // Buffer-withdrawal-portion basis points changed.
    event BufferWithdrawalPortionBpsSet(uint256 bps);


    // Effective-TPE companion event to TokenRebased so
    // integrators don't have to subtract unharvestedBC off-chain.
    event TokenRebasedEffective(
        uint256 indexed reportTimestamp,
        uint256 preEffectiveTPE,
        uint256 postEffectiveTPE,
        uint256 preTotalShares,
        uint256 postTotalShares,
        uint256 unharvestedBCBucket
    );

    /**
    * @dev As AragonApp, Quoti contract must be initialized with following variables:
    *      NB: by default, staking and the whole Quoti pool are in paused state
    *
    * The contract's balance must be non-zero to allow initial holder bootstrap.
    *
    * @param _quotiLocator quoti locator contract
    * @param _eip712QtETH eip712 helper contract for QtETH
    */
    function initialize(address _quotiLocator, address _eip712QtETH)
        public
        payable
        onlyInit
    {
        _bootstrapInitialHolder();
        _initialize_v2(_quotiLocator, _eip712QtETH);
        initialized();
    }

    /**
     * initializer for the Quoti version "2"
     */
    function _initialize_v2(address _quotiLocator, address _eip712QtETH) internal {
        _setContractVersion(2);

        QUOTI_LOCATOR_POSITION.setStorageAddress(_quotiLocator);
        _initializeEIP712QtETH(_eip712QtETH);

        // No WithdrawalQueue->Burner allowance is granted: under the direct-burn
        // model the Burner never transfers qtETH from the WithdrawalQueue, so an
        // allowance is unnecessary, and QtETH v2 does not expose _approve.


        // Initialise accBCMultiplier to MULTIPLIER_RAY (RAY = 1.0) on first run.
        // The getter already returns RAY when the slot is zero, so this write is not
        // required for correctness; it sets an explicit starting value for the first
        // oracle report's BCRewardAccumulatorUpdated event and warms the slot for
        // cheaper subsequent reads.
        // The `== 0` guard is idempotent: a re-run of _initialize_v2 must not
        // overwrite a multiplier that has already grown above RAY across past reports.
        if (ACC_BC_MULTIPLIER_POSITION.getStorageUint256() == 0) {
            ACC_BC_MULTIPLIER_POSITION.setStorageUint256(MULTIPLIER_RAY);
        }

        emit QuotiLocatorSet(_quotiLocator);
    }

    /**
     * @notice A function to finalize upgrade to v2 (from v1). Can be called only once
     * @dev Value "1" in CONTRACT_VERSION_POSITION is skipped due to change in numbering
     *
     * The initial protocol token holder must exist.
     */
    function finalizeUpgrade_v2(address _quotiLocator, address _eip712QtETH) external {
        _checkContractVersion(0);
        require(hasInitialized(), "NOT_INITIALIZED");

        require(_quotiLocator != address(0), "QUOTI_LOCATOR_ZERO_ADDRESS");
        require(_eip712QtETH != address(0), "EIP712_STETH_ZERO_ADDRESS");

        require(_sharesOf(INITIAL_TOKEN_HOLDER) != 0, "INITIAL_HOLDER_EXISTS");

        _initialize_v2(_quotiLocator, _eip712QtETH);
    }


    /**
     * @notice Stops accepting new Ether to the protocol
     *
     * @dev While accepting new Ether is stopped, calls to the `submit` function,
     * as well as to the default payable function, will revert.
     *
     * Emits `StakingPaused` event.
     */
    function pauseStaking() external {
        _auth(STAKING_PAUSE_ROLE);

        _pauseStaking();
    }

    /**
     * @notice Resumes accepting new Ether to the protocol (if `pauseStaking` was called previously)
     * NB: Staking could be rate-limited by imposing a limit on the stake amount
     * at each moment in time, see `setStakingLimit()` and `removeStakingLimit()`
     *
     * @dev Preserves staking limit if it was set previously
     *
     * Emits `StakingResumed` event
     */
    function resumeStaking() external {
        _auth(STAKING_CONTROL_ROLE);
        require(hasInitialized(), "NOT_INITIALIZED");

        _resumeStaking();
    }

    /**
     * @notice Sets the staking rate limit
     *
     * ▲ Stake limit
     * │.....  .....   ........ ...            ....     ... Stake limit = max
     * │      .       .        .   .   .      .    . . .
     * │     .       .              . .  . . .      . .
     * │            .                .  . . .
     * │──────────────────────────────────────────────────> Time
     * │     ^      ^          ^   ^^^  ^ ^ ^     ^^^ ^     Stake events
     *
     * @dev Reverts if:
     * - `_maxStakeLimit` == 0
     * - `_maxStakeLimit` >= 2^96
     * - `_maxStakeLimit` < `_stakeLimitIncreasePerBlock`
     * - `_maxStakeLimit` / `_stakeLimitIncreasePerBlock` >= 2^32 (only if `_stakeLimitIncreasePerBlock` != 0)
     *
     * Emits `StakingLimitSet` event
     *
     * @param _maxStakeLimit max stake limit value
     * @param _stakeLimitIncreasePerBlock stake limit increase per single block
     */
    function setStakingLimit(uint256 _maxStakeLimit, uint256 _stakeLimitIncreasePerBlock) external {
        _auth(STAKING_CONTROL_ROLE);

        STAKING_STATE_POSITION.setStorageStakeLimitStruct(
            STAKING_STATE_POSITION.getStorageStakeLimitStruct().setStakingLimit(_maxStakeLimit, _stakeLimitIncreasePerBlock)
        );

        emit StakingLimitSet(_maxStakeLimit, _stakeLimitIncreasePerBlock);
    }

    /**
     * @notice Removes the staking rate limit
     *
     * Emits `StakingLimitRemoved` event
     */
    function removeStakingLimit() external {
        _auth(STAKING_CONTROL_ROLE);

        STAKING_STATE_POSITION.setStorageStakeLimitStruct(STAKING_STATE_POSITION.getStorageStakeLimitStruct().removeStakingLimit());

        emit StakingLimitRemoved();
    }

    /**
     * @notice Check staking state: whether it's paused or not
     */
    function isStakingPaused() external view returns (bool) {
        return STAKING_STATE_POSITION.getStorageStakeLimitStruct().isStakingPaused();
    }


    /**
     * @notice Returns how much Ether can be staked in the current block
     * @dev Special return values:
     * - 2^256 - 1 if staking is unlimited;
     * - 0 if staking is paused or if limit is exhausted.
     */
    function getCurrentStakeLimit() external view returns (uint256) {
        return _getCurrentStakeLimit(STAKING_STATE_POSITION.getStorageStakeLimitStruct());
    }

    /**
     * @notice Returns full info about current stake limit params and state
     * @dev Might be used for the advanced integration requests.
     * @return isStakingPaused staking pause state (equivalent to return of isStakingPaused())
     * @return isStakingLimitSet whether the stake limit is set
     * @return currentStakeLimit current stake limit (equivalent to return of getCurrentStakeLimit())
     * @return maxStakeLimit max stake limit
     * @return maxStakeLimitGrowthBlocks blocks needed to restore max stake limit from the fully exhausted state
     * @return prevStakeLimit previously reached stake limit
     * @return prevStakeBlockNumber previously seen block number
     */
    function getStakeLimitFullInfo()
        external
        view
        returns (
            bool isStakingPaused,
            bool isStakingLimitSet,
            uint256 currentStakeLimit,
            uint256 maxStakeLimit,
            uint256 maxStakeLimitGrowthBlocks,
            uint256 prevStakeLimit,
            uint256 prevStakeBlockNumber
        )
    {
        StakeLimitState.Data memory stakeLimitData = STAKING_STATE_POSITION.getStorageStakeLimitStruct();

        isStakingPaused = stakeLimitData.isStakingPaused();
        isStakingLimitSet = stakeLimitData.isStakingLimitSet();

        currentStakeLimit = _getCurrentStakeLimit(stakeLimitData);

        maxStakeLimit = stakeLimitData.maxStakeLimit;
        maxStakeLimitGrowthBlocks = stakeLimitData.maxStakeLimitGrowthBlocks;
        prevStakeLimit = stakeLimitData.prevStakeLimit;
        prevStakeBlockNumber = stakeLimitData.prevStakeBlockNumber;
    }

    /**
    * @notice Send funds to the pool
    * @dev Users are able to submit their funds by transacting to the fallback function.
    * Unlike vanilla Ethereum Deposit contract, accepting only 32-Ether transactions, Quoti
    * accepts payments of any size. Submitted Ethers are stored in Buffer until someone calls
    * deposit() and pushes them to the Ethereum Deposit contract.
    */
    // solhint-disable-next-line no-complex-fallback
    function() external payable {
        // protection against accidental submissions by calling non-existent function
        require(msg.data.length == 0, "NON_EMPTY_DATA");
        _submit(0);
    }

    /**
     * @notice Send funds to the pool with optional _referral parameter
     * @dev This function is alternative way to submit funds. Supports optional referral address.
     * @return Amount of QtETH shares generated
     */
    function submit(address _referral) external payable returns (uint256) {
        return _submit(_referral);
    }

    /**
     * @notice A payable function for execution layer rewards. Can be called only by `ExecutionLayerRewardsVault`
     * @dev We need a dedicated function because funds received by the default payable function
     * are treated as a user deposit
     */
    function receiveELRewards() external payable {
        require(msg.sender == getQuotiLocator().elRewardsVault());

        TOTAL_EL_REWARDS_COLLECTED_POSITION.setStorageUint256(getTotalELRewardsCollected().add(msg.value));

        emit ELRewardsReceived(msg.value);
    }

    /**
    * @notice A payable function for withdrawals acquisition. Can be called only by `WithdrawalVault`
    * @dev We need a dedicated function because funds received by the default payable function
    * are treated as a user deposit
    */
    function receiveWithdrawals() external payable {
        require(msg.sender == getQuotiLocator().withdrawalVault());

        emit WithdrawalsReceived(msg.value);
    }

    /**
     * @notice Stop pool routine operations
     */
    function stop() external {
        _auth(PAUSE_ROLE);

        _stop();
        _pauseStaking();
    }

    /**
     * @notice Resume pool routine operations
     * @dev Staking is resumed after this call using the previously set limits (if any)
     */
    function resume() external {
        _auth(RESUME_ROLE);

        _resume();
        _resumeStaking();
    }

    /**
     * The structure is used to aggregate the `handleOracleReport` provided data.
     * @dev Using the in-memory structure addresses `stack too deep` issues.
     */
    struct OracleReportedData {
        // Oracle timings
        uint256 reportTimestamp;
        uint256 timeElapsed;
        // CL values
        uint256 clValidators;
        uint256 postCLBalance;
        // EL values
        uint256 withdrawalVaultBalance;
        uint256 elRewardsVaultBalance;
        uint256 sharesRequestedToBurn;
        // Decision about withdrawals processing
        uint256[] withdrawalFinalizationBatches;
        uint256 simulatedShareRate;
    }

    /**
     * The structure is used to preload the contract using `getQuotiLocator()` via single call
     */
    struct OracleReportContracts {
        address accountingOracle;
        address elRewardsVault;
        address oracleReportSanityChecker;
        address burner;
        address withdrawalQueue;
        address withdrawalVault;
        address postTokenRebaseReceiver;
    }

    /**
    * @notice Updates accounting stats, collects EL rewards and distributes collected rewards
    *         if beacon balance increased, performs withdrawal requests finalization
    * @dev periodically called by the AccountingOracle contract
    *
    * @param _reportTimestamp the moment of the oracle report calculation
    * @param _timeElapsed seconds elapsed since the previous report calculation
    * @param _clValidators number of Quoti validators on Consensus Layer
    * @param _clBalance sum of all Quoti validators' balances on Consensus Layer
    * @param _withdrawalVaultBalance withdrawal vault balance on Execution Layer at `_reportTimestamp`
    * @param _elRewardsVaultBalance elRewards vault balance on Execution Layer at `_reportTimestamp`
    * @param _sharesRequestedToBurn shares requested to burn through Burner at `_reportTimestamp`
    * @param _withdrawalFinalizationBatches the ascendingly-sorted array of withdrawal request IDs obtained by calling
    * WithdrawalQueue.calculateFinalizationBatches. Empty array means that no withdrawal requests should be finalized
    * @param _simulatedShareRate share rate that was simulated by oracle when the report data created (1e27 precision)
    *
    * NB: `_simulatedShareRate` should be calculated off-chain by calling the method with `eth_call` JSON-RPC API
    * while passing empty `_withdrawalFinalizationBatches` and `_simulatedShareRate` == 0, plugging the returned values
    * to the following formula: `_simulatedShareRate = (postTotalPooledEther * 1e27) / postTotalShares`
    *
    * @return postRebaseAmounts[0]: `postTotalPooledEther` amount of ether in the protocol after report
    * @return postRebaseAmounts[1]: `postTotalShares` amount of shares in the protocol after report
    * @return postRebaseAmounts[2]: `withdrawals` withdrawn from the withdrawals vault
    * @return postRebaseAmounts[3]: `elRewards` withdrawn from the execution layer rewards vault
    */
    function handleOracleReport(
        // Oracle timings
        uint256 _reportTimestamp,
        uint256 _timeElapsed,
        // CL values
        uint256 _clValidators,
        uint256 _clBalance,
        // EL values
        uint256 _withdrawalVaultBalance,
        uint256 _elRewardsVaultBalance,
        uint256 _sharesRequestedToBurn,
        // Decision about withdrawals processing
        uint256[] _withdrawalFinalizationBatches,
        uint256 _simulatedShareRate
    ) external returns (uint256[4] postRebaseAmounts) {
        _whenNotStopped();

        return _handleOracleReport(
            OracleReportedData(
                _reportTimestamp,
                _timeElapsed,
                _clValidators,
                _clBalance,
                _withdrawalVaultBalance,
                _elRewardsVaultBalance,
                _sharesRequestedToBurn,
                _withdrawalFinalizationBatches,
                _simulatedShareRate
            )
        );
    }

    /**
     * @notice Unsafely change deposited validators
     *
     * The method unsafely changes deposited validator counter.
     * Can be required when onboarding external validators to Quoti
     * (i.e., had deposited before and rotated their type-0x00 withdrawal credentials to Quoti)
     *
     * @param _newDepositedValidators new value
     */
    function unsafeChangeDepositedValidators(uint256 _newDepositedValidators) external {
        _auth(UNSAFE_CHANGE_DEPOSITED_VALIDATORS_ROLE);

        DEPOSITED_VALIDATORS_POSITION.setStorageUint256(_newDepositedValidators);

        emit DepositedValidatorsChanged(_newDepositedValidators);
    }

    /**
    * @notice Get the amount of Ether temporary buffered on this contract balance
    * @dev Buffered balance is kept on the contract from the moment the funds are received from user
    * until the moment they are actually sent to the official Deposit contract.
    * @return amount of buffered funds in wei
    */
    function getBufferedEther() external view returns (uint256) {
        return _getBufferedEther();
    }

    /**
     * @notice Get total amount of execution layer rewards collected to Quoti contract
     * @dev Ether got through QuotiExecutionLayerRewardsVault is kept on this contract's balance the same way
     * as other buffered Ether is kept (until it gets deposited)
     * @return amount of funds received as execution layer rewards in wei
     */
    function getTotalELRewardsCollected() public view returns (uint256) {
        return TOTAL_EL_REWARDS_COLLECTED_POSITION.getStorageUint256();
    }

    /**
     * @notice Gets authorized oracle address
     * @return address of oracle contract
     */
    function getQuotiLocator() public view returns (IQuotiLocator) {
        return IQuotiLocator(QUOTI_LOCATOR_POSITION.getStorageAddress());
    }

    /**
    * @notice Returns the key values related to Consensus Layer side of the contract. It historically contains beacon
    * @return depositedValidators - number of deposited validators from Quoti contract side
    * @return beaconValidators - number of Quoti validators visible on Consensus Layer, reported by oracle
    * @return beaconBalance - total amount of ether on the Consensus Layer side (sum of all the balances of Quoti validators)
    *
    * @dev `beacon` in naming still here for historical reasons
    */
    function getBeaconStat() external view returns (uint256 depositedValidators, uint256 beaconValidators, uint256 beaconBalance) {
        depositedValidators = DEPOSITED_VALIDATORS_POSITION.getStorageUint256();
        beaconValidators = CL_VALIDATORS_POSITION.getStorageUint256();
        beaconBalance = CL_BALANCE_POSITION.getStorageUint256();
    }

    /**
     * @dev Check that Quoti allows depositing buffered ether to the consensus layer
     * Depends on the bunker state and protocol's pause state
     */
    function canDeposit() public view returns (bool) {
        return !_withdrawalQueue().isBunkerModeActive() && !isStopped();
    }

    /**
     * @dev Returns depositable ether amount.
     * Takes into account unfinalized qtETH required by WithdrawalQueue
     */
    function getDepositableEther() public view returns (uint256) {
        uint256 bufferedEther = _getBufferedEther();
        uint256 withdrawalReserve = _withdrawalQueue().unfinalizedQtETH();
        return bufferedEther > withdrawalReserve ? bufferedEther - withdrawalReserve : 0;
    }

    /**
     * @dev Invokes a deposit call to the Staking Router contract and updates buffered counters
     * @param _maxDepositsCount max deposits count
     * @param _stakingModuleId id of the staking module to be deposited
     * @param _depositCalldata module calldata
     */
    function deposit(uint256 _maxDepositsCount, uint256 _stakingModuleId, bytes _depositCalldata) external {
        IQuotiLocator locator = getQuotiLocator();

        require(msg.sender == locator.depositSecurityModule(), "APP_AUTH_DSM_FAILED");
        require(canDeposit(), "CAN_NOT_DEPOSIT");

        IStakingRouter stakingRouter = _stakingRouter();
        uint256 depositsCount = Math256.min(
            _maxDepositsCount,
            stakingRouter.getStakingModuleMaxDepositsCount(_stakingModuleId, getDepositableEther())
        );

        uint256 depositsValue;
        if (depositsCount > 0) {
            depositsValue = depositsCount.mul(DEPOSIT_SIZE);
            /// @dev firstly update the local state of the contract to prevent a reentrancy attack,
            ///     even if the StakingRouter is a trusted contract.
            BUFFERED_ETHER_POSITION.setStorageUint256(_getBufferedEther().sub(depositsValue));
            emit Unbuffered(depositsValue);

            uint256 newDepositedValidators = DEPOSITED_VALIDATORS_POSITION.getStorageUint256().add(depositsCount);
            DEPOSITED_VALIDATORS_POSITION.setStorageUint256(newDepositedValidators);
            emit DepositedValidatorsChanged(newDepositedValidators);
        }

        /// @dev transfer ether to StakingRouter and make a deposit at the same time. All the ether
        ///     sent to StakingRouter is counted as deposited. If StakingRouter can't deposit all
        ///     passed ether it MUST revert the whole transaction (never happens in normal circumstances)
        stakingRouter.deposit.value(depositsValue)(depositsCount, _stakingModuleId, _depositCalldata);
    }

    /**
     * @dev calculate the amount of rewards and distribute it
     */
    function _processRewards(
        OracleReportContext memory _reportContext,
        uint256 _postCLBalance,
        uint256 _withdrawnWithdrawals,
        uint256 _withdrawnElRewards
    ) internal returns (uint256 sharesMintedAsFees) {
        return QuotiOracleReportLib.processRewardsAndDistribute(
            _reportContext.preCLBalance,
            _postCLBalance,
            _withdrawnWithdrawals,
            _withdrawnElRewards,
            _reportContext.preEffectiveTPE,
            _reportContext.preTotalShares,
            address(_stakingRouter()),
            _treasury()
        );
    }

    /**
     * @dev Process user deposit, mints liquid tokens and increase the pool buffer
     * @param _referral address of referral.
     * @return amount of QtETH shares generated
     */
    function _submit(address _referral) internal returns (uint256) {
        require(msg.value != 0, "ZERO_DEPOSIT");

        StakeLimitState.Data memory stakeLimitData = STAKING_STATE_POSITION.getStorageStakeLimitStruct();
        // There is an invariant that protocol pause also implies staking pause.
        // Thus, no need to check protocol pause explicitly.
        require(!stakeLimitData.isStakingPaused(), "STAKING_PAUSED");

        if (stakeLimitData.isStakingLimitSet()) {
            uint256 currentStakeLimit = stakeLimitData.calculateCurrentStakeLimit();

            require(msg.value <= currentStakeLimit, "STAKE_LIMIT");

            STAKING_STATE_POSITION.setStorageStakeLimitStruct(stakeLimitData.updatePrevStakeLimit(currentStakeLimit - msg.value));
        }

        // _mintBCShares MUST run BEFORE the linear deposit-share mint.
        // _mintBCShares internally calls harvestBCReward, which computes
        // rewardShares = _getSharesByPooledEth(pending) using current
        // totalShares / effectiveTPE. If the linear mint ran first,
        // totalShares would already be inflated by ~msg.value while
        // effectiveTPE = (rawTPE − the unharvested bonding-curve reward
        // reserve) would still be at its pre-deposit value (rawTPE only
        // updates at the _setBufferedEther line below). The harvest would then
        // mint rewardShares ≈ pending × (1 + msg.value/effectiveTPE), dropping
        // the share rate by ≈ pending × msg.value / effectiveTPE² per submit.
        // Calling _mintBCShares first lets the harvest see consistent
        // pre-deposit state; rewardShares = pending exactly, and the rate is
        // preserved (≤1 wei floor-div drift).
        uint256 bcSharesAmount = _ethereumToShares(msg.value);
        _mintBCShares(msg.sender, bcSharesAmount);

        // Mint deposit shares (linear, 1:1 with ETH).
        // getSharesByPooledEth uses the effective-TPE share rate. The
        // _mintBCShares call above (a) harvested `pending` from the
        // unharvested bonding-curve reward reserve and (b) minted
        // `_getSharesByPooledEth(pending)` shares to the depositor — these grow
        // totalShares and effectiveTPE by the same amount, preserving the
        // ratio. The buffer update on the next line adds msg.value to both
        // effectiveTPE and to the share-rate-implied totalShares mint here, also
        // preserving the ratio. Result: flat 1:1 deposit share at the prevailing
        // rate.
        uint256 sharesAmount = getSharesByPooledEth(msg.value);
        _mintShares(msg.sender, sharesAmount);

        _setBufferedEther(_getBufferedEther().add(msg.value));
        emit Submitted(msg.sender, msg.value, _referral);

        _emitTransferAfterMintingShares(msg.sender, sharesAmount);
        return sharesAmount;
    }

    // ================================================================
    // Dual accounting: direct-burn withdrawal flow
    // ================================================================

    // ----------------------------------------------------------------
    // ERC-721 withdrawal-queue admin: address setter, role, and event
    // ----------------------------------------------------------------

    bytes32 public constant SET_WITHDRAWAL_QUEUE_ROLE =
        0xa26fdc94022c7caf19853d6c492fdadd6f6286118c569b907a43cf1868969909; // keccak256("SET_WITHDRAWAL_QUEUE_ROLE")

    event WithdrawalQueueSet(address indexed withdrawalQueue);

    function getWithdrawalQueue() external view returns (address) {
        return WITHDRAWAL_QUEUE_POSITION.getStorageAddress();
    }

    function setWithdrawalQueue(address _withdrawalQueue) external {
        _auth(SET_WITHDRAWAL_QUEUE_ROLE);
        require(_withdrawalQueue != address(0), "WQ:0");
        WITHDRAWAL_QUEUE_POSITION.setStorageAddress(_withdrawalQueue);
        emit WithdrawalQueueSet(_withdrawalQueue);
    }

    // ----------------------------------------------------------------
    // Buffer-withdrawal-portion admin setter
    // ----------------------------------------------------------------

    /// @notice Set the basis-points portion of `_getBufferedEther()` that
    ///         withdrawal-queue finalisation may spend in addition to the ether
    ///         received during the same oracle report (EL rewards and validator
    ///         withdrawals). Default 0 restricts finalisation to that
    ///         freshly-received ether only. Max 10000 (= 100% of buffer).
    /// @dev ACL-gated; see SET_BUFFER_WITHDRAWAL_PORTION_ROLE.
    function setBufferWithdrawalPortionBps(uint256 _bps) external {
        _auth(SET_BUFFER_WITHDRAWAL_PORTION_ROLE);
        require(_bps <= BUFFER_PORTION_BPS_BASE, "BPS:OOR");
        BUFFER_WITHDRAWAL_PORTION_BPS_POSITION.setStorageUint256(_bps);
        emit BufferWithdrawalPortionBpsSet(_bps);
    }

    /// @notice Current basis-points portion of the buffer available to withdrawal-queue finalisation.
    function getBufferWithdrawalPortionBps() external view returns (uint256) {
        return BUFFER_WITHDRAWAL_PORTION_BPS_POSITION.getStorageUint256();
    }

    // ================================================================
    // Fee distribution — QuotiOracleReportLib.distributeFee
    // ================================================================
    //
    // Fee distribution is performed in QuotiOracleReportLib.distributeFee,
    // DELEGATECALL'd from `_processRewards` so that its storage writes apply
    // to Quoti's own storage.
    //
    // The library mints fee shares and performs the per-recipient transfers
    // via direct storage-slot access on the QtETH `shares` mapping (slot 0).
    // It self-checks the slot-derivation invariant on every call by reading
    // back the freshly-minted shares; see the comment on SHARES_MAPPING_SLOT
    // in the library file.

    /**
     * @dev Gets the amount of Ether temporary buffered on this contract balance
     */
    function _getBufferedEther() internal view returns (uint256) {
        return BUFFERED_ETHER_POSITION.getStorageUint256();
    }

    function _setBufferedEther(uint256 _newBufferedEther) internal {
        BUFFERED_ETHER_POSITION.setStorageUint256(_newBufferedEther);
    }

    /// @dev Calculates and returns the total base balance (multiple of 32) of validators in transient state,
    ///     i.e. submitted to the official Deposit contract but not yet visible in the CL state.
    /// @return transient balance in wei (1e-18 Ether)
    function _getTransientBalance() internal view returns (uint256) {
        uint256 depositedValidators = DEPOSITED_VALIDATORS_POSITION.getStorageUint256();
        uint256 clValidators = CL_VALIDATORS_POSITION.getStorageUint256();
        // clValidators can never be less than deposited ones.
        assert(depositedValidators >= clValidators);
        return (depositedValidators - clValidators).mul(DEPOSIT_SIZE);
    }

    /**
     * @dev Gets the total amount of Ether controlled by the system
     * @return total balance in wei
     */
    function _getTotalPooledEther() internal view returns (uint256) {
        return _getBufferedEther()
            .add(CL_BALANCE_POSITION.getStorageUint256())
            .add(_getTransientBalance());
    }

    function _pauseStaking() internal {
        STAKING_STATE_POSITION.setStorageStakeLimitStruct(
            STAKING_STATE_POSITION.getStorageStakeLimitStruct().setStakeLimitPauseState(true)
        );

        emit StakingPaused();
    }

    function _resumeStaking() internal {
        STAKING_STATE_POSITION.setStorageStakeLimitStruct(
            STAKING_STATE_POSITION.getStorageStakeLimitStruct().setStakeLimitPauseState(false)
        );

        emit StakingResumed();
    }

    function _getCurrentStakeLimit(StakeLimitState.Data memory _stakeLimitData) internal view returns (uint256) {
        if (_stakeLimitData.isStakingPaused()) {
            return 0;
        }
        if (!_stakeLimitData.isStakingLimitSet()) {
            return uint256(-1);
        }

        return _stakeLimitData.calculateCurrentStakeLimit();
    }

    /**
     * @dev Size-efficient analog of the `auth(_role)` modifier
     * @param _role Permission name
     */
    function _auth(bytes32 _role) internal view {
        require(canPerform(msg.sender, _role, new uint256[](0)), "APP_AUTH_FAILED");
    }

    /**
     * @dev Intermediate data structure for `_handleOracleReport`
     * Helps to overcome `stack too deep` issue.
     */
    struct OracleReportContext {
        uint256 preCLValidators;
        uint256 preCLBalance;
        uint256 preTotalPooledEther;
        uint256 preTotalShares;
        uint256 sharesToBurn;
        uint256 sharesMintedAsFees;
        uint256 preEffectiveTPE;
        uint256 etherToLockOnWQ;
        uint256 sharesToBurnFromWQ;
    }

    /**
     * @dev Handle oracle report method operating with the data-packed structs
     * Using structs helps to overcome 'stack too deep' issue.
     *
     * The method updates the protocol's accounting state.
     * Key steps:
     * 1. Take a snapshot of the current (pre-) state
     * 2. Pass the report data to sanity checker (reverts if malformed)
     * 3. Pre-calculate the ether to lock for withdrawal queue and shares to be burnt
     * 4. Pass the accounting values to sanity checker to smoothen positive token rebase
     *    (i.e., postpone the extra rewards to be applied during the next rounds)
     * 5. Invoke finalization of the withdrawal requests
     * 6. Burn excess shares within the allowed limit (can postpone some shares to be burnt later)
     * 7. Distribute protocol fee (treasury & node operators)
     * 8. Complete token rebase by informing observers (emit an event and call the external receivers if any)
     * 9. Sanity check for the provided simulated share rate
     */
    function _handleOracleReport(OracleReportedData memory _reportedData) internal returns (uint256[4]) {
        OracleReportContracts memory contracts = _loadOracleReportContracts();

        // Reentrancy is controlled solely by the msg.sender check below: this path is reachable only
        // by the AccountingOracle, so no separate reentrancy guard is required. This msg.sender check
        // is therefore the load-bearing reentrancy gate.
        require(msg.sender == contracts.accountingOracle, "APP_AUTH_FAILED");
        require(_reportedData.reportTimestamp <= block.timestamp, "INVALID_REPORT_TIMESTAMP");

        OracleReportContext memory reportContext;

        // Step 1.
        // Take a snapshot of the current (pre-) state
        reportContext.preTotalPooledEther = _getTotalPooledEther();
        reportContext.preTotalShares = _getTotalShares();
        reportContext.preCLValidators = CL_VALIDATORS_POSITION.getStorageUint256();
        reportContext.preCLBalance = QuotiOracleReportLib.processClStateUpdate(
            _reportedData.reportTimestamp,
            reportContext.preCLValidators,
            _reportedData.clValidators,
            _reportedData.postCLBalance
        );
        // Snapshot effective TPE (rawTPE minus the unharvested bonding-curve reward reserve) before any
        // report-driven mutation; it feeds the fee distribution (Step 7) and the rebase event
        // (Step 8). `_effectiveOf` clamps to 1 rather than subtracting: if a catastrophic slash
        // drove the reserve at or above rawTPE, a raw subtraction would underflow and revert every
        // report, so the clamp keeps reports succeeding and the Step 8.5 insolvency check fails safe.
        reportContext.preEffectiveTPE = _effectiveOf(reportContext.preTotalPooledEther);


        // Step 2.
        // Pass the report data to sanity checker (reverts if malformed)
        _checkAccountingOracleReport(contracts, _reportedData, reportContext);

        // Step 3. Pre-calculate the ether to lock for the withdrawal queue and the shares to be
        // burnt. sharesToBurnFromWQ is captured here and burned directly from the queue in Step 5.5.
        (
            reportContext.etherToLockOnWQ,
            reportContext.sharesToBurnFromWQ
        ) = _precomputeWQFinalization(
            _reportedData.withdrawalFinalizationBatches,
            _reportedData.simulatedShareRate
        );

        // Step 4.
        // Pass the accounting values to sanity checker to smoothen positive token rebase.
        // WQ shares (sharesToBurnFromWQ) are passed as 0: qtETH is non-transferable, so queue
        // shares cannot be routed through the Burner and are instead burned directly from the queue
        // in Step 5.5. They must NOT be counted in the returned sharesToBurn (feeds commitSharesToBurn).
        uint256 withdrawals;
        uint256 elRewards;
        (
            withdrawals, elRewards, , reportContext.sharesToBurn
        ) = IOracleReportSanityChecker(contracts.oracleReportSanityChecker).smoothenTokenRebase(
            reportContext.preTotalPooledEther,
            reportContext.preTotalShares,
            reportContext.preCLBalance,
            _reportedData.postCLBalance,
            _reportedData.withdrawalVaultBalance,
            _reportedData.elRewardsVaultBalance,
            _reportedData.sharesRequestedToBurn,
            reportContext.etherToLockOnWQ,
            0 // WQ shares burned directly in Step 5.5, not via Burner
        );

        // Step 5.
        // Invoke finalization of the withdrawal requests (send ether to withdrawal queue, assign shares to be burnt).
        // Finalizes against the oracle-supplied last batch id at the oracle-supplied simulatedShareRate.
        QuotiOracleReportLib.collectRewardsAndProcessWithdrawals(
            contracts.elRewardsVault,
            contracts.withdrawalVault,
            withdrawals,
            elRewards,
            _reportedData.withdrawalFinalizationBatches,
            _reportedData.simulatedShareRate,
            reportContext.etherToLockOnWQ
        );

        // Step 5.5. Route the WQ-share burn through the Burner. Settle the withdrawal queue's
        // bonding-curve ledger at source, move the bonding-curve-free shares to the Burner internally
        // (soulbound preserved — no transferSharesFrom), and count them. The shares are burned from the
        // Burner in Step 6 (uniform and centrally accounted; the Burner carries no bonding-curve weight).
        if (reportContext.sharesToBurnFromWQ > 0) {
            _routeWQBurnToBurner(contracts.burner, reportContext.sharesToBurnFromWQ);
        }

        emit ETHDistributed(
            _reportedData.reportTimestamp,
            reportContext.preCLBalance,
            _reportedData.postCLBalance,
            withdrawals,
            elRewards,
            _getBufferedEther()
        );

        // Step 6.
        // Burn the requested shares from the Burner — the cover/non-cover shares from
        // smoothenTokenRebase plus the withdrawal-queue shares routed to the Burner in Step 5.5.
        if (reportContext.sharesToBurn > 0 || reportContext.sharesToBurnFromWQ > 0) {
            IBurner(contracts.burner).commitSharesToBurn(reportContext.sharesToBurn.add(reportContext.sharesToBurnFromWQ));
            _burnShares(contracts.burner, reportContext.sharesToBurn.add(reportContext.sharesToBurnFromWQ));
        }

        // Step 7.
        // Distribute protocol fee (treasury & node operators)
        reportContext.sharesMintedAsFees = _processRewards(
            reportContext,
            _reportedData.postCLBalance,
            withdrawals,
            elRewards
        );

        // Step 8.
        // Complete token rebase by informing observers (emit an event and call the external receivers if any)
        (
            uint256 postTotalShares,
            uint256 postTotalPooledEther
        ) = QuotiOracleReportLib.completeTokenRebase(
            _reportedData.reportTimestamp,
            _reportedData.timeElapsed,
            reportContext.preTotalShares,
            reportContext.preTotalPooledEther,
            reportContext.preEffectiveTPE,
            reportContext.sharesMintedAsFees,
            contracts.postTokenRebaseReceiver,
            _getTotalPooledEther()
        );

        // Step 8.5. Fail-safe on catastrophic insolvency: if effectiveTPE has collapsed below the
        // floor (MIN_EFFECTIVE_TPE) — the unharvested bonding-curve reward reserve has reached or
        // nearly reached rawTPE, since effectiveTPE = rawTPE - reserve — the deposit-share backing is
        // effectively gone. The protocol does not auto-socialise the loss (governance decides); it emits
        // the insolvency signal and pauses staking via the existing pause primitive so fresh deposits
        // cannot price against the clamped rate. The Step 1 clamp already prevented the subtraction
        // underflow that would otherwise revert the report; governance reopens with resumeStaking()
        // after recapitalisation.
        if (QuotiOracleReportLib.flagInsolvencyIfNeeded(postTotalPooledEther)) {
            _pauseStaking();
        }

        // Step 9. Sanity check for the provided simulated share rate.
        // Only meaningful when batches were finalized: an empty-batch report finalizes nothing, so the
        // rate prices nothing and the check is skipped. sharesToBurnFromWQ is the authoritative "shares
        // burnt due to withdrawals" count, since the queue's shares are burned directly at Step 5.5.
        if (_reportedData.withdrawalFinalizationBatches.length != 0) {
            // Validate simulatedShareRate against the effective-TPE basis (rawTPE minus the unharvested
            // bonding-curve reward reserve) — the same basis withdrawal requests are priced at — floored
            // to MIN_EFFECTIVE_TPE.
            QuotiOracleReportLib.checkSimulatedRate(
                contracts.oracleReportSanityChecker,
                postTotalPooledEther,
                postTotalShares,
                reportContext.etherToLockOnWQ,
                reportContext.sharesToBurnFromWQ,
                _reportedData.simulatedShareRate
            );
        }

        return [postTotalPooledEther, postTotalShares, withdrawals, elRewards];
    }

    /**
     * @dev Pass the provided oracle data to the sanity checker contract
     * Works with structures to overcome `stack too deep`
     */
    function _checkAccountingOracleReport(
        OracleReportContracts memory _contracts,
        OracleReportedData memory _reportedData,
        OracleReportContext memory _reportContext
    ) internal view {
        IOracleReportSanityChecker(_contracts.oracleReportSanityChecker).checkAccountingOracleReport(
            _reportedData.timeElapsed,
            _reportContext.preCLBalance,
            _reportedData.postCLBalance,
            _reportedData.withdrawalVaultBalance,
            _reportedData.elRewardsVaultBalance,
            _reportedData.sharesRequestedToBurn,
            _reportContext.preCLValidators,
            _reportedData.clValidators
        );
    }

    /**
     * @dev Step 3 helper. Calls prefinalize with the oracle-supplied batches
     * and simulatedShareRate to capture (etherToLock, sharesToBurn). Returns
     * zeros for empty batches. WQ shares are burned directly from the WQ
     * address in Step 5.5 (NON_TRANSFERABLE prevents Burner routing).
     */
    /// @dev Route the finalized WQ-share burn through the Burner. Settle the withdrawal queue's
    ///      bonding-curve ledger at source (so only bonding-curve-free shares move), move the shares
    ///      to the Burner internally (soulbound preserved), and count them.
    function _routeWQBurnToBurner(address _burner, uint256 _shares) internal {
        address wq = WITHDRAWAL_QUEUE_POSITION.getStorageAddress();
        _settleBCLedgerAtWQ(wq, _shares, _sharesOf(wq));
        _moveSharesForBurn(wq, _burner, _shares);
        IBurner(_burner).registerWithdrawalBurn(_shares);
    }

    function _precomputeWQFinalization(
        uint256[] memory _batches,
        uint256 _simulatedShareRate
    ) internal view returns (uint256 etherToLockOnWQ, uint256 sharesToBurnFromWQ) {
        if (_batches.length == 0) return (0, 0);
        address wq = WITHDRAWAL_QUEUE_POSITION.getStorageAddress();
        if (wq == address(0)) return (0, 0);
        (etherToLockOnWQ, sharesToBurnFromWQ) =
            IWithdrawalQueueUpstream(wq).prefinalize(_batches, _simulatedShareRate);
    }

    /**
     * @dev Load the contracts used for `handleOracleReport` internally.
     */
    function _loadOracleReportContracts() internal view returns (OracleReportContracts memory ret) {
        (
            ret.accountingOracle,
            ret.elRewardsVault,
            ret.oracleReportSanityChecker,
            ret.burner,
            ret.withdrawalQueue,
            ret.withdrawalVault,
            ret.postTokenRebaseReceiver
        ) = getQuotiLocator().oracleReportComponentsForQuoti();
    }

    function _stakingRouter() internal view returns (IStakingRouter) {
        return IStakingRouter(getQuotiLocator().stakingRouter());
    }

    /// @notice Forward deposit-ledger shares from the calling module to a reward
    ///         recipient. Soulbound-preserving: the debit source is hard-wired to
    ///         msg.sender (no _from param), so a caller can only move shares it
    ///         already owns. Pure share move — no mint/burn, no totalShares change,
    ///         no bonding-curve ledger or reward-reserve effect. Gated by
    ///         DISTRIBUTE_MODULE_REWARDS_ROLE. The share mover runs in the library
    ///         under DELEGATECALL so its sstores write Quoti's storage.
    function transferModuleRewardShares(address _recipient, uint256 _sharesAmount) external {
        _auth(DISTRIBUTE_MODULE_REWARDS_ROLE);
        QuotiOracleReportLib.forwardModuleRewardShares(msg.sender, _recipient, _sharesAmount);
    }

    function _withdrawalQueue() internal view returns (IWithdrawalQueue) {
        return IWithdrawalQueue(getQuotiLocator().withdrawalQueue());
    }

    function _treasury() internal view returns (address) {
        return getQuotiLocator().treasury();
    }

    /**
     * @notice Mints shares on behalf of 0xdead address,
     * the shares amount is equal to the contract's balance.     *
     *
     * Allows to get rid of zero checks for `totalShares` and `totalPooledEther`
     * and overcome corner cases.
     *
     * NB: reverts if the current contract's balance is zero.
     *
     * @dev must be invoked before using the token
     */
    function _bootstrapInitialHolder() internal {
        uint256 balance = address(this).balance;
        assert(balance != 0);

        if (_getTotalShares() == 0) {
            // if protocol is empty bootstrap it with the contract's balance
            // address(0xdead) is a holder for initial shares
            _setBufferedEther(balance);
            // emitting `Submitted` before Transfer events to preserver events order in tx
            emit Submitted(INITIAL_TOKEN_HOLDER, balance, 0);
            _mintInitialShares(balance);
        }
    }
}
