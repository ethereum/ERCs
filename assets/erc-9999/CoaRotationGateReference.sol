// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {ICoaRotationGate} from "./ICoaRotationGate.sol";

interface IERC165 {
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
}

interface IERC1271 {
    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4);
}

/// @notice The two policy checks that a gate calls on its fixed verifier.
interface ICoaPolicyVerifier {
    error InvalidDomainCount();
    error InvalidPolicy();
    error InvalidEncoding();

    function checkSmallPolicy(
        uint8 domainCount,
        bytes calldata oldPolicy,
        bytes calldata newPolicy,
        uint8 minBlocking
    ) external pure returns (bool accepted, uint8 reasonCode, uint16 witnessMask);

    function checkSmallPolicyExact(
        uint8 domainCount,
        bytes calldata oldPolicy,
        bytes calldata newPolicy,
        uint8 minBlocking
    ) external pure returns (bool accepted, uint8 reasonCode, uint16 witnessMask);
}

/// @title Reference policy verifier
/// @notice Compares two policies over every coalition of at most 12 control domains.
/// @dev Bit `c` of a truth table tells whether coalition mask `c` wins. A table
/// has 2^n bits, stored in at most 16 words, so one bitwise operation evaluates
/// 256 coalitions. All loops are bounded by the policy size and resource limits.
/// Unaudited reference code.
contract CoaPolicyVerifierReference is ICoaPolicyVerifier {
    // `a` and `b` hold the domain, the two node references, or `k` and `m`.
    // `weights` packs one byte per domain: the seats it holds in a threshold node.
    struct Node {
        uint256 op;
        uint256 a;
        uint256 b;
        uint256 weights;
        uint256 value;
    }

    struct Reader {
        uint256 at;
        uint256 seat;
        uint256 referenced;
        uint256 thresholdSum;
        uint256 work;
    }

    uint8 public constant SAFETY = 1;
    uint8 public constant BLOCKING = 2;
    uint8 public constant LOSS = 3;
    uint256 public constant MAX_NODES = 32;
    uint256 public constant MAX_THRESHOLD_SUM = 255;
    uint256 public constant MAX_WORK = 1536;

    uint256 private constant MAX_DOMAINS = 12;
    uint256 private constant MAX_POLICY_BYTES = 449;
    uint256 private constant HEADER_BYTES = 97;
    // Selector, four argument words, two length words and two padded policies.
    uint256 private constant MAX_CHECK_CALL_BYTES = 4 + 6 * 32 + 2 * ((MAX_POLICY_BYTES + 31) / 32 * 32);

    uint256 private constant OP_SEAT = 0;
    uint256 private constant OP_AND = 1;
    uint256 private constant OP_OR = 2;
    uint256 private constant OP_THRESHOLD = 3;

    /// @inheritdoc ICoaPolicyVerifier
    function checkSmallPolicy(
        uint8 domainCount,
        bytes calldata oldPolicy,
        bytes calldata newPolicy,
        uint8 minBlocking
    ) external pure returns (bool, uint8, uint16) {
        _checkCall(domainCount, oldPolicy, newPolicy, minBlocking);
        return _check(domainCount, oldPolicy, newPolicy, minBlocking, false);
    }

    /// @inheritdoc ICoaPolicyVerifier
    function checkSmallPolicyExact(
        uint8 domainCount,
        bytes calldata oldPolicy,
        bytes calldata newPolicy,
        uint8 minBlocking
    ) external pure returns (bool, uint8, uint16) {
        _checkCall(domainCount, oldPolicy, newPolicy, minBlocking);
        return _check(domainCount, oldPolicy, newPolicy, minBlocking, true);
    }

    /// @dev The order of these checks is normative.
    function _checkCall(uint8 domainCount, bytes calldata oldPolicy, bytes calldata newPolicy, uint8 minBlocking)
        private
        pure
    {
        if (oldPolicy.length > MAX_POLICY_BYTES || newPolicy.length > MAX_POLICY_BYTES) revert InvalidPolicy();
        if (
            msg.data.length > MAX_CHECK_CALL_BYTES
                || keccak256(msg.data)
                    != keccak256(abi.encodeWithSelector(msg.sig, domainCount, oldPolicy, newPolicy, minBlocking))
        ) revert InvalidEncoding();
        if (domainCount == 0 || domainCount > MAX_DOMAINS) revert InvalidDomainCount();
    }

    function _check(
        uint8 domainCount,
        bytes calldata oldPolicy,
        bytes calldata newPolicy,
        uint8 minBlocking,
        bool exact
    ) private pure returns (bool, uint8, uint16) {
        uint256[] memory incumbent = _load(oldPolicy, domainCount);
        uint256[] memory proposal = _load(newPolicy, domainCount);
        return _compare(incumbent, proposal, domainCount, minBlocking, exact);
    }

    /// @dev Reports the first violated rule in the order SAFETY, LOSS, BLOCKING.
    function _compare(
        uint256[] memory incumbent,
        uint256[] memory proposal,
        uint256 domains,
        uint256 floor,
        bool exact
    ) private pure returns (bool, uint8, uint16) {
        (bool found, uint256 witness) = _firstWitness(_minus(proposal, incumbent), 0);
        if (found) return (false, SAFETY, uint16(witness));

        if (exact) {
            (found, witness) = _firstWitness(_minus(incumbent, proposal), 0);
            if (found) return (false, LOSS, uint16(witness));
        }

        if (floor != 0) {
            // A failure set blocks when its survivors lose. The empty coalition
            // always loses, so a smallest blocking set always exists.
            (, witness) = _firstWitness(_losing(proposal, domains), (1 << domains) - 1);
            if (_size(witness) < floor) return (false, BLOCKING, uint16(witness));
        }
        return (true, 0, 0);
    }

    // Policy decoding

    /// @dev Validates one policy and returns its truth table.
    function _load(bytes calldata policy, uint256 domains) private pure returns (uint256[] memory) {
        return _table(_decode(policy, domains), domains);
    }

    function _decode(bytes calldata policy, uint256 domains) private pure returns (Node[] memory) {
        if (policy.length < HEADER_BYTES) revert InvalidPolicy();
        uint256 programStart = HEADER_BYTES + uint8(policy[96]);
        if (programStart == HEADER_BYTES || policy.length <= programStart) revert InvalidPolicy();

        bytes calldata seats = policy[HEADER_BYTES:programStart];
        bytes calldata program = policy[programStart:];
        _checkRoots(policy, seats, program);
        for (uint256 i; i < seats.length; ++i) {
            if (uint8(seats[i]) >= domains) revert InvalidPolicy();
        }
        return _parse(seats, program);
    }

    function _checkRoots(bytes calldata policy, bytes calldata seats, bytes calldata program) private pure {
        bytes32 rosterRoot = bytes32(policy[64:96]);
        if (rosterRoot == bytes32(0)) revert InvalidPolicy();
        if (bytes32(policy[32:64]) != keccak256(abi.encode(seats))) revert InvalidPolicy();
        if (bytes32(policy[0:32]) != keccak256(abi.encode(rosterRoot, seats.length, seats, program))) {
            revert InvalidPolicy();
        }
    }

    function _parse(bytes calldata seats, bytes calldata program) private pure returns (Node[] memory nodes) {
        uint256 count = uint8(program[0]);
        if (count == 0 || count > MAX_NODES) revert InvalidPolicy();

        nodes = new Node[](count);
        Reader memory reader;
        reader.at = 1;
        for (uint256 i; i < count; ++i) {
            Node memory node = nodes[i];
            node.op = _next(program, reader);
            if (node.op == OP_SEAT) {
                if (reader.seat == seats.length) revert InvalidPolicy();
                node.a = uint8(seats[reader.seat++]);
            } else if (node.op == OP_AND || node.op == OP_OR) {
                node.a = _next(program, reader);
                node.b = _next(program, reader);
                if (node.a >= i || node.b >= i) revert InvalidPolicy();
                reader.referenced |= (1 << node.a) | (1 << node.b);
            } else if (node.op == OP_THRESHOLD) {
                node.a = _next(program, reader);
                node.b = _next(program, reader);
                _assignSeats(node, reader, seats);
            } else {
                revert InvalidPolicy();
            }
        }

        if (reader.at != program.length || reader.seat != seats.length) revert InvalidPolicy();
        // Every node except the last must be referenced. References only point back.
        if (reader.referenced != (1 << (count - 1)) - 1) revert InvalidPolicy();
        if (reader.thresholdSum > MAX_THRESHOLD_SUM || reader.work > MAX_WORK) revert InvalidPolicy();
    }

    function _next(bytes calldata program, Reader memory reader) private pure returns (uint256) {
        if (reader.at >= program.length) revert InvalidPolicy();
        return uint8(program[reader.at++]);
    }

    /// @dev Gives a threshold node its next `m` seats and accounts for its cost.
    function _assignSeats(Node memory node, Reader memory reader, bytes calldata seats) private pure {
        uint256 end = reader.seat + node.b;
        if (node.a == 0 || node.a > node.b || end > seats.length) revert InvalidPolicy();

        uint256 weights;
        uint256 distinct;
        while (reader.seat < end) {
            uint256 shift = 8 * uint256(uint8(seats[reader.seat++]));
            if (((weights >> shift) & 0xff) == 0) ++distinct;
            // At most 255 seats exist, so a byte lane cannot overflow.
            weights += 1 << shift;
        }
        node.weights = weights;
        reader.thresholdSum += node.a;
        reader.work += node.a * distinct;
    }

    // Truth tables

    function _table(Node[] memory nodes, uint256 domains) private pure returns (uint256[] memory table) {
        table = new uint256[](domains > 8 ? 1 << (domains - 8) : 1);
        uint256[] memory votes = new uint256[](MAX_THRESHOLD_SUM + 1);
        uint256 used = _usedBits(domains);
        for (uint256 i; i < table.length; ++i) {
            table[i] = _evaluate(nodes, votes, domains, i) & used;
        }
    }

    /// @dev Evaluates the program for coalitions `256 * word` to `256 * word + 255`.
    function _evaluate(Node[] memory nodes, uint256[] memory votes, uint256 domains, uint256 word)
        private
        pure
        returns (uint256)
    {
        for (uint256 i; i < nodes.length; ++i) {
            Node memory node = nodes[i];
            if (node.op == OP_SEAT) {
                node.value = _coalitionsWith(node.a, word);
            } else if (node.op == OP_AND) {
                node.value = nodes[node.a].value & nodes[node.b].value;
            } else if (node.op == OP_OR) {
                node.value = nodes[node.a].value | nodes[node.b].value;
            } else {
                node.value = _threshold(node, votes, domains, word);
            }
        }
        return nodes[nodes.length - 1].value;
    }

    /// @dev `votes[j]` is the set of coalitions with at least `j` votes so far.
    /// Adding a domain of weight `w` updates it to
    /// `votes[j] | (votes[max(j - w, 0)] & coalitionsWith(domain))`.
    function _threshold(Node memory node, uint256[] memory votes, uint256 domains, uint256 word)
        private
        pure
        returns (uint256)
    {
        uint256 k = node.a;
        votes[0] = type(uint256).max;
        for (uint256 i = 1; i <= k; ++i) {
            votes[i] = 0;
        }
        for (uint256 domain; domain < domains; ++domain) {
            uint256 weight = (node.weights >> (8 * domain)) & 0xff;
            uint256 members = _coalitionsWith(domain, word);
            if (weight == 0 || members == 0) continue;
            // k <= 255 and votes has 256 entries. Descending order reads each
            // lower entry before this domain has changed it.
            assembly ("memory-safe") {
                let first := add(votes, 0x20)
                for { let j := k } j { j := sub(j, 1) } {
                    let entry := add(first, shl(5, j))
                    let prior := add(first, shl(5, mul(gt(j, weight), sub(j, weight))))
                    mstore(entry, or(mload(entry), and(mload(prior), members)))
                }
            }
        }
        return votes[k];
    }

    /// @dev Coalitions in the given word that include `domain`. The quotient has
    /// alternating runs of 2^domain ones and zeros, starting with ones at bit 0.
    /// Those are the coalitions without the domain, hence the complement.
    function _coalitionsWith(uint256 domain, uint256 word) private pure returns (uint256) {
        if (domain >= 8) return ((word >> (domain - 8)) & 1) == 0 ? 0 : type(uint256).max;
        return ~(type(uint256).max / ((1 << (1 << domain)) + 1));
    }

    function _usedBits(uint256 domains) private pure returns (uint256) {
        return domains < 8 ? (1 << (1 << domains)) - 1 : type(uint256).max;
    }

    function _minus(uint256[] memory left, uint256[] memory right) private pure returns (uint256[] memory result) {
        result = new uint256[](left.length);
        for (uint256 i; i < left.length; ++i) {
            result[i] = left[i] & ~right[i];
        }
    }

    function _losing(uint256[] memory table, uint256 domains) private pure returns (uint256[] memory result) {
        result = new uint256[](table.length);
        uint256 used = _usedBits(domains);
        for (uint256 i; i < table.length; ++i) {
            result[i] = ~table[i] & used;
        }
    }

    // Witnesses

    /// @dev Maps each coalition in `table` to `coalition ^ flip` and returns the
    /// smallest result, with ties broken by ascending domain list.
    function _firstWitness(uint256[] memory table, uint256 flip) private pure returns (bool found, uint256 best) {
        uint256 bestSize;
        unchecked {
            for (uint256 word; word < table.length; ++word) {
                uint256 bits = table[word];
                for (uint256 i; bits != 0; ++i) {
                    if ((bits & 1) != 0) {
                        uint256 candidate = ((word << 8) | i) ^ flip;
                        uint256 size = _size(candidate);
                        if (!found || size < bestSize || (size == bestSize && _listedBefore(candidate, best))) {
                            found = true;
                            best = candidate;
                            bestSize = size;
                        }
                    }
                    bits >>= 1;
                }
            }
        }
    }

    /// @dev For distinct sets of equal size, the ascending list that sorts first
    /// belongs to the set holding the lowest domain on which they differ.
    function _listedBefore(uint256 left, uint256 right) private pure returns (bool) {
        unchecked {
            uint256 difference = left ^ right;
            return (left & difference & (~difference + 1)) != 0;
        }
    }

    function _size(uint256 mask) private pure returns (uint256 size) {
        unchecked {
            for (; mask != 0; mask &= mask - 1) {
                ++size;
            }
        }
    }
}

