// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {CheckBase} from "./CheckBase.sol";
import {VerifierEntry} from "../src/IVerifierRegistry.sol";
import {IProofAdapter} from "../src/IProofAdapter.sol";
import {Halo2EzklAdapterV4} from "../src/Halo2EzklAdapterV4.sol";
import {ProofStatus} from "../src/ProofCheck.sol";

/// The reference adapter's code with one precompile replaced by an address that has no code, which
/// is what a chain without that precompile looks like to a contract. `absent` 4 replaces none.
contract AdapterOnAChainWithout is Halo2EzklAdapterV4 {
    uint256 internal immutable absent;
    address internal immutable standIn;

    constructor(uint256 absent_, address standIn_) {
        absent = absent_;
        standIn = standIn_;
    }

    function _precompile(uint256 i) internal view override returns (address) {
        return i == absent ? standIn : super._precompile(i);
    }
}

/// The ERC's Adapter section: an adapter MUST revert if a precompile it depends on is absent from the
/// chain. The reference adapter probes MODEXP, ECADD, ECMUL and ECPAIRING; on a chain without one of
/// them, every check reads Unverifiable, whatever is presented.
contract MissingPrecompileTest is CheckBase {
    address internal noCode;

    function setUp() public override {
        super.setUp();
        noCode = makeAddr("an account without code");
        assertEq(noCode.code.length, 0);
    }

    function _register(AdapterOnAChainWithout a) internal returns (bytes32 id, VerifierEntry memory e) {
        e = _entry(address(a), SOLO, 1, OUTPUT_SIZE, soloGas, SOLO_VK_HASH);
        id = registry.register(e, address(a), SOLO);
    }

    function test_with_every_precompile_present_the_answers_are_those_of_the_reference_adapter() public {
        AdapterOnAChainWithout a = new AdapterOnAChainWithout(4, noCode);
        (bytes32 id, VerifierEntry memory e) = _register(a);
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes memory wrong = bytes.concat(o);
        _setWord(wrong, 9, _word(wrong, 9) + 1);
        _assertStatus(_check(id, e, address(a), SOLO, soloGas, c, o, p), ProofStatus.Valid);
        _assertStatus(_check(id, e, address(a), SOLO, soloGas, c, wrong, p), ProofStatus.Invalid);
        _assertStatus(_check(soloId, soloEntry, address(adapterV4), SOLO, soloGas, c, o, p), ProofStatus.Valid);
    }

    function test_a_missing_precompile_makes_every_check_unverifiable() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes memory wrong = bytes.concat(o);
        _setWord(wrong, 9, _word(wrong, 9) + 1);
        for (uint256 i = 0; i < 4; i++) {
            AdapterOnAChainWithout a = new AdapterOnAChainWithout(i, noCode);
            (bytes32 id, VerifierEntry memory e) = _register(a);
            _assertStatus(_check(id, e, address(a), SOLO, soloGas, c, o, p), ProofStatus.Unverifiable);
            _assertStatus(_check(id, e, address(a), SOLO, soloGas, c, wrong, p), ProofStatus.Unverifiable);
            _assertStatus(_check(id, e, address(a), SOLO, soloGas, c, o, hex"00"), ProofStatus.Unverifiable);
        }
    }

    function test_the_adapter_reverts_with_the_missing_precompile() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes memory call = abi.encodeCall(IProofAdapter.verify, (SOLO, SOLO_VK_HASH, OUTPUT_SIZE, c, o, p));
        for (uint256 i = 0; i < 4; i++) {
            AdapterOnAChainWithout a = new AdapterOnAChainWithout(i, noCode);
            (bool ok, bytes memory ret) = address(a).staticcall{gas: soloGas}(call);
            assertFalse(ok);
            assertEq(ret, abi.encodeWithSelector(Halo2EzklAdapterV4.PrecompileMissing.selector, noCode));
        }
    }
}
