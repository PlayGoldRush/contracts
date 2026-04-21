// SPDX-License-Identifier: UNLICENSED

pragma solidity 0.8.34;

import {ISwapRouter02} from "../interfaces/ISwapRouter02.sol";

contract MockSwapRouter {
	function exactInputSingle(ISwapRouter02.ExactInputSingleParams calldata)
		external pure returns (uint256) { return 0; }
}
