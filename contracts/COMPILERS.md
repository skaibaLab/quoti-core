# Compiler versions

This protocol uses several Solidity versions. The older Aragon-based contracts keep the compiler
that they were audited and deployed with. A different compiler produces different bytecode for a
live contract. Newer components use newer compilers. For this reason, the source files in this
repository have different `pragma` lines, and most of them point to this document.

Set each version below in `hardhat.config.ts`, under `solidity.compilers`. Hardhat selects one
compiler for each file. It matches the `pragma` line in the file. You must list a version there for
each file that needs it.

| Version | Optimizer runs | EVM target | Used for |
| --- | --- | --- | --- |
| 0.4.24 | 200 | constantinople | The Aragon app core (`contracts/0.4.24/**`). This version stays fixed to the compiler of the first deployment. |
| 0.6.11 | 200 | istanbul | The standard Ethereum deposit contract. |
| 0.6.12 | 200 | istanbul | The wrapped qtETH token. |
| 0.8.4 | 200 | istanbul | `WithdrawalsManagerProxy`. |
| 0.8.9 | 200 | istanbul | Most of the modern protocol (`contracts/0.8.9/**`). |
| 0.8.25 | 200, `viaIR` | cancun | Components that need newer language features. |
| 0.8.34 | 10000 | cancun | The local copy of `CircuitBreaker`. These settings agree with the settings of the source project. Its `transient` storage needs cancun or a later target. |

This repository does not contain source files for all of the versions above. Read the top-level
`README.md` to find out what this release contains.

## Pragma conventions

- **Each contract sets one exact version** (`pragma solidity 0.8.9;`). The compiler for a deployed
  and verified contract then stays the same.
- **Shared libraries and interfaces** use a range, because more than one compiler must import them.
  An example is `pragma solidity >=0.4.24 <0.9.0;`.

When you add a contract, use the compiler of the directory that holds it. Do not add a new version.
Each new compiler adds another set of build artifacts. It also adds another set of verification
inputs. You must then keep all of them fixed for the life of the deployment.
