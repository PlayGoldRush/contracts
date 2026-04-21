// SPDX-License-Identifier: UNLICENSED

pragma solidity 0.8.34;

import {IGoldRush} from "./IGoldRush.sol";
import {IGoldToken} from "./IGoldToken.sol";

interface IAgentVault {

	error NotKeeper();
	error DepositTooSmall();
	error InsufficientShares();
	error ZeroShares();
	error ZeroDeposit();
	error StakeExceedsBalance();
	error NothingToClaim();

	event Deposit(address indexed user, uint256 ethAmount, uint256 sharesMinted);
	event Withdraw(address indexed user, uint256 ethAmount, uint256 sharesBurned);
	event KeeperUpdated(address newKeeper);
	event GoldClaimed(address indexed user, uint256 amount, uint256 fee);

	function deposit() external payable;
	function withdraw(uint256 shareAmount) external;
	function play(uint8[] calldata mineIds, uint256 stakeAmount) external;
	function harvest() external;
	function claimGold() external;
	function setKeeper(address _keeper) external;

	function goldrush() external view returns (IGoldRush);
	function goldToken() external view returns (IGoldToken);
	function name() external view returns (string memory);
	function keeper() external view returns (address);
	function sharesOf(address user) external view returns (uint256);
	function totalShares() external view returns (uint256);
	function deposited(address user) external view returns (uint256);
	function sharePrice() external view returns (uint256);
	function convertToETH(uint256 shareAmount) external view returns (uint256);
	function convertToShares(uint256 ethAmount) external view returns (uint256);
	function pendingGold(address user) external view returns (uint256);
	function accGoldPerShare() external view returns (uint256);
}
