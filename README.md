<div>
    <img alt="Quoti" src="https://img.shields.io/badge/v2.1-version?label=quoti&labelColor=rgb(91%2C%20162%2C%20252)&color=white"/>
    <img alt="License" src="https://img.shields.io/badge/GPL--3.0-license?label=license&labelColor=orange&color=white"/>
    <img alt="Solidity" src="https://img.shields.io/badge/multiver-s?style=flat&label=solidity&labelColor=rgb(86%2C%2085%2C%20212)&color=white"/>
    <img alt="Aragon OS" src="https://img.shields.io/badge/4.4.0-version?style=flat&label=aragon%2Fos&labelColor=rgb(70%2C%20100%2C%20246)&color=white"/>
    <img alt="Node.js" src="https://img.shields.io/badge/%3E%3D20-version?style=flat&label=node.js&labelColor=rgb(62%2C%20109%2C%2026)&color=white"/>
    <img alt="TypeScript" src="https://img.shields.io/badge/%5E5.8.3-version?style=flat&label=typescript&labelColor=rgb(78%2C%20119%2C%20194)&color=white" />
    <img alt="Hardhat" src="https://img.shields.io/badge/%5E2.24.0-version?style=flat&label=hardhat&labelColor=rgb(251%2C%20240%2C%2056)&color=white" />
    <img alt="Ethers" src="https://img.shields.io/badge/%5E6.13.5-version?style=flat&label=ethers&labelColor=rgb(51%2C%2077%2C%20121)&color=white" />
</div>

**Quoti on Ethereum** is a liquid staking protocol. It lets you earn staking rewards. You do not
lock your ether, and you do not operate any infrastructure.

You send ether to the Quoti smart contract. The contract sends you qtETH tokens in return. The
contract then stakes your ether with the node operators that the DAO selects. The DAO pools all
deposits. The node operators never get direct access to user assets. Your qtETH balance shows the
quantity of ether that you can request to withdraw.

**In this release, qtETH is non-transferable.** You cannot send it to another account. The only
permitted transfer sends qtETH to the withdrawal queue of the protocol when you request a
withdrawal.

### Rewards depend on the bonding curve

Most liquid staking tokens pay the same APR to every holder. Quoti does not. Your APR depends on
the point on the bonding curve at which you deposit.

Each deposit writes two separate ledgers:

- **Deposit shares** set your `balanceOf`. The protocol prices them linearly. If you deposit 100
  ETH, you see about 100 qtETH. The bonding curve does not change this number.
- **Bonding-curve shares** set your reward weight. The protocol prices them on the curve in
  `QtETH.sol::_ethereumToShares`. The price of each new curve share increases with the supply of
  curve shares.

The result is a permanent difference in reward weight between cohorts. The same quantity of ETH
receives fewer curve shares at a higher total supply than at a lower one. Each later depositor
therefore takes a smaller slice of every future oracle reward. The multiplier keeps this difference
in place as the pool grows.

Two consequences matter to anyone who reads a balance or calculates a yield:

- **APR is per cohort, not per protocol.** Two accounts can hold the same qtETH balance and still
  earn different rewards, because their deposit times differ.
- **The share rate is not an APR proxy.** The protocol keeps the share rate approximately flat and
  pays rewards through the second ledger. To measure the yield of an account, read
  `pendingReward(account)` over time.

For the mathematics, the constants, and the safety bounds, read
[Bonding curve](https://quoti.org/docs/dual-accounting/bonding-curve/) and
[Dual accounting](https://quoti.org/docs/dual-accounting/overview/).

**Note:** Read the [documentation](https://quoti.org/docs/) before you use this repository.

---

### What this repository contains

This is a **source-only** release. Its purpose is the review of the protocol contracts.

This release contains:

- the Solidity protocol contracts (`contracts/`). This includes the testnet-only contracts in
  `contracts/testnets/`, which carry a warning in their own README file
- the TypeScript helper library that interacts with the contracts (`lib/`)
- the build, lint, and compiler configuration

This release does not contain:

- the test suite (`test/`)
- the Hardhat task definitions (`tasks/`)
- the deployment and operational scripts (`scripts/`)
- the source files for the documentation site (`docs/`)
- some upgrade contracts and some contracts for older compilers

The CI workflows that run the tests are set to manual dispatch, because this release has no test
suite.

The commands `yarn install` and `yarn hardhat compile` work on a new clone.

---

### Key features

- No minimum deposit
- qtETH, a staking token that increases its balance as it collects rewards
- Reward weight set by a bonding curve, which gives earlier deposits a larger slice
- Automatic withdrawals inside the protocol
- Governance by the Quoti DAO

---

### Learn more

- [What is Quoti](https://quoti.org/docs/intro/what-is-quoti/)
- [Architecture](https://quoti.org/docs/intro/architecture/)
- [Dual accounting](https://quoti.org/docs/dual-accounting/overview/)
- [Non-transferable qtETH](https://quoti.org/docs/dual-accounting/non-transferable-qteth/)
- [Deployed addresses](https://quoti.org/docs/deployed/addresses/)
- [Glossary](https://quoti.org/docs/intro/glossary/)

## Bug Bounty

Please refer to the [Quoti Bug Bounty](/bugbounty.md).

## Contributing

Please refer to the [Quoti Contribution Guide](/CONTRIBUTING.md).

## Code of Conduct

Please refer to the [Quoti Contributor Code of Conduct](/CODE_OF_CONDUCT.md).

## License

2026 Quoti <info@quoti.org>

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, version 3 of the License, or any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
GNU General Public License for more details.

You should have received a copy of the [GNU General Public License](LICENSE)
along with this program. If not, see <https://www.gnu.org/licenses/>.
