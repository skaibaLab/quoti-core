// SPDX-FileCopyrightText: 2026 Quoti <info@quoti.org>
// SPDX-License-Identifier: GPL-3.0

/* See contracts/COMPILERS.md */
pragma solidity 0.4.24;

/**
 * @title QuotiBufferSweeper
 * @notice Minimal, one-shot recovery implementation for the Quoti (qtETH) Aragon
 *         app proxy on the Hoodi testnet. The deployed Quoti v2 implementation has
 *         no ETH-recovery selector and sits 317 bytes under the 24,576-byte code
 *         limit, so a `Quoti` subclass cannot be deployed. This standalone base is
 *         installed as the proxy's implementation only for the duration of a single
 *         DAO vote, which drains the buffered ETH and then restores the original
 *         Quoti implementation in the same atomic execution.
 *
 * @dev    Designed to run via `delegatecall` from `AppProxyUpgradeable`, so
 *         `address(this)` is the Quoti proxy and `msg.sender` is preserved as the
 *         caller of the proxy (the Aragon Voting app when executed by a vote).
 *         It zeroes the unstructured `bufferedEther` slot so the restored Quoti
 *         implementation reports a consistent buffer afterwards.
 */
contract QuotiBufferSweeper {
    // keccak256("quoti.Quoti.bufferedEther"), matching Quoti.sol's BUFFERED_ETHER_POSITION
    bytes32 internal constant BUFFERED_ETHER_POSITION =
        0xebcd5ad6503debde6f66176f91c93481347db4f2327633056fe2a941e3d3ed48;

    // Aragon Voting app on Hoodi. Executed DAO votes call the proxy with
    // msg.sender == Voting (delegatecall preserves msg.sender), so this is the
    // only address permitted to drain the contract.
    address internal constant VOTING = 0x2F04539ff8a446dC211392Dd7B2117dD476832ee;

    event EtherRecovered(address indexed recipient, uint256 amount);

    /// @notice Sends the entire ETH balance of this contract to `_recipient` and
    ///         zeroes the buffered-ether counter. Callable only by the Voting app.
    function recoverAllEther(address _recipient) external {
        require(msg.sender == VOTING, "ONLY_VOTING");
        require(_recipient != address(0), "ZERO_RECIPIENT");

        uint256 amount = address(this).balance;

        // effects before interaction: zero the unstructured bufferedEther slot
        bytes32 position = BUFFERED_ETHER_POSITION;
        assembly {
            sstore(position, 0)
        }

        require(_recipient.call.value(amount)(), "RECOVER_FAILED");
        emit EtherRecovered(_recipient, amount);
    }
}
