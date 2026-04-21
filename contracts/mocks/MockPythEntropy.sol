// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.34;

interface IEntropyConsumerCallback {
	function _entropyCallback(uint64 sequence, address provider, bytes32 randomNumber) external;
}

contract MockPythEntropy {
	uint64 private _seq;

	struct Request {
		address consumer;
		bytes32 userRandom;
	}
	mapping(uint64 => Request) public requests;

	function getFee(address) external pure returns (uint256) { return 0.000005 ether; }

	function requestWithCallback(address, bytes32 userRandom) external payable returns (uint64) {
		_seq++;
		requests[_seq] = Request(msg.sender, userRandom);
		return _seq;
	}

	function fulfillRequest(uint64 seq) external {
		Request memory req = requests[seq];
		require(req.consumer != address(0), "no request");
		bytes32 random = keccak256(abi.encodePacked(req.userRandom, block.timestamp, seq));
		delete requests[seq];
		IEntropyConsumerCallback(req.consumer)._entropyCallback(seq, address(this), random);
	}
}
