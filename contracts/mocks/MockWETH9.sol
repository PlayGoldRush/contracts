// SPDX-License-Identifier: UNLICENSED

pragma solidity 0.8.34;

contract MockWETH9 {
	function deposit() external payable {}
	function approve(address, uint256) external pure returns (bool) { return true; }
}
