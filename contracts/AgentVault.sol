// SPDX-License-Identifier: UNLICENSED

pragma solidity 0.8.34;

import {IAgentVault} from "./interfaces/IAgentVault.sol";
import {IGoldRush} from "./interfaces/IGoldRush.sol";
import {IGoldToken} from "./interfaces/IGoldToken.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Address} from "@openzeppelin/contracts/utils/Address.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title AgentVault
/// @notice A managed vault that lets depositors pool ETH and delegate GoldRush
///         play decisions to a keeper bot. Depositors receive shares proportional
///         to their contribution and earn ETH winnings plus GOLD rewards. A 2%
///         performance fee on profits is taken by the vault owner on withdrawal.
/// @dev The keeper calls `play()` each shift to stake vault funds across mines.
///      GOLD rewards are distributed via a reward-per-share accumulator pattern.
contract AgentVault is IAgentVault, Ownable, ReentrancyGuard {

	/// @notice Minimum ETH required per deposit.
	uint256 public constant MIN_DEPOSIT = 0.001 ether;
	/// @notice Performance fee in basis points, charged on ETH profit at withdrawal.
	uint256 public constant PERFORMANCE_FEE_BPS = 200; // 2%
	/// @notice Website with UI to the game.
	string public constant website = "https://playgoldrush.xyz/";

	/// @notice The GoldRush game contract this vault plays.
	IGoldRush  public immutable goldrush;
	/// @notice The GOLD token contract.
	IGoldToken public immutable goldToken;
	/// @notice Human-readable vault name.
	string     public name;
	/// @notice Address authorized to call `play()` on behalf of the vault.
	address    public keeper;

	uint256 public totalShares;
	mapping(address => uint256) public sharesOf;
	mapping(address => uint256) public deposited;

	// GOLD reward accounting (reward-per-share pattern)
	uint256 public accGoldPerShare; // scaled by 1e18
	mapping(address => uint256) public goldDebt;

	modifier onlyKeeper() {
		if (msg.sender != keeper) revert NotKeeper();
		_;
	}

	constructor(address _goldrush, address _keeper, address _owner, string memory _name) Ownable(_owner) {
		goldrush  = IGoldRush(_goldrush);
		goldToken = IGoldRush(_goldrush).goldToken();
		keeper    = _keeper;
		name      = _name;
	}

	/// @notice Deposits ETH into the vault in exchange for shares.
	/// @dev Settles any pending GOLD for the caller before minting new shares.
	function deposit() external payable nonReentrant {
		if (msg.value == 0) revert ZeroDeposit();
		if (msg.value < MIN_DEPOSIT) revert DepositTooSmall();

		// Settle pending GOLD before changing shares
		if (sharesOf[msg.sender] > 0) {
			_transferPendingGold(msg.sender);
		}

		uint256 preBalance = address(this).balance - msg.value;
		uint256 sharesToMint;

		if (totalShares == 0 || preBalance == 0) {
			totalShares  = 0;
			sharesToMint = msg.value;
		} else {
			sharesToMint = msg.value * totalShares / preBalance;
		}

		sharesOf[msg.sender]  += sharesToMint;
		totalShares           += sharesToMint;
		deposited[msg.sender] += msg.value;

		goldDebt[msg.sender] = sharesOf[msg.sender] * accGoldPerShare / 1e18;

		emit Deposit(msg.sender, msg.value, sharesToMint);
	}

	/// @notice Burns shares and returns the proportional ETH minus any performance fee on profit.
	/// @param shareAmount Number of shares to redeem.
	function withdraw(uint256 shareAmount) external nonReentrant {
		if (shareAmount == 0) revert ZeroShares();
		if (sharesOf[msg.sender] < shareAmount) revert InsufficientShares();

		// Settle pending GOLD before changing shares
		_transferPendingGold(msg.sender);

		uint256 ethAmount = shareAmount * address(this).balance / totalShares;

		uint256 proportionalCost = shareAmount * deposited[msg.sender] / sharesOf[msg.sender];
		deposited[msg.sender] -= proportionalCost;

		uint256 fee;
		if (ethAmount > proportionalCost) {
			fee = (ethAmount - proportionalCost) * PERFORMANCE_FEE_BPS / 10_000;
		}

		sharesOf[msg.sender] -= shareAmount;
		totalShares          -= shareAmount;

		goldDebt[msg.sender] = sharesOf[msg.sender] * accGoldPerShare / 1e18;

		if (fee > 0) Address.sendValue(payable(owner()), fee);
		Address.sendValue(payable(msg.sender), ethAmount - fee);

		emit Withdraw(msg.sender, ethAmount - fee, shareAmount);
	}

	/// @notice Stakes vault ETH into the current GoldRush shift. Keeper-only.
	/// @dev Claims any pending ETH/GOLD from prior shifts before deploying.
	/// @param mineIds Array of mine IDs (0–24) to stake on.
	/// @param stakeAmount Total ETH to stake (split equally across selected mines).
	function play(uint8[] calldata mineIds, uint256 stakeAmount) external onlyKeeper nonReentrant {
		if (stakeAmount > address(this).balance) revert StakeExceedsBalance();
		try goldrush.claimETH() {} catch {}
		_harvestGold();
		if (stakeAmount > address(this).balance) revert StakeExceedsBalance();
		goldrush.deploy{value: stakeAmount}(mineIds);
	}

	/// @notice Claims pending ETH and GOLD rewards from GoldRush into the vault.
	function harvest() external nonReentrant {
		try goldrush.claimETH() {} catch {}
		_harvestGold();
	}

	/// @notice Withdraws the caller's accumulated GOLD rewards (minus 2% performance fee).
	function claimGold() external nonReentrant {
		uint256 pending = pendingGold(msg.sender);
		if (pending == 0) revert NothingToClaim();

		uint256 fee = pending * PERFORMANCE_FEE_BPS / 10_000;
		goldDebt[msg.sender] = sharesOf[msg.sender] * accGoldPerShare / 1e18;

		if (fee > 0) goldToken.transfer(owner(), fee);
		goldToken.transfer(msg.sender, pending - fee);

		emit GoldClaimed(msg.sender, pending, fee);
	}

	/// @notice Returns the GOLD rewards available to claim for a given depositor.
	/// @param user Address to query.
	function pendingGold(address user) public view returns (uint256) {
		if (sharesOf[user] == 0) return 0;
		return sharesOf[user] * accGoldPerShare / 1e18 - goldDebt[user];
	}

	/// @notice Updates the keeper address. Owner-only.
	/// @param _keeper New keeper address.
	function setKeeper(address _keeper) external onlyOwner {
		keeper = _keeper;
		emit KeeperUpdated(_keeper);
	}

	/// @notice Returns the current ETH value of one share (scaled by 1e18).
	function sharePrice() external view returns (uint256) {
		if (totalShares == 0) return 1e18;
		return address(this).balance * 1e18 / totalShares;
	}

	/// @notice Converts a share amount to its current ETH value.
	/// @param shareAmount Number of shares.
	function convertToETH(uint256 shareAmount) external view returns (uint256) {
		if (totalShares == 0) return shareAmount;
		return shareAmount * address(this).balance / totalShares;
	}

	/// @notice Converts an ETH amount to the equivalent number of shares.
	/// @param ethAmount Amount of ETH.
	function convertToShares(uint256 ethAmount) external view returns (uint256) {
		if (totalShares == 0) return ethAmount;
		uint256 balance = address(this).balance;
		if (balance == 0) return ethAmount;
		return ethAmount * totalShares / balance;
	}

	function _harvestGold() internal {
		uint256 before = goldToken.balanceOf(address(this));
		try goldrush.claimGOLD() {} catch {}
		uint256 received = goldToken.balanceOf(address(this)) - before;
		if (received > 0 && totalShares > 0) {
			accGoldPerShare += received * 1e18 / totalShares;
		}
	}

	function _transferPendingGold(address user) internal {
		uint256 pending = pendingGold(user);
		if (pending > 0) {
			uint256 fee = pending * PERFORMANCE_FEE_BPS / 10_000;
			if (fee > 0) goldToken.transfer(owner(), fee);
			goldToken.transfer(user, pending - fee);
			emit GoldClaimed(user, pending, fee);
		}
	}

	receive() external payable {}
}
