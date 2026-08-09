// SPDX-FileCopyrightText: 2026 Quoti <info@quoti.org>
// SPDX-License-Identifier: GPL-3.0

/* See contracts/COMPILERS.md */
pragma solidity 0.8.9;

import {IERC20} from "@openzeppelin/contracts-v4.4/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts-v4.4/token/ERC721/IERC721.sol";
import {SafeERC20} from "@openzeppelin/contracts-v4.4/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts-v4.4/utils/math/Math.sol";

import {AccessControlEnumerable} from "./utils/access/AccessControlEnumerable.sol";
import {IBurner} from "../common/interfaces/IBurner.sol";

/**
  * @title Interface defining ERC20-compatible QtETH token
  */
interface IQtETH is IERC20 {
    /**
      * @notice Get qtETH amount by the provided shares amount
      * @param _sharesAmount shares amount
      * @dev dual to `getSharesByPooledEth`.
      */
    function getPooledEthByShares(uint256 _sharesAmount) external view returns (uint256);

    /**
      * @notice Get shares amount by the provided qtETH amount
      * @param _pooledEthAmount qtETH amount
      * @dev dual to `getPooledEthByShares`.
      */
    function getSharesByPooledEth(uint256 _pooledEthAmount) external view returns (uint256);

    /**
      * @notice Get shares amount of the provided account
      * @param _account provided account address.
      */
    function sharesOf(address _account) external view returns (uint256);

    /**
      * @notice Transfer `_sharesAmount` qtETH shares from `_sender` to `_receiver` using allowance.
      */
    function transferSharesFrom(
        address _sender, address _recipient, uint256 _sharesAmount
    ) external returns (uint256);
}

/**
  * @notice A dedicated contract for qtETH burning requests scheduling
  *
  * @dev Burning qtETH means 'decrease total underlying shares amount to perform qtETH positive token rebase'
  */
