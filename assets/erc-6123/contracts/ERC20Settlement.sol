// SPDX-License-Identifier: CC0-1.0
pragma solidity >=0.7.0;

import "./ISDC.sol";
import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {SignedMath} from "@openzeppelin/contracts/utils/math/SignedMath.sol";
import "@openzeppelin/contracts/utils/Strings.sol";
import "./IAsyncTransfer.sol";

/*------------------------------------------- DESCRIPTION ---------------------------------------------------------------------------------------
* @title Reference (example) Implementation for Settlement Token Interface
* @dev This token performs transfers on-chain.
* Token is tied to one SDC address and only that SDC can call transfers.
* The provider calls IAsyncTransferCallback.afterTransfer once per single or batch request.
*/
contract ERC20Settlement is ERC20, IAsyncTransfer{

    modifier onlySDC() {
        require(msg.sender == sdcAddress, "Only allowed to be called from SDC Address"); _;
    }

    address private immutable tokenManager;
    address public sdcAddress;

    constructor() ERC20("SDCToken", "SDCT") {
        tokenManager = msg.sender;
    }

    function setSDCAddress(address operator) external {
        require(msg.sender == tokenManager, "Only token manager");
        require(operator != address(0) && sdcAddress == address(0), "Invalid SDC registration");
        sdcAddress = operator;
    }

    function mint(address to, uint256 amount) public {
        require(msg.sender == tokenManager, "Only token manager");
        _mint(to, amount);
    }

    function transferAndCallback(address to, int256 value, uint256 transactionID, IAsyncTransferCallback callbackContract) external override {
        transferFromAndCallback(sdcAddress, to, value, transactionID, callbackContract);
    }

    function transferFromAndCallback(address from, address to, int256 value, uint256 transactionID, IAsyncTransferCallback callbackContract) public override onlySDC {
        emit TransferRequested(from, to, value, transactionID, callbackContract);
        (address payer, address payee, uint256 amount) = resolveTransfer(from, to, value);
        bool success = balanceOf(payer) >= amount;
        if (success) _transfer(payer, payee, amount);
        callbackContract.afterTransfer(success, transactionID, Strings.toString(transactionID));
    }

    function transferBatchAndCallback(address[] memory to, int256[] memory values, uint256 transactionID, IAsyncTransferCallback callbackContract) external override {
        address[] memory from = new address[](to.length);
        for (uint256 i = 0; i < to.length; i++) from[i] = sdcAddress;
        transferBatchFromAndCallback(from, to, values, transactionID, callbackContract);
    }

    function transferBatchFromAndCallback(address[] memory from, address[] memory to, int256[] memory values, uint256 transactionID, IAsyncTransferCallback callbackContract) public override onlySDC {
        require (from.length == to.length, "Array Length mismatch");
        require (to.length == values.length, "Array Length mismatch");
        require(values.length != 0, "Empty transfer batch");
        emit TransferBatchRequested(from, to, values, transactionID, callbackContract);

        // Resolve every leg before checking gross debits against opening balances.
        uint256[] memory amounts = new uint256[](values.length);
        for (uint256 i = 0; i < values.length; i++) {
            (from[i], to[i], amounts[i]) = resolveTransfer(from[i], to[i], values[i]);
        }
        for(uint256 i = 0; i < from.length; i++){
            uint256 available = balanceOf(from[i]);
            for (uint256 j = 0; j <= i; j++) {
                if (from[j] != from[i]) continue;
                if (amounts[j] > available) {
                    callbackContract.afterTransfer(false, transactionID, Strings.toString(transactionID));
                    return;
                }
                available -= amounts[j];
            }
        }
        for(uint256 i = 0; i < to.length; i++){
            _transfer(from[i], to[i], amounts[i]);
        }
        callbackContract.afterTransfer(true, transactionID, Strings.toString(transactionID));
    }

    function resolveTransfer(address from, address to, int256 value) private pure returns (address, address, uint256) {
        require(from != address(0) && to != address(0) && from != to, "Invalid transfer parties");
        return value < 0 ? (to, from, SignedMath.abs(value)) : (from, to, uint256(value));
    }
}
