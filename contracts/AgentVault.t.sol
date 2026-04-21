// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.34;

import {AgentVault, IAgentVault} from "./AgentVault.sol";
import {GoldRush, IGoldRush}     from "./GoldRush.sol";
import {GoldToken}               from "./GoldToken.sol";
import {IGoldToken}              from "./interfaces/IGoldToken.sol";
import {IWETH9}                  from "./interfaces/IWETH9.sol";
import {MockWETH9}               from "./mocks/MockWETH9.sol";
import {MockUniswapV3Pool}       from "./mocks/MockUniswapV3Pool.sol";
import {MockSwapRouter}          from "./mocks/MockSwapRouter.sol";
import {MockPythEntropy}         from "./mocks/MockPythEntropy.sol";
import {IEntropy}                from "@pythnetwork/entropy-sdk-solidity/IEntropy.sol";
import {ISwapRouter02}           from "./interfaces/ISwapRouter02.sol";
import {Test}                    from "forge-std/Test.sol";

contract AgentVaultTest is Test {
	GoldRush   game;
	GoldToken  token;
	AgentVault vault;
	address    owner;
	address    treasury;
	address    keeper;
	address    alice;
	address    bob;
	address    externalPlayer;

	function setUp() public {
		owner          = makeAddr("owner");
		treasury       = makeAddr("treasury");
		keeper         = makeAddr("keeper");
		alice          = makeAddr("alice");
		bob            = makeAddr("bob");
		externalPlayer = makeAddr("externalPlayer");
		vm.deal(owner,          10 ether);
		vm.deal(keeper,         10 ether);
		vm.deal(alice,          10 ether);
		vm.deal(bob,            10 ether);
		vm.deal(externalPlayer, 10 ether);

		vm.startPrank(owner);
		token = new GoldToken(120_000e18);
		game  = new GoldRush(
			IGoldToken( address(token)),
			treasury,
			IEntropy(   0x36825bf3Fbdf5a29E2d5148bfe7Dcf7B5639e320),
			0x6CC14824Ea2918f5De5C2f75A9Da968ad4BD6344,
			IWETH9(     0x4200000000000000000000000000000000000006),
			ISwapRouter02(0x2626664c2603336E57B271c5C0b26F421741e481)
		);
		token.transfer(address(game), 100_000e18);
		vm.stopPrank();

		vm.etch(address(game.weth()),        address(new MockWETH9()).code);
		vm.etch(address(game.swapRouter()),  address(new MockSwapRouter()).code);
		vm.etch(address(game.pythEntropy()), address(new MockPythEntropy()).code);
		MockUniswapV3Pool pool = new MockUniswapV3Pool(10_000, address(token), address(game.weth()), 0);

		vm.startPrank(owner);
		game.setPool(address(pool));
		vault = new AgentVault(address(game), keeper, owner, "Test Vault");
		game.setVaultRegistration(address(vault), true);
		vm.stopPrank();
	}

	// ---- deposit() tests ----

	function test_deposit_first() public {
		vm.prank(alice);
		vault.deposit{value: 1 ether}();

		assertEq(vault.sharesOf(alice), 1 ether);
		assertEq(vault.totalShares(), 1 ether);
		assertEq(vault.deposited(alice), 1 ether);
		assertEq(address(vault).balance, 1 ether);
	}

	function test_deposit_second_samePrice() public {
		vm.prank(alice);
		vault.deposit{value: 1 ether}();
		vm.prank(bob);
		vault.deposit{value: 1 ether}();

		assertEq(vault.sharesOf(alice), 1 ether);
		assertEq(vault.sharesOf(bob), 1 ether);
		assertEq(vault.totalShares(), 2 ether);
		assertEq(address(vault).balance, 2 ether);
	}

	function test_deposit_afterPriceIncrease() public {
		vm.prank(alice);
		vault.deposit{value: 1 ether}();

		// Simulate vault gaining ETH (e.g. from winnings)
		vm.deal(address(vault), 2 ether);

		vm.prank(bob);
		vault.deposit{value: 1 ether}();

		// Bob gets fewer shares: 1 ETH * 1e18 shares / 2 ETH = 0.5e18 shares
		assertEq(vault.sharesOf(bob), 0.5 ether);
		assertEq(vault.totalShares(), 1.5 ether);
		assertEq(address(vault).balance, 3 ether);
	}

	function test_deposit_revert_zero() public {
		vm.expectRevert(IAgentVault.ZeroDeposit.selector);
		vm.prank(alice);
		vault.deposit{value: 0}();
	}

	function test_deposit_revert_belowMinimum() public {
		vm.expectRevert(IAgentVault.DepositTooSmall.selector);
		vm.prank(alice);
		vault.deposit{value: 0.0001 ether}();
	}

	// ---- withdraw() tests ----

	function test_withdraw_full() public {
		vm.prank(alice);
		vault.deposit{value: 1 ether}();

		uint256 balanceBefore = alice.balance;
		vm.prank(alice);
		vault.withdraw(1 ether);

		assertEq(alice.balance, balanceBefore + 1 ether);
		assertEq(vault.sharesOf(alice), 0);
		assertEq(vault.totalShares(), 0);
	}

	function test_withdraw_partial() public {
		vm.prank(alice);
		vault.deposit{value: 1 ether}();

		uint256 balanceBefore = alice.balance;
		vm.prank(alice);
		vault.withdraw(0.5 ether);

		assertEq(alice.balance, balanceBefore + 0.5 ether);
		assertEq(vault.sharesOf(alice), 0.5 ether);
		assertEq(vault.deposited(alice), 0.5 ether);
	}

	function test_withdraw_afterWin_feeOnProfit() public {
		vm.prank(alice);
		vault.deposit{value: 1 ether}();

		// Simulate vault gaining 1 ETH profit
		vm.deal(address(vault), 2 ether);

		uint256 ownerBefore = owner.balance;
		uint256 aliceBefore = alice.balance;
		vm.prank(alice);
		vault.withdraw(1 ether); // all shares

		// ethAmount = 2 ETH, cost = 1 ETH, profit = 1 ETH, fee = 2% of 1 = 0.02 ETH
		uint256 expectedFee = 0.02 ether;
		assertEq(owner.balance, ownerBefore + expectedFee);
		assertEq(alice.balance, aliceBefore + 2 ether - expectedFee);
	}

	function test_withdraw_afterLoss_noFee() public {
		vm.prank(alice);
		vault.deposit{value: 1 ether}();

		// Simulate vault losing ETH
		vm.deal(address(vault), 0.5 ether);

		uint256 ownerBefore = owner.balance;
		uint256 aliceBefore = alice.balance;
		vm.prank(alice);
		vault.withdraw(1 ether);

		// No fee (loss)
		assertEq(owner.balance, ownerBefore);
		assertEq(alice.balance, aliceBefore + 0.5 ether);
	}

	function test_withdraw_feeGoesToOwner() public {
		vm.prank(alice);
		vault.deposit{value: 1 ether}();
		vm.deal(address(vault), 3 ether);

		uint256 ownerBefore = owner.balance;
		vm.prank(alice);
		vault.withdraw(1 ether);

		// profit = 3 - 1 = 2, fee = 2% of 2 = 0.04 ETH
		assertEq(owner.balance, ownerBefore + 0.04 ether);
	}

	function test_withdraw_revert_zero() public {
		vm.expectRevert(IAgentVault.ZeroShares.selector);
		vm.prank(alice);
		vault.withdraw(0);
	}

	function test_withdraw_revert_insufficient() public {
		vm.prank(alice);
		vault.deposit{value: 1 ether}();

		vm.expectRevert(IAgentVault.InsufficientShares.selector);
		vm.prank(alice);
		vault.withdraw(2 ether);
	}

	// ---- play() tests ----

	function test_play_success() public {
		_startGame();
		vm.prank(alice);
		vault.deposit{value: 1 ether}();

		uint256 vaultBefore = address(vault).balance;
		uint256 gameBefore  = address(game).balance;

		vm.prank(keeper);
		vault.play(_allMineIds(), 0.5 ether);

		assertEq(address(vault).balance, vaultBefore - 0.5 ether);
		assertEq(address(game).balance, gameBefore + 0.5 ether);
	}

	function test_play_claimsFirst() public {
		_startGame();
		vm.prank(alice);
		vault.deposit{value: 1 ether}();

		// Vault plays round 1 on all mines
		vm.prank(keeper);
		vault.play(_allMineIds(), 0.5 ether);

		// Resolve shift — vault wins (only player, gets prize pool back)
		vm.warp(block.timestamp + game.SHIFT_DURATION() + 1);
		_reset("random-not-winning-jackpot");

		// Vault balance is 0.5 ETH (kept in reserve), unclaimed rewards in GoldRush
		uint256 vaultBalanceBefore = address(vault).balance;
		assertEq(vaultBalanceBefore, 0.5 ether);

		// play() should claim pending ETH first (auto-checkpoint + claim), then stake
		vm.prank(keeper);
		vault.play(_allMineIds(), 0.1 ether);

		// Vault got winnings from round 1 (minus house fees), then staked 0.1
		// Balance should be > 0.5 - 0.1 = 0.4 (because winnings were claimed)
		assertGt(address(vault).balance, 0.4 ether);
	}

	function test_play_noPendingClaim() public {
		_startGame();
		vm.prank(alice);
		vault.deposit{value: 1 ether}();

		// No pending claims — play still works
		vm.prank(keeper);
		vault.play(_allMineIds(), 0.5 ether);

		assertEq(address(vault).balance, 0.5 ether);
	}

	function test_play_revert_notKeeper() public {
		_startGame();
		vm.prank(alice);
		vault.deposit{value: 1 ether}();

		vm.expectRevert(IAgentVault.NotKeeper.selector);
		vm.prank(alice);
		vault.play(_allMineIds(), 0.5 ether);
	}

	function test_play_revert_exceedsBalance() public {
		_startGame();
		vm.prank(alice);
		vault.deposit{value: 1 ether}();

		vm.expectRevert(IAgentVault.StakeExceedsBalance.selector);
		vm.prank(keeper);
		vault.play(_allMineIds(), 2 ether);
	}

	// ---- harvest() tests ----

	function test_harvest_success() public {
		_startGame();
		vm.prank(alice);
		vault.deposit{value: 1 ether}();

		// Play and resolve
		vm.prank(keeper);
		vault.play(_allMineIds(), 0.5 ether);
		vm.warp(block.timestamp + game.SHIFT_DURATION() + 1);
		_reset("random-not-winning-jackpot");

		uint256 vaultBefore = address(vault).balance;
		vault.harvest();

		assertGt(address(vault).balance, vaultBefore);
	}

	function test_harvest_noPending() public {
		// No revert when nothing to claim
		vault.harvest();
	}

	// ---- integration tests ----

	function test_fullCycle_win() public {
		_startGame();

		// Alice deposits into vault
		vm.prank(alice);
		vault.deposit{value: 1 ether}();
		uint256 sharePriceBefore = vault.sharePrice();

		// External player stakes on all mines (provides pot for vault to win from)
		vm.prank(externalPlayer);
		game.deploy{value: 2 ether}(_allMineIds());

		// Vault stakes on mine 5 only
		uint8[] memory mine5 = new uint8[](1);
		mine5[0] = 5;
		vm.prank(keeper);
		vault.play(mine5, 0.5 ether);

		// Resolve shift — mine 5 wins
		// randomNumber % 25 must equal 5
		vm.warp(block.timestamp + game.SHIFT_DURATION() + 1);
		_reset(bytes32(uint256(5)));

		// Harvest winnings
		vault.harvest();

		// Share price should have increased
		assertGt(vault.sharePrice(), sharePriceBefore);
	}

	function test_fullCycle_loss() public {
		_startGame();

		vm.prank(alice);
		vault.deposit{value: 1 ether}();
		uint256 sharePriceBefore = vault.sharePrice();

		// Vault stakes on mine 0 only
		uint8[] memory mine0 = new uint8[](1);
		mine0[0] = 0;
		vm.prank(keeper);
		vault.play(mine0, 0.5 ether);

		// External player stakes on all mines
		vm.prank(externalPlayer);
		game.deploy{value: 0.5 ether}(_allMineIds());

		// Resolve shift — mine 5 wins (not mine 0)
		vm.warp(block.timestamp + game.SHIFT_DURATION() + 1);
		_reset(bytes32(uint256(5)));

		// Try to harvest (vault lost, nothing to claim)
		vault.harvest();

		// Share price should have decreased (lost 0.5 ETH stake)
		assertLt(vault.sharePrice(), sharePriceBefore);
	}

	// ---- access control tests ----

	function test_setKeeper() public {
		address newKeeper = makeAddr("newKeeper");
		vm.prank(owner);
		vault.setKeeper(newKeeper);
		assertEq(vault.keeper(), newKeeper);
	}

	function test_setKeeper_revert_notOwner() public {
		vm.expectRevert();
		vm.prank(alice);
		vault.setKeeper(alice);
	}

	// ---- vault registry tests ----

	function test_vaultRegistration() public {
		assertEq(game.registeredVaults(address(vault)), true);

		vm.prank(owner);
		game.setVaultRegistration(address(vault), false);
		assertEq(game.registeredVaults(address(vault)), false);
	}

	function test_vaultRegistration_revert_notOwner() public {
		vm.expectRevert();
		vm.prank(alice);
		game.setVaultRegistration(address(vault), false);
	}

	// ---- view function tests ----

	function test_sharePrice_initial() public {
		assertEq(vault.sharePrice(), 1e18);
	}

	function test_convertToETH() public {
		vm.prank(alice);
		vault.deposit{value: 1 ether}();
		vm.deal(address(vault), 2 ether);

		// 0.5 shares at price 2.0 = 1 ETH
		assertEq(vault.convertToETH(0.5 ether), 1 ether);
	}

	function test_convertToShares() public {
		vm.prank(alice);
		vault.deposit{value: 1 ether}();
		vm.deal(address(vault), 2 ether);

		// 1 ETH at price 2.0 = 0.5 shares
		assertEq(vault.convertToShares(1 ether), 0.5 ether);
	}

	// ---- helpers ----

	function _startGame() internal {
		vm.prank(owner);
		game.startGame();
	}

	function _callReset(bytes32 randomNumber) internal {
		uint256 fee = game.getEntropyFee();
		vm.prank(owner);
		game.reset{value: fee}(randomNumber);
	}

	function _fireCallback(bytes32 randomNumber) internal {
		address entropy  = address(game.pythEntropy());
		address provider = game.pythProvider();
		vm.prank(entropy);
		game._entropyCallback(1, provider, randomNumber);
	}

	function _reset(bytes32 randomNumber) internal {
		_callReset(randomNumber);
		_fireCallback(randomNumber);
	}

	function _allMineIds() internal pure returns (uint8[] memory) {
		uint8[] memory ids = new uint8[](25);
		for (uint8 i; i < 25; i++) {
			ids[i] = i;
		}
		return ids;
	}
}
