// SPDX-License-Identifier: UNLICENSED

pragma solidity 0.8.34;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IGoldToken is IERC20 {
	function burn(uint256 amount) external;
}
