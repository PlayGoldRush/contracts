// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.34;

import {GoldRush, IGoldRush}           from "./GoldRush.sol";
import {GoldToken}          from "./GoldToken.sol";
import {IGoldToken}         from "./interfaces/IGoldToken.sol";
import {IWETH9}             from "./interfaces/IWETH9.sol";
import {MockWETH9}          from "./mocks/MockWETH9.sol";
import {MockUniswapV3Pool}  from "./mocks/MockUniswapV3Pool.sol";
import {MockSwapRouter}     from "./mocks/MockSwapRouter.sol";
import {MockPythEntropy}    from "./mocks/MockPythEntropy.sol";
import {IEntropy}           from "@pythnetwork/entropy-sdk-solidity/IEntropy.sol";
import {ISwapRouter02}      from "./interfaces/ISwapRouter02.sol";
import {Test}               from "forge-std/Test.sol";

contract GoldRushTest is Test {
	GoldRush  game;
	GoldToken token;
	address   owner;
	address   treasury;
	address   player;
	address   player2;

	function setUp() public {
		owner    = makeAddr("owner");
		treasury = makeAddr("treasury");
		player   = makeAddr("player");
		player2  = makeAddr("player2");
		vm.deal(owner,   1 ether);
		vm.deal(player,  1 ether);
		vm.deal(player2, 1 ether);

		vm.startPrank(owner);
		token = new GoldToken(120_000e18); // 100k for the game + 10k for LP (against 1 ETH) + 10k for the treasury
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
		vm.stopPrank();
	}

	/// ---- deploy() unit tests ----

	function test_deploy_success() public {
		// PREPARE
		_startGame();
		uint256 playerEthBalanceBefore = player.balance;

		// ACT
		(uint64 shiftId, uint256 stakePerMine, uint256 totalStaked) = _deploy();

		// ASSERT: ETH balances
		assertEq(address(game).balance, totalStaked);
		assertEq(player.balance, playerEthBalanceBefore - totalStaked);
		// ASSERT: shift accounting
		(,, uint256 shiftTotalStaked,,,,, bool resolved,,,,,  uint256 minerCount) = game.shifts(shiftId);
		assertEq(shiftTotalStaked, totalStaked);
		assertEq(minerCount, 1);
		assertEq(resolved, false);
		// ASSERT: per-mine stakes
		uint256[25] memory mineStakes = game.getShiftMineStakes(shiftId);
		for (uint8 i; i < 25; i++) {
			assertEq(mineStakes[i], stakePerMine);
		}
		// ASSERT: miner position
		(, bool registered) = game.miners(shiftId, player);
		assertEq(registered, true);
		// ASSERT: last played shift
		assertEq(game.lastPlayedShift(player), shiftId);
		// ASSERT: jackpot
		assertEq(game.jackpotPool(), 0);
		// ASSERT: unclaimed ETH
		assertEq(game.unclaimedETH(player), 0);
	}

	/// ---- reset() unit tests ----

	function test_reset_success_callbackRequested() public {
		// PREPARE
		_startGame();
		_deploy();
		uint64 shiftId = 1;
		vm.warp(block.timestamp + game.SHIFT_DURATION() + 1);
		uint256 entropyFee = game.getEntropyFee();
		uint256 ownerBalanceBefore = owner.balance;

		// ACT
		bytes32 randomNumber = "random-not-winning-jackpot";
		_callReset(randomNumber);

		// ASSERT: entropy requested, shift not yet resolved
		(,,,,,, bool resolved,,,,, uint64 seqNum,) = game.shifts(shiftId);
		assertEq(resolved, false);
		assertEq(seqNum, 1);
		// ASSERT: shift has not advanced
		assertEq(game.currentShiftId(), shiftId);
		// ASSERT: owner paid entropy fee
		assertEq(owner.balance, ownerBalanceBefore - entropyFee);
	}

	function test_reset_success_callbackResolved() public {
		// PREPARE
		_startGame();
		_deploy();
		uint64 shiftId = 1;
		(uint256 totalStaked, uint256 adminFee, uint256 jackpotInflow,
		 uint256 treasuryFee, uint256 buyback, uint256 ethPrizePool) = _shiftFees();
		vm.warp(block.timestamp + game.SHIFT_DURATION() + 1);
		uint256 entropyFee = game.getEntropyFee();
		uint256 ownerBalanceBefore = owner.balance;
		uint256 treasuryBalanceBefore = treasury.balance;

		// ACT
		bytes32 randomNumber = "random-not-winning-jackpot";
		_reset(randomNumber);

		// ASSERT: resolved shift state
		(,,,,, uint8 winningMine, bool resolved,
		 bool jackpotTriggered,,,,, uint256 minerCount) = game.shifts(shiftId);
		assertEq(resolved, true);
		assertEq(jackpotTriggered, false);
		assertEq(winningMine, uint8(uint256(randomNumber) % 25));
		assertEq(minerCount, 1);
		// ASSERT: game advanced to next shift
		assertEq(game.currentShiftId(), shiftId + 1);
		(, uint256 newStart, uint256 newEnd,,,) = game.getCurrentShiftInfo();
		assertGt(newEnd, newStart); // new shift has valid window
		assertEq(newEnd, newStart + game.SHIFT_DURATION());
		// ASSERT: fee distributions
		assertEq(owner.balance, ownerBalanceBefore + adminFee - entropyFee);
		assertEq(treasury.balance, treasuryBalanceBefore + treasuryFee);
		// ASSERT: jackpot seeded (not paid out)
		assertEq(game.jackpotPool(), jackpotInflow);
		// ASSERT: ETH prize pool recorded in resolved shift
		(,, uint256 storedTotal,, uint256 storedPrizePool,,,,,,,,) = game.shifts(shiftId);
		assertEq(storedTotal, totalStaked);
		assertEq(storedPrizePool, ethPrizePool);
		// ASSERT: game contract ETH reduced by fees
		assertEq(address(game).balance, totalStaked - adminFee - treasuryFee - buyback);
	}

	function test_reset_success_jackpotTriggered() public {
		// PREPARE
		_startGame();
		_deploy();
		uint64 shiftId        = 1;
		(uint256 totalStaked, uint256 adminFee, uint256 jackpotInflow,
		 uint256 treasuryFee,, uint256 ethPrizePool) = _shiftFees();
		uint256 jackpotPayout = jackpotInflow;
		uint256 toWinner      = jackpotPayout * 7000 / 10000;
		uint256 toReseed      = jackpotPayout * 2000 / 10000;
		uint256 toTreasury    = jackpotPayout - toWinner - toReseed;
		vm.warp(block.timestamp + game.SHIFT_DURATION() + 1);
		uint256 entropyFee    = game.getEntropyFee();
		uint256 ownerBefore   = owner.balance;
		uint256 treasuryBefore = treasury.balance;

		// ACT
		bytes32 jackpotNumber = bytes32(uint256(36));
		_reset(jackpotNumber);

		// ASSERT: jackpot triggered
		(,,,,, uint8 winningMine, bool resolved, bool jackpotTriggered,
		 uint256 storedJackpotPayout,,,,) = game.shifts(shiftId);
		assertEq(resolved, true);
		assertEq(jackpotTriggered, true);
		assertEq(winningMine, uint8(uint256(jackpotNumber) % 25));
		assertEq(storedJackpotPayout, toWinner);
		// ASSERT: jackpot pool reseeded (20%)
		assertEq(game.jackpotPool(), toReseed);
		// ASSERT: treasury received regular fee + jackpot treasury cut
		assertEq(treasury.balance, treasuryBefore + treasuryFee + toTreasury);
		// ASSERT: owner received admin fee minus entropy fee
		assertEq(owner.balance, ownerBefore + adminFee - entropyFee);
		// ASSERT: ETH prize pool stored correctly
		(,, uint256 storedTotal,, uint256 storedPrizePool,,,,,,,,) = game.shifts(shiftId);
		assertEq(storedTotal, totalStaked);
		assertEq(storedPrizePool, ethPrizePool);
	}

	/// ---- checkpoint() unit tests ----

	function test_checkpoint_success() public {
		// PREPARE
		_startGame();
		_deploy();
		uint64 shiftId        = 1;
		(,,,,, uint256 ethPrizePool) = _shiftFees();
		vm.warp(block.timestamp + game.SHIFT_DURATION() + 1);
		_reset("random-not-winning-jackpot");
		uint256 playerEthBefore = player.balance;

		// ACT
		vm.prank(player);
		game.checkpoint(shiftId);

		// ASSERT: rewards credited to mappings, not yet sent
		(bool checkpointed,) = game.miners(shiftId, player);
		assertEq(checkpointed, true);
		assertEq(game.unclaimedETH(player), ethPrizePool);
		assertEq(game.unclaimedGold(player), game.GOLD_PER_SHIFT());
		// ASSERT: no ETH transferred yet
		assertEq(player.balance, playerEthBefore);
	}

	/// ---- claimETH() unit tests ----

	function test_claimETH_success() public {
		// PREPARE
		_startGame();
		_deploy();
		uint64 shiftId        = 1;
		(,,,,, uint256 ethPrizePool) = _shiftFees();
		vm.warp(block.timestamp + game.SHIFT_DURATION() + 1);
		_reset("random-not-winning-jackpot");
		uint256 playerEthBefore = player.balance;

		// ACT
		vm.prank(player);
		game.claimETH();

		// ASSERT: ETH received
		assertEq(player.balance, playerEthBefore + ethPrizePool);
		assertEq(game.unclaimedETH(player), 0);
		// ASSERT: auto-checkpoint fired
		(bool checkpointed,) = game.miners(shiftId, player);
		assertEq(checkpointed, true);
	}

	function test_claimETH_jackpot_success() public {
		// PREPARE
		_startGame();
		_deploy();
		uint64 shiftId        = 1;
		(,, uint256 jackpotInflow,,, uint256 ethPrizePool) = _shiftFees();
		uint256 toWinner      = jackpotInflow * 7000 / 10000;
		vm.warp(block.timestamp + game.SHIFT_DURATION() + 1);
		bytes32 jackpotNumber = bytes32(uint256(36));
		_reset(jackpotNumber);
		uint256 playerEthBefore = player.balance;

		// ACT
		vm.prank(player);
		game.claimETH();

		// ASSERT: player received prize pool + jackpot winner share
		assertEq(player.balance, playerEthBefore + ethPrizePool + toWinner);
		assertEq(game.unclaimedETH(player), 0);
		// ASSERT: jackpotWinner resolved lazily to player
		(,,,,,,,,,, address jackpotWinner,,) = game.shifts(shiftId);
		assertEq(jackpotWinner, player);
	}

	/// ---- claimGOLD() unit tests ----

	function test_claimGOLD_immediate_success() public {
		// PREPARE
		_startGame();
		_deploy();
		vm.warp(block.timestamp + game.SHIFT_DURATION() + 1);
		_reset("random-not-winning-jackpot");
		uint256 goldReward  = game.GOLD_PER_SHIFT();
		uint256 smeltingFee = goldReward * game.SMELTING_FEE_BPS() / 10_000;

		// ACT
		vm.prank(player);
		game.claimGOLD();

		// ASSERT: received gold minus 10% smelting fee (fee burned, no other holders)
		assertEq(token.balanceOf(player), goldReward - smeltingFee);
		assertEq(game.unclaimedGold(player), 0);
	}

	function test_claimGOLD_afterSmeltingAccrual_success() public {
		// PREPARE
		_startGame();
		_deploy();
		_deployAs(player2);
		uint64 shiftId = 1;
		vm.warp(block.timestamp + game.SHIFT_DURATION() + 1);
		_reset("random-not-winning-jackpot");
		uint256 goldPerPlayer = game.GOLD_PER_SHIFT() / 2;
		uint256 smeltingFee   = goldPerPlayer * game.SMELTING_FEE_BPS() / 10_000;

		// Checkpoint player2 first so their unclaimed gold exists before player's fee is shed
		vm.prank(player2);
		game.checkpoint(shiftId);

		// ACT: player claims — pays smelting fee, which accrues to player2
		vm.prank(player);
		game.claimGOLD();

		// ASSERT: player2 has pending smelted gold before claiming
		assertEq(game.pendingSmeltedGold(player2), smeltingFee);

		// ACT: player2 claims — receives base gold + accrued smelting fee, pays own fee
		vm.prank(player2);
		game.claimGOLD();

		// ASSERT: player paid fee; player2's received fee == paid fee, nets out
		assertEq(token.balanceOf(player),  goldPerPlayer - smeltingFee);
		assertEq(token.balanceOf(player2), goldPerPlayer);
	}

	/// ---- helpers ----

	function _startGame() internal {
		vm.prank(owner);
		game.startGame();
	}

	function _deploy() internal returns (uint64 shiftId, uint256 stakePerMine, uint256 totalStaked) {
		shiftId      = game.currentShiftId();
		stakePerMine = game.MIN_STAKE_PER_MINE();
		totalStaked  = stakePerMine * game.MINE_COUNT();

		vm.expectEmit();
		emit IGoldRush.MinesClaimed(shiftId, player, stakePerMine, totalStaked);
		vm.prank(player);
		game.deploy{value: totalStaked}(_allMineIds());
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

	function _deployAs(address who) internal {
		uint256 totalStaked = game.MIN_STAKE_PER_MINE() * game.MINE_COUNT();
		vm.prank(who);
		game.deploy{value: totalStaked}(_allMineIds());
	}

	function _shiftFees() internal view returns (
		uint256 totalStaked,
		uint256 adminFee,
		uint256 jackpotInflow,
		uint256 treasuryFee,
		uint256 buyback,
		uint256 ethPrizePool
	) {
		totalStaked   = game.MIN_STAKE_PER_MINE() * game.MINE_COUNT();
		adminFee      = totalStaked * 200 / 10000;
		jackpotInflow = totalStaked * 200 / 10000;
		treasuryFee   = totalStaked * 100 / 10000;
		buyback       = totalStaked * 300 / 10000;
		ethPrizePool  = totalStaked - adminFee - jackpotInflow - treasuryFee - buyback;
	}

	function _allMineIds() internal pure returns (uint8[] memory) {
		uint8[] memory allMineIds = new uint8[](25);
		for (uint8 i; i < 25; i++) {
			allMineIds[i] = i;
		}
		return allMineIds;
	}
}
