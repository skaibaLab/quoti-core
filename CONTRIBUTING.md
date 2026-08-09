# Quoti Contribution Guide

Thank you for your interest in Quoti. This guide tells you how to contribute to this repository.
It explains what this repository contains, how to build it, and which conventions to follow.

## What this repository contains

This is a source-only release. It contains the protocol contracts, the TypeScript helper library,
and the build configuration. It does not contain the test suite, the Hardhat tasks, the deployment
scripts, or the documentation sources. The top-level `README.md` gives the full list.

This guide describes only the work that you can do in this repository. When the team publishes the
test suite and the deployment scripts, this guide will get the sections for them.

## Ways to contribute

### Report a security problem

> [!CAUTION]
> Do not open a public issue for a vulnerability in the contracts or the protocol. Follow the
> [security policy](/SECURITY.md) and send a private report to info@quoti.org.

### Open an issue

Use GitHub issues for bugs in the off-chain code and for feature requests.

- **Bug report.** First, look at the open issues. If a report for your bug exists, add your details
  to that report. If no report exists, open a new one. Use this route for the off-chain code only.
  For the contracts, use the security policy above.
- **Feature request.** Describe the change that you want. Explain how it helps the protocol.

If you want to change the tooling or the CI configuration, open a feature request first. The
maintainers can then agree the approach with you before you start.

For a larger protocol change, open a feature request or send an email to info@quoti.org.

### Improve the documentation

Good documentation helps every reader. You can correct an error, add an example, or make an
explanation more clear. These changes are welcome.

The full documentation is at [quoti.org/docs](https://quoti.org/docs/).

## Getting started

### Requirements

- [Node.js](https://nodejs.org/en) version 20 (LTS), with `corepack` enabled
- [Yarn](https://yarnpkg.com/), installed by corepack
- [Foundry](https://book.getfoundry.sh/), the current version

> [!TIP]
> On macOS with Homebrew, install Node.js with a version manager. Use
> [`n`](https://github.com/tj/n) or [`nvm`](https://github.com/nvm-sh/nvm).
>
> This example uses `n` in the zsh shell:
>
> ```bash
> brew install n
> echo "\n\nexport N_PREFIX=\$HOME/.local\nexport PATH=\$N_PREFIX/bin:\$PATH" >> ~/.zshrc
> source ~/.zshrc
> n lts
> corepack enable
> cd /path/to/quoti-core
> yarn
> ```

### Setup

You do not need root permissions. The installation stays inside the project directory.

Clone the repository:

```bash
git clone <repository-url> quoti-core
cd quoti-core
```

Install the dependencies:

```bash
yarn install
```

Compile the contracts:

```bash
yarn compile
```

The compile step also generates the Typechain types. If you get an error at any step, open an issue
on GitHub.

## Repository structure

### Contracts

The contracts are in the `/contracts` directory. Each subdirectory name gives the Solidity version
of the contracts inside it. For example, `/contracts/0.4.24` holds contracts for Solidity v0.4.24.
The `/contracts/common` subdirectory holds the interfaces and libraries that more than one version
uses.

`/contracts/testnets` holds testnet-only contracts. Do not deploy them to mainnet. Read
`/contracts/testnets/README.md` first.

`contracts/COMPILERS.md` lists each compiler version and its settings.

### Library

The TypeScript helpers are in the `/lib` directory. When you add a file to this directory, export
its modules again from `/lib/index.ts`. The import statements then stay short and consistent.

### Typechain types

Hardhat generates the Typechain types into the `/typechain-types` directory.

> [!WARNING]
> Do not edit the files in this directory. Each compilation writes them again.

If your IDE does not index this directory and shows import errors, do one of these steps:

- Open `/typechain-types/index.ts`. This tells the IDE to index the directory.
- Delete the `/typechain-types` directory. Then run `yarn hardhat compile --force`.

### Configuration files

The configuration files are in the root directory. They set the build options, the lint rules, and
the compiler versions.

## Conventions

Your contribution must follow the conventions below.

### Solidity code

- Format the code with Solhint. Run `yarn lint:sol`.
- Follow the
  [official Solidity style guide](https://docs.soliditylang.org/en/latest/style-guide.html). This
  project makes some exceptions to it.
- Read the contracts that exist. Use the same names, patterns, and layout.

### TypeScript code

- Format the code with ESLint. Run `yarn lint:ts`.
- Follow the patterns in the code that exists.

### Commit messages

Use the [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/) format.

### Documentation

- Keep the comments and the documentation correct when you change the code.
- For a large change, update the related documents in the repository.

## Checks before a pull request

Run these commands. All of them must pass.

```bash
yarn compile     # compile the contracts and generate types
yarn lint:sol    # lint the Solidity code
yarn lint:ts     # lint the TypeScript code
forge build      # build with Foundry
```

The CI workflow runs the two lint jobs on each push. A pull request with a lint error cannot merge.

> [!NOTE]
> `yarn typecheck` does not pass in this release. Some helpers in `/lib` refer to contracts and test
> files that this release does not contain. The CI workflow does not run this check for that reason.

## Branches

`main` is the default branch and the only long-lived branch.

Create a branch for your work. Open a pull request against `main`. Each pull request needs one
approving review before it can merge.

## Code of conduct

Read the [Quoti Contributor Code of Conduct](/CODE_OF_CONDUCT.md). It applies to everyone who
takes part in this project.
