// SPDX-License-Identifier: UNLICENSED

pragma solidity 0.8.34;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "./interfaces/IGoldToken.sol";

/// @title GoldToken
/// @notice The GOLD ERC-20 token for the GoldRush mining game. Minted at deploy,
///         burned via buyback-and-burn and smelting mechanics to create deflation.
contract GoldToken is IGoldToken, ERC20 {

	/// @notice Website with UI to the game.
	string public constant website = "https://playgoldrush.xyz/";

	/// @param amount Total initial supply minted to the deployer.
	constructor(uint256 amount) ERC20("Gold", "GOLD") {
		_mint(msg.sender, amount);
	}

	/// @notice Burns tokens from the caller's balance.
	/// @param amount Number of tokens to burn.
	function burn(uint256 amount) external {
		_burn(msg.sender, amount);
	}
}
