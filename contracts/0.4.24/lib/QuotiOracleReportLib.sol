// SPDX-FileCopyrightText: 2026 Quoti <info@quoti.org>
// SPDX-License-Identifier: GPL-3.0
pragma solidity 0.4.24;

import "@aragon/os/contracts/common/UnstructuredStorage.sol";
import "@aragon/os/contracts/lib/math/SafeMath.sol";

/// @dev Upstream ERC-721 WQ interface (0.8.9 WithdrawalQueueERC721) — only
/// the finalization surface needed by QuotiOracleReportLib.
interface IWithdrawalQueueUpstream {
    function getLastRequestId() external view returns (uint256);
    function getLastFinalizedRequestId() external view returns (uint256);
    function prefinalize(uint256[] _batches, uint256 _maxShareRate)
        external view returns (uint256, uint256);
    function finalize(uint256 _lastRequestIdToBeFinalized, uint256 _maxShareRate) external payable;
}

/// External-only interfaces the library needs. Kept inline so the library file
/// is self-contained (no shared header to keep in sync).
interface IQuotiExecutionLayerRewardsVaultLib {
    function withdrawRewards(uint256 _maxAmount) external returns (uint256);
}

interface IWithdrawalVaultLib {
    function withdrawWithdrawals(uint256 _amount) external;
}

interface IPostTokenRebaseReceiverLib {
    function handlePostTokenRebase(
        uint256 reportTimestamp,
        uint256 timeElapsed,
        uint256 preTotalShares,
        uint256 preTotalEther,
        uint256 postTotalShares,
        uint256 postTotalEther,
        uint256 sharesMintedAsFees
    ) external;
}

interface IStakingRouterLib {
    function getStakingRewardsDistribution()
        external
        view
        returns (
            address[] recipients,
            uint256[] moduleIds,
            uint96[] modulesFees,
            uint96 totalFee,
            uint256 precisionPoints
        );

    function reportRewardsMinted(uint256[] _stakingModuleIds, uint256[] _totalShares) external;
}

interface IOracleReportSanityCheckerLib {
    function checkSimulatedShareRate(
        uint256 _postTotalPooledEther,
        uint256 _postTotalShares,
        uint256 _etherLockedOnWithdrawalQueue,
        uint256 _sharesBurntDueToWithdrawals,
        uint256 _simulatedShareRate
    ) external view;
}


