// SPDX-License-Identifier: UNLICENSED

pragma solidity 0.8.34;

contract MockChainlinkPriceFeed {
	uint8 public decimals;
	int256 public price;

	constructor(uint8 _decimals, int256 _price) {
		decimals = _decimals;
		price = _price;
	}

	function latestRoundData()
		external
		view
		returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
	{
		return (1, price, block.timestamp, block.timestamp, 1);
	}
}