contract Burner is IBurner, AccessControlEnumerable {
    using SafeERC20 for IERC20;

    error AppAuthQuotiFailed();
    error DirectETHTransfer();
    error ZeroRecoveryAmount();
    error QtETHRecoveryWrongFunc();
    error ZeroBurnAmount();
    error BurnAmountExceedsActual(uint256 requestedAmount, uint256 actualAmount);
    error ZeroAddress(string field);

    // keccak256("REQUEST_BURN_MY_STETH_ROLE")
    bytes32 public constant REQUEST_BURN_MY_STETH_ROLE =
        0x28186f938b759084eea36948ef1cd8b40ec8790a98d5f1a09b70879fe054e5cc;
    // keccak256("REQUEST_BURN_SHARES_ROLE")
    bytes32 public constant REQUEST_BURN_SHARES_ROLE =
        0x4be29e0e4eb91f98f709d98803cba271592782e293b84a625e025cbb40197ba8;

    uint256 private coverSharesBurnRequested;
    uint256 private nonCoverSharesBurnRequested;

    uint256 private totalCoverSharesBurnt;
    uint256 private totalNonCoverSharesBurnt;

    address public immutable STETH;
    address public immutable TREASURY;

    /**
      * Emitted when a new qtETH burning request is added by the `requestedBy` address.
      */
    event QtETHBurnRequested(
        bool indexed isCover,
        address indexed requestedBy,
        uint256 amountOfQtETH,
        uint256 amountOfShares
    );

    /**
      * Emitted when the qtETH `amount` (corresponding to `amountOfShares` shares) burnt for the `isCover` reason.
      */
    event QtETHBurnt(
        bool indexed isCover,
        uint256 amountOfQtETH,
        uint256 amountOfShares
    );

    /**
      * Emitted when the excessive qtETH `amount` (corresponding to `amountOfShares` shares) recovered (i.e. transferred)
      * to the Quoti treasure address by `requestedBy` sender.
      */
    event ExcessQtETHRecovered(
        address indexed requestedBy,
        uint256 amountOfQtETH,
        uint256 amountOfShares
    );

    /**
      * Emitted when the ERC20 `token` recovered (i.e. transferred)
      * to the Quoti treasure address by `requestedBy` sender.
      */
    event ERC20Recovered(
        address indexed requestedBy,
        address indexed token,
        uint256 amount
    );

    /**
      * Emitted when the ERC721-compatible `token` (NFT) recovered (i.e. transferred)
      * to the Quoti treasure address by `requestedBy` sender.
      */
    event ERC721Recovered(
        address indexed requestedBy,
        address indexed token,
        uint256 tokenId
    );

    /**
      * Ctor
      *
      * @param _admin the Quoti DAO Aragon agent contract address
      * @param _treasury the Quoti treasury address (see QtETH/ERC20/ERC721-recovery interfaces)
      * @param _qtETH qtETH token address
      * @param _totalCoverSharesBurnt Shares burnt counter init value (cover case)
      * @param _totalNonCoverSharesBurnt Shares burnt counter init value (non-cover case)
      */
    constructor(
        address _admin,
        address _treasury,
        address _qtETH,
        uint256 _totalCoverSharesBurnt,
        uint256 _totalNonCoverSharesBurnt
    ) {
        if (_admin == address(0)) revert ZeroAddress("_admin");
        if (_treasury == address(0)) revert ZeroAddress("_treasury");
        if (_qtETH == address(0)) revert ZeroAddress("_qtETH");

        _setupRole(DEFAULT_ADMIN_ROLE, _admin);
        _setupRole(REQUEST_BURN_SHARES_ROLE, _qtETH);

        TREASURY = _treasury;
        STETH = _qtETH;

        totalCoverSharesBurnt = _totalCoverSharesBurnt;
        totalNonCoverSharesBurnt = _totalNonCoverSharesBurnt;
    }

    /**
      * @notice BE CAREFUL, the provided qtETH will be burnt permanently.
      *
      * Transfers `_qtETHAmountToBurn` qtETH tokens from the message sender and irreversibly locks these
      * on the burner contract address. Internally converts `_qtETHAmountToBurn` amount into underlying
      * shares amount (`_qtETHAmountToBurnAsShares`) and marks the converted amount for burning
      * by increasing the `coverSharesBurnRequested` counter.
      *
      * @param _qtETHAmountToBurn qtETH tokens to burn
      *
      */
    function requestBurnMyQtETHForCover(uint256 _qtETHAmountToBurn) external onlyRole(REQUEST_BURN_MY_STETH_ROLE) {
        IQtETH(STETH).transferFrom(msg.sender, address(this), _qtETHAmountToBurn);
        uint256 sharesAmount = IQtETH(STETH).getSharesByPooledEth(_qtETHAmountToBurn);
        _requestBurn(sharesAmount, _qtETHAmountToBurn, true /* _isCover */);
    }

    /**
      * @notice BE CAREFUL, the provided qtETH will be burnt permanently.
      *
      * Transfers `_sharesAmountToBurn` qtETH shares from `_from` and irreversibly locks these
      * on the burner contract address. Marks the shares amount for burning
      * by increasing the `coverSharesBurnRequested` counter.
      *
      * @param _from address to transfer shares from
      * @param _sharesAmountToBurn qtETH shares to burn
      *
      */
    function requestBurnSharesForCover(address _from, uint256 _sharesAmountToBurn) external onlyRole(REQUEST_BURN_SHARES_ROLE) {
        uint256 qtETHAmount = IQtETH(STETH).transferSharesFrom(_from, address(this), _sharesAmountToBurn);
        _requestBurn(_sharesAmountToBurn, qtETHAmount, true /* _isCover */);
    }

    /**
      * @notice BE CAREFUL, the provided qtETH will be burnt permanently.
      *
      * Transfers `_qtETHAmountToBurn` qtETH tokens from the message sender and irreversibly locks these
      * on the burner contract address. Internally converts `_qtETHAmountToBurn` amount into underlying
      * shares amount (`_qtETHAmountToBurnAsShares`) and marks the converted amount for burning
      * by increasing the `nonCoverSharesBurnRequested` counter.
      *
      * @param _qtETHAmountToBurn qtETH tokens to burn
      *
      */
    function requestBurnMyQtETH(uint256 _qtETHAmountToBurn) external onlyRole(REQUEST_BURN_MY_STETH_ROLE) {
        IQtETH(STETH).transferFrom(msg.sender, address(this), _qtETHAmountToBurn);
        uint256 sharesAmount = IQtETH(STETH).getSharesByPooledEth(_qtETHAmountToBurn);
        _requestBurn(sharesAmount, _qtETHAmountToBurn, false /* _isCover */);
    }

    /**
      * @notice BE CAREFUL, the provided qtETH will be burnt permanently.
      *
      * Transfers `_sharesAmountToBurn` qtETH shares from `_from` and irreversibly locks these
      * on the burner contract address. Marks the shares amount for burning
      * by increasing the `nonCoverSharesBurnRequested` counter.
      *
      * @param _from address to transfer shares from
      * @param _sharesAmountToBurn qtETH shares to burn
      *
      */
    function requestBurnShares(address _from, uint256 _sharesAmountToBurn) external onlyRole(REQUEST_BURN_SHARES_ROLE) {
        uint256 qtETHAmount = IQtETH(STETH).transferSharesFrom(_from, address(this), _sharesAmountToBurn);
        _requestBurn(_sharesAmountToBurn, qtETHAmount, false /* _isCover */);
    }

    /**
      * @notice STRATEGY B / Option 1a: mark WQ shares for burning that Quoti has ALREADY pushed to
      *         this Burner INTERNALLY (soulbound — no `transferSharesFrom` pull). Counter-only; the
      *         actual burn still happens via `commitSharesToBurn` + the report's `_burnShares(burner)`.
      *         The pushed shares must be BC-free (settled at the WQ first) so the Burner holds zero BC weight.
      * @param _sharesAmountToBurn qtETH shares (already held by the Burner) to mark for burning
      */
    function registerWithdrawalBurn(uint256 _sharesAmountToBurn) external onlyRole(REQUEST_BURN_SHARES_ROLE) {
        uint256 qtETHAmount = IQtETH(STETH).getPooledEthByShares(_sharesAmountToBurn);
        _requestBurn(_sharesAmountToBurn, qtETHAmount, false /* _isCover */);
    }

    /**
      * Transfers the excess qtETH amount (e.g. belonging to the burner contract address
      * but not marked for burning) to the Quoti treasury address set upon the
      * contract construction.
      */
    function recoverExcessQtETH() external {
        uint256 excessQtETH = getExcessQtETH();

        if (excessQtETH > 0) {
            uint256 excessSharesAmount = IQtETH(STETH).getSharesByPooledEth(excessQtETH);

            emit ExcessQtETHRecovered(msg.sender, excessQtETH, excessSharesAmount);

            IQtETH(STETH).transfer(TREASURY, excessQtETH);
        }
    }

    /**
      * Intentionally deny incoming ether
      */
    receive() external payable {
        revert DirectETHTransfer();
    }

    /**
      * Transfers a given `_amount` of an ERC20-token (defined by the `_token` contract address)
      * currently belonging to the burner contract address to the Quoti treasury address.
      *
      * @param _token an ERC20-compatible token
      * @param _amount token amount
      */
    function recoverERC20(address _token, uint256 _amount) external {
        if (_amount == 0) revert ZeroRecoveryAmount();
        if (_token == STETH) revert QtETHRecoveryWrongFunc();

        emit ERC20Recovered(msg.sender, _token, _amount);

        IERC20(_token).safeTransfer(TREASURY, _amount);
    }

    /**
      * Transfers a given token_id of an ERC721-compatible NFT (defined by the token contract address)
      * currently belonging to the burner contract address to the Quoti treasury address.
      *
      * @param _token an ERC721-compatible token
      * @param _tokenId minted token id
      */
    function recoverERC721(address _token, uint256 _tokenId) external {
        if (_token == STETH) revert QtETHRecoveryWrongFunc();

        emit ERC721Recovered(msg.sender, _token, _tokenId);

        IERC721(_token).transferFrom(address(this), TREASURY, _tokenId);
    }

    /**
     * Commit cover/non-cover burning requests and logs cover/non-cover shares amount just burnt.
     *
     * NB: The real burn enactment to be invoked after the call (via internal Quoti._burnShares())
     *
     * Increments `totalCoverSharesBurnt` and `totalNonCoverSharesBurnt` counters.
     * Decrements `coverSharesBurnRequested` and `nonCoverSharesBurnRequested` counters.
     * Does nothing if zero amount passed.
     *
     * @param _sharesToBurn amount of shares to be burnt
     */
    function commitSharesToBurn(uint256 _sharesToBurn) external virtual override {
        if (msg.sender != STETH) revert AppAuthQuotiFailed();

        if (_sharesToBurn == 0) {
            return;
        }

        uint256 memCoverSharesBurnRequested = coverSharesBurnRequested;
        uint256 memNonCoverSharesBurnRequested = nonCoverSharesBurnRequested;

        uint256 burnAmount = memCoverSharesBurnRequested + memNonCoverSharesBurnRequested;

        if (_sharesToBurn > burnAmount) {
            revert BurnAmountExceedsActual(_sharesToBurn, burnAmount);
        }

        uint256 sharesToBurnNow;
        if (memCoverSharesBurnRequested > 0) {
            uint256 sharesToBurnNowForCover = Math.min(_sharesToBurn, memCoverSharesBurnRequested);

            totalCoverSharesBurnt += sharesToBurnNowForCover;
            uint256 qtETHToBurnNowForCover = IQtETH(STETH).getPooledEthByShares(sharesToBurnNowForCover);
            emit QtETHBurnt(true /* isCover */, qtETHToBurnNowForCover, sharesToBurnNowForCover);

            coverSharesBurnRequested -= sharesToBurnNowForCover;
            sharesToBurnNow += sharesToBurnNowForCover;
        }
        if (memNonCoverSharesBurnRequested > 0 && sharesToBurnNow < _sharesToBurn) {
            uint256 sharesToBurnNowForNonCover = Math.min(
                _sharesToBurn - sharesToBurnNow,
                memNonCoverSharesBurnRequested
            );

            totalNonCoverSharesBurnt += sharesToBurnNowForNonCover;
            uint256 qtETHToBurnNowForNonCover = IQtETH(STETH).getPooledEthByShares(sharesToBurnNowForNonCover);
            emit QtETHBurnt(false /* isCover */, qtETHToBurnNowForNonCover, sharesToBurnNowForNonCover);

            nonCoverSharesBurnRequested -= sharesToBurnNowForNonCover;
            sharesToBurnNow += sharesToBurnNowForNonCover;
        }
        assert(sharesToBurnNow == _sharesToBurn);
    }

    /**
      * Returns the current amount of shares locked on the contract to be burnt.
      */
    function getSharesRequestedToBurn() external view virtual override returns (
        uint256 coverShares, uint256 nonCoverShares
    ) {
        coverShares = coverSharesBurnRequested;
        nonCoverShares = nonCoverSharesBurnRequested;
    }

    /**
      * Returns the total cover shares ever burnt.
      */
    function getCoverSharesBurnt() external view virtual override returns (uint256) {
        return totalCoverSharesBurnt;
    }

    /**
      * Returns the total non-cover shares ever burnt.
      */
    function getNonCoverSharesBurnt() external view virtual override returns (uint256) {
        return totalNonCoverSharesBurnt;
    }

    /**
      * Returns the qtETH amount belonging to the burner contract address but not marked for burning.
      */
    function getExcessQtETH() public view returns (uint256)  {
        return IQtETH(STETH).getPooledEthByShares(_getExcessQtETHShares());
    }

    function _getExcessQtETHShares() internal view returns (uint256) {
        uint256 sharesBurnRequested = (coverSharesBurnRequested + nonCoverSharesBurnRequested);
        uint256 totalShares = IQtETH(STETH).sharesOf(address(this));

        // sanity check, don't revert
        if (totalShares <= sharesBurnRequested) {
            return 0;
        }

        return totalShares - sharesBurnRequested;
    }

    function _requestBurn(uint256 _sharesAmount, uint256 _qtETHAmount, bool _isCover) private {
        if (_sharesAmount == 0) revert ZeroBurnAmount();

        emit QtETHBurnRequested(_isCover, msg.sender, _qtETHAmount, _sharesAmount);

        if (_isCover) {
            coverSharesBurnRequested += _sharesAmount;
        } else {
            nonCoverSharesBurnRequested += _sharesAmount;
        }
    }
}