/// @title Reference migration gate
/// @notice Installs a policy only after the account authorizes it and the
/// verifier finds no violation of the selected conservation rule.
/// @dev The gate compares declared assignments. The account must authenticate the
/// roster and custody evidence and enforce the installed configuration.
/// Unaudited reference code.
contract CoaRotationGateReference is ICoaRotationGate, IERC165 {
    uint8 private constant MODE_SAFETY = 1;
    uint8 private constant MODE_EXACT = 2;

    uint8 private constant REASON_SAFETY = 1;
    uint8 private constant REASON_BLOCKING = 2;
    uint8 private constant REASON_LOSS = 3;
    uint8 private constant REASON_UNKNOWN = 255;

    bytes32 private constant MIGRATION_TAG = keccak256("CoA.Static.Migration.v2");

    address public immutable override account;
    address public immutable override verifier;
    bytes32 public immutable override domainUniverseRoot;
    uint8 public immutable override domainCount;
    uint8 public immutable override minBlocking;
    uint8 public immutable override conservationMode;

    bytes32 public override activePolicyHash;
    bytes32 public override controlDomainsRoot;
    uint64 public override epoch;

    constructor(
        address account_,
        address verifier_,
        bytes32 domainUniverseRoot_,
        uint8 domainCount_,
        uint8 minBlocking_,
        uint8 conservationMode_,
        bytes memory initialPolicy
    ) {
        if (domainUniverseRoot_ == bytes32(0)) revert InvalidEncoding();
        if (conservationMode_ != MODE_SAFETY && conservationMode_ != MODE_EXACT) revert InvalidEncoding();
        if (account_.code.length == 0) revert Unauthorized();
        bytes32 codeHead;
        assembly ("memory-safe") {
            extcodecopy(account_, 0, 0, 1)
            codeHead := mload(0)
        }
        if (bytes1(codeHead) == 0xef) revert Unauthorized();

        account = account_;
        verifier = verifier_;
        domainUniverseRoot = domainUniverseRoot_;
        domainCount = domainCount_;
        minBlocking = minBlocking_;
        conservationMode = conservationMode_;

        // Comparing the policy with itself validates it and enforces the floor.
        _requireConserved(initialPolicy, initialPolicy);
        activePolicyHash = keccak256(initialPolicy);
        (, controlDomainsRoot) = abi.decode(initialPolicy, (bytes32, bytes32));
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure override returns (bool) {
        return interfaceId == type(ICoaRotationGate).interfaceId || interfaceId == type(IERC165).interfaceId;
    }

    /// @inheritdoc ICoaRotationGate
    function migrate(bytes calldata oldPolicy, bytes calldata newPolicy, bytes calldata authWitness)
        external
        override
    {
        if (keccak256(msg.data) != keccak256(abi.encodeCall(this.migrate, (oldPolicy, newPolicy, authWitness)))) {
            revert InvalidEncoding();
        }
        if (keccak256(oldPolicy) != activePolicyHash) revert IncumbentMismatch();

        bytes32 proposedHash = _requireAuthorized(newPolicy, authWitness);
        _requireConserved(oldPolicy, newPolicy);
        _install(proposedHash, bytes32(newPolicy[32:64]), bytes32(newPolicy[0:32]));
    }

    /// @inheritdoc ICoaRotationGate
    function migrationDigest(bytes32 proposedHash, uint64 validUntil) public view override returns (bytes32) {
        // Every field is one static word, so joining the two encodings gives the
        // same bytes as a single 13-field abi.encode.
        return keccak256(
            bytes.concat(
                abi.encode(
                    MIGRATION_TAG, block.chainid, address(this), account, verifier, epoch, activePolicyHash
                ),
                abi.encode(controlDomainsRoot, domainUniverseRoot, domainCount, minBlocking, proposedHash, validUntil)
            )
        );
    }

    function _requireAuthorized(bytes calldata newPolicy, bytes calldata authWitness)
        private
        view
        returns (bytes32 proposedHash)
    {
        if (authWitness.length < 8) revert Unauthorized();
        uint64 validUntil = uint64(bytes8(authWitness[:8]));
        if (block.timestamp > validUntil) revert Expired();

        proposedHash = keccak256(newPolicy);
        bytes32 digest = migrationDigest(proposedHash, validUntil);
        bytes memory data = abi.encodeCall(IERC1271.isValidSignature, (digest, authWitness[8:]));
        address target = account;
        bytes32 magic = IERC1271.isValidSignature.selector;
        bool authorized;
        assembly ("memory-safe") {
            let success := staticcall(gas(), target, add(data, 32), mload(data), 0, 32)
            if iszero(success) {
                let ptr := mload(0x40)
                returndatacopy(ptr, 0, returndatasize())
                revert(ptr, returndatasize())
            }
            authorized := and(eq(returndatasize(), 32), eq(mload(0), magic))
        }
        if (!authorized) revert Unauthorized();
    }

    /// @dev Verifier reverts propagate unchanged. Only a clean acceptance passes,
    /// and any verdict undefined for the mode becomes UNKNOWN.
    function _requireConserved(bytes memory oldPolicy, bytes memory newPolicy) private view {
        bool accepted;
        uint8 reason;
        uint16 witness;
        if (conservationMode == MODE_SAFETY) {
            (accepted, reason, witness) =
                ICoaPolicyVerifier(verifier).checkSmallPolicy(domainCount, oldPolicy, newPolicy, minBlocking);
        } else {
            (accepted, reason, witness) =
                ICoaPolicyVerifier(verifier).checkSmallPolicyExact(domainCount, oldPolicy, newPolicy, minBlocking);
        }
        if (accepted && reason == 0 && witness == 0) return;

        bool defined = reason == REASON_SAFETY || reason == REASON_BLOCKING
            || (reason == REASON_LOSS && conservationMode == MODE_EXACT);
        if (accepted || !defined) revert AuthorityConcentrationDetected(REASON_UNKNOWN, 0);
        revert AuthorityConcentrationDetected(reason, witness);
    }

    function _install(bytes32 proposedHash, bytes32 controlRoot, bytes32 executionRoot) private {
        bytes32 oldHash = activePolicyHash;
        // Checked arithmetic reverts instead of wrapping.
        uint64 newEpoch = epoch + 1;
        activePolicyHash = proposedHash;
        controlDomainsRoot = controlRoot;
        epoch = newEpoch;
        emit Migrated(newEpoch, oldHash, proposedHash, controlRoot, executionRoot);
    }
}
