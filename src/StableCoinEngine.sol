// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { StableCoin } from "./StableCoin.sol";
import { AggregatorV3Interface } from "./interfaces/AggregatorV3Interface.sol";

/// @title StableCoinEngine
/// @author Uzair Baig
/// @notice Core engine of an over-collateralized, ETH-backed stablecoin.
/// @dev Users lock ETH as collateral and mint sUSD debt against it. Every
///      position must stay at least 150% collateralized:
///
///          healthFactor = (collateralValueUsd * 2 / 3) / debt
///
///      A health factor below 1 (1e18) means the position can be liquidated:
///      anyone may repay some or all of the debt and receive the equivalent
///      ETH plus a 10% bonus. The 2/3 factor is exactly the 150% rule — at
///      the limit, $150 of ETH backs $100 of sUSD and the health factor is 1.
///
///      Example at ETH = $2,000: deposit 10 ETH ($20,000), mint up to
///      13,333.33 sUSD. Minting 10,000 sUSD gives a health factor of 1.333.
///      If ETH falls to $1,400 the collateral is worth $14,000, the health
///      factor drops to 0.933, and the position becomes liquidatable.
///
///      The ETH/USD price comes from a Chainlink-style feed. Prices older
///      than `PRICE_TIMEOUT` (3 hours) are rejected, so the engine never
///      acts on stale data.
contract StableCoinEngine {
    // ---------------------------------------------------------------------
    // Constants
    // ---------------------------------------------------------------------

    /// @notice Health factors are scaled by 1e18; 1e18 is the minimum safe value.
    uint256 public constant MIN_HEALTH_FACTOR = 1e18;

    /// @dev Liquidation threshold as a fraction: only 2/3 of the collateral
    ///      value counts toward the health factor, which enforces at least
    ///      150% collateralization (1 / (2/3) = 1.5).
    uint256 public constant LIQUIDATION_THRESHOLD_NUMERATOR = 2;
    uint256 public constant LIQUIDATION_THRESHOLD_DENOMINATOR = 3;

    /// @notice Liquidators receive 10% extra collateral as a bonus.
    uint256 public constant LIQUIDATION_BONUS_PERCENT = 10;

    /// @notice Maximum accepted age of a price-feed answer.
    uint256 public constant PRICE_TIMEOUT = 3 hours;

    uint256 private constant PRECISION = 1e18;
    /// @dev Chainlink ETH/USD answers have 8 decimals; scale them to 18.
    uint256 private constant FEED_PRECISION = 1e10;

    // ---------------------------------------------------------------------
    // State
    // ---------------------------------------------------------------------

    /// @notice The sUSD token this engine mints and burns.
    StableCoin public immutable stableCoin;

    /// @notice Chainlink-style ETH/USD price feed.
    AggregatorV3Interface public immutable priceFeed;

    /// @notice ETH collateral deposited by each user, in wei.
    mapping(address user => uint256) public collateralDeposited;

    /// @notice sUSD debt minted by each user (not their token balance).
    mapping(address user => uint256) public stableCoinMinted;

    /// @dev Simple reentrancy guard: 1 = unlocked, 2 = locked.
    uint256 private _lock = 1;

    // ---------------------------------------------------------------------
    // Events
    // ---------------------------------------------------------------------

    event CollateralDeposited(address indexed user, uint256 amount);
    event CollateralRedeemed(address indexed redeemFrom, address indexed redeemTo, uint256 amount);
    event StableCoinMinted(address indexed user, uint256 amount);
    event StableCoinBurned(address indexed user, uint256 amount);
    event Liquidated(address indexed user, address indexed liquidator, uint256 debtCovered, uint256 collateralSeized);

    // ---------------------------------------------------------------------
    // Errors
    // ---------------------------------------------------------------------

    error ZeroAmount();
    error ZeroAddress();
    error BreaksHealthFactor(uint256 healthFactor);
    error HealthFactorOk();
    error HealthFactorNotImproved();
    error DebtToCoverExceedsDebt();
    error InsufficientCollateral();
    error InsufficientDebt();
    error StalePrice();
    error InvalidPrice();
    error TransferFailed();
    error ReentrantCall();

    modifier nonReentrant() {
        if (_lock != 1) revert ReentrantCall();
        _lock = 2;
        _;
        _lock = 1;
    }

    modifier moreThanZero(uint256 amount) {
        if (amount == 0) revert ZeroAmount();
        _;
    }

    /// @param priceFeed_ Chainlink ETH/USD feed (or `MockPriceFeed` locally).
    /// @param stableCoin_ The `StableCoin` token. After deployment, the token
    ///        owner must call `stableCoin.setEngine(address(engine))`.
    constructor(address priceFeed_, address stableCoin_) {
        if (priceFeed_ == address(0) || stableCoin_ == address(0)) revert ZeroAddress();
        priceFeed = AggregatorV3Interface(priceFeed_);
        stableCoin = StableCoin(stableCoin_);
    }

    // ---------------------------------------------------------------------
    // Deposit / mint
    // ---------------------------------------------------------------------

    /// @notice Deposit ETH collateral. Send the ETH with the call.
    function depositCollateral() public payable nonReentrant moreThanZero(msg.value) {
        _depositCollateral(msg.sender, msg.value);
    }

    /// @notice Mint sUSD against already-deposited collateral.
    /// @dev Reverts if the resulting health factor would drop below 1,
    ///      i.e. if the position would be less than 150% collateralized.
    function mintStableCoin(uint256 amount) public nonReentrant moreThanZero(amount) {
        _mintStableCoin(msg.sender, amount);
    }

    /// @notice Deposit ETH and mint sUSD in a single transaction.
    /// @param amountToMint sUSD to mint against the deposited ETH.
    function depositAndMint(uint256 amountToMint) external payable nonReentrant moreThanZero(msg.value) {
        _depositCollateral(msg.sender, msg.value);
        _mintStableCoin(msg.sender, amountToMint);
    }

    // ---------------------------------------------------------------------
    // Burn / redeem
    // ---------------------------------------------------------------------

    /// @notice Repay sUSD debt. The engine pulls the sUSD from the caller,
    ///         so approve the engine for `amount` first.
    function burnStableCoin(uint256 amount) public nonReentrant moreThanZero(amount) {
        _burnStableCoin(msg.sender, msg.sender, amount);
    }

    /// @notice Withdraw ETH collateral.
    /// @dev Reverts if withdrawing would push the health factor below 1.
    ///      Users with no debt may withdraw everything.
    function redeemCollateral(uint256 amount) public nonReentrant moreThanZero(amount) {
        _redeemCollateral(msg.sender, msg.sender, amount, true);
    }

    /// @notice Repay debt and withdraw collateral in a single transaction.
    /// @dev Approve the engine for `amountToBurn` sUSD first.
    function burnAndRedeem(uint256 amountToBurn, uint256 amountCollateralToRedeem) external nonReentrant {
        if (amountToBurn == 0 && amountCollateralToRedeem == 0) revert ZeroAmount();
        if (amountToBurn > 0) _burnStableCoin(msg.sender, msg.sender, amountToBurn);
        if (amountCollateralToRedeem > 0) {
            _redeemCollateral(msg.sender, msg.sender, amountCollateralToRedeem, true);
        }
    }

    // ---------------------------------------------------------------------
    // Liquidation
    // ---------------------------------------------------------------------

    /// @notice Liquidate an under-collateralized position.
    /// @dev The liquidator repays `debtToCover` of the user's sUSD debt
    ///      (approve the engine first) and receives ETH worth that amount
    ///      plus a 10% bonus, taken from the user's collateral. If the bonus
    ///      would exceed the user's remaining collateral, the liquidator
    ///      receives all of it. A partial liquidation must improve the
    ///      user's health factor; repaying the full debt always succeeds.
    /// @param user The under-collateralized account.
    /// @param debtToCover Amount of the user's sUSD debt to repay.
    function liquidate(address user, uint256 debtToCover) external nonReentrant moreThanZero(debtToCover) {
        uint256 startingHealthFactor = getHealthFactor(user);
        if (startingHealthFactor >= MIN_HEALTH_FACTOR) revert HealthFactorOk();
        if (debtToCover > stableCoinMinted[user]) revert DebtToCoverExceedsDebt();

        uint256 collateralForDebt = getTokenAmountFromUsd(debtToCover);
        uint256 bonus = (collateralForDebt * LIQUIDATION_BONUS_PERCENT) / 100;
        uint256 collateralToSeize = collateralForDebt + bonus;
        if (collateralToSeize > collateralDeposited[user]) {
            collateralToSeize = collateralDeposited[user];
        }

        // Effects first, then token/ETH transfers.
        stableCoinMinted[user] -= debtToCover;
        collateralDeposited[user] -= collateralToSeize;
        emit Liquidated(user, msg.sender, debtToCover, collateralToSeize);
        emit CollateralRedeemed(user, msg.sender, collateralToSeize);

        // Pull and burn the liquidator's sUSD.
        if (!stableCoin.transferFrom(msg.sender, address(this), debtToCover)) revert TransferFailed();
        stableCoin.burn(debtToCover);

        // Pay the liquidator in ETH.
        (bool success,) = payable(msg.sender).call{ value: collateralToSeize }("");
        if (!success) revert TransferFailed();

        if (stableCoinMinted[user] > 0 && getHealthFactor(user) <= startingHealthFactor) {
            revert HealthFactorNotImproved();
        }
    }

    // ---------------------------------------------------------------------
    // Internal accounting
    // ---------------------------------------------------------------------

    function _depositCollateral(address user, uint256 amount) internal {
        collateralDeposited[user] += amount;
        emit CollateralDeposited(user, amount);
    }

    function _mintStableCoin(address user, uint256 amount) internal {
        if (amount == 0) revert ZeroAmount();
        stableCoinMinted[user] += amount;
        _revertIfHealthFactorBroken(user);
        stableCoin.mint(user, amount);
        emit StableCoinMinted(user, amount);
    }

    /// @dev Repays `amount` of `onBehalfOf`'s debt using sUSD pulled from
    ///      `from` (who must have approved the engine).
    function _burnStableCoin(address onBehalfOf, address from, uint256 amount) internal {
        if (amount > stableCoinMinted[onBehalfOf]) revert InsufficientDebt();
        stableCoinMinted[onBehalfOf] -= amount;
        emit StableCoinBurned(onBehalfOf, amount);
        if (!stableCoin.transferFrom(from, address(this), amount)) revert TransferFailed();
        stableCoin.burn(amount);
    }

    function _redeemCollateral(address from, address to, uint256 amount, bool checkHealthFactor) internal {
        if (amount > collateralDeposited[from]) revert InsufficientCollateral();
        collateralDeposited[from] -= amount;
        // Check before sending ETH, so a broken position never pays out.
        if (checkHealthFactor) _revertIfHealthFactorBroken(from);
        emit CollateralRedeemed(from, to, amount);
        (bool success,) = payable(to).call{ value: amount }("");
        if (!success) revert TransferFailed();
    }

    function _revertIfHealthFactorBroken(address user) internal view {
        uint256 healthFactor = getHealthFactor(user);
        if (healthFactor < MIN_HEALTH_FACTOR) revert BreaksHealthFactor(healthFactor);
    }

    // ---------------------------------------------------------------------
    // Views: health factor and price conversion
    // ---------------------------------------------------------------------

    /// @notice A user's total debt and collateral value.
    /// @return totalStableCoinMinted sUSD debt, in 18 decimals.
    /// @return collateralValueInUsd Collateral value in USD, 18 decimals.
    function getAccountInformation(address user)
        public
        view
        returns (uint256 totalStableCoinMinted, uint256 collateralValueInUsd)
    {
        totalStableCoinMinted = stableCoinMinted[user];
        collateralValueInUsd = getUsdValue(collateralDeposited[user]);
    }

    /// @notice Health factor scaled by 1e18. Below 1e18 = liquidatable.
    /// @dev Users with no debt have the maximum health factor.
    function getHealthFactor(address user) public view returns (uint256) {
        (uint256 totalMinted, uint256 collateralValueInUsd) = getAccountInformation(user);
        if (totalMinted == 0) return type(uint256).max;
        uint256 collateralAdjustedForThreshold =
            (collateralValueInUsd * LIQUIDATION_THRESHOLD_NUMERATOR) / LIQUIDATION_THRESHOLD_DENOMINATOR;
        return (collateralAdjustedForThreshold * PRECISION) / totalMinted;
    }

    /// @notice USD value (18 decimals) of an ETH amount (wei).
    /// @dev At ETH = $2,000: getUsdValue(1 ether) == 2000e18.
    function getUsdValue(uint256 ethAmount) public view returns (uint256) {
        return (ethAmount * _getEthPrice()) / PRECISION;
    }

    /// @notice ETH amount (wei) worth a given USD amount (18 decimals).
    /// @dev At ETH = $2,000: getTokenAmountFromUsd(2000e18) == 1 ether.
    function getTokenAmountFromUsd(uint256 usdAmount) public view returns (uint256) {
        return (usdAmount * PRECISION) / _getEthPrice();
    }

    /// @dev Latest ETH price scaled to 18 decimals, with staleness checks.
    function _getEthPrice() internal view returns (uint256) {
        (uint80 roundId, int256 answer,, uint256 updatedAt, uint80 answeredInRound) = priceFeed.latestRoundData();
        if (answer <= 0) revert InvalidPrice();
        if (updatedAt == 0 || answeredInRound < roundId) revert StalePrice();
        if (block.timestamp - updatedAt > PRICE_TIMEOUT) revert StalePrice();
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint256(answer) * FEED_PRECISION;
    }
}
