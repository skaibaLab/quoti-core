# Testnet-only contracts

> **Nothing in this directory is production code. Do not deploy any of it to mainnet.**

These contracts do one of two jobs. They recover funds from a **testnet** deployment, or they
replace a component of one. They are not part of the protocol. The repository keeps them because
they show how the team operated those testnet deployments.

Two of these contracts can send native ETH to any address. The production contracts do not permit
this. Do not deploy one of these contracts against a live protocol. Also, do not leave one as an
Aragon app base after the governance transaction that installs and removes it. In both cases, the
contract sends away all of the ETH that the proxy holds.

| Contract | Purpose |
| --- | --- |
| `0.4.24/QuotiBufferRecoverStub.sol` | A temporary Aragon app base. It moves the buffered ETH out of an unused testnet deployment in one vote. |
| `0.4.24/QuotiBufferSweeper.sol` | The same function as the contract above, but for a different testnet governance address. |
| `0.8.9/WithdrawalVaultRecoverStub.sol` | A temporary `WithdrawalVault` implementation. It moves a trapped testnet vault balance. |
| `0.8.9/SecondOpinionOracle__Mock.sol` | A mock second-opinion oracle for local and testnet tests. |

Each contract has its own NatSpec comments. The comments give the exact conditions that the contract
was written for. Read them before you use any of these contracts.
