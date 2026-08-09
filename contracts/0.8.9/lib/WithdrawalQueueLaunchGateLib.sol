// SPDX-FileCopyrightText: 2026 Quoti <info@quoti.org>
// SPDX-License-Identifier: GPL-3.0

/* See contracts/COMPILERS.md */
pragma solidity 0.8.9;

import {UnstructuredStorage} from "./UnstructuredStorage.sol";

/// @title Storage bodies for the launch-hardening claim gate.
/// @notice Extracted from WithdrawalQueueBase/WithdrawalQueue to recover bytecode space
///         in WithdrawalQueueERC721. Called via Solidity link-library
///         (DELEGATECALL); no assembly is added here — all storage access goes through
///         the audited UnstructuredStorage helper.
/// @dev Designed for removal via future upgrade along with the claim gate itself.
library WithdrawalQueueLaunchGateLib {
    using UnstructuredStorage for bytes32;

    // keccak256("quoti.WithdrawalQueue.claimDelay")
    bytes32 internal constant CLAIM_DELAY_POSITION =
        0xa014302076405cf5bc4c55c6b069fa9b7c7b74351d6ec0981816dfd3c64ecb82;
    // keccak256("quoti.WithdrawalQueue.claimsPaused")
    bytes32 internal constant CLAIMS_PAUSED_POSITION =
        0x5ad0973e21fdabc4a12f0cd0549fbe6ed6a9ffdab59f7d3c1cf2c9c36c8382ef;
    // keccak256("quoti.WithdrawalQueue.claimsPausedAt")
    bytes32 internal constant CLAIMS_PAUSED_AT_POSITION =
        0x3c4781a7a001b7e30bb0bbef35b111186555fb7ddc7bf6471a19cc7aa216fd74;

    uint256 internal constant MAX_CLAIM_DELAY = 30 days;
    uint256 internal constant DRAIN_TIMELOCK = 7 days;
    uint256 internal constant INITIAL_CLAIM_DELAY = 5 days;

    error ClaimsArePaused();
    error ClaimsNotPaused();
    error ClaimDelayTooLarge();
    error ClaimDelayCannotIncrease();
    error ClaimDelayNotMet();
    error DrainTimelockNotMet();
    error ZeroRecipient();

    /// @notice Returns the current per-claim post-finalize delay in seconds.
    function getClaimDelay() external view returns (uint256) {
        return CLAIM_DELAY_POSITION.getStorageUint256();
    }

    /// @notice Returns true when claims are paused via the hardening gate.
    function isClaimsPaused() external view returns (bool) {
        return CLAIMS_PAUSED_POSITION.getStorageUint256() != 0;
    }

    /// @notice Returns the timestamp when claims were paused (0 if not paused or after resume).
    function claimsPausedAt() external view returns (uint256) {
        return CLAIMS_PAUSED_AT_POSITION.getStorageUint256();
    }

    /// @notice Reverts with ClaimsArePaused if claims are currently paused.
    function checkNotPaused() external view {
        if (CLAIMS_PAUSED_POSITION.getStorageUint256() != 0) revert ClaimsArePaused();
    }

    /// @notice Reverts with ClaimDelayNotMet if the per-claim delay has not elapsed.
    /// @param _finalizedAt timestamp when the checkpoint was finalized.
    function checkDelayMet(uint256 _finalizedAt) external view {
        uint256 delay = CLAIM_DELAY_POSITION.getStorageUint256();
        if (delay > 0 && block.timestamp < _finalizedAt + delay) revert ClaimDelayNotMet();
    }

    /// @notice Ratchet the delay down; validates and writes storage.
    function setClaimDelay(uint256 _seconds) external {
        uint256 current = CLAIM_DELAY_POSITION.getStorageUint256();
        if (_seconds > current) revert ClaimDelayCannotIncrease();
        if (_seconds > MAX_CLAIM_DELAY) revert ClaimDelayTooLarge();
        CLAIM_DELAY_POSITION.setStorageUint256(_seconds);
    }

    /// @notice Pause all claims; records timestamp for drain timelock.
    function pauseClaims() external {
        CLAIMS_PAUSED_POSITION.setStorageUint256(1);
        CLAIMS_PAUSED_AT_POSITION.setStorageUint256(block.timestamp);
    }

    /// @notice Resume claims; resets drain timelock.
    function resumeClaims() external {
        CLAIMS_PAUSED_POSITION.setStorageUint256(0);
        CLAIMS_PAUSED_AT_POSITION.setStorageUint256(0);
    }

    /// @notice Validate drain preconditions and return the amount to drain.
    /// @dev Does NOT perform the transfer or reset lockedEtherAmount — the caller does.
    /// @param _recipient address that will receive ETH (validated here).
    /// @return amount full ETH balance of the calling contract.
    function prepareDrain(address _recipient) external view returns (uint256 amount) {
        if (CLAIMS_PAUSED_POSITION.getStorageUint256() == 0) revert ClaimsNotPaused();
        uint256 pausedAt = CLAIMS_PAUSED_AT_POSITION.getStorageUint256();
        if (block.timestamp < pausedAt + DRAIN_TIMELOCK) revert DrainTimelockNotMet();
        if (_recipient == address(0)) revert ZeroRecipient();
        return address(this).balance;
    }

    /// @notice Set CLAIM_DELAY_POSITION to INITIAL_CLAIM_DELAY. Called from _initialize.
    function initializeClaimDelay() external {
        CLAIM_DELAY_POSITION.setStorageUint256(INITIAL_CLAIM_DELAY);
    }
}
