// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/// @dev The parts of the Chainlink VRF v2.5 wrapper this contract calls (names and shapes as in Chainlink's public documentation; see the notes on what was and was not checked).
interface IVRFV2PlusWrapper {
    function requestRandomWordsInNative(uint32 callbackGasLimit, uint16 requestConfirmations, uint32 numWords, bytes calldata extraArgs) external payable returns (uint256 requestId);
    function calculateRequestPriceNative(uint32 callbackGasLimit, uint32 numWords) external view returns (uint256);
}

interface IFulfillRandomness { function fulfillRandomness(uint256 requestId, uint256 word) external; }

/// @title ChainlinkVrfSource: lets a `JuryArbiter` draw its panel from a Chainlink VRF v2.5 wrapper, paying in the chain's native token.
/// @notice No owner and no admin. It is bound at construction to ONE wrapper and ONE jury address and can serve only that jury.
///         What this contract does and does not do:
///         - It requests one random word per call from the wrapper and hands the word to the jury when the wrapper delivers it.
///         - It does NOT verify the VRF proof itself. The proof is checked by Chainlink's coordinator before the wrapper calls back; this contract trusts a call from the wrapper address and nothing else.
///           So the randomness is as verifiable as Chainlink's VRF is, and no more.
///         - Fees: it pays the wrapper's native price from its own balance. Anyone can send native token to it. If the balance is too low the request fails, the jury treats the draw as unanswered,
///           and after `randomTimeout` the jury's WEAKER block-hash fallback opens. Funding it is a cost the deployer or the users carry; nothing here refunds the sender of the funds.
///         - There is no way to take native token back out: send only what you are willing to spend on requests. A single request can never cost more than `maxPrice`. A word whose request was replaced by a later one is ignored by the jury.
///         - The callback gas limit is fixed at construction (at least 1 000 000). The jury's `fulfillRandomness` costs about 380 000 gas for 5 seats in the mock test, and more for the 7 seats of an appeal; re-measure on the target chain.
contract ChainlinkVrfSource {
    IVRFV2PlusWrapper public immutable wrapper;
    address public immutable jury;
    uint32 public immutable callbackGasLimit;
    uint16 public immutable confirmations;
    uint256 public immutable maxPrice;          // the most one request may cost, in native token; a request that would cost more reverts (and the jury waits for its fallback)

    // the tag Chainlink uses for the extra-args struct (VRFV2PlusClient.EXTRA_ARGS_V1_TAG = bytes4(keccak256("VRF ExtraArgsV1")))
    bytes4 private constant EXTRA_ARGS_V1_TAG = bytes4(keccak256("VRF ExtraArgsV1"));

    error OnlyJury(); error OnlyWrapper(); error Underfunded(uint256 need, uint256 have); error BadConfig(); error PriceTooHigh(uint256 price, uint256 max);
    event Requested(uint256 indexed requestId, uint256 salt, uint256 paid);
    event Fulfilled(uint256 indexed requestId);
    event Ignored(uint256 indexed requestId);

    constructor(IVRFV2PlusWrapper wrapper_, address jury_, uint32 callbackGasLimit_, uint16 confirmations_, uint256 maxPrice_) {
        if (address(wrapper_).code.length == 0 || jury_ == address(0) || callbackGasLimit_ < 1_000_000 || confirmations_ < 3 || confirmations_ > 200 || maxPrice_ == 0) revert BadConfig();
        wrapper = wrapper_; jury = jury_; callbackGasLimit = callbackGasLimit_; confirmations = confirmations_; maxPrice = maxPrice_;
    }

    receive() external payable {}

    /// @notice Price of one request in native token right now (reads the wrapper; moves with gas price).
    function price() public view returns (uint256) { return wrapper.calculateRequestPriceNative(callbackGasLimit, 1); }

    /// @notice Called by the jury. The salt is not sent to Chainlink; it is only logged.
    function requestRandomness(uint256 salt) external returns (uint256 requestId) {
        if (msg.sender != jury) revert OnlyJury();
        uint256 p = price();
        if (p > maxPrice) revert PriceTooHigh(p, maxPrice);
        if (address(this).balance < p) revert Underfunded(p, address(this).balance);
        bytes memory extra = abi.encodeWithSelector(EXTRA_ARGS_V1_TAG, bool(true));   // nativePayment = true
        requestId = wrapper.requestRandomWordsInNative{value: p}(callbackGasLimit, confirmations, 1, extra);
        emit Requested(requestId, salt, p);
    }

    /// @notice The wrapper's callback. Only the wrapper may call it. A failure to reach the jury must not make the wrapper's callback revert.
    function rawFulfillRandomWords(uint256 requestId, uint256[] calldata randomWords) external {
        if (msg.sender != address(wrapper)) revert OnlyWrapper();
        if (randomWords.length == 0) return;
        try IFulfillRandomness(jury).fulfillRandomness(requestId, randomWords[0]) { emit Fulfilled(requestId); } catch { emit Ignored(requestId); }   // Fulfilled means the jury took the call; Ignored means it reverted
    }
}
