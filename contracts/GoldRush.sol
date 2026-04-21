// SPDX-License-Identifier: UNLICENSED

pragma solidity 0.8.34;

import {IGoldRush} from "./interfaces/IGoldRush.sol";
import {IGoldToken} from "./interfaces/IGoldToken.sol";
import {IWETH9} from "./interfaces/IWETH9.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Address} from "@openzeppelin/contracts/utils/Address.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IEntropy} from "@pythnetwork/entropy-sdk-solidity/IEntropy.sol";
import {IEntropyConsumer} from "@pythnetwork/entropy-sdk-solidity/IEntropyConsumer.sol";
import {ISwapRouter02} from "./interfaces/ISwapRouter02.sol";
import {IUniswapV3Pool} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Pool.sol";

/// @title GoldRush
/// @notice A shift-based mining game where players stake ETH across any of 25 mines and
///         compete for ETH and GOLD rewards each round. Every five minutes a verifiably
///         random winning mine is drawn; players staked on that mine split the ETH prize
///         pool and the shift's GOLD emission proportionally. A portion of each pot seeds
///         a growing jackpot with a 5% chance of paying out each shift. Earned GOLD sits 
///         unclaimed until withdrawn, compounding additional tokens from the smelting fees
///         of miners who claim before you do.
/// @dev Randomness is sourced from Pyth Entropy. Anyone may advance a completed shift by
///      calling `reset` and covering the entropy fee. ETH and GOLD rewards accumulate
///      on-chain and are claimed separately.
contract GoldRush is IGoldRush, Ownable, ReentrancyGuard, IEntropyConsumer {

	/// @notice Duration of a single shift.
	uint256 public constant SHIFT_DURATION = 5 minutes;
	/// @notice Number of mines available to stake on each shift.
	uint256 public constant MINE_COUNT = 25;
	/// @notice Minimum ETH a player must stake per selected mine.
	uint256 public constant MIN_STAKE_PER_MINE  = 0.0001 ether;
	/// @notice Total GOLD minted per resolved shift and split among winners.
	uint256 public constant GOLD_PER_SHIFT = 1e18;
	/// @notice Jackpot triggers when the entropy-derived roll is divisible by this value.
	uint256 public constant JACKPOT_TRIGGER_MODULO = 20;
	/// @notice Maximum ETH spent on the GOLD buyback per shift.
	uint256 public constant MAX_BUYBACK_PER_SHIFT = 0.002 ether;
	/// @notice Maximum miners that can register per shift.
	/// @dev    Prevents O(n) gas DoS in the jackpot winner selection loop.
	uint256 public constant MAX_MINERS_PER_SHIFT = 10_000;
	/// @notice Smelting fee in basis points (10%).
	uint256 public constant SMELTING_FEE_BPS = 1000;
	/// @notice Website with UI to the game
	string public constant website = "https://playgoldrush.xyz/";

	IEntropy    public immutable pythEntropy;
	address     public immutable pythProvider;
	IWETH9      public immutable weth;
	ISwapRouter02 public immutable swapRouter;

	IGoldToken public immutable goldToken;
	address    public immutable treasury;
	address    public pool;
	bool       public gameStarted;
	uint64     public currentShiftId;

	mapping(uint64 => Shift)                             public shifts;
	mapping(uint64 => mapping(address => MinerPosition)) public miners;
	mapping(uint64 => mapping(uint256 => address))       internal shiftMinerByIndex;
	mapping(uint64 => uint64)                            public entropySequenceToShift;

	uint256 public jackpotPool;
	mapping(address => uint256) public unclaimedETH;
	mapping(address => uint64)  public lastPlayedShift;

	uint256 public totalUnclaimedGold;
	uint256 public accSmeltingPerUnclaimed;
	mapping(address => uint256) public unclaimedGold;
	mapping(address => uint256) public smeltingDebt;
	mapping(address => uint256) public smeltedGoldBalance;
	mapping(address => bool)    public registeredVaults;

	constructor(
		IGoldToken  _goldToken,
		address     _treasury,
		IEntropy    _pythEntropy,
		address     _pythProvider,
		IWETH9      _weth,
		ISwapRouter02 _swapRouter
	) Ownable(msg.sender) {
		goldToken    = _goldToken;
		treasury     = _treasury;
		pythEntropy  = _pythEntropy;
		pythProvider = _pythProvider;
		weth         = _weth;
		swapRouter   = _swapRouter;
	}

	/// @notice Stakes ETH across a chosen set of mines for the current shift.
	/// @dev The submitted ETH is divided equally across all selected mines; any dust
	///      from integer division is returned to the caller immediately. A player may
	///      stake on any number of mines from 1 to MINE_COUNT — covering more mines
	///      lowers the per-mine stake but ensures the player is present on whichever
	///      mine the random draw lands on. Multiple calls per shift are allowed; stakes
	///      accumulate. Automatically checkpoints the caller's previous shift before staking.
	/// @param mineIds Array of mine IDs (0–24) to deploy on; no duplicates permitted within a call.
	function deploy(uint8[] calldata mineIds) external payable nonReentrant {
		if (!gameStarted) revert GameNotStarted();
		_autoCheckpointPrevious(msg.sender);

		Shift storage shift = shifts[currentShiftId];
		if (block.timestamp >= shift.endTime) revert ShiftNotActive();
		if (mineIds.length == 0)              revert NoMinesSelected();

		uint256 numMines     = mineIds.length;
		uint256 stakePerMine = msg.value / numMines;
		uint256 dust         = msg.value - (stakePerMine * numMines);
		if (stakePerMine < MIN_STAKE_PER_MINE) revert InsufficientStakePerMine();

		MinerPosition storage pos = miners[currentShiftId][msg.sender];

		if (!pos.registered) {
			if (shift.minerCount >= MAX_MINERS_PER_SHIFT) revert ShiftFull();
			shiftMinerByIndex[currentShiftId][shift.minerCount] = msg.sender;
			unchecked { shift.minerCount++; }
			pos.registered = true;
		}

		for (uint256 i; i < numMines; ) {
			uint8 mineId = mineIds[i];
			if (mineId >= MINE_COUNT) revert InvalidMineId();
			shift.stakedPerMine[mineId] += stakePerMine;
			pos.stakePerMine[mineId]    += stakePerMine;
			unchecked { ++i; }
		}

		uint256 totalActualStake = msg.value - dust;
		shift.totalStaked          += totalActualStake;
		lastPlayedShift[msg.sender] = currentShiftId;

		if (dust > 0) Address.sendValue(payable(msg.sender), dust);
		emit MinesClaimed(currentShiftId, msg.sender, stakePerMine, totalActualStake);
	}

	/// @notice Withdraws all ETH rewards accumulated by the caller across past shifts.
	/// @dev Automatically checkpoints the caller's most recent unresolved shift before
	///      withdrawing, so winnings are always up to date.
	function claimETH() external nonReentrant {
		_autoCheckpointPrevious(msg.sender);
		uint256 amount = unclaimedETH[msg.sender];
		if (amount == 0) revert NothingToClaim();
		unclaimedETH[msg.sender] = 0;
		Address.sendValue(payable(msg.sender), amount);
		emit ETHClaimed(msg.sender, amount);
	}

	/// @notice Claims the caller's accumulated GOLD tokens.
	/// @dev A 10% smelting fee is applied to the mined GOLD portion on claim. That fee
	///      is redistributed proportionally to all other miners who still hold unclaimed
	///      GOLD at the time of this call. A player who delays claiming first accumulates
	///      smelting fees shed by earlier claimants, then pays their own fee when they
	///      eventually withdraw. Automatically checkpoints the previous shift first.
	function claimGOLD() external nonReentrant {
		_autoCheckpointPrevious(msg.sender);
		_updateSmelting(msg.sender);
		uint256 mined   = unclaimedGold[msg.sender];
		uint256 smelted = smeltedGoldBalance[msg.sender];
		uint256 gross   = mined + smelted;
		if (gross == 0) revert NothingToClaim();

		uint256 fee;
		if (mined > 0 && totalUnclaimedGold > 0) {
			fee = mined * SMELTING_FEE_BPS / 10_000;
			uint256 remaining = totalUnclaimedGold - mined;
			if (remaining > 0) accSmeltingPerUnclaimed += (fee * 1e18) / remaining;
			else               goldToken.burn(fee);
		}

		uint256 net = gross - fee;
		totalUnclaimedGold            -= mined;
		unclaimedGold[msg.sender]      = 0;
		smeltedGoldBalance[msg.sender] = 0;
		smeltingDebt[msg.sender]       = accSmeltingPerUnclaimed;

		goldToken.transfer(msg.sender, net);
		emit GOLDClaimed(msg.sender, gross, fee, net);
	}

	/// @notice Settles a specific completed shift for the caller, crediting ETH and GOLD rewards.
	/// @dev Safe to call at any time after the shift resolves. Unclaimed GOLD credited
	///      here continues to earn smelting yield from other miners' future claims until
	///      the player calls `claimGOLD`.
	/// @param shiftId The shift to checkpoint.
	function checkpoint(uint64 shiftId) external nonReentrant {
		_checkpointMiner(shiftId, msg.sender);
	}

	/// @notice Advances a completed, unresolved shift by requesting verifiable randomness
	///         from Pyth Entropy, which triggers shift resolution via callback.
	/// @dev Anyone may call this; the caller must supply at least the current Pyth entropy
	///      fee via `msg.value` — any excess is refunded. A non-zero `userRandom` value
	///      must be provided to contribute to the entropy mix. Empty shifts (no stakes)
	///      are skipped immediately without requesting entropy.
	/// @param userRandom Caller-supplied entropy contribution; must not be zero.
	function reset(bytes32 userRandom) external payable nonReentrant {
		if (!gameStarted) revert GameNotStarted();

		Shift storage shift = shifts[currentShiftId];
		if (block.timestamp < shift.endTime)  revert ShiftNotEnded();
		if (shift.resolved)                   revert ShiftAlreadyResolved();
		if (shift.entropySequenceNumber != 0) revert EntropyAlreadyRequested();

		if (shift.totalStaked == 0) {
			shift.resolved = true;
			emit EmptyShiftSkipped(currentShiftId);
			_startNextShift();
			if (msg.value > 0) Address.sendValue(payable(msg.sender), msg.value);
			return;
		}

		if (userRandom == bytes32(0)) revert InvalidUserRandom();

		uint256 fee = pythEntropy.getFee(pythProvider);
		if (msg.value < fee) revert InsufficientEntropyFee();

		uint64 sequenceNumber = pythEntropy.requestWithCallback{value: fee}(pythProvider, userRandom);
		shift.entropySequenceNumber = sequenceNumber;
		entropySequenceToShift[sequenceNumber] = currentShiftId;

		emit EntropyRequested(currentShiftId, sequenceNumber);

		uint256 excess = msg.value - fee;
		if (excess > 0) Address.sendValue(payable(msg.sender), excess);
	}

	/// @notice Initialises the first shift and opens the game to players.
	/// @dev Owner-only. Can only be called once.
	function startGame() external onlyOwner {
		if (gameStarted) revert GameAlreadyStarted();
		gameStarted    = true;
		currentShiftId = 1;
		_initShift(1);
	}

	/// @notice Sets the Uniswap V3 pool used for the GOLD buyback-and-burn. Can only be set once.
	/// @dev Owner-only. A portion of each winning shift's pot is used to market-buy GOLD
	///      through this pool and burn it, creating deflationary pressure on the token supply.
	/// @param _pool Address of the Uniswap V3 WETH/GOLD pool.
	function setPool(address _pool) external onlyOwner {
		if (pool != address(0)) revert PoolAlreadySet();
		pool = _pool;
	}

	function setVaultRegistration(address vault, bool registered) external onlyOwner {
		registeredVaults[vault] = registered;
		emit VaultRegistrationChanged(vault, registered);
	}

	/// @notice Returns the ETH staked on each of the 25 mines for a given shift.
	/// @param shiftId The shift to query.
	function getShiftMineStakes(uint64 shiftId) external view returns (uint256[25] memory) {
		return shifts[shiftId].stakedPerMine;
	}

	/// @notice Returns a summary of the current shift's state.
	/// @return shiftId      The current shift number.
	/// @return startTime    Unix timestamp when the current shift began.
	/// @return endTime      Unix timestamp when the current shift ends.
	/// @return totalStaked  Total ETH staked across all mines in this shift.
	/// @return timeRemaining Seconds remaining until the shift ends (0 if already ended).
	/// @return isActive     True if the shift is ongoing and accepting stakes.
	function getCurrentShiftInfo() external view returns (
		uint64  shiftId,
		uint256 startTime,
		uint256 endTime,
		uint256 totalStaked,
		uint256 timeRemaining,
		bool    isActive
	) {
		Shift storage s = shifts[currentShiftId];
		uint256 remaining = block.timestamp >= s.endTime ? 0 : s.endTime - block.timestamp;
		return (currentShiftId, s.startTime, s.endTime, s.totalStaked, remaining,
			gameStarted && block.timestamp < s.endTime && !s.resolved);
	}

	/// @notice Returns the pending reward balances for a given miner.
	/// @dev `pendingSmeltedGOLD` grows continuously as other miners claim their GOLD,
	///      independently of any on-chain action by the queried miner.
	/// @param miner          The address to query.
	/// @return pendingETH          ETH winnings ready to withdraw.
	/// @return pendingGOLD         Mined GOLD not yet claimed (subject to smelting fee on withdrawal).
	/// @return pendingSmeltedGOLD  Additional GOLD earned from others' smelting fees, claimable fee-free.
	function getPendingRewards(address miner) external view returns (
		uint256 pendingETH,
		uint256 pendingGOLD,
		uint256 pendingSmeltedGOLD
	) {
		pendingETH         = unclaimedETH[miner];
		pendingGOLD        = unclaimedGold[miner];
		pendingSmeltedGOLD = pendingSmeltedGold(miner);
	}

	/// @notice Returns the current Pyth entropy fee required to call `reset`.
	function getEntropyFee() external view returns (uint256) {
		return pythEntropy.getFee(pythProvider);
	}

	/// @notice Whether the current shift has ended and can be advanced by calling `reset`.
	/// @return True when the shift timer has expired, it hasn't been resolved yet,
	///         and no entropy request is already in flight.
	function isShiftResolvable() external view returns (bool) {
		Shift storage s = shifts[currentShiftId];
		return gameStarted
			&& block.timestamp >= s.endTime
			&& !s.resolved
			&& s.entropySequenceNumber == 0;
	}

	/// @notice Returns the outcome of a resolved shift.
	/// @param shiftId The shift to query.
	/// @return winningMineId  The mine that won (0–24).
	/// @return totalStaked    Total ETH staked across all mines.
	/// @return ethPrizePool   ETH distributed to winners.
	/// @return winnersStaked  ETH staked on the winning mine.
	/// @return jackpotTriggered Whether the jackpot fired this shift.
	/// @return jackpotPayout  ETH paid out from the jackpot (0 if not triggered).
	/// @return resolved       Whether the shift has been resolved.
	function getShiftResult(uint64 shiftId) external view returns (
		uint8   winningMineId,
		uint256 totalStaked,
		uint256 ethPrizePool,
		uint256 winnersStaked,
		bool    jackpotTriggered,
		uint256 jackpotPayout,
		bool    resolved
	) {
		Shift storage s = shifts[shiftId];
		return (
			s.winningMineId,
			s.totalStaked,
			s.ethPrizePool,
			s.winnersStaked,
			s.jackpotTriggered,
			s.jackpotPayout,
			s.resolved
		);
	}

	function pendingSmeltedGold(address miner) public view returns (uint256) {
		uint256 accDelta = accSmeltingPerUnclaimed - smeltingDebt[miner];
		return smeltedGoldBalance[miner] + (unclaimedGold[miner] * accDelta) / 1e18;
	}

	function getEntropy() internal view override returns (address) { return address(pythEntropy); }

	function entropyCallback(uint64 sequenceNumber, address, bytes32 randomNumber) internal override nonReentrant {
		uint64 shiftId = entropySequenceToShift[sequenceNumber];
		if (shiftId == 0) return;
		Shift storage shift = shifts[shiftId];
		if (shift.resolved) return;
		_resolveShift(shiftId, shift, randomNumber);
	}

	function _initShift(uint64 shiftId) internal {
		Shift storage shift = shifts[shiftId];
		shift.startTime = block.timestamp;
		shift.endTime   = block.timestamp + SHIFT_DURATION;
		emit GameStarted(shiftId, shift.startTime, shift.endTime);
	}

	function _startNextShift() internal {
		unchecked { currentShiftId++; }
		_initShift(currentShiftId);
	}

	function _resolveShift(uint64 shiftId, Shift storage shift, bytes32 randomNumber) internal {
		uint8   winningMineId = uint8(uint256(randomNumber) % MINE_COUNT);
		uint256 winnersStaked = shift.stakedPerMine[winningMineId];

		shift.winningMineId = winningMineId;
		shift.winnersStaked = winnersStaked;
		shift.resolved      = true;

		if (winnersStaked == 0) {
			jackpotPool += shift.totalStaked;
			emit ShiftResolved(shiftId, winningMineId, shift.totalStaked, 0, 0, false);
			_startNextShift();
			return;
		}

		uint256 totalStaked   = shift.totalStaked;
		// 2% admin, 3% buyback, 2% jackpot, 1% treasury, 92% prize pool
		uint256 adminFee      = totalStaked * 200 / 10000;
		uint256 buybackFee    = totalStaked * 300 / 10000;
		uint256 jackpotInflow = totalStaked * 200 / 10000;
		uint256 treasuryFee   = totalStaked * 100 / 10000;
		uint256 ethPrizePool  = totalStaked - adminFee - buybackFee - jackpotInflow - treasuryFee;
		shift.ethPrizePool = ethPrizePool;

		jackpotPool += jackpotInflow;
		uint256 jackpotPayout;

		uint256 jackpotRoll = uint256(keccak256(abi.encode(randomNumber, "jackpot")));
		if (jackpotPool != 0 && jackpotRoll % JACKPOT_TRIGGER_MODULO == 0) {
			jackpotPayout = jackpotPool;
			// 70% winner, 20% reseed, 10% treasury
			uint256 toWinner   = jackpotPayout * 7000 / 10000;
			uint256 toReseed   = jackpotPayout * 2000 / 10000;
			uint256 toTreasury = jackpotPayout - toWinner - toReseed;
			shift.jackpotTriggered  = true;
			shift.jackpotPayout     = toWinner;
			shift.jackpotRandomSeed = keccak256(abi.encode(randomNumber, "winner"));
			jackpotPool = toReseed;
			Address.sendValue(payable(treasury), toTreasury);
		}

		Address.sendValue(payable(owner()), adminFee);
		Address.sendValue(payable(treasury), treasuryFee);

		uint256 cappedBuyback = buybackFee > MAX_BUYBACK_PER_SHIFT ? MAX_BUYBACK_PER_SHIFT : buybackFee;
		uint256 buybackExcess = buybackFee - cappedBuyback;
		if (buybackExcess > 0) Address.sendValue(payable(owner()), buybackExcess);
		_buyback(cappedBuyback);

		emit ShiftResolved(shiftId, winningMineId, totalStaked, ethPrizePool, jackpotPayout, shift.jackpotTriggered);
		_startNextShift();
	}

	function _autoCheckpointPrevious(address miner) internal {
		uint64 last = lastPlayedShift[miner];
		if (last == 0 || last >= currentShiftId) return;
		_checkpointMiner(last, miner);
	}

	function _checkpointMiner(uint64 shiftId, address miner) internal {
		Shift storage shift = shifts[shiftId];
		MinerPosition storage pos = miners[shiftId][miner];
		if (pos.checkpointed || !shift.resolved) return;

		pos.checkpointed = true;
		uint8   winningMineId      = shift.winningMineId;
		uint256 minerStakeOnWinner = pos.stakePerMine[winningMineId];

		if (minerStakeOnWinner == 0) {
			emit MinerCheckpointed(shiftId, miner, 0, 0);
			return;
		}
		uint256 winnersStaked      = shift.winnersStaked;
		uint256 ethReward          = (shift.ethPrizePool * minerStakeOnWinner) / winnersStaked;

		if (shift.jackpotTriggered) {
			address winner = _resolveJackpotWinner(shiftId, shift);
			if (winner == miner) {
				uint256 jackpotShare = shift.jackpotPayout;
				ethReward += jackpotShare;
				emit JackpotWon(shiftId, miner, jackpotShare);
			}
		}

		uint256 goldReward = (GOLD_PER_SHIFT * minerStakeOnWinner) / winnersStaked;
		if (ethReward  > 0) unclaimedETH[miner] += ethReward;
		if (goldReward > 0) {
			_updateSmelting(miner);
			unclaimedGold[miner]   += goldReward;
			totalUnclaimedGold     += goldReward;
			smeltingDebt[miner]     = accSmeltingPerUnclaimed;
		}

		emit MinerCheckpointed(shiftId, miner, ethReward, goldReward);
	}

	function _resolveJackpotWinner(uint64 shiftId, Shift storage shift) internal returns (address) {
		if (shift.jackpotWinner != address(0)) return shift.jackpotWinner;
		uint256 sample = uint256(shift.jackpotRandomSeed) % shift.winnersStaked;
		uint256 cumulative;
		address fallbackWinner;
		for (uint256 i; i < shift.minerCount; ) {
			address addr = shiftMinerByIndex[shiftId][i];
			uint256 stake = miners[shiftId][addr].stakePerMine[shift.winningMineId];
			if (stake > 0) {
				if (fallbackWinner == address(0)) fallbackWinner = addr;
				unchecked {
					if (sample < cumulative + stake) { shift.jackpotWinner = addr; return addr; }
					cumulative += stake;
				}
			}
			unchecked { ++i; }
		}
		shift.jackpotWinner = fallbackWinner;
		return fallbackWinner;
	}

	function _updateSmelting(address miner) internal {
		uint256 pending = unclaimedGold[miner];
		if (pending == 0) return;
		uint256 delta = accSmeltingPerUnclaimed - smeltingDebt[miner];
		if (delta == 0) return;
		smeltedGoldBalance[miner] += (pending * delta) / 1e18;
		smeltingDebt[miner]        = accSmeltingPerUnclaimed;
	}

	function _buyback(uint256 amount) internal {
		if (pool == address(0) || amount == 0) return;
		weth.deposit{value: amount}();
		weth.approve(address(swapRouter), amount);
		uint24 poolFee = IUniswapV3Pool(pool).fee();

		uint256 bought = swapRouter.exactInputSingle(
			ISwapRouter02.ExactInputSingleParams({
				tokenIn:           address(weth),
				tokenOut:          address(goldToken),
				fee:               poolFee,
				recipient:         address(this),
				amountIn:          amount,
				amountOutMinimum:  0,
				sqrtPriceLimitX96: 0
			})
		);
		uint256 toDistribute = bought / 10;
		uint256 toBurn       = bought - toDistribute;
		goldToken.burn(toBurn);
		if (toDistribute > 0) {
			if (totalUnclaimedGold > 0)
				accSmeltingPerUnclaimed += (toDistribute * 1e18) / totalUnclaimedGold;
			else
				goldToken.burn(toDistribute);
		}
	}

}
