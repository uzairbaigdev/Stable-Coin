// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { StableCoin } from "../src/StableCoin.sol";
import { StableCoinEngine } from "../src/StableCoinEngine.sol";
import { MockPriceFeed } from "../src/mocks/MockPriceFeed.sol";

/// @dev Minimal subset of Foundry's cheatcode interface, declared locally so
///      this project has zero external dependencies.
interface Vm {
    function prank(address msgSender) external;
    function startPrank(address msgSender) external;
    function stopPrank() external;
    function deal(address account, uint256 newBalance) external;
    function warp(uint256 newTimestamp) external;
    function expectRevert(bytes4 revertData) external;
    function expectRevert(bytes calldata revertData) external;
}

/// @title StableCoinEngineTest
/// @notice Tests use a mock ETH price of exactly $2,000, so every expected
///         value below can be checked by hand:
///         10 ETH = $20,000 collateral, max mint at 150% = 13,333.33 sUSD,
///         minting 10,000 sUSD gives health factor 1.333...
contract StableCoinEngineTest {
    Vm internal constant vm = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);

    StableCoin internal stableCoin;
    StableCoinEngine internal engine;
    MockPriceFeed internal priceFeed;

    address internal user = address(0xA11CE);
    address internal liquidator = address(0x119);
    address internal bob = address(0xB0B);

    uint256 internal constant COLLATERAL = 10 ether;
    uint256 internal constant MINT_AMOUNT = 10_000 ether; // 10,000 sUSD

    function setUp() public {
        vm.warp(1_700_000_000);
        priceFeed = new MockPriceFeed(8, 2000e8); // ETH = $2,000
        stableCoin = new StableCoin();
        engine = new StableCoinEngine(address(priceFeed), address(stableCoin));
        stableCoin.setEngine(address(engine));

        vm.deal(user, 100 ether);
        vm.deal(liquidator, 100 ether);
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    /// @dev User deposits 10 ETH and mints 10,000 sUSD (health factor 1.333).
    function _depositAndMint() internal {
        vm.prank(user);
        engine.depositAndMint{ value: COLLATERAL }(MINT_AMOUNT);
    }

    function _assertEq(uint256 a, uint256 b, string memory message) internal pure {
        require(a == b, message);
    }

    function _assertTrue(bool condition, string memory message) internal pure {
        require(condition, message);
    }

    // ---------------------------------------------------------------------
    // Price conversion
    // ---------------------------------------------------------------------

    function test_GetUsdValue_Exact() public view {
        _assertEq(engine.getUsdValue(1 ether), 2000 ether, "1 ETH = $2,000");
        _assertEq(engine.getUsdValue(10 ether), 20_000 ether, "10 ETH = $20,000");
        _assertEq(engine.getUsdValue(0.5 ether), 1000 ether, "0.5 ETH = $1,000");
    }

    function test_GetTokenAmountFromUsd_Exact() public view {
        _assertEq(engine.getTokenAmountFromUsd(2000 ether), 1 ether, "$2,000 = 1 ETH");
        _assertEq(engine.getTokenAmountFromUsd(100 ether), 0.05 ether, "$100 = 0.05 ETH");
    }

    // ---------------------------------------------------------------------
    // Deposit and mint
    // ---------------------------------------------------------------------

    function test_DepositCollateral_UpdatesAccount() public {
        vm.prank(user);
        engine.depositCollateral{ value: COLLATERAL }();

        _assertEq(engine.collateralDeposited(user), COLLATERAL, "collateral recorded");
        _assertEq(address(engine).balance, COLLATERAL, "engine holds ETH");
        (uint256 debt, uint256 collateralValue) = engine.getAccountInformation(user);
        _assertEq(debt, 0, "no debt yet");
        _assertEq(collateralValue, 20_000 ether, "collateral worth $20,000");
        _assertEq(engine.getHealthFactor(user), type(uint256).max, "no debt = max health factor");
    }

    function test_DepositAndMint_HappyPathExactBalances() public {
        _depositAndMint();

        _assertEq(stableCoin.balanceOf(user), MINT_AMOUNT, "user received 10,000 sUSD");
        _assertEq(stableCoin.totalSupply(), MINT_AMOUNT, "total supply");
        _assertEq(engine.stableCoinMinted(user), MINT_AMOUNT, "debt recorded");
        _assertEq(user.balance, 90 ether, "user spent 10 ETH");
        // (20,000 * 2/3) / 10,000 = 1.3333...
        _assertEq(engine.getHealthFactor(user), 1_333_333_333_333_333_333, "health factor 1.333");
    }

    function test_Mint_AtMaxCollateralizationSucceeds() public {
        vm.startPrank(user);
        engine.depositCollateral{ value: COLLATERAL }();
        // $20,000 / 1.5 = $13,333.33 max; 13,333 sUSD keeps health factor > 1.
        engine.mintStableCoin(13_333 ether);
        vm.stopPrank();

        _assertEq(engine.getHealthFactor(user), 1_000_025_000_625_015_625, "health factor just above 1");
    }

    function test_Mint_BeyondLimitReverts() public {
        vm.startPrank(user);
        engine.depositCollateral{ value: COLLATERAL }();
        // 13,334 sUSD against $20,000 is below 150% collateralization.
        vm.expectRevert(abi.encodeWithSelector(StableCoinEngine.BreaksHealthFactor.selector, 999_950_002_499_875_006));
        engine.mintStableCoin(13_334 ether);
        vm.stopPrank();
    }

    function test_Mint_WithoutCollateralReverts() public {
        vm.prank(user);
        vm.expectRevert(abi.encodeWithSelector(StableCoinEngine.BreaksHealthFactor.selector, 0));
        engine.mintStableCoin(1 ether);
    }

    // ---------------------------------------------------------------------
    // Burn and redeem
    // ---------------------------------------------------------------------

    function test_BurnAndRedeem_ExactBalances() public {
        _depositAndMint();

        vm.startPrank(user);
        stableCoin.approve(address(engine), 4000 ether);
        engine.burnAndRedeem(4000 ether, 2 ether);
        vm.stopPrank();

        _assertEq(stableCoin.balanceOf(user), 6000 ether, "6,000 sUSD left");
        _assertEq(engine.stableCoinMinted(user), 6000 ether, "debt reduced to 6,000");
        _assertEq(engine.collateralDeposited(user), 8 ether, "8 ETH still locked");
        _assertEq(user.balance, 92 ether, "2 ETH returned");
        _assertEq(stableCoin.totalSupply(), 6000 ether, "burned supply gone");
        // (8 * $2,000 * 2/3) / 6,000 = 1.777...
        _assertEq(engine.getHealthFactor(user), 1_777_777_777_777_777_777, "health factor improved");
    }

    function test_Redeem_BreakingHealthFactorReverts() public {
        _depositAndMint();

        // Redeeming 3 ETH leaves $14,000 against 10,000 debt: factor 0.933.
        vm.prank(user);
        vm.expectRevert(abi.encodeWithSelector(StableCoinEngine.BreaksHealthFactor.selector, 933_333_333_333_333_333));
        engine.redeemCollateral(3 ether);
    }

    function test_Redeem_AllWithNoDebt() public {
        vm.startPrank(user);
        engine.depositCollateral{ value: COLLATERAL }();
        engine.redeemCollateral(COLLATERAL);
        vm.stopPrank();

        _assertEq(user.balance, 100 ether, "all ETH returned");
        _assertEq(engine.collateralDeposited(user), 0, "no collateral left");
    }

    function test_Burn_WithoutApprovalReverts() public {
        _depositAndMint();

        vm.prank(user);
        vm.expectRevert(StableCoin.InsufficientAllowance.selector);
        engine.burnStableCoin(100 ether);
    }

    // ---------------------------------------------------------------------
    // Liquidation
    // ---------------------------------------------------------------------

    function test_PriceDrop_MakesPositionLiquidatable() public {
        _depositAndMint();
        _assertTrue(engine.getHealthFactor(user) >= 1e18, "healthy at $2,000");

        priceFeed.updateAnswer(1400e8); // ETH falls to $1,400
        // ($14,000 * 2/3) / 10,000 = 0.9333...
        _assertEq(engine.getHealthFactor(user), 933_333_333_333_333_333, "health factor 0.933");
    }

    function test_Liquidate_PaysBonusAndImprovesHealthFactor() public {
        _depositAndMint();

        // Liquidator mints their own sUSD to repay with: 20 ETH -> 10,000 sUSD.
        vm.prank(liquidator);
        engine.depositAndMint{ value: 20 ether }(MINT_AMOUNT);

        priceFeed.updateAnswer(1400e8); // user's health factor falls to 0.933

        uint256 liquidatorEthBefore = liquidator.balance;
        vm.startPrank(liquidator);
        stableCoin.approve(address(engine), 5000 ether);
        engine.liquidate(user, 5000 ether);
        vm.stopPrank();

        // $5,000 of debt at $1,400 = 3.5714... ETH, plus 10% bonus.
        uint256 expectedSeized = 3_928_571_428_571_428_570;
        _assertEq(liquidator.balance, liquidatorEthBefore + expectedSeized, "liquidator paid with bonus");
        _assertEq(stableCoin.balanceOf(liquidator), 5000 ether, "liquidator spent 5,000 sUSD");
        _assertEq(engine.stableCoinMinted(user), 5000 ether, "user debt halved");
        _assertEq(engine.collateralDeposited(user), 10 ether - expectedSeized, "user collateral reduced");
        // Remaining: ~6.0714 ETH ($8,500) against 5,000 debt = factor 1.1333.
        _assertEq(engine.getHealthFactor(user), 1_133_333_333_333_333_333, "health factor improved");
    }

    function test_Liquidate_FullDebtWhenUnderwater() public {
        _depositAndMint();
        vm.prank(liquidator);
        engine.depositAndMint{ value: 20 ether }(MINT_AMOUNT);

        priceFeed.updateAnswer(900e8); // collateral $9,000 < debt 10,000

        uint256 liquidatorEthBefore = liquidator.balance;
        vm.startPrank(liquidator);
        stableCoin.approve(address(engine), MINT_AMOUNT);
        engine.liquidate(user, MINT_AMOUNT);
        vm.stopPrank();

        // Bonus would exceed the collateral, so liquidator gets all 10 ETH.
        _assertEq(liquidator.balance, liquidatorEthBefore + 10 ether, "liquidator got all collateral");
        _assertEq(engine.stableCoinMinted(user), 0, "debt fully cleared");
        _assertEq(engine.collateralDeposited(user), 0, "collateral fully seized");
    }

    function test_Liquidate_HealthyPositionReverts() public {
        _depositAndMint();

        vm.prank(liquidator);
        vm.expectRevert(StableCoinEngine.HealthFactorOk.selector);
        engine.liquidate(user, 100 ether);
    }

    function test_Liquidate_MoreThanDebtReverts() public {
        _depositAndMint();
        priceFeed.updateAnswer(1400e8);

        vm.prank(liquidator);
        vm.expectRevert(StableCoinEngine.DebtToCoverExceedsDebt.selector);
        engine.liquidate(user, MINT_AMOUNT + 1);
    }

    // ---------------------------------------------------------------------
    // Price feed safety
    // ---------------------------------------------------------------------

    function test_StalePrice_Reverts() public {
        vm.warp(block.timestamp + 3 hours + 1 seconds);

        vm.expectRevert(StableCoinEngine.StalePrice.selector);
        engine.getUsdValue(1 ether);
    }

    function test_InvalidPrice_Reverts() public {
        priceFeed.updateAnswer(0);

        vm.expectRevert(StableCoinEngine.InvalidPrice.selector);
        engine.getUsdValue(1 ether);
    }

    // ---------------------------------------------------------------------
    // Guards and token rules
    // ---------------------------------------------------------------------

    function test_ZeroAmountsRevert() public {
        vm.startPrank(user);
        vm.expectRevert(StableCoinEngine.ZeroAmount.selector);
        engine.depositCollateral{ value: 0 }();

        vm.expectRevert(StableCoinEngine.ZeroAmount.selector);
        engine.mintStableCoin(0);

        vm.expectRevert(StableCoinEngine.ZeroAmount.selector);
        engine.burnStableCoin(0);

        vm.expectRevert(StableCoinEngine.ZeroAmount.selector);
        engine.redeemCollateral(0);

        vm.expectRevert(StableCoinEngine.ZeroAmount.selector);
        engine.liquidate(user, 0);
        vm.stopPrank();
    }

    function test_OnlyEngineCanMintAndBurn() public {
        vm.prank(user);
        vm.expectRevert(StableCoin.NotEngine.selector);
        stableCoin.mint(user, 100 ether);

        vm.prank(user);
        vm.expectRevert(StableCoin.NotEngine.selector);
        stableCoin.burn(100 ether);
    }

    function test_SetEngine_OnlyOnce() public {
        vm.expectRevert(StableCoin.EngineAlreadySet.selector);
        stableCoin.setEngine(bob);
    }

    function test_ERC20_TransferWorks() public {
        _depositAndMint();

        vm.prank(user);
        stableCoin.transfer(bob, 250 ether);

        _assertEq(stableCoin.balanceOf(bob), 250 ether, "bob received sUSD");
        _assertEq(stableCoin.balanceOf(user), MINT_AMOUNT - 250 ether, "user balance reduced");
        // Debt stays with the minter even after transferring the tokens away.
        _assertEq(engine.stableCoinMinted(user), MINT_AMOUNT, "debt unchanged by transfer");
    }
}
