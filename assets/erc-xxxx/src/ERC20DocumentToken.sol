// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "openzeppelin-contracts/contracts/token/ERC20/ERC20.sol";
import {ERCXXXX} from "./erc-xxxx/ERCXXXX.sol";

/// @title ERC20DocumentToken
/// @notice ERC-20 reference implementation with attached ERC-XXXX module.
contract ERC20DocumentToken is ERC20, ERCXXXX {
    /**
     * @notice Deploys the token and assigns ownership of the document module.
     * @param name_ ERC-20 token name.
     * @param symbol_ ERC-20 token symbol.
     * @param initialOwner Account allowed to mint and to manage documents.
     */
    constructor(string memory name_, string memory symbol_, address initialOwner)
        ERC20(name_, symbol_)
        ERCXXXX(initialOwner)
    {}

    /**
     * @notice Mints new tokens to an account.
     * @dev Restricted to the owner. Provided so the example token is usable; not part of ERC-XXXX.
     * @param to Recipient of the minted tokens.
     * @param amount Quantity of tokens to mint.
     */
    function mint(address to, uint256 amount) external onlyOwner {
        _mint(to, amount);
    }
}
