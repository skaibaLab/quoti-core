// SPDX-FileCopyrightText: 2026 Quoti <info@quoti.org>
// SPDX-License-Identifier: GPL-3.0

/* See contracts/COMPILERS.md */
pragma solidity 0.8.9;

/**
 * @title WithdrawalVaultRecoverStub
 * @notice TESTNET-ONLY throwaway implementation. It is upgraded into the WithdrawalVault
 *         proxy *temporarily* to sweep native ETH out of the vault, then immediately
 *         replaced by the canonical WithdrawalVault implementation.
 *
 *         DO NOT deploy this to mainnet and DO NOT leave it set as the proxy implementation.
 *         It deliberately provides an arbitrary-recipient native-ETH egress, which is the
 *         exact property the real WithdrawalVault omits for safety. It exists only so a
 *         governance-authorized operator can recover stuck test ETH on Hoodi without
 *         modifying the audited WithdrawalVault.sol.
 *
 * @dev Intended to be invoked via the proxy's `proxy_upgradeTo(stub, setupCalldata)` path,
 *      where `setupCalldata = recoverEther(_to)` is delegatecalled in the proxy's context.
 *      Under delegatecall, `address(this)` is the proxy (holding the ETH) and storage reads
 *      hit the proxy's slots, so the EIP-1967 admin guard below restricts the sweep to the
 *      same admin that is authorized to upgrade the proxy.
 */
contract WithdrawalVaultRecoverStub {
    /// @dev `bytes32(uint256(keccak256("eip1967.proxy.admin")) - 1)` — matches WithdrawalsManagerProxy.
    bytes32 private constant ADMIN_SLOT = 0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103;

    error Unauthorized();
    error TransferFailed();

    /**
     * @notice Sweeps the full native-ETH balance of the (proxy) context to `_to`.
     * @dev Gated to the EIP-1967 proxy admin so it is safe even in the brief window where
     *      the stub is the live implementation before the real impl is restored.
     */
    function recoverEther(address payable _to) external {
        address admin;
        // solhint-disable-next-line no-inline-assembly
        assembly {
            admin := sload(ADMIN_SLOT)
        }
        if (msg.sender != admin) revert Unauthorized();

        (bool ok, ) = _to.call{value: address(this).balance}("");
        if (!ok) revert TransferFailed();
    }
}
