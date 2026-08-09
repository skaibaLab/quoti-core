// SPDX-FileCopyrightText: 2026 Quoti <info@quoti.org>
// SPDX-License-Identifier: GPL-3.0

/* See contracts/COMPILERS.md */
pragma solidity 0.4.24;

/**
 * @title QuotiBufferRecoverStub
 * @notice TESTNET-ONLY throwaway Aragon-app base. It is set as the Quoti app base via
 *         `Kernel.setApp(APP_BASES_NAMESPACE, quotiAppId, this)` *inside a single governance
 *         vote*, used to sweep the proxy's native-ETH balance (stuck buffered ETH) to a
 *         recipient, and then immediately replaced by the original Quoti base in the SAME
 *         vote (zero exposure window).
 *
 *         DO NOT deploy to mainnet and DO NOT leave set as the app base. It deliberately
 *         exposes an arbitrary-recipient native-ETH egress that the real Quoti omits on
 *         purpose to protect buffered ETH.
 *
 * @dev Runs via delegatecall in the Quoti proxy's storage context, so `address(this)` is the
 *      Quoti proxy holding the ETH. Declares NO state variables, so it cannot collide with
 *      Quoti's unstructured (keccak-slot) storage. The sweep is gated to the old-deployment
 *      Aragon Voting app: when a vote enacts, the CallsScript executor runs in the Voting
 *      app's context, so `msg.sender` of this call is the Voting app.
 */
contract QuotiBufferRecoverStub {
    // Old-deployment Aragon Voting app (0xc88c…cfa3) — the ONLY legitimate caller.
    address internal constant VOTING = 0xc88c5BB830aEAf4D7b79e31a195009FEa11BCfA3;

    event EtherRecovered(address indexed to, uint256 amount);

    function recoverEther(address _to) external {
        require(msg.sender == VOTING, "ONLY_VOTING");
        require(_to != address(0), "ZERO_RECIPIENT");
        uint256 bal = address(this).balance;
        emit EtherRecovered(_to, bal);
        // solhint-disable-next-line avoid-call-value
        require(_to.call.value(bal)(), "ETH_SEND_FAILED");
    }
}
