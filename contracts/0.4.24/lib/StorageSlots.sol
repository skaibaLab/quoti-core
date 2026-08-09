// SPDX-FileCopyrightText: 2026 Quoti <info@quoti.org>
// SPDX-License-Identifier: GPL-3.0
pragma solidity 0.4.24;

/// @notice Single source of truth for the storage slot constants shared
///         between Quoti, QtETH, and QuotiOracleReportLib. Centralizing them
///         prevents divergent slot values: a typo in any keccak256 seed string
///         would otherwise silently corrupt state under DELEGATECALL.
library StorageSlots {
    // ----------------------------------------------------------------
    // Quoti.sol slots (also referenced by QuotiOracleReportLib via DELEGATECALL)
    // ----------------------------------------------------------------

    /// keccak256("quoti.Quoti.bufferedEther")
    bytes32 internal constant BUFFERED_ETHER_POSITION =
        0xebcd5ad6503debde6f66176f91c93481347db4f2327633056fe2a941e3d3ed48;

    /// keccak256("quoti.Quoti.depositedValidators")
    bytes32 internal constant DEPOSITED_VALIDATORS_POSITION =
        0x80ed16bc9d09379c14731d1702b49c90e568f3e51f12d3588cbd159c7f8ca41d;

    /// keccak256("quoti.Quoti.beaconBalance")
    bytes32 internal constant CL_BALANCE_POSITION =
        0xbd433696ab520e0984e46b400f56b9e1bda01b2cd125caaed281e5b99826f409;

    /// keccak256("quoti.Quoti.beaconValidators")
    bytes32 internal constant CL_VALIDATORS_POSITION =
        0x3c52e896aefafa6f53a4ddcca5b7c82f795857f19206049c8c0436516edf1eb9;

    /// keccak256("quoti.Quoti.withdrawalQueue") — ERC-721 withdrawal queue
    bytes32 internal constant WITHDRAWAL_QUEUE_POSITION =
        0x2b1036c3a7b4a083fc2361d03125ff20315cd86761db2b554c3986e50e35649f;

    /// keccak256("quoti.Quoti.bufferWithdrawalPortionBps")
    bytes32 internal constant BUFFER_WITHDRAWAL_PORTION_BPS_POSITION =
        0x5ed93bf946a453365e894a135cfd0e9de549dd5683678cc2dea82ec20ad37fd1;

    // ----------------------------------------------------------------
    // QtETH.sol slots (also referenced by QuotiOracleReportLib via DELEGATECALL)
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

    /// keccak256("quoti.QtETH.bcRewardCarryOver")
    bytes32 internal constant BC_REWARD_CARRY_OVER_POSITION =
        0x7d57e7207fddef4d2c2065dea477f5d3a62eff4e189531c333cb43910b4132b0;
}
