// SPDX-FileCopyrightText: 2026 Quoti <info@quoti.org>
// SPDX-License-Identifier: GPL-3.0

/* See contracts/COMPILERS.md */
pragma solidity 0.4.24;

import "openzeppelin-solidity/contracts/token/ERC20/IERC20.sol";
import "@aragon/os/contracts/common/UnstructuredStorage.sol";
import "@aragon/os/contracts/lib/math/SafeMath.sol";
import "./utils/Pausable.sol";
import "../common/lib/Math256.sol";
import "./lib/QuotiOracleReportLib.sol";
import "./lib/UnstructuredRefStorage.sol";
import "./lib/QtETHTransferLib.sol";

/**
 * @title Interest-bearing ERC20-like token for Quoti Liquid Staking protocol.
 *        Dual-accounting design with auto-compounding.
 *
 * CORE IDEA — two share ledgers plus a global multiplier:
 *   • depositShares (linear, 1:1 with ETH) — powers balanceOf() via share rate.
 *   • bondingCurveShares (BC)              — raw curve output; quadratic curve denominator.
 *   • weightedBC[user] = bcShares / entryMultiplier — reward weight.
 *   • accBCMultiplier (global, RAY)        — grows each oracle report by the
 *     staker-reward yield rate; later entry ⇒ higher multiplier ⇒ discounted
 *     weightedBC ⇒ early depositors auto-compound their advantage.
 *
 * THREE-BUCKET ACCOUNTING:
 *   rawTPE        = _getTotalPooledEther()            // actual ETH in protocol
 *   unharvestedBC = TOTAL_UNHARVESTED_BC_REWARDS_POS  // pending-reward bucket
 *   effectiveTPE  = rawTPE − unharvestedBC            // share-rate basis
 *
 * WHY effectiveTPE: CL growth raises rawTPE. Pricing shares on rawTPE would
 * inflate depositShares while users still see `+pending` — a double count.
 * Subtracting the bucket keeps the share rate flat for all non-BC accounting;
 * the staker portion flows only through pending → harvest.
 *
 * NEGATIVE REBASE: rawTPE and effectiveTPE fall by the loss (deposit shares
 * absorb it); unharvestedBC and per-user pending are unchanged (protected).
 *
 * TRANSFERABILITY: qtETH ships NON-TRANSFERABLE — _transfer / transferShares /
 * transferSharesFrom / approve revert. Transfer-path code is retained below
 * for a possible future transferable variant.
 */