/// @notice External library carrying oracle-report helpers that touch ONLY
///         `UnstructuredStorage`-based slots. Called via `DELEGATECALL` so the
///         function bodies live in this library's deployed bytecode while
///         storage reads/writes still hit Quoti's slots.
///
///         Slot constants mirror StorageSlots — the single source of truth
///         shared with Quoti and QtETH. Storage-layout drift is the only
///         failure mode; matching StorageSlots prevents it.
library QuotiOracleReportLib {
    using UnstructuredStorage for bytes32;
    using SafeMath for uint256;

    // ----------------------------------------------------------------
    // Slot constants — MUST match StorageSlots.sol (canonical reference)
    // ----------------------------------------------------------------
    /// keccak256("quoti.Quoti.bufferedEther") — see StorageSlots.BUFFERED_ETHER_POSITION
    bytes32 internal constant BUFFERED_ETHER_POSITION =
        0xebcd5ad6503debde6f66176f91c93481347db4f2327633056fe2a941e3d3ed48;
    /// keccak256("quoti.Quoti.depositedValidators") — see StorageSlots.DEPOSITED_VALIDATORS_POSITION
    bytes32 internal constant DEPOSITED_VALIDATORS_POSITION =
        0x80ed16bc9d09379c14731d1702b49c90e568f3e51f12d3588cbd159c7f8ca41d;
    /// keccak256("quoti.Quoti.beaconBalance") — see StorageSlots.CL_BALANCE_POSITION
    bytes32 internal constant CL_BALANCE_POSITION =
        0xbd433696ab520e0984e46b400f56b9e1bda01b2cd125caaed281e5b99826f409;
    /// keccak256("quoti.Quoti.beaconValidators") — see StorageSlots.CL_VALIDATORS_POSITION
    bytes32 internal constant CL_VALIDATORS_POSITION =
        0x3c52e896aefafa6f53a4ddcca5b7c82f795857f19206049c8c0436516edf1eb9;
    /// keccak256("quoti.Quoti.withdrawalQueue") — upstream ERC-721 WQ
    /// Must match WITHDRAWAL_QUEUE_POSITION in Quoti.sol (0xdb83f040...e5a9202)
    bytes32 internal constant WITHDRAWAL_QUEUE_POSITION =
        0x2b1036c3a7b4a083fc2361d03125ff20315cd86761db2b554c3986e50e35649f;
    /// keccak256("quoti.QtETH.totalUnharvestedBCRewards") — see StorageSlots.TOTAL_UNHARVESTED_BC_REWARDS_POSITION
    bytes32 internal constant TOTAL_UNHARVESTED_BC_REWARDS_POSITION =
        0x2386465558613f1574e0bb336c61cb6546925444742ce14c54f19597ca2ecafc;
    /// keccak256("quoti.QtETH.totalShares") — see StorageSlots.TOTAL_SHARES_POSITION
    bytes32 internal constant TOTAL_SHARES_POSITION =
        0xd496fafdce710ba5b8ec9accf923b3c707dcacf72d1264b1785f675e66b756b8;
    /// keccak256("quoti.QtETH.accRewardPerWeightedBC") — see StorageSlots.ACC_REWARD_PER_WEIGHTED_BC_POSITION
    bytes32 internal constant ACC_REWARD_PER_WEIGHTED_BC_POSITION =
        0x5deb278fe1ea749b98c04645b3f9e86a6509ac6205c5fc7f04b3f73dc67018d2;
    /// keccak256("quoti.QtETH.totalWeightedBC") — see StorageSlots.TOTAL_WEIGHTED_BC_POSITION
    bytes32 internal constant TOTAL_WEIGHTED_BC_POSITION =
        0x778dd1ad8b4c675c1518d4525078c77370957c548b974d48489e3a1baabdaa55;
    /// keccak256("quoti.QtETH.accBCMultiplier") — see StorageSlots.ACC_BC_MULTIPLIER_POSITION
    bytes32 internal constant ACC_BC_MULTIPLIER_POSITION =
        0x55c423205e3e587f18f38140c90854c6586d4ce5bcf7e14bedc59f013618f0fb;
    /// keccak256("quoti.QtETH.bcRewardCarryOver") — see StorageSlots.BC_REWARD_CARRY_OVER_POSITION
    bytes32 internal constant BC_REWARD_CARRY_OVER_POSITION =
        0x7d57e7207fddef4d2c2065dea477f5d3a62eff4e189531c333cb43910b4132b0;

    /// Base slot of QtETH's `shares` mapping (UnstructuredStorage, not slot 0).
    /// Entry slot for shares[account]: keccak256(abi.encode(account, SHARES_POSITION)).
    /// keccak256("quoti.QtETH.shares")
    bytes32 internal constant SHARES_POSITION =
        0x36790ad8029ebfc617b64eb50c6d60ea8b1205f8b356287a9925e185bb4bb69e;

    // ----------------------------------------------------------------
    // Numeric constants — MUST match Quoti + QtETH
    // ----------------------------------------------------------------

    uint256 internal constant DEPOSIT_SIZE = 32 ether;
    uint256 internal constant REWARD_PRECISION = 1e27;
    uint256 internal constant MULTIPLIER_RAY = 1e27;
    /// @dev Insolvency floor (1e-6 ETH) — MUST match QtETHTransferLib.MIN_EFFECTIVE_TPE. Below
    ///      this effectiveTPE the share rate has collapsed to a near-zero, numerically-broken regime where
    ///      a fee mint (feeETH·shares/effectiveTPE) would produce an unboundedly large share amount; the
    ///      report also flags insolvency and pauses staking. Far below any real TVL, so it never trips in
    ///      normal operation.
    uint256 internal constant MIN_EFFECTIVE_TPE = 1e12;

    // ----------------------------------------------------------------
    // Events — MUST match Quoti (same signatures → same topic[0] hashes).
    // Emitted under DELEGATECALL so they appear at Quoti's address.
    // ----------------------------------------------------------------

    event CLValidatorsUpdated(
        uint256 indexed reportTimestamp,
        uint256 preCLValidators,
        uint256 postCLValidators
    );

    event TokenRebased(
        uint256 indexed reportTimestamp,
        uint256 timeElapsed,
        uint256 preTotalShares,
        uint256 preTotalEther,
        uint256 postTotalShares,
        uint256 postTotalEther,
        uint256 sharesMintedAsFees
    );

    event TokenRebasedEffective(
        uint256 indexed reportTimestamp,
        uint256 preEffectiveTPE,
        uint256 postEffectiveTPE,
        uint256 preTotalShares,
        uint256 postTotalShares,
        uint256 unharvestedBCBucket
    );

    event BCRewardAccumulatorUpdated(
        uint256 stakerRewardsAdded,
        uint256 newAccRewardPerWeightedBC,
        uint256 newTotalUnharvestedBCRewards,
        uint256 newAccBCMultiplier
    );

    /// IERC20-compatible Transfer (Quoti emits this for share movements
    /// converted to qtETH amounts via the share rate).
    event Transfer(address indexed from, address indexed to, uint256 value);
    /// QtETH-specific TransferShares (raw share movement; same args as
    /// QtETH's TransferShares so observers reading either contract see the same
    /// topic[0]).
    event TransferShares(
        address indexed from,
        address indexed to,
        uint256 sharesValue
    );

    /// @dev Emitted (under DELEGATECALL from Quoti) when a report observes catastrophic
    ///      insolvency (post-report effectiveTPE collapsed below MIN_EFFECTIVE_TPE) and the caller
    ///      auto-pauses staking. `rawTPE` is the post-report rawTPE for off-chain correlation.
    event InsolvencyPauseSet(uint256 bucket, uint256 rawTPE);

    /// @notice Detect catastrophic insolvency. If the post-report effectiveTPE has collapsed
    ///         below MIN_EFFECTIVE_TPE (the unharvested-BC reserve now exceeds the deposit-share backing),
    ///         emit the signal and return true so the caller can pause staking via the existing
    ///         staking-pause primitive (the effectiveTPE clamp already prevents the subtraction-underflow
    ///         revert). Governance reopens deposits with resumeStaking() after a deliberate re-base /
    ///         recapitalisation.
    function flagInsolvencyIfNeeded(uint256 _rawTPEpost) external returns (bool) {
        uint256 bucket = TOTAL_UNHARVESTED_BC_REWARDS_POSITION.getStorageUint256();
        // Post-report effectiveTPE, clamped like _effectiveOf (1 when bucket >= rawTPE).
        uint256 eff = bucket >= _rawTPEpost ? 1 : _rawTPEpost - bucket;
        // Insolvency = effectiveTPE collapsed below MIN_EFFECTIVE_TPE, matching the fee/harvest gates so
        // the same condition that zeroes mints also pauses staking (deposits can't price against the
        // collapsed rate). The `bucket > 0` guard excludes the empty/bootstrap state (rawTPE ≈ 1 wei, no
        // unharvested-BC rewards) so a freshly-deployed, not-yet-funded protocol is never falsely paused.
        if (bucket > 0 && eff < MIN_EFFECTIVE_TPE) {
            emit InsolvencyPauseSet(bucket, _rawTPEpost);
            return true;
        }
        return false;
    }

    /// @notice EffectiveTPE basis for the finalization-rate check. Subtracts the
    ///         post-report unharvested-BC bucket so the cap (`simulatedShareRate`) is validated on the SAME
    ///         basis withdrawal requests are priced at (getSharesByPooledEth = effectiveTPE), not rawTPE —
    ///         otherwise after a slash the rawTPE cap stays above the true rate and exiters escape the
    ///         slash. Floors at MIN_EFFECTIVE_TPE (the same insolvency-floor constant) so a deep slash
    ///         can't drive checkSimulatedShareRate into ActualShareRateIsZero.
    function effectivePostTPEForCheck(uint256 _rawPostTPE, uint256 _bucket) internal pure returns (uint256) {
        return _rawPostTPE > _bucket + MIN_EFFECTIVE_TPE ? _rawPostTPE - _bucket : MIN_EFFECTIVE_TPE;
    }

    /// @notice Step 9 — validate the oracle's simulatedShareRate against the EFFECTIVE-TPE basis.
    ///         The whole check (bucket read + effectiveTPE floor + the sanity-checker STATICCALL) lives
    ///         here so Quoti keeps only a thin DELEGATECALL.
    function checkSimulatedRate(
        address _sanityChecker,
        uint256 _rawPostTPE,
        uint256 _postTotalShares,
        uint256 _etherLockedOnWithdrawalQueue,
        uint256 _sharesBurntDueToWithdrawals,
        uint256 _simulatedShareRate
    ) external view {
        uint256 bucket = TOTAL_UNHARVESTED_BC_REWARDS_POSITION.getStorageUint256();
        IOracleReportSanityCheckerLib(_sanityChecker).checkSimulatedShareRate(
            effectivePostTPEForCheck(_rawPostTPE, bucket),
            _postTotalShares,
            _etherLockedOnWithdrawalQueue,
            _sharesBurntDueToWithdrawals,
            _simulatedShareRate
        );
    }

    // ----------------------------------------------------------------
    // External entry points (external => DELEGATECALL boundary)
    // ----------------------------------------------------------------

    /// @notice Step 1 — write `_postClValidators` and `_postClBalance` to
    ///         storage; sanity-check the validator-count delta; return the
    ///         pre-balance adjusted for newly-appeared validators (each gets
    ///         a 32-ETH credit so the rewards calc only sees actual rebase).
    function processClStateUpdate(
        uint256 _reportTimestamp,
        uint256 _preClValidators,
        uint256 _postClValidators,
        uint256 _postClBalance
    ) external returns (uint256 preCLBalance) {
        uint256 depositedValidators = DEPOSITED_VALIDATORS_POSITION.getStorageUint256();
        require(_postClValidators <= depositedValidators, "REPORTED_MORE_DEPOSITED");
        require(_postClValidators >= _preClValidators, "REPORTED_LESS_VALIDATORS");

        if (_postClValidators > _preClValidators) {
            CL_VALIDATORS_POSITION.setStorageUint256(_postClValidators);
        }

        uint256 appearedValidators = _postClValidators - _preClValidators;
        preCLBalance = CL_BALANCE_POSITION.getStorageUint256().add(
            appearedValidators.mul(DEPOSIT_SIZE)
        );

        CL_BALANCE_POSITION.setStorageUint256(_postClBalance);

        emit CLValidatorsUpdated(_reportTimestamp, _preClValidators, _postClValidators);
    }

    /// @notice Step 5 — collect EL rewards + validator withdrawals into the
    ///         buffer, then finalize the WQ batches supplied by the oracle.
    ///         The oracle is the authority for batch selection and
    ///         simulatedShareRate.
    function collectRewardsAndProcessWithdrawals(
        address _elRewardsVault,
        address _withdrawalVault,
        uint256 _withdrawalsToWithdraw,
        uint256 _elRewardsToWithdraw,
        uint256[] _withdrawalFinalizationBatches,
        uint256 _simulatedShareRate,
        uint256 _etherToLockOnWQ
    ) external {
        if (_elRewardsToWithdraw > 0) {
            IQuotiExecutionLayerRewardsVaultLib(_elRewardsVault).withdrawRewards(_elRewardsToWithdraw);
        }
        if (_withdrawalsToWithdraw > 0) {
            IWithdrawalVaultLib(_withdrawalVault).withdrawWithdrawals(_withdrawalsToWithdraw);
        }

        uint256 postBufferedEther = BUFFERED_ETHER_POSITION.getStorageUint256()
            .add(_elRewardsToWithdraw)
            .add(_withdrawalsToWithdraw);

        if (_etherToLockOnWQ > 0 && _withdrawalFinalizationBatches.length > 0) {
            address wq = WITHDRAWAL_QUEUE_POSITION.getStorageAddress();
            IWithdrawalQueueUpstream(wq).finalize.value(_etherToLockOnWQ)(
                _withdrawalFinalizationBatches[_withdrawalFinalizationBatches.length - 1],
                _simulatedShareRate
            );
            postBufferedEther = postBufferedEther.sub(_etherToLockOnWQ);
        }

        BUFFERED_ETHER_POSITION.setStorageUint256(postBufferedEther);
    }

    // ----------------------------------------------------------------
    // Internal helpers (used by the external entry points above)
    // ----------------------------------------------------------------

    function _effectiveOf(uint256 _raw) internal view returns (uint256) {
        uint256 bucket = TOTAL_UNHARVESTED_BC_REWARDS_POSITION.getStorageUint256();
        if (bucket >= _raw) return 1;
        return _raw - bucket;
    }

    /// @notice Auto-compound accumulator update. Thin external wrapper; logic lives in
    ///         `_updateBCRewardAccumulatorCore` so `processRewardsAndDistribute`
    ///         can call it internally without a DELEGATECALL hop.
    function updateBCRewardAccumulator(uint256 _stakerRewards, uint256 _preEffectiveTPE)
        external
        returns (uint256 unrouted)
    {
        return _updateBCRewardAccumulatorCore(_stakerRewards, _preEffectiveTPE);
    }

    /**
     * @dev BC reward accumulator update — the core reward-distribution routine, an O(1)
     * reward-per-weight accumulator. Called once per PROFITABLE oracle report with `_stakerRewards` = the
     * post-fee (90%) staker portion. It distributes that amount to ALL bonding-curve
     * stakers BY WEIGHT in O(1) (no per-user loop), compounds the early-mover
     * multiplier, and loses zero wei to integer division (floor remainders carry to
     * the next report).
     *
     * `unrouted` is non-zero ONLY in the empty-pool case (Step b): a reward arrived
     * with no stakers to receive it. The production caller does NOT act on it (the
     * reward is already counted once in rawTPE and accrues to deposit holders via the
     * share rate); the value is returned only for harness/telemetry callers. Every other
     * path returns 0.
     *
     * Steps:
     * (a) Fold prior carry-over back in; early-return if there is nothing to distribute.
     *     This is the SLASH-SAFE no-op: a negative rebase passes `_stakerRewards == 0`,
     *     so with no carry every accumulator below is left untouched.
     * (b) Empty-pool guard: if no weightedBC exists there is no one to distribute to;
     *     return the reward as `unrouted` (the caller leaves it in rawTPE, NOT
     *     re-buffered) and clear stale carry.
     * (c) Compute `delta` = RAY-scaled reward per unit of weightedBC. The 1e27 scaling
     *     preserves precision for tiny rewards; if it still floors to 0 the reward is
     *     too small to move the accumulator, so carry the whole amount to next report.
     * (d) Derive `consumed` (the exactly-representable wei) and carry the floor remainder.
     *     Guarantees the conservation invariant: bucket + carry == total reward ever fed in.
     * (e) Increase the MONOTONIC reward accumulator by `delta` — the O(1) distribution to all
     *     holders (each user's pending = weightedBC * accReward - rewardDebt).
     * (f) Grow the unharvested-BC bucket by `consumed` — the ETH backing that now-claimable
     *     pending (and the amount subtracted from rawTPE to derive effectiveTPE).
     * (g) Compound `accBCMultiplier` by (1 + consumed/preEffectiveTPE) = this report's yield
     *     rate. The global yield-index that discounts later entrants (the early-mover
     *     advantage); only ever ratchets up.
     */
    function _updateBCRewardAccumulatorCore(uint256 _stakerRewards, uint256 _preEffectiveTPE)
        private
        returns (uint256 unrouted)
    {
        // Step (a). Fold prior carry-over back in. `effective == 0` is the slash-safe
        // early return: a negative rebase passes `_stakerRewards == 0`, so with no
        // carry there is nothing to distribute and every accumulator stays untouched.
        uint256 carry = BC_REWARD_CARRY_OVER_POSITION.getStorageUint256();
        uint256 effective = _stakerRewards.add(carry);
        if (effective == 0) return 0;

        // Step (b). Empty-pool guard: no weightedBC means no recipients (and a div-by-zero
        // below). Return `effective` as `unrouted` (the caller leaves it in rawTPE —
        // it is already counted once there — instead of re-buffering it), and clear any stale
        // carry since there is no pool to hold it against.
        uint256 totalWBC = TOTAL_WEIGHTED_BC_POSITION.getStorageUint256();
        if (totalWBC == 0) {
            if (carry > 0) BC_REWARD_CARRY_OVER_POSITION.setStorageUint256(0);
            return effective;
        }

        // Step (c). delta = RAY-scaled reward per unit of weightedBC for this round. The
        // 1e27 (REWARD_PRECISION) scaling preserves precision for small rewards; if it
        // still floors to 0 the reward can't move the accumulator yet, so carry it whole.
        uint256 accReward = ACC_REWARD_PER_WEIGHTED_BC_POSITION.getStorageUint256();
        uint256 delta = effective.mul(REWARD_PRECISION).div(totalWBC);
        if (delta == 0) {
            BC_REWARD_CARRY_OVER_POSITION.setStorageUint256(effective);
            return 0;
        }

        // Step (d). consumed = the exactly-representable wei (delta multiplied back down).
        // The floor remainder (effective - consumed) carries to the next report — this is
        // what guarantees `bucket + carry == total reward ever fed in` (no wei lost).
        uint256 consumed = delta.mul(totalWBC).div(REWARD_PRECISION);
        uint256 newCarry = effective.sub(consumed);
        if (newCarry != carry) {
            BC_REWARD_CARRY_OVER_POSITION.setStorageUint256(newCarry);
        }

        // Step (e). Increase the monotonic reward accumulator by delta. This single write
        // distributes the reward to every holder at once (read lazily as
        // weightedBC * accReward - rewardDebt) and never decreases.
        accReward = accReward.add(delta);
        ACC_REWARD_PER_WEIGHTED_BC_POSITION.setStorageUint256(accReward);

        // Step (f). Grow the unharvested-BC bucket by exactly `consumed` — the ETH that now
        // backs the pending just credited in (e), and the value subtracted from rawTPE to
        // keep the share rate flat (effectiveTPE = rawTPE - bucket).
        uint256 bucket = TOTAL_UNHARVESTED_BC_REWARDS_POSITION.getStorageUint256()
            .add(consumed);
        TOTAL_UNHARVESTED_BC_REWARDS_POSITION.setStorageUint256(bucket);

        // Step (g). Compound accBCMultiplier by (1 + consumed/preEffectiveTPE) = this
        // report's yield rate. This is the global yield-index whose snapshot at deposit
        // becomes a user's entryMultiplier, discounting later entrants. Only ratchets up.
        // Defensive read: an uninitialised slot reads as RAY (= 1.0).
        uint256 oldMult = ACC_BC_MULTIPLIER_POSITION.getStorageUint256();
        if (oldMult == 0) oldMult = MULTIPLIER_RAY;
        uint256 newMultiplier = oldMult;
        // Only compound the multiplier while effectiveTPE is meaningful, matching the other
        // divide-by-effectiveTPE sites (fee mint, harvest, insolvency flag). During insolvency
        // _preEffectiveTPE is floored to 1; compounding consumed/effectiveTPE against it would inflate the
        // multiplier without bound (growthRay = consumed*1e27/1) and overflow a later report's multiplication,
        // causing handleOracleReport to revert permanently. The multiplier is consumed only at deposit time, and
        // deposits are paused while insolvent, so skipping the update below the floor is safe.
        if (_preEffectiveTPE >= MIN_EFFECTIVE_TPE && consumed > 0) {
            uint256 growthRay = consumed.mul(MULTIPLIER_RAY).div(_preEffectiveTPE);
            if (growthRay > 0) {
                newMultiplier = oldMult
                    .mul(MULTIPLIER_RAY.add(growthRay))
                    .div(MULTIPLIER_RAY);
                ACC_BC_MULTIPLIER_POSITION.setStorageUint256(newMultiplier);
            }
        }

        emit BCRewardAccumulatorUpdated(consumed, accReward, bucket, newMultiplier);
        return 0;
    }

    /// Internal struct that bundles distribution data to stay within the 16-slot
    /// local-variable (stack-too-deep) limit inside the external entry point.
    struct _FeeCtx {
        uint256 sharesMintedAsFees;
        uint256 feeETH;
        uint256 totalEth;       // effectivePreTPE + feeETH
        uint256 totalShares;    // post-mint total shares
        uint96 totalFee;
    }

    /// Bundled distribution data from the staking router. Memory-only.
    struct _Dist {
        address[] recipients;
        uint256[] moduleIds;
        uint96[] modulesFees;
        uint96 totalFee;
        uint256 precisionPoints;
    }

    /// @notice Step 7 — full fee-distribution flow.
    ///
    ///         Steps:
    ///           1. Fetch staking-router distribution config (external call).
    ///           2. Compute `feeETH` and `sharesMintedAsFees` (linear formula).
    ///           3. Mint shares to address(this) (Quoti) — TOTAL_SHARES + shares[Quoti].
    ///           4. For each module recipient with non-zero fee, transfer their
    ///              proportional share — shares[Quoti]−=, shares[recipient]+=.
    ///           5. Transfer remainder to treasury.
    ///           6. Emit Transfer + TransferShares events for each movement.
    ///           7. Call StakingRouter.reportRewardsMinted.
    ///
    /// @dev    All shares-mapping accesses use direct slot derivation
    ///         (keccak256(addr, SHARES_POSITION)). Defensive: if the
    ///         derived slot for `address(this)` doesn't see the freshly-minted
    ///         shares immediately after the mint, the caller's storage layout
    ///         has drifted from SHARES_POSITION; revert. This is the only way
    ///         storage drift can manifest, so checking once per report (cheap
    ///         relative to the StakingRouter call) is enough.
    function distributeFee(
        uint256 _effectivePreTPE,
        uint256 _preTotalShares,
        uint256 _totalRewards,
        address _stakingRouter,
        address _treasury
    ) external returns (uint256 sharesMintedAsFees, uint256 feeETH) {
        return _distributeFeeCore(_effectivePreTPE, _preTotalShares, _totalRewards, _stakingRouter, _treasury);
    }

    function _distributeFeeCore(
        uint256 _effectivePreTPE,
        uint256 _preTotalShares,
        uint256 _totalRewards,
        address _stakingRouter,
        address _treasury
    ) private returns (uint256 sharesMintedAsFees, uint256 feeETH) {
        _Dist memory dist = _readDist(_stakingRouter);
        if (dist.totalFee == 0) return (0, 0);

        _FeeCtx memory ctx;
        ctx.totalFee = dist.totalFee;
        ctx.feeETH = _totalRewards.mul(uint256(dist.totalFee)).div(dist.precisionPoints);
        // Never mint fee shares against a collapsed effectiveTPE. Gate when effectiveTPE has
        // fallen below MIN_EFFECTIVE_TPE: this catches both the bucket>=rawTPE cliff (effectiveTPE clamped
        // to 1) and the near-zero band, where a tiny divisor would otherwise mint a disproportionately
        // large fee-share amount to the treasury. Below the gate, mint zero and defer fees to a governance recovery.
        ctx.sharesMintedAsFees =
            _effectivePreTPE < MIN_EFFECTIVE_TPE ? 0 : ctx.feeETH.mul(_preTotalShares).div(_effectivePreTPE);
        ctx.totalEth = _effectivePreTPE.add(ctx.feeETH);
        ctx.totalShares = _mintFeeSharesToQuoti(ctx.sharesMintedAsFees);

        uint256[] memory moduleRewards = _distributeModuleShares(
            dist.recipients,
            dist.modulesFees,
            ctx
        );
        _transferTreasuryRemainder(moduleRewards, ctx, _treasury);

        IStakingRouterLib(_stakingRouter).reportRewardsMinted(dist.moduleIds, moduleRewards);

        return (ctx.sharesMintedAsFees, ctx.feeETH);
    }

    /// @notice Step 7 orchestrator — combines the fee distribution (distributeFee) and
    ///         the BC-reward accumulator update (updateBCRewardAccumulator) into a single
    ///         DELEGATECALL from Quoti.
    function processRewardsAndDistribute(
        uint256 _preCLBalance,
        uint256 _postCLBalance,
        uint256 _withdrawnWithdrawals,
        uint256 _withdrawnElRewards,
        uint256 _preEffectiveTPE,
        uint256 _preTotalShares,
        address _stakingRouter,
        address _treasury
    ) external returns (uint256 sharesMintedAsFees) {
        uint256 postCLTotalBalance = _postCLBalance.add(_withdrawnWithdrawals);
        if (postCLTotalBalance > _preCLBalance) {
            uint256 totalRewards = (postCLTotalBalance - _preCLBalance).add(_withdrawnElRewards);
            sharesMintedAsFees = _distributeAndAccumulate(
                totalRewards,
                _preEffectiveTPE,
                _preTotalShares,
                _stakingRouter,
                _treasury
            );
        }
        // Negative branch: sharesMintedAsFees remains 0 (default).
    }

    /// @dev Inner positive-rebase logic split out to keep processRewardsAndDistribute
    ///      under the 16-slot stack limit.
    function _distributeAndAccumulate(
        uint256 _totalRewards,
        uint256 _preEffectiveTPE,
        uint256 _preTotalShares,
        address _stakingRouter,
        address _treasury
    ) private returns (uint256 sharesMintedAsFees) {
        uint256 feeETH;
        (sharesMintedAsFees, feeETH) = _distributeFeeCore(
            _preEffectiveTPE,
            _preTotalShares,
            _totalRewards,
            _stakingRouter,
            _treasury
        );
        // Do not re-buffer the empty-pool staker remainder. `_totalRewards` is already
        // reflected exactly once in rawTPE (CL growth via CL_BALANCE at Step 1; withdrawn EL /
        // withdrawals moved into the buffer at Step 5). Re-buffering the unrouted remainder would count
        // it a second time, overstating pooled ETH with an unbacked balance. With no BC pool the bucket is
        // untouched, so the reward correctly accrues to deposit holders through the (now higher) effectiveTPE
        // share rate. The returned `unrouted` is intentionally discarded here (still surfaced by the external
        // `updateBCRewardAccumulator` wrapper for harness/telemetry callers).
        _updateBCRewardAccumulatorCore(_totalRewards.sub(feeETH), _preEffectiveTPE);
    }

    function _readDist(address _stakingRouter) private view returns (_Dist memory dist) {
        (
            dist.recipients,
            dist.moduleIds,
            dist.modulesFees,
            dist.totalFee,
            dist.precisionPoints
        ) = IStakingRouterLib(_stakingRouter).getStakingRewardsDistribution();
        require(dist.recipients.length == dist.modulesFees.length, "WRONG_RECIPIENTS_INPUT");
        require(dist.moduleIds.length == dist.modulesFees.length, "WRONG_MODULE_IDS_INPUT");
    }

    function _transferTreasuryRemainder(
        uint256[] memory _moduleRewards,
        _FeeCtx memory _ctx,
        address _treasury
    ) private {
        uint256 totalModuleRewards;
        for (uint256 j; j < _moduleRewards.length; ++j) {
            totalModuleRewards = totalModuleRewards.add(_moduleRewards[j]);
        }
        uint256 treasuryShares = _ctx.sharesMintedAsFees.sub(totalModuleRewards);
        if (treasuryShares > 0) {
            _transferSharesAndEmit(address(this), _treasury, treasuryShares, _ctx.totalEth, _ctx.totalShares);
        }
    }

    /// Mint sharesMintedAsFees to address(this) via direct slot writes;
    /// returns the new TOTAL_SHARES. Includes a SHARES_POSITION drift check.
    function _mintFeeSharesToQuoti(uint256 _sharesMintedAsFees)
        private
        returns (uint256 newTotalShares)
    {
        newTotalShares = TOTAL_SHARES_POSITION.getStorageUint256().add(_sharesMintedAsFees);
        TOTAL_SHARES_POSITION.setStorageUint256(newTotalShares);

        bytes32 quotiSharesSlot = _sharesSlot(address(this));
        uint256 quotiSharesBefore = _sloadAt(quotiSharesSlot);
        uint256 expected = quotiSharesBefore.add(_sharesMintedAsFees);
        _sstoreAt(quotiSharesSlot, expected);
        require(_sloadAt(quotiSharesSlot) == expected, "SHARES_SLOT_DRIFT");
    }

    /// Per-module fee distribution. Returns moduleRewards array; caller sums
    /// it to compute the treasury remainder.
    function _distributeModuleShares(
        address[] memory _recipients,
        uint96[] memory _modulesFees,
        _FeeCtx memory _ctx
    ) private returns (uint256[] memory moduleRewards) {
        moduleRewards = new uint256[](_recipients.length);
        for (uint256 i; i < _recipients.length; ++i) {
            if (_modulesFees[i] == 0) continue;
            uint256 iShares = _ctx.sharesMintedAsFees
                .mul(uint256(_modulesFees[i]))
                .div(uint256(_ctx.totalFee));
            moduleRewards[i] = iShares;
            _transferSharesAndEmit(
                address(this),
                _recipients[i],
                iShares,
                _ctx.totalEth,
                _ctx.totalShares
            );
        }
    }

    function _sharesSlot(address _account) private pure returns (bytes32) {
        return keccak256(abi.encode(_account, SHARES_POSITION));
    }

    function _sloadAt(bytes32 slot) private view returns (uint256 v) {
        assembly { v := sload(slot) }
    }

    function _sstoreAt(bytes32 slot, uint256 val) private {
        assembly { sstore(slot, val) }
    }

    /// @notice Forward deposit-ledger shares from a module to a reward recipient.
    /// Pure share move (no mint/burn, no totalShares change, no BC ledger). Caller
    /// (Quoti) gates authorization; here we only enforce move-safety. Executes under
    /// DELEGATECALL so the sstores write Quoti's storage.
    function forwardModuleRewardShares(address _from, address _to, uint256 _shares) external {
        require(_to != address(0), "TRANSFER_TO_ZERO_ADDR");
        require(_to != address(this), "TRANSFER_TO_STETH_CONTRACT");
        bytes32 fromSlot = _sharesSlot(_from);
        uint256 fromBal = _sloadAt(fromSlot);
        require(_shares <= fromBal, "BALANCE_EXCEEDED");
        _sstoreAt(fromSlot, fromBal.sub(_shares));
        bytes32 toSlot = _sharesSlot(_to);
        _sstoreAt(toSlot, _sloadAt(toSlot).add(_shares));
    }

    function _transferSharesAndEmit(
        address _from,
        address _to,
        uint256 _shares,
        uint256 _totalEth,
        uint256 _totalShares
    ) private {
        bytes32 fromSlot = _sharesSlot(_from);
        bytes32 toSlot = _sharesSlot(_to);
        uint256 fromBalance = _sloadAt(fromSlot);
        require(fromBalance >= _shares, "BALANCE_EXCEEDED");
        _sstoreAt(fromSlot, fromBalance - _shares);
        _sstoreAt(toSlot, _sloadAt(toSlot).add(_shares));

        // Emit Transfer (eth-denominated) + TransferShares (share-denominated)
        // matching QtETH's `_emitTransferAfterMintingShares`.
        uint256 ethAmount = _shares.mul(_totalEth).div(_totalShares);
        emit Transfer(_from, _to, ethAmount);
        emit TransferShares(_from, _to, _shares);
    }

    /// @notice Step 8 — emit the post-rebase events and notify the optional
    ///         post-rebase receiver. Reads `postTotalShares` and
    ///         `postTotalPooledEther` from storage; returns them so the caller
    ///         (Quoti) can include them in its return tuple.
    /// @dev    Inputs flattened to primitives to avoid moving struct
    ///         definitions across the lib boundary.
    function completeTokenRebase(
        uint256 _reportTimestamp,
        uint256 _timeElapsed,
        uint256 _preTotalShares,
        uint256 _preTotalPooledEther,
        uint256 _preEffectiveTPE,
        uint256 _sharesMintedAsFees,
        address _postTokenRebaseReceiver,
        uint256 _postTotalPooledEther
    ) external returns (uint256 postTotalShares, uint256 postTotalPooledEther) {
        postTotalShares = TOTAL_SHARES_POSITION.getStorageUint256();
        postTotalPooledEther = _postTotalPooledEther;

        if (_postTokenRebaseReceiver != address(0)) {
            IPostTokenRebaseReceiverLib(_postTokenRebaseReceiver).handlePostTokenRebase(
                _reportTimestamp,
                _timeElapsed,
                _preTotalShares,
                _preTotalPooledEther,
                postTotalShares,
                postTotalPooledEther,
                _sharesMintedAsFees
            );
        }

        // Effective-TPE companion event.
        emit TokenRebasedEffective(
            _reportTimestamp,
            _preEffectiveTPE,
            _effectiveOf(postTotalPooledEther),
            _preTotalShares,
            postTotalShares,
            TOTAL_UNHARVESTED_BC_REWARDS_POSITION.getStorageUint256()
        );

        emit TokenRebased(
            _reportTimestamp,
            _timeElapsed,
            _preTotalShares,
            _preTotalPooledEther,
            postTotalShares,
            postTotalPooledEther,
            _sharesMintedAsFees
        );
    }
}
