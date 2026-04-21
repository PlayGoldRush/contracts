// SPDX-License-Identifier: UNLICENSED

pragma solidity 0.8.34;

contract MockUniswapV3Pool {
	uint24 public fee;
	address public token0;
	address public token1;
	uint160 public sqrtPriceX96;

	constructor(uint24 _fee, address _token0, address _token1, uint160 _sqrtPriceX96) {
		fee = _fee;
		token0 = _token0;
		token1 = _token1;
		sqrtPriceX96 = _sqrtPriceX96;
	}

	function slot0()
		external
		view
		returns (
			uint160,
			int24 tick,
			uint16 observationIndex,
			uint16 observationCardinality,
			uint16 observationCardinalityNext,
			uint8 feeProtocol,
			bool unlocked
		)
	{
		return (sqrtPriceX96, 0, 0, 0, 0, 0, true);
	}
}
