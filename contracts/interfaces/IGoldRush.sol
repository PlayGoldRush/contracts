// SPDX-License-Identifier: UNLICENSED

pragma solidity 0.8.34;

import "./IGoldToken.sol";
import "./IWETH9.sol";
import {IEntropy}    from "@pythnetwork/entropy-sdk-solidity/IEntropy.sol";
import {ISwapRouter02} from "./ISwapRouter02.sol";

interface IGoldRush {

	struct Shift {
		uint256 startTime;
		uint256 endTime;
		uint256[25] stakedPerMine;
		uint256 totalStaked;
		uint256 winnersStaked;
		uint256 ethPrizePool;
		uint8   winningMineId;
		bool    resolved;
		bool    jackpotTriggered;
		uint256 jackpotPayout;
		bytes32 jackpotRandomSeed;
		address jackpotWinner;
		uint64  entropySequenceNumber;
		uint256 minerCount;
	}

	struct MinerPosition {
		uint256[25] stakePerMine;
		bool        checkpointed;
		bool        registered;
	}

	error InsufficientEntropyFee();
	error InvalidUserRandom();
	error GameNotStarted();
	error GameAlreadyStarted();
	error ShiftNotActive();
	error ShiftNotEnded();
	error ShiftAlreadyResolved();
	error EntropyAlreadyRequested();
	error NoMinesSelected();
	error InvalidMineId();
	error InsufficientStakePerMine();
	error NothingToClaim();
	error PoolAlreadySet();
	error ShiftFull();

	event GameStarted(uint64 indexed shiftId, uint256 startTime, uint256 endTime);
	event MinesClaimed(
		uint64  indexed shiftId,
		address indexed miner,
		uint256 stakePerMine,
		uint256 totalStaked
	);
	event EntropyRequested(uint64 indexed shiftId, uint64 sequenceNumber);
	event ShiftResolved(
		uint64 indexed shiftId,
		uint8  winningMineId,
		uint256 totalStaked,
		uint256 ethPrizePool,
		uint256 jackpotPayout,
		bool   jackpotTriggered
	);
	event MinerCheckpointed(uint64 indexed shiftId, address indexed miner, uint256 ethReward, uint256 goldReward);
	event JackpotWon(uint64 indexed shiftId, address indexed winner, uint256 ethAmount);
	event ETHClaimed(address indexed miner, uint256 amount);
	event GOLDClaimed(address indexed miner, uint256 grossAmount, uint256 fee, uint256 netAmount);
	event EmptyShiftSkipped(uint64 indexed shiftId);
	event VaultRegistrationChanged(address indexed vault, bool registered);

	function startGame() external;
	function setPool(address _pool) external;
	function deploy(uint8[] calldata mineIds) external payable;
	function reset(bytes32 userRandom) external payable;
	function claimETH() external;
	function claimGOLD() external;
	function checkpoint(uint64 shiftId) external;
	function setVaultRegistration(address vault, bool registered) external;

	function getShiftMineStakes(uint64 shiftId) external view returns (uint256[25] memory);
	function getCurrentShiftInfo() external view returns (
		uint64  shiftId,
		uint256 startTime,
		uint256 endTime,
		uint256 totalStaked,
		uint256 timeRemaining,
		bool    isActive
	);
	function getPendingRewards(address miner) external view returns (
		uint256 pendingETH,
		uint256 pendingGOLD,
		uint256 pendingSmeltedGOLD
	);
	function getEntropyFee() external view returns (uint256);
	function isShiftResolvable() external view returns (bool);
	function getShiftResult(uint64 shiftId) external view returns (
		uint8   winningMineId,
		uint256 totalStaked,
		uint256 ethPrizePool,
		uint256 winnersStaked,
		bool    jackpotTriggered,
		uint256 jackpotPayout,
		bool    resolved
	);

	function pythEntropy()  external view returns (IEntropy);
	function pythProvider() external view returns (address);
	function weth()         external view returns (IWETH9);
	function swapRouter()   external view returns (ISwapRouter02);

	function goldToken() external view returns (IGoldToken);
	function pool()      external view returns (address);
	function gameStarted() external view returns (bool);
	function currentShiftId() external view returns (uint64);
	function jackpotPool() external view returns (uint256);
	function treasury() external view returns (address);
	function unclaimedETH(address) external view returns (uint256);
	function lastPlayedShift(address) external view returns (uint64);
	function entropySequenceToShift(uint64) external view returns (uint64);
	function registeredVaults(address) external view returns (bool);
}