contract QtETH is IERC20, Pausable {
    using SafeMath for uint256;
    using UnstructuredStorage for bytes32;

    address constant internal INITIAL_TOKEN_HOLDER = 0xdead;
    uint256 constant internal INFINITE_ALLOWANCE = ~uint256(0);

    /// @dev Bonding-curve constants.
    uint256 constant internal TOKEN_PRICE_INITIAL = 0.0000001 ether;
    uint256 constant internal TOKEN_PRICE_INCREMENTAL = 1 ether;
    uint256 constant internal SCALE_FACTOR = 1000000000;

    /// @dev Fixed-point precision (RAY = 1e27) used by BOTH:
    ///      (a) the accRewardPerWeightedBC accumulator, and
    ///      (b) the auto-compound accBCMultiplier.
    ///      Set to 1e27 so that small reward deltas don't round to zero
    ///      against realistic totalWeightedBC magnitudes (~1e18 wei units).
    uint256 constant internal REWARD_PRECISION = 1e27;

    /// @dev Alias for REWARD_PRECISION when used as multiplier precision. Same
    ///      value, separate name so reading the code makes it obvious which
    ///      fixed-point system is being used.
    uint256 constant internal MULTIPLIER_RAY = 1e27;

    /// @dev Minimum raw bcShares minted per deposit — the dust floor for the
    ///      bonding-curve ledger. There is intentionally no companion floor on
    ///      weightedBC: weightedBC is only ever a multiplier in the reward math,
    ///      never a divisor, so a zero-weight position is safe — it earns no BC
    ///      reward. A weightedBC floor (`bcShares · RAY / accBCMultiplier ≥ 1e9`)
    ///      would rise with accBCMultiplier and eventually reject all small deposits.
    uint256 constant internal MIN_BC_SHARES_AT_DEPOSIT = 1e9;

    /// @dev Hard cap on `_totalBCShares` to prevent silent uint256 overflow
    ///      inside `_ethereumToShares`. The curve's
    ///      dominant term is `_scaledIncremental² · _totalBCShares²` =
    ///      `1e18 · _totalBCShares²`. uint256 max ≈ 1.16e77, so overflow
    ///      occurs at `_totalBCShares > ~3.3e29`. CURVE_MAX_BC = 1e29 leaves
    ///      ~1 order of magnitude safety margin from the actual overflow
    ///      bound and ~2 orders of magnitude headroom over realistic
    ///      operating envelopes (~1e26–1e28 at multi-million-ETH pool
    ///      sizes). New deposits revert "BC:CAP" once
    ///      this cap is hit; protocol must then govern an upgrade to a
    ///      higher-precision curve before further bonding mints can happen.
    uint256 constant internal CURVE_MAX_BC = 1e29;

    /// @dev Defense-in-depth for curve-cap overflow safety. The CURVE_MAX_BC
    ///      cap above bounds `_totalBCShares` (the dominant sqrt
    ///      argument term) but does NOT bound `_ethereum` directly. The
    ///      second sqrt argument term is `2 * (P_i*1e18) * (eth*1e18)` =
    ///      `2e45 * eth`, which would overflow uint256 at `eth > 5.8e31` wei
    ///      (~58T ETH — physically impossible, but not contract-enforced).
    ///      MAX_DEPOSIT_PER_TX = 1e26 wei (~100M ETH per single submit) sits
    ///      ~5.8e5x below the overflow point and well above any realistic
    ///      deposit; it closes the per-tx unbounded-variable gap so the
    ///      curve math is provably safe inside the cap regardless of how
    ///      `_ethereum` is supplied.
    uint256 constant internal MAX_DEPOSIT_PER_TX = 1e26;

    // ================================================================
    // UnstructuredStorage-keyed mapping slots.
    // Each mapping lives at a named keccak-derived slot rather than a
    // declaration-order slot, so adding storage variables in future cannot
    // shift an existing mapping (slot-drift safety).
    // keccak256("quoti.QtETH.shares")
    bytes32 internal constant SHARES_POSITION =
        0x36790ad8029ebfc617b64eb50c6d60ea8b1205f8b356287a9925e185bb4bb69e;
    // keccak256("quoti.QtETH.allowances")
    bytes32 internal constant ALLOWANCES_POSITION =
        0x5ca3ad3eba390f56a99d72f5ee08fae54fccb18b1123a03395d5adabd3ad2295;
    // keccak256("quoti.QtETH.bcShares")
    bytes32 internal constant BC_SHARES_POSITION =
        0x570e93f66387aa8820847ae9d377677972af7aa87aace5c18396469b06972232;
    // keccak256("quoti.QtETH.weightedBC")
    bytes32 internal constant WEIGHTED_BC_POSITION =
        0x4414d99a75b12f49f80309c2d4105f337de1e3cf53e98dde243e5ae5c2f4a576;
    // keccak256("quoti.QtETH.entryMultiplier")
    bytes32 internal constant ENTRY_MULTIPLIER_POSITION =
        0x3389800622a61fe46c28cde518b074f6d47898be5c54cf53e5f076dfb2339a48;
    // keccak256("quoti.QtETH.rewardDebt")
    bytes32 internal constant REWARD_DEBT_POSITION =
        0x4b8bcd90a35e3330a92b79b3c45ba167787e54b97722fd4b695128363929d797;

    // ----------------------------------------------------------------
    // Typed slot-access helpers — inlined by the compiler.
    // In Solidity 0.4.24 storage mapping references cannot be returned
    // from functions, so each mapping is accessed via assembly-based
    // read/write helpers that resolve the EVM slot at runtime.
    // ----------------------------------------------------------------

    function _sharesRead(address _a) private view returns (uint256) {
        return UnstructuredRefStorage.storageMapAddressUint256Read(SHARES_POSITION, _a);
    }
    function _sharesWrite(address _a, uint256 _v) private {
        UnstructuredRefStorage.storageMapAddressUint256Write(SHARES_POSITION, _a, _v);
    }

    function _allowancesRead(address _o, address _s) private view returns (uint256) {
        return UnstructuredRefStorage.storageMapAddressMapAddressUint256Read(ALLOWANCES_POSITION, _o, _s);
    }
    function _allowancesWrite(address _o, address _s, uint256 _v) private {
        UnstructuredRefStorage.storageMapAddressMapAddressUint256Write(ALLOWANCES_POSITION, _o, _s, _v);
    }

    function _bcSharesRead(address _a) private view returns (uint256) {
        return UnstructuredRefStorage.storageMapAddressUint256Read(BC_SHARES_POSITION, _a);
    }
    function _bcSharesWrite(address _a, uint256 _v) private {
        UnstructuredRefStorage.storageMapAddressUint256Write(BC_SHARES_POSITION, _a, _v);
    }

    function _weightedBCRead(address _a) private view returns (uint256) {
        return UnstructuredRefStorage.storageMapAddressUint256Read(WEIGHTED_BC_POSITION, _a);
    }
    function _weightedBCWrite(address _a, uint256 _v) private {
        UnstructuredRefStorage.storageMapAddressUint256Write(WEIGHTED_BC_POSITION, _a, _v);
    }

    function _entryMultiplierRead(address _a) private view returns (uint256) {
        return UnstructuredRefStorage.storageMapAddressUint256Read(ENTRY_MULTIPLIER_POSITION, _a);
    }
    function _entryMultiplierWrite(address _a, uint256 _v) private {
        UnstructuredRefStorage.storageMapAddressUint256Write(ENTRY_MULTIPLIER_POSITION, _a, _v);
    }

    function _rewardDebtRead(address _a) private view returns (uint256) {
        return UnstructuredRefStorage.storageMapAddressUint256Read(REWARD_DEBT_POSITION, _a);
    }
    function _rewardDebtWrite(address _a, uint256 _v) private {
        UnstructuredRefStorage.storageMapAddressUint256Write(REWARD_DEBT_POSITION, _a, _v);
    }

    /// keccak256("quoti.QtETH.totalShares")
    bytes32 internal constant TOTAL_SHARES_POSITION =
        0xd496fafdce710ba5b8ec9accf923b3c707dcacf72d1264b1785f675e66b756b8;

    /// @dev Address of the ERC-721 NFT withdrawal queue.
    /// Used by transferFrom WQ-recipient gate.
    /// keccak256("quoti.Quoti.withdrawalQueue")
    bytes32 internal constant WITHDRAWAL_QUEUE_POSITION =
        0x2b1036c3a7b4a083fc2361d03125ff20315cd86761db2b554c3986e50e35649f;

    /// @dev Σ bcShares[u]. Drives the bonding-curve denominator in
    /// _ethereumToShares. NOT used by the accumulator.
    /// keccak256("quoti.QtETH.totalBCShares")
    bytes32 internal constant TOTAL_BC_SHARES_POSITION =
        0x906769b639386b1adee44f2983b05d171486ef38386d7554a315cac8e2ad2b42;

    /// keccak256("quoti.QtETH.accRewardPerWeightedBC")
    /// Reward accumulator, keyed on weightedBC.
    /// Grows by `stakerRewards · RAY / totalWeightedBC` each oracle report.
    /// keccak256("quoti.QtETH.accRewardPerWeightedBC")
    bytes32 internal constant ACC_REWARD_PER_WEIGHTED_BC_POSITION =
        0x5deb278fe1ea749b98c04645b3f9e86a6509ac6205c5fc7f04b3f73dc67018d2;

    /// Σ weightedBC[u]. Used as the denominator when growing
    /// accRewardPerWeightedBC each report.
    /// keccak256("quoti.QtETH.totalWeightedBC")
    bytes32 internal constant TOTAL_WEIGHTED_BC_POSITION =
        0x778dd1ad8b4c675c1518d4525078c77370957c548b974d48489e3a1baabdaa55;

    /// Global auto-compound multiplier in RAY (1e27) precision.
    /// Reads as RAY (= 1.0) when uninitialised. Each oracle report multiplies
    /// it by (1 + stakerRewards / preEffectiveTPE), so it monotonically grows
    /// across rewards. New deposits divide their fresh bcShares by this
    /// multiplier when computing weightedBC, so later entrants get a smaller
    /// reward-weight slice — the auto-compound effect.
    /// keccak256("quoti.QtETH.accBCMultiplier")
    bytes32 internal constant ACC_BC_MULTIPLIER_POSITION =
        0x55c423205e3e587f18f38140c90854c6586d4ce5bcf7e14bedc59f013618f0fb;

    /// Tracks the pending-reward bucket that's excluded from effectiveTPE.
    /// keccak256("quoti.QtETH.totalUnharvestedBCRewards")
    bytes32 internal constant TOTAL_UNHARVESTED_BC_REWARDS_POSITION =
        0x2386465558613f1574e0bb336c61cb6546925444742ce14c54f19597ca2ecafc;

    /// Staker rewards that would yield delta = 0 in the accumulator
    /// (because totalBC * 1 wei > stakerRewards * PRECISION) are
    /// held here and added to the next non-zero-delta accumulator update,
    /// rather than being left permanently unattributed in the unharvested bucket.
    /// keccak256("quoti.QtETH.bcRewardCarryOver")
    bytes32 internal constant BC_REWARD_CARRY_OVER_POSITION =
        0x7d57e7207fddef4d2c2065dea477f5d3a62eff4e189531c333cb43910b4132b0;

    event TransferShares(
        address indexed from,
        address indexed to,
        uint256 sharesValue
    );

    event SharesBurnt(
        address indexed account,
        uint256 preRebaseTokenAmount,
        uint256 postRebaseTokenAmount,
        uint256 sharesAmount
    );

    /// @notice Emitted when a user's pending BC reward materialises as deposit shares.
    event RewardHarvested(
        address indexed account,
        uint256 rewardETH,
        uint256 rewardShares
    );

    /// @notice Emitted when an exiting position's pending BC reward is forfeited (released to the
    /// unharvested-reward bucket for the remaining holders) instead of harvested, to avoid minting at the
    /// transiently reduced share rate during withdrawal-queue finalization. Declared here so it is part of
    /// the contract ABI; emitted from QtETHTransferLib.forfeitBCRewardToBucket under DELEGATECALL.
    event RewardForfeited(
        address indexed account,
        uint256 pending
    );

    /// @notice Emitted when the global BC reward accumulator changes.
    /// Includes the new accBCMultiplier value as well so integrators see
    /// both signals (reward distribution + compound rate) from a single event.
    event BCRewardAccumulatorUpdated(
        uint256 stakerRewardsAdded,
        uint256 newAccRewardPerWeightedBC,
        uint256 newTotalUnharvestedBCRewards,
        uint256 newAccBCMultiplier
    );

    /// @notice Emitted when a deposit would mint zero weighted BC — reverts, logged once.
    event ZeroBCWeightDepositRejected(address indexed depositor, uint256 ethAmount);

    // ================================================================
    // ERC20 (transfers disabled — Pausable + explicit reverts)
    // ================================================================

    function name() external pure returns (string) { return "Quoti Staked ETH"; }
    function symbol() external pure returns (string) { return "qtETH"; }
    function decimals() external pure returns (uint8) { return 18; }

    function totalSupply() external view returns (uint256) {
        // Total supply reflects the full ETH under protocol control, including
        // the unharvested BC-reward bucket. Callers comparing totalSupply to
        // Σ balanceOf must know that Σ balanceOf < totalSupply by exactly
        // unharvestedBC (the bucket is not attributed to any single account yet).
        return _getTotalPooledEther();
    }
    function getTotalPooledEther() external view returns (uint256) { return _getTotalPooledEther(); }

    /**
     * @notice balanceOf = depositShareValue (at share rate vs effectiveTPE)
     *                   + pendingBCReward (the user's slice of unharvestedBC).
     * @dev Fixed-point identity: for any two users u,v:
     *        Σ depositShareValue + Σ pendingBCReward = effectiveTPE + unharvestedBC = rawTPE
     *      So the sum of all balances equals totalSupply (modulo 1-wei floor dust).
     */
    function balanceOf(address _account) external view returns (uint256) {
        return getPooledEthByShares(_sharesOf(_account)).add(_pendingBCReward(_account));
    }

    function transfer(address, uint256) external returns (bool) { revert("NON_TRANSFERABLE"); }
    function allowance(address _owner, address _spender) external view returns (uint256) {
        return _allowancesRead(_owner, _spender);
    }

    function approve(address _spender, uint256 _amount) external returns (bool) {
        _approve(msg.sender, _spender, _amount);
        return true;
    }

    /// @dev WQ-only transferFrom. Recipient MUST be the
    /// configured withdrawal queue — user-to-user transfers remain blocked.
    /// Entry point upstream WithdrawalQueueBase._requestWithdrawal calls to
    /// escrow user shares at request time. Prevents the share-rate distortion that
    /// burning at request time would cause, by MOVING shares (not burning) — totalShares
    /// is unchanged at request time.
    function transferFrom(address _sender, address _recipient, uint256 _amount) external returns (bool) {
        require(_recipient == _getWithdrawalQueue(), "ONLY_WQ_RECIPIENT");
        _spendAllowance(_sender, msg.sender, _amount);
        uint256 sharesToTransfer = getSharesByPooledEth(_amount);
        _transfer(_sender, _recipient, sharesToTransfer);
        return true;
    }

    function increaseAllowance(address, uint256) external returns (bool) { revert("NON_TRANSFERABLE"); }
    function decreaseAllowance(address, uint256) external returns (bool) { revert("NON_TRANSFERABLE"); }
    function transferShares(address _recipient, uint256 _sharesAmount) external returns (uint256) { _recipient; _sharesAmount; revert("NON_TRANSFERABLE"); }
    function transferSharesFrom(address, address, uint256) external returns (uint256) { revert("NON_TRANSFERABLE"); }

    // ================================================================
    // Share rate (EFFECTIVE TPE) — core of the dual-accounting design
    // ================================================================

    function getTotalShares() external view returns (uint256) { return _getTotalShares(); }
    function sharesOf(address _account) external view returns (uint256) { return _sharesOf(_account); }

    /**
     * @dev Share rate uses EFFECTIVE totalPooledEther = rawTPE − unharvestedBCRewards.
     *      Callers of getSharesByPooledEth / getPooledEthByShares therefore see a
     *      share rate that does NOT inflate when oracle reports deliver staker
     *      rewards — those rewards route through the BC accumulator instead.
     */
    function getSharesByPooledEth(uint256 _ethAmount) public view returns (uint256) {
        return _ethAmount.mul(_getTotalShares()).div(_getEffectiveTotalPooledEther());
    }

    function getPooledEthByShares(uint256 _sharesAmount) public view returns (uint256) {
        return _sharesAmount.mul(_getEffectiveTotalPooledEther()).div(_getTotalShares());
    }

    /**
     * @dev Effective totalPooledEther subtracts the accumulator bucket.
     *      If unharvestedBC >= rawTPE (reachable only through rounding),
     *      clamp to 1 wei to prevent division by zero.
     */
    function _getEffectiveTotalPooledEther() internal view returns (uint256) {
        return _effectiveOf(_getTotalPooledEther());
    }

    /// @dev Same clamp as `_getEffectiveTotalPooledEther` but with a caller-supplied
    ///      raw TPE — saves redundant SLOADs in oracle-report paths that already
    ///      have rawTPE in scope.
    function _effectiveOf(uint256 _raw) internal view returns (uint256) {
        uint256 bucket = TOTAL_UNHARVESTED_BC_REWARDS_POSITION.getStorageUint256();
        if (bucket >= _raw) return 1;
        return _raw - bucket;
    }

    // ================================================================
    // BC-share views
    // ================================================================

    function bcSharesOf(address _account) external view returns (uint256) { return _bcSharesRead(_account); }
    function getTotalBCShares() external view returns (uint256) {
        return TOTAL_BC_SHARES_POSITION.getStorageUint256();
    }
    /// Stored weighted reward weight (FIXED between interactions).
    function weightedBCOf(address _account) external view returns (uint256) { return _weightedBCRead(_account); }
    function entryMultiplierOf(address _account) external view returns (uint256) {
        return _entryMultiplierRead(_account);
    }
    function getTotalWeightedBC() external view returns (uint256) {
        return TOTAL_WEIGHTED_BC_POSITION.getStorageUint256();
    }
    function getAccRewardPerWeightedBC() external view returns (uint256) {
        return ACC_REWARD_PER_WEIGHTED_BC_POSITION.getStorageUint256();
    }
    /// Current auto-compound multiplier (RAY). Reads as RAY (=1.0)
    /// pre-init; that's the correct neutral-element value, so harvest math
    /// still works on a fresh deploy without an explicit init.
    function getAccBCMultiplier() external view returns (uint256) {
        return _accBCMultiplier();
    }
    function getTotalUnharvestedBCRewards() public view returns (uint256) {
        return TOTAL_UNHARVESTED_BC_REWARDS_POSITION.getStorageUint256();
    }
    function pendingReward(address _account) external view returns (uint256) {
        return _pendingBCReward(_account);
    }

    /// @dev Defensive read of accBCMultiplier — treats an uninitialised slot
    ///      as RAY (= 1.0). This means division-by-multiplier in
    ///      _mintBCShares always returns sensible weightedBC, even if
    ///      Quoti._initialize_v2 has not seeded the slot.
    function _accBCMultiplier() internal view returns (uint256) {
        uint256 m = ACC_BC_MULTIPLIER_POSITION.getStorageUint256();
        return m == 0 ? MULTIPLIER_RAY : m;
    }

    /// @notice Materialise pending BC reward as deposit shares. Called automatically
    ///         on deposit/burn; also callable directly by the user.
    function claimReward() external {
        _harvestBCReward(msg.sender);
    }

    // ================================================================
    // Abstract hooks
    // ================================================================

    function _getTotalPooledEther() internal view returns (uint256);

    function _getTotalShares() internal view returns (uint256) {
        return TOTAL_SHARES_POSITION.getStorageUint256();
    }

    function _sharesOf(address _account) internal view returns (uint256) { return _sharesRead(_account); }

    // ================================================================
    // Reward accumulator logic
    // ================================================================

    /**
     * @dev Pending formula — uses weightedBC, not raw bcShares.
     *
     *   pending = weightedBC[u] · accRewardPerWeightedBC / PRECISION − rewardDebt
     *
     * Derivation:
     *   1. accRewardPerWeightedBC is "ETH per unit-weightedBC, accumulated
     *      across every report since genesis" (in RAY-scaled units).
     *   2. (weightedBC[u] · accRewardPerWeightedBC) is the ETH this user
     *      WOULD have received if they had held weightedBC[u] forever.
     *   3. rewardDebt[u] is the same product, snapshotted at the user's
     *      last interaction. So accumulated − debt = "ETH this user has
     *      earned SINCE that snapshot" — i.e. their pending balance.
     *
     * Always ≥ 0 by construction:
     *   - weightedBC[u] only changes inside _mintBCShares / _burnShares /
     *     _harvestBCReward, and EVERY one of those re-snapshots
     *     rewardDebt to match the new weightedBC at the current
     *     accumulator. So debt never drifts ABOVE the accumulator.
     */
    function _pendingBCReward(address _account) internal view returns (uint256) {
        uint256 userWBC = _weightedBCRead(_account);
        if (userWBC == 0) return 0;

        uint256 accReward = ACC_REWARD_PER_WEIGHTED_BC_POSITION.getStorageUint256();
        uint256 accumulated = userWBC.mul(accReward).div(REWARD_PRECISION);
        uint256 debt = _rewardDebtRead(_account);

        if (accumulated <= debt) return 0;
        return accumulated.sub(debt);
    }

    /**
     * @dev Harvest — moves pending ETH from the accumulator bucket to the user's
     *      deposit shares. Keeps the share rate flat because unharvestedBC and
     *      TS move by offsetting amounts (see effectiveTPE invariant below).
     *
     *      Invariant preserved across harvest:
     *          effectiveTPE_after / TS_after == effectiveTPE_before / TS_before
     *      because:
     *          effectiveTPE_after = (rawTPE − (unharvestedBC − pending))
     *                             = effectiveTPE_before + pending
     *          TS_after           = TS_before + rewardShares
     *          rewardShares       = pending · TS_before / effectiveTPE_before
     */
    /// @dev Harvest pending BC reward — delegates to QtETHTransferLib.harvestBCReward.
    function _harvestBCReward(address _account) internal {
        QtETHTransferLib.harvestBCReward(_account);
    }

    /// @dev BC-share mint — delegates to QtETHTransferLib.mintBCShares.
    ///      Harvest first, then library updates both BC ledgers.
    function _mintBCShares(address _recipient, uint256 _bcSharesAmount) internal {
        _harvestBCReward(_recipient);
        QtETHTransferLib.mintBCShares(_recipient, _bcSharesAmount);
    }

    /**
     * @dev Accumulator update — called from Quoti._processRewards().
     *      Two SSTOREs on the steady path:
     *        (1) accRewardPerWeightedBC  — distributes ETH proportional to
     *                                       each user's stable weightedBC.
     *        (2) accBCMultiplier         — compounds the future-reward
     *                                       discount for new entrants.
     *
     *      `_preEffectiveTPE` is needed because the multiplier's growth
     *      ratio is `stakerRewards / preEffectiveTPE` — i.e. the yield
     *      this report delivered to the staker pool. Quoti captures
     *      preEffectiveTPE at step 1 of _handleOracleReport and passes it
     *      down through _processRewards.
     *
     *      Reading the function top-to-bottom:
     *        a. Fold any carry-over from a prior round that rounded to 0.
     *        b. Empty-pool guard: if no holder has weightedBC yet, return
     *           the entire effective amount so Quoti can hold it in the
     *           buffer as a dust credit. Reset the carry-over, since
     *           accumulating carry-over against an empty pool indefinitely
     *           would be incorrect.
     *        c. delta = effective · RAY / totalWeightedBC. If delta rounds
     *           to 0 (totalWeightedBC much larger than effective · RAY),
     *           carry the entire effective forward instead of leaving it
     *           unattributed.
     *        d. consumed = delta · totalWeightedBC / RAY. Always ≤ effective;
     *           the difference is the new carry.
     *        e. accRewardPerWeightedBC += delta.
     *        f. unharvestedBC bucket += consumed (this is the ETH the share
     *           rate must subtract so balances don't double-count).
     *        g. Compound accBCMultiplier by (1 + consumed/preEffectiveTPE)
     *           in RAY arithmetic. Skip if preEffectiveTPE is 0 (genesis)
     *           or if the growth would round to zero.
     *
     *      WHY consumed (not effective) feeds the multiplier growth:
     *        The multiplier represents "yield delivered to the BC reward
     *        weight pool". Carry-over residuals haven't been delivered
     *        yet — they sit in BC_REWARD_CARRY_OVER until a future round
     *        consumes them. Compounding on `effective` would double-count
     *        the residual in subsequent rounds.
     */

    // ================================================================
    // Deposit-share mint / burn
    // ================================================================

    function _mintShares(address _recipient, uint256 _sharesAmount) internal returns (uint256 newTotalShares) {
        require(_recipient != address(0), "MINT_TO_ZERO_ADDR");
        newTotalShares = _getTotalShares().add(_sharesAmount);
        TOTAL_SHARES_POSITION.setStorageUint256(newTotalShares);
        _sharesWrite(_recipient, _sharesRead(_recipient).add(_sharesAmount));
    }

    /**
     * @dev Burn deposit shares — harvests first so pending rewards aren't lost,
     *      then burns deposit shares AND proportional BC shares together.
     *      Called by Quoti.requestWithdrawal() (direct-burn flow).
     */
    function _burnShares(address _account, uint256 _sharesAmount) internal returns (uint256 newTotalShares) {
        require(_account != address(0), "BURN_FROM_ZERO_ADDR");

        _harvestBCReward(_account);

        uint256 accountShares = _sharesRead(_account);
        require(_sharesAmount <= accountShares, "BALANCE_EXCEEDED");

        uint256 preRebaseTokenAmount = getPooledEthByShares(_sharesAmount);

        newTotalShares = _getTotalShares().sub(_sharesAmount);
        TOTAL_SHARES_POSITION.setStorageUint256(newTotalShares);
        _sharesWrite(_account, accountShares.sub(_sharesAmount));

        // Burn TWO ledgers proportionally — raw bcShares (for the
        // curve) and weightedBC (for the accumulator). The same round-up
        // (ceil-div) applies to BOTH ledgers, since either one being
        // floor-rounded to 0 would re-enable the reward-on-unbacked-stake
        // attack described below.
        //
        // Why ceil-div: an attacker who can burn 1 wei of deposit shares and
        // keep 100% of their BC weight would earn rewards on stake they no
        // longer back. Ceil-div forces every positive deposit-burn to also
        // burn AT LEAST 1 wei of BC AND 1 wei of weightedBC.
        //
        // Ceil-div formula: (a*b + c − 1) / c. Clamp at the user's holding
        // to guard against the case where _sharesAmount == accountShares
        // (exact division + 1 would otherwise exceed).
        if (_bcSharesRead(_account) > 0 && accountShares > 0) {
            _burnBCAndWeighted(_account, _sharesAmount, accountShares);
        }

        uint256 postRebaseTokenAmount = getPooledEthByShares(_sharesAmount);
        emit SharesBurnt(_account, preRebaseTokenAmount, postRebaseTokenAmount, _sharesAmount);
    }

    /// @dev Delegates to QtETHTransferLib.burnBCAndWeighted.
    function _burnBCAndWeighted(address _account, uint256 _sharesAmount, uint256 _accountShares) internal {
        QtETHTransferLib.burnBCAndWeighted(_account, _sharesAmount, _accountShares);
    }

    /// @dev Settle a holder's BC ledger IN PLACE (forfeit pending +
    ///      burn the proportional bcShares/weightedBC) WITHOUT changing totalShares. Strips BC
    ///      weight off WQ shares before they are pushed to the Burner, so the Burner only ever
    ///      holds BC-free shares.
    ///
    ///      Finalization over-mint guard: there is deliberately NO _harvestBCReward call here.
    ///      Harvesting MINTS shares sized by `getSharesByPooledEth(pending)`, and at this point in
    ///      _handleOracleReport the share rate is transiently depressed — the withdrawal's ETH has
    ///      been locked (Step 5) but its shares are not yet burned (Step 6) — so a harvest would over-mint
    ///      unbacked shares, diluting the remaining holders. Instead, _burnBCAndWeighted
    ///      FORFEITS the pending into the bucket (no mint, reads no rate), releasing it into
    ///      effectiveTPE for the remaining holders.
    function _settleBCLedgerAtWQ(address _account, uint256 _sharesPortion, uint256 _accountShares) internal {
        if (_accountShares > 0) {
            _burnBCAndWeighted(_account, _sharesPortion, _accountShares);
        }
    }

    /// @dev Move shares internally WITHOUT touching the BC ledger or
    ///      totalShares (the BC was already settled at source). The soulbound property is
    ///      preserved: this is an internal-only move, NOT a public transfer. The moved shares
    ///      are burned later from `_to`.
    function _moveSharesForBurn(address _from, address _to, uint256 _shares) internal {
        uint256 fromShares = _sharesRead(_from);
        require(_shares <= fromShares, "BALANCE_EXCEEDED");
        _sharesWrite(_from, fromShares.sub(_shares));
        _sharesWrite(_to, _sharesRead(_to).add(_shares));
    }

    // ================================================================
    // Bonding curve — keyed on TOTAL_BC_SHARES
    // ================================================================

    function _ethereumToShares(uint256 _ethereum) internal view returns (uint256) {
        uint256 _tokenPriceInitial = TOKEN_PRICE_INITIAL * 1e18;
        uint256 _scaledIncremental = TOKEN_PRICE_INCREMENTAL / SCALE_FACTOR;
        uint256 _totalBCShares = TOTAL_BC_SHARES_POSITION.getStorageUint256();
        // Hard cap before any unguarded `*` / `**` ops can wrap.
        // See CURVE_MAX_BC docstring for the math behind 1e29.
        // The same bound also implicitly limits `_totalBCShares + minted`,
        // since a successful mint here is added to the slot AFTER this
        // function returns.
        require(_totalBCShares <= CURVE_MAX_BC, "BC:CAP");
        // Defense-in-depth: bound the second unbounded variable
        // (`_ethereum`) so the second sqrt term cannot overflow regardless
        // of caller. See MAX_DEPOSIT_PER_TX docstring.
        require(_ethereum <= MAX_DEPOSIT_PER_TX, "BC:ETH_CAP");
        uint256 _sharesReceived =
         (
            (
                Math256.sqrt(
                        (_tokenPriceInitial**2)
                        + (2*(_scaledIncremental * 1e18)*(_ethereum * 1e18))
                        + (((_scaledIncremental)**2)*(_totalBCShares**2))
                        + (2*(_scaledIncremental)*_tokenPriceInitial*_totalBCShares)
                    )
                - _tokenPriceInitial
            ) / _scaledIncremental
        ) - _totalBCShares;
        return _sharesReceived;
    }

    // ================================================================
    // Event helpers
    // ================================================================

    function _emitTransferEvents(address _from, address _to, uint _tokenAmount, uint256 _sharesAmount) internal {
        emit Transfer(_from, _to, _tokenAmount);
        emit TransferShares(_from, _to, _sharesAmount);
    }

    function _emitTransferAfterMintingShares(address _to, uint256 _sharesAmount) internal {
        _emitTransferEvents(address(0), _to, getPooledEthByShares(_sharesAmount), _sharesAmount);
    }

    function _mintInitialShares(uint256 _sharesAmount) internal {
        _mintShares(INITIAL_TOKEN_HOLDER, _sharesAmount);
        _emitTransferAfterMintingShares(INITIAL_TOKEN_HOLDER, _sharesAmount);
    }

    // ================================================================
    // ERC-20 internal helpers (approve / transferFrom path)
    // ================================================================

    /// @dev Internal slot reader used by transferFrom WQ-recipient gate.
    function _getWithdrawalQueue() internal view returns (address) {
        return WITHDRAWAL_QUEUE_POSITION.getStorageAddress();
    }

    /// @dev ERC-20 _approve — delegates to QtETHTransferLib.approve.
    function _approve(address _owner, address _spender, uint256 _amount) internal {
        QtETHTransferLib.approve(_owner, _spender, _amount);
    }

    /// @dev ERC-20 _spendAllowance — delegates to QtETHTransferLib.spendAllowance.
    function _spendAllowance(address _owner, address _spender, uint256 _amount) internal {
        QtETHTransferLib.spendAllowance(_owner, _spender, _amount);
    }

    /// @dev BC dual-ledger share transfer. The only caller is transferFrom, which gates the
    ///      recipient to the WithdrawalQueue (qtETH is soulbound). Harvests the sender (pays out their
    ///      pre-request reward), then QtETHTransferLib.transfer moves the shares to the queue and
    ///      RETIRES the sender's BC weight — the queue holds no BC weight and never
    ///      earns, so it is not harvested here. (Restoring transferability would require crediting a
    ///      non-WQ recipient instead of retiring — see QtETHTransferLib._retireBCLedger.)
    function _transfer(address _sender, address _recipient, uint256 _sharesAmount) internal {
        require(_sender != address(0), "TRANSFER_FROM_ZERO_ADDR");
        require(_recipient != address(0), "TRANSFER_TO_ZERO_ADDR");
        require(_recipient != address(this), "TRANSFER_TO_STETH_CONTRACT");
        _whenNotStopped();
        _harvestBCReward(_sender);
        QtETHTransferLib.transfer(_sender, _recipient, _sharesAmount);
    }
}
