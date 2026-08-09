// SPDX-FileCopyrightText: 2026 Quoti <info@quoti.org>
// SPDX-License-Identifier: GPL-3.0
pragma solidity 0.4.24;

import "@aragon/os/contracts/common/UnstructuredStorage.sol";
import "@aragon/os/contracts/lib/math/SafeMath.sol";
import "./UnstructuredRefStorage.sol";

/// @notice External library hosting the bonding-curve accounting bodies for QtETH.
///         Called via DELEGATECALL from QtETH wrappers, so all storage reads and writes
///         target QtETH's (Quoti's) slots. Every slot constant below MUST match QtETH
///         exactly; any divergence silently corrupts state.
///
///         Functions are `public` to give callers a stable ABI for DELEGATECALL dispatch.
///
///         This library introduces no assembly of its own; all assembly resides in the
///         audited UnstructuredStorage (Aragon) and UnstructuredRefStorage libraries.
library QtETHTransferLib {
    using SafeMath for uint256;
    using UnstructuredStorage for bytes32;

    // ----------------------------------------------------------------
    // Slot constants — MUST match QtETH.sol exactly
    // ----------------------------------------------------------------

    /// keccak256("quoti.QtETH.totalShares")
    bytes32 internal constant TOTAL_SHARES_POSITION =
        0xd496fafdce710ba5b8ec9accf923b3c707dcacf72d1264b1785f675e66b756b8;

    /// keccak256("quoti.QtETH.accRewardPerWeightedBC")
    bytes32 internal constant ACC_REWARD_PER_WEIGHTED_BC_POSITION =
        0x5deb278fe1ea749b98c04645b3f9e86a6509ac6205c5fc7f04b3f73dc67018d2;

    /// keccak256("quoti.QtETH.totalWeightedBC")
    bytes32 internal constant TOTAL_WEIGHTED_BC_POSITION =
        0x778dd1ad8b4c675c1518d4525078c77370957c548b974d48489e3a1baabdaa55;

    /// keccak256("quoti.QtETH.accBCMultiplier")
    bytes32 internal constant ACC_BC_MULTIPLIER_POSITION =
        0x55c423205e3e587f18f38140c90854c6586d4ce5bcf7e14bedc59f013618f0fb;

    /// keccak256("quoti.QtETH.totalUnharvestedBCRewards")
    bytes32 internal constant TOTAL_UNHARVESTED_BC_REWARDS_POSITION =
        0x2386465558613f1574e0bb336c61cb6546925444742ce14c54f19597ca2ecafc;

    // MUST stay byte-identical to QtETH.sol.
    // keccak256("quoti.QtETH.totalBCShares")
    bytes32 internal constant TOTAL_BC_SHARES_POSITION =
        0x906769b639386b1adee44f2983b05d171486ef38386d7554a315cac8e2ad2b42;

    // Mapping base slots — MUST match QtETH.sol.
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
    // Numeric constants — MUST match QtETH + Quoti
    // ----------------------------------------------------------------

    uint256 internal constant INFINITE_ALLOWANCE = ~uint256(0);
    uint256 internal constant REWARD_PRECISION = 1e27;
    uint256 internal constant MULTIPLIER_RAY = 1e27;
    uint256 internal constant MIN_BC_SHARES_AT_DEPOSIT = 1e9;
    /// @dev Insolvency floor (1e-6 ETH). Below this effectiveTPE the share rate has collapsed into a
    ///      near-zero regime: _getEffectiveTotalPooledEther clamps to 1 once the unharvested-reward
    ///      bucket >= raw total pooled ether, and a deep slash can also leave effectiveTPE a small
    ///      positive value. Minting against such a small divisor would produce a disproportionately
    ///      large share count, so harvest and fee mints are skipped below this floor. It sits far below
    ///      any realistic TVL, so it is not reached in normal operation. MUST match
    ///      QuotiOracleReportLib.MIN_EFFECTIVE_TPE.
    uint256 internal constant MIN_EFFECTIVE_TPE = 1e12;

    // ----------------------------------------------------------------
    // Events — MUST match QtETH exactly (same signatures → same topics).
    // Emitted under DELEGATECALL so they appear at Quoti's address.
    // ----------------------------------------------------------------

    event Transfer(address indexed from, address indexed to, uint256 value);
    event TransferShares(address indexed from, address indexed to, uint256 sharesValue);
    event RewardHarvested(address indexed account, uint256 rewardETH, uint256 rewardShares);
    event RewardForfeited(address indexed account, uint256 pending);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    // ----------------------------------------------------------------
    // Internal slot-access helpers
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

    // ----------------------------------------------------------------
    // Local copies of QtETH helpers, kept here to avoid a call
    // back across the DELEGATECALL boundary
    // ----------------------------------------------------------------

    /// @dev Total shares from UnstructuredStorage.
    function _getTotalShares() private view returns (uint256) {
        return TOTAL_SHARES_POSITION.getStorageUint256();
    }

    /// @dev Total pooled ether, read from Quoti's storage under DELEGATECALL.
    ///      Quoti._getTotalPooledEther() sums bufferedEther + depositedValidators * 32e18 + beaconBalance.
    ///      Under DELEGATECALL address(this) is the Quoti proxy, so this.getTotalPooledEther() resolves
    ///      to a STATICCALL to Quoti's own implementation.
    function _getTotalPooledEther() private view returns (uint256) {
        // Under DELEGATECALL address(this) is the Quoti proxy. Quoti exposes
        // getTotalPooledEther() externally (since QtETH defines it as abstract).
        // Calling it as `this.getTotalPooledEther()` makes a STATICCALL to self.
        return IQuotiSelf(address(this)).getTotalPooledEther();
    }

    /// @dev Effective TPE = rawTPE − unharvestedBCRewards (clamped to 1).
    function _getEffectiveTotalPooledEther() private view returns (uint256) {
        uint256 raw = _getTotalPooledEther();
        uint256 bucket = TOTAL_UNHARVESTED_BC_REWARDS_POSITION.getStorageUint256();
        if (bucket >= raw) return 1;
        return raw - bucket;
    }

    /// @dev Local equivalent of getSharesByPooledEth; computed in-library to avoid a STATICCALL.
    function _getSharesByPooledEth(uint256 _ethAmount) private view returns (uint256) {
        return _ethAmount.mul(_getTotalShares()).div(_getEffectiveTotalPooledEther());
    }

    /// @dev Local equivalent of getPooledEthByShares; computed in-library to avoid a STATICCALL.
    function _getPooledEthByShares(uint256 _sharesAmount) private view returns (uint256) {
        return _sharesAmount.mul(_getEffectiveTotalPooledEther()).div(_getTotalShares());
    }

    /// @dev Local equivalent of accBCMultiplier; returns MULTIPLIER_RAY (1e27) when the stored value is 0.
    function _accBCMultiplier() private view returns (uint256) {
        uint256 m = ACC_BC_MULTIPLIER_POSITION.getStorageUint256();
        return m == 0 ? MULTIPLIER_RAY : m;
    }

    /// @dev Local equivalent of _mintShares; increments TOTAL_SHARES and shares[recipient].
    function _mintShares(address _recipient, uint256 _sharesAmount) private {
        uint256 newTS = _getTotalShares().add(_sharesAmount);
        TOTAL_SHARES_POSITION.setStorageUint256(newTS);
        _sharesWrite(_recipient, _sharesRead(_recipient).add(_sharesAmount));
    }

    /// @dev Pending BC reward for account.
    function _pendingBCReward(address _account) private view returns (uint256) {
        uint256 userWBC = _weightedBCRead(_account);
        if (userWBC == 0) return 0;
        uint256 accReward = ACC_REWARD_PER_WEIGHTED_BC_POSITION.getStorageUint256();
        uint256 accumulated = userWBC.mul(accReward).div(REWARD_PRECISION);
        uint256 debt = _rewardDebtRead(_account);
        if (accumulated <= debt) return 0;
        return accumulated.sub(debt);
    }

    // ----------------------------------------------------------------
    // Public library functions — called via DELEGATECALL from QtETH
    // ----------------------------------------------------------------

    /// @notice Harvest pending BC reward: drain bucket, mint shares, re-snapshot debt.
    ///         Emits RewardHarvested + Transfer + TransferShares via DELEGATECALL.
    ///         Returns pendingShares so QtETH wrapper can verify.
    function harvestBCReward(address _account) public returns (uint256 rewardShares) {
        uint256 pending = _pendingBCReward(_account);
        if (pending > 0) {
            // Never mint at a collapsed (insolvent) share rate; preserve pending for a governance recovery.
            // Gate when effectiveTPE has fallen below MIN_EFFECTIVE_TPE: this covers both the clamp to 1
            // (when the unharvested-reward bucket >= raw total pooled ether) and the small-positive regime,
            // where a tiny divisor would otherwise mint a disproportionately large share count. Return
            // BEFORE the rewardDebt re-snapshot so the holder's pending reward is not silently dropped.
            uint256 eff = _getEffectiveTotalPooledEther();
            if (eff < MIN_EFFECTIVE_TPE) return;
            rewardShares = pending.mul(_getTotalShares()).div(eff);
            if (rewardShares > 0) {
                uint256 bucket = TOTAL_UNHARVESTED_BC_REWARDS_POSITION.getStorageUint256();
                if (pending > bucket) {
                    TOTAL_UNHARVESTED_BC_REWARDS_POSITION.setStorageUint256(0);
                } else {
                    TOTAL_UNHARVESTED_BC_REWARDS_POSITION.setStorageUint256(bucket - pending);
                }
                _mintShares(_account, rewardShares);
                uint256 rewardETH = _getPooledEthByShares(rewardShares);
                emit RewardHarvested(_account, pending, rewardShares);
                emit Transfer(address(0), _account, rewardETH);
                emit TransferShares(address(0), _account, rewardShares);
            }
        }
        uint256 accReward = ACC_REWARD_PER_WEIGHTED_BC_POSITION.getStorageUint256();
        _rewardDebtWrite(_account, _weightedBCRead(_account).mul(accReward).div(REWARD_PRECISION));
    }

    /// @notice Mint bonding-curve shares on deposit (dual-ledger).
    ///         Caller (QtETH._mintBCShares) harvests BEFORE calling this if needed.
    ///         After this call, caller should emit any needed events.
    function mintBCShares(address _recipient, uint256 _bcSharesAmount) public {
        require(_bcSharesAmount >= MIN_BC_SHARES_AT_DEPOSIT, "BC:DMIN");

        uint256 multiplier = _accBCMultiplier();

        uint256 newWBC = _bcSharesAmount.mul(MULTIPLIER_RAY).div(multiplier);

        // Harvest at OLD weightedBC first (QtETH wrapper calls harvestBCReward first)
        // Then update both ledgers.
        _bcSharesWrite(_recipient, _bcSharesRead(_recipient).add(_bcSharesAmount));
        uint256 totalBC = TOTAL_BC_SHARES_POSITION.getStorageUint256();
        TOTAL_BC_SHARES_POSITION.setStorageUint256(totalBC.add(_bcSharesAmount));

        _weightedBCWrite(_recipient, _weightedBCRead(_recipient).add(newWBC));
        uint256 totalWBC = TOTAL_WEIGHTED_BC_POSITION.getStorageUint256();
        TOTAL_WEIGHTED_BC_POSITION.setStorageUint256(totalWBC.add(newWBC));

        if (_entryMultiplierRead(_recipient) == 0) {
            _entryMultiplierWrite(_recipient, multiplier);
        }

        uint256 accReward = ACC_REWARD_PER_WEIGHTED_BC_POSITION.getStorageUint256();
        _rewardDebtWrite(_recipient, _weightedBCRead(_recipient).mul(accReward).div(REWARD_PRECISION));
    }

    /// @dev Forfeit a position's pending BC reward into the bucket WITHOUT minting (reads no share rate).
    ///      Drains `pending` from the bucket, releasing it into effectiveTPE (and thus to the remaining
    ///      holders via the share rate); rewardDebt is re-snapshotted by the caller's burn. Kept in a
    ///      separate frame so its locals stay within the 0.4.24 stack-slot limit in burnBCAndWeighted.
    function _forfeitPendingToBucket(address _account) private {
        uint256 forfeited = _pendingBCReward(_account);
        if (forfeited > 0) {
            uint256 bucketBefore = TOTAL_UNHARVESTED_BC_REWARDS_POSITION.getStorageUint256();
            // pending <= bucket by invariant (Σ pending <= bucket); clamp defensively.
            if (forfeited > bucketBefore) {
                TOTAL_UNHARVESTED_BC_REWARDS_POSITION.setStorageUint256(0);
            } else {
                TOTAL_UNHARVESTED_BC_REWARDS_POSITION.setStorageUint256(bucketBefore - forfeited);
            }
            emit RewardForfeited(_account, forfeited);
        }
    }

    /// @notice Burn both BC ledgers proportionally, rounding the burn up (ceil-div) so a partial
    ///         request cannot leave sub-wei earning weight behind, and FORFEITING any pending BC
    ///         reward into the bucket first (no mint).
    ///         Called from QtETH._burnBCAndWeighted on two paths:
    ///           - _burnShares: the caller harvested first, so `pending` is already 0 here; the
    ///             forfeit block is a no-op and the holder keeps their reward (minted by the harvest).
    ///           - _settleBCLedgerAtWQ (WQ finalization): there is NO preceding harvest, because the
    ///             live share rate is transiently depressed in that window (the withdrawal ETH is
    ///             already locked but the shares are not yet burned), so `getSharesByPooledEth(pending)`
    ///             would mint unbacked shares.
    ///             Forfeiting instead drains `pending` from the bucket, releasing it into effectiveTPE
    ///             (to the remaining holders via the share rate), and reads no share rate, so it is
    ///             unaffected by the transiently depressed window. The rewardDebt re-snapshot at the end
    ///             zeroes pending.
    function burnBCAndWeighted(address _account, uint256 _sharesAmount, uint256 _accountShares) public {
        // Forfeit any pending BC reward into the bucket FIRST (no mint). Extracted to a private helper
        // so its locals live in a separate frame, within the 0.4.24 16-slot stack limit.
        _forfeitPendingToBucket(_account);

        uint256 userBCShares = _bcSharesRead(_account);
        uint256 bcToBurn = userBCShares.mul(_sharesAmount).add(_accountShares.sub(1)).div(_accountShares);
        if (bcToBurn > userBCShares) bcToBurn = userBCShares;
        if (bcToBurn > 0) {
            _bcSharesWrite(_account, userBCShares.sub(bcToBurn));
            uint256 totalBC = TOTAL_BC_SHARES_POSITION.getStorageUint256();
            TOTAL_BC_SHARES_POSITION.setStorageUint256(totalBC.sub(bcToBurn));
        }

        uint256 userWBC = _weightedBCRead(_account);
        if (userWBC > 0) {
            uint256 wbcToBurn = userWBC.mul(_sharesAmount).add(_accountShares.sub(1)).div(_accountShares);
            if (wbcToBurn > userWBC) wbcToBurn = userWBC;
            if (wbcToBurn > 0) {
                _weightedBCWrite(_account, userWBC.sub(wbcToBurn));
                uint256 totalWBC = TOTAL_WEIGHTED_BC_POSITION.getStorageUint256();
                TOTAL_WEIGHTED_BC_POSITION.setStorageUint256(totalWBC.sub(wbcToBurn));
            }
        }

        uint256 accReward = ACC_REWARD_PER_WEIGHTED_BC_POSITION.getStorageUint256();
        uint256 postWBC = _weightedBCRead(_account);
        _rewardDebtWrite(_account, postWBC.mul(accReward).div(REWARD_PRECISION));
    }

    /// @notice ERC-20 _approve. Emits Approval under DELEGATECALL.
    function approve(address _owner, address _spender, uint256 _amount) public {
        require(_owner != address(0), "APPROVE_FROM_ZERO_ADDR");
        require(_spender != address(0), "APPROVE_TO_ZERO_ADDR");
        _allowancesWrite(_owner, _spender, _amount);
        emit Approval(_owner, _spender, _amount);
    }

    /// @notice ERC-20 _spendAllowance.
    function spendAllowance(address _owner, address _spender, uint256 _amount) public {
        uint256 current = _allowancesRead(_owner, _spender);
        if (current != INFINITE_ALLOWANCE) {
            require(current >= _amount, "ALLOWANCE_EXCEEDED");
            _allowancesWrite(_owner, _spender, current.sub(_amount));
        }
    }

    /// @notice Internal BC dual-ledger transfer. Called from QtETH._transfer — the only transfer path,
    ///         which transferFrom gates to `_recipient == WithdrawalQueue` (qtETH is soulbound). Moves
    ///         the shares to the recipient (the queue) and RETIRES the sender's BC weight — the queue
    ///         is credited nothing, so it never earns. Emits Transfer + TransferShares under
    ///         DELEGATECALL.
    function transfer(address _sender, address _recipient, uint256 _sharesAmount) public {
        uint256 currentSenderShares = _sharesRead(_sender);
        require(_sharesAmount <= currentSenderShares, "BALANCE_EXCEEDED");

        _sharesWrite(_sender, currentSenderShares.sub(_sharesAmount));
        _sharesWrite(_recipient, _sharesRead(_recipient).add(_sharesAmount));

        _retireBCLedger(_sender, _sharesAmount, currentSenderShares);

        uint256 pooledEth = _getPooledEthByShares(_sharesAmount);
        emit Transfer(_sender, _recipient, pooledEth);
        emit TransferShares(_sender, _recipient, _sharesAmount);
    }

    /// @dev RETIRE the sender's transferred BC weight. The proportional weight
    ///      (bcShares / weightedBC × _sharesAmount / _currentSenderShares) is subtracted from the
    ///      sender AND from the global totals; the recipient (the WithdrawalQueue) is credited NOTHING.
    ///      The accumulator denominator (TOTAL_WEIGHTED_BC) shrinks, so the in-queue yield flows
    ///      continuously to the remaining weight-holders. Because the queue accrues no pending reward,
    ///      the moved position leaves no accrued reward to be stranded, forfeited, or captured by
    ///      transaction ordering.
    ///
    ///      This ALWAYS retires because the only transfer path is the WQ-gated transferFrom. Restoring
    ///      qtETH transferability (a governance upgrade) would require re-introducing a credit-recipient
    ///      branch (moving the weight to a non-WQ recipient instead of retiring it).
    function _retireBCLedger(address _sender, uint256 _sharesAmount, uint256 _currentSenderShares) private {
        if (_currentSenderShares == 0) return;
        uint256 senderBCShares = _bcSharesRead(_sender);
        if (senderBCShares == 0) return; // no BC to retire (weightedBC is 0 too — minted together)
        uint256 senderWBC = _weightedBCRead(_sender);

        // CEIL-div (matching burnBCAndWeighted): round the retired weight up so a partial request always
        // retires AT LEAST the proportional weight, and an exiter can never keep earning weight on shares
        // it has moved to the queue. Clamp to the sender's holding so the global SafeMath.sub cannot underflow.
        uint256 bcToRetire = senderBCShares.mul(_sharesAmount).add(_currentSenderShares.sub(1)).div(_currentSenderShares);
        if (bcToRetire > senderBCShares) bcToRetire = senderBCShares;
        uint256 wbcToRetire = senderWBC.mul(_sharesAmount).add(_currentSenderShares.sub(1)).div(_currentSenderShares);
        if (wbcToRetire > senderWBC) wbcToRetire = senderWBC;

        // Debit the sender and re-snapshot its debt to the new (reduced) weight.
        _bcSharesWrite(_sender, senderBCShares.sub(bcToRetire));
        _weightedBCWrite(_sender, senderWBC.sub(wbcToRetire));
        uint256 accReward = ACC_REWARD_PER_WEIGHTED_BC_POSITION.getStorageUint256();
        _rewardDebtWrite(_sender, _weightedBCRead(_sender).mul(accReward).div(REWARD_PRECISION));

        // Retire from the global totals (the queue is credited nothing).
        TOTAL_BC_SHARES_POSITION.setStorageUint256(TOTAL_BC_SHARES_POSITION.getStorageUint256().sub(bcToRetire));
        TOTAL_WEIGHTED_BC_POSITION.setStorageUint256(TOTAL_WEIGHTED_BC_POSITION.getStorageUint256().sub(wbcToRetire));
    }
}

/// @dev Minimal interface for the STATICCALL back to self (Quoti) under DELEGATECALL.
interface IQuotiSelf {
    function getTotalPooledEther() external view returns (uint256);
}
