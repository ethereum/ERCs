// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PermissionedERC20} from "../contracts/PermissionedERC20.sol";
import {TransferOracle} from "../contracts/TransferOracle.sol";
import {ITransferOracle} from "../contracts/interfaces/ITransferOracle.sol";
import {RiscZeroVerifier} from "../contracts/verifier/RiscZeroVerifier.sol";

contract TransferAmountsTest {
    uint256 private constant SCALE = 10 ** 15;
    address private constant RECIPIENT = address(0x1234);
    bytes32 private constant USD = sha256("USD");

    function testOracleRejectsZeroAmount() external {
        RiscZeroVerifier verifier = new RiscZeroVerifier();
        TransferOracle oracle = new TransferOracle(address(verifier), address(this), address(this), SCALE, USD);

        _assertRevert(
            address(oracle),
            abi.encodeCall(oracle.canTransfer, (address(this), address(this), RECIPIENT, 0)),
            TransferOracle.TransferOracle__ZeroAmount.selector
        );
    }

    function testTransferAmounts() external {
        RiscZeroVerifier verifier = new RiscZeroVerifier();
        // The token is the third contract this test deploys.
        address tokenAddress = address(uint160(uint256(keccak256(abi.encodePacked(hex"d694", address(this), hex"03")))));
        TransferOracle oracle = new TransferOracle(address(verifier), tokenAddress, address(this), SCALE, USD);
        PermissionedERC20 token = new PermissionedERC20("USD", "USD", address(oracle), address(this));
        assert(address(token) == tokenAddress);
        token.mint(address(this), 4 ether);
        token.approve(address(this), 1);

        _assertRevert(address(token), abi.encodeCall(token.transfer, (RECIPIENT, 0)), PermissionedERC20.PermissionedERC20__ZeroAmount.selector);
        _assertRevert(address(token), abi.encodeCall(token.transferFrom, (address(this), RECIPIENT, 0)), PermissionedERC20.PermissionedERC20__ZeroAmount.selector);

        bytes32 proof = bytes32(uint256(1));
        bytes32 proofId = keccak256(abi.encodePacked(proof, proof, proof));
        ITransferOracle.TransferApproval memory approval =
            ITransferOracle.TransferApproval(address(this), RECIPIENT, 0, 2 ether, 0, proofId);
        bytes memory proofBytes = abi.encode(proof);
        bytes memory inputs = abi.encode(proof, proof, proof, uint256(0), uint256(2000), USD, uint64(0));
        _assertRevert(address(oracle), abi.encodeCall(oracle.approveTransfer, (approval, proofBytes, inputs)), TransferOracle.TransferOracle__InvalidApprovalData.selector);

        approval.minAmt = 1.5 ether;
        inputs = abi.encode(proof, proof, proof, uint256(1500), uint256(2000), sha256("EUR"), uint64(0));
        _assertRevert(address(oracle), abi.encodeCall(oracle.approveTransfer, (approval, proofBytes, inputs)), TransferOracle.TransferOracle__InvalidPublicInputs.selector);

        inputs = abi.encode(proof, proof, proof, uint256(1500), uint256(2000), USD, uint64(0));
        approval.maxAmt += 1;
        _assertRevert(
            address(oracle),
            abi.encodeCall(oracle.approveTransfer, (approval, proofBytes, inputs)),
            TransferOracle.TransferOracle__InvalidPublicInputs.selector
        );
        approval.maxAmt -= 1;
        oracle.approveTransfer(approval, proofBytes, inputs);
        _assertRevert(address(token), abi.encodeCall(token.transfer, (RECIPIENT, 1.5 ether - 1)), TransferOracle.TransferOracle__NoApprovalFound.selector);
        _assertRevert(address(token), abi.encodeCall(token.transfer, (RECIPIENT, 2 ether + 1)), TransferOracle.TransferOracle__NoApprovalFound.selector);
        assert(token.transfer(RECIPIENT, 1.5 ether));

        proof = bytes32(uint256(2));
        approval.proofId = keccak256(abi.encodePacked(proof, proof, proof));
        inputs = abi.encode(proof, proof, proof, uint256(1500), uint256(2000), USD, uint64(0));
        oracle.approveTransfer(approval, abi.encode(proof), inputs);
        assert(token.transfer(RECIPIENT, 2 ether));
        assert(token.balanceOf(RECIPIENT) == 3.5 ether);
    }

    function _assertRevert(address target, bytes memory data, bytes4 selector) private {
        (bool success, bytes memory result) = target.call(data);
        assert(!success && bytes4(result) == selector);
    }
}
