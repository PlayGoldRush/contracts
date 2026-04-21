// SPDX-License-Identifier: UNLICENSED

pragma solidity 0.8.34;

interface IWETH9 {
	function deposit() external payable;
	function approve(address spender, uint256 amount) external returns (bool);
}
