// SPDX-License-Identifier: CC0-1.0
pragma solidity >=0.8.0;

import "./SDCSingleTrade.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/utils/Strings.sol";
import "./ERC20Settlement.sol";


/**
 * @title Reference Implementation of ERC6123 - Smart Derivative Contract
 * @notice This reference implementation is based on a finite state machine with predefined trade and process states (see enums below)
 * Some comments on the implementation:
 * - trade and process states are used in modifiers to check which function is able to be called at which state
 * - trade data are stored in the contract
 * - trade data matching is done in incept and confirm routine (comparing the hash of the provided data)
 * - ERC-20 token is used for three participants: counterparty1 and counterparty2 and sdc
 * - when prefunding is done sdc contract will hold agreed amounts and perform settlement on those
 * - sdc also keeps track on internal balances for each counterparty
 * - the token manager registers this SDC once before prefunding
 * - upon termination all remaining 'locked' amounts will be transferred back to the counterparties
 *------------------------------------*
     * Setup with Pledge Account
     *
     *  Settlement:
     *  _bookSettlement
     *      Update internal balances
     *      Message
     *  Rebalance:
     *      Book Party2 -> Party1:   X
     *      Rebalance Check
     *          Failed
     *              Book SDC -> Party1:   X
     *              Terminate
 *-------------------------------------*
*/

contract SDCSingleTradePledgedBalance is SDCSingleTrade, ISDC {

    struct MarginRequirement {
        uint256 buffer;
        uint256 terminationFee;
    }

    mapping(address => MarginRequirement) private marginRequirements; // Storage of M and P per counterparty address

    int256[] private settlementAmounts;
    string[] private settlementData;

    address public immutable valuationProvider;
    address private settlementInitiator;
    uint256 private pendingTransferID;
    bool private payingFromPledge;
    bool private retryingPledge;

    constructor(
        address _party1,
        address _party2,
        address _settlementToken,
        uint256 _initialBuffer,         // m
        uint256 _initialTerminationFee, // p
        address _valuationProvider
    ) SDCSingleTrade(_party1,_party2,_settlementToken) {
        require(_valuationProvider != address(0), "Invalid valuation provider");
        valuationProvider = _valuationProvider;
        uint256 limit = uint256(type(int256).max);
        require(_initialBuffer <= limit && _initialTerminationFee <= limit - _initialBuffer,
            "Pledge exceeds signed transfer range");
        marginRequirements[party1] = MarginRequirement(_initialBuffer, _initialTerminationFee);
        marginRequirements[party2] = MarginRequirement(_initialBuffer, _initialTerminationFee);
    }

    /*
     * Settlement can be initiated when margin accounts are locked, a valuation request event is emitted containing tradeData and valuationViewParty
     * Changes Process State to Valuation&Settlement
     * can be called only when ProcessState = Rebalanced and TradeState = Active
     */
    function initiateSettlement(address initiator) external override onlyWhenSettled {
        requireAuthorizedParty(initiator);
        settlementInitiator = initiator;
        setTradeState(TradeState.Valuation);
        emit SettlementRequested(initiator, tradeData, settlementData[settlementData.length - 1]);
    }

    /*
     * Performs a settelement only when processState is ValuationAndSettlement
     * Puts process state to "inTransfer"
     * Checks Settlement amount according to valuationViewParty: If SettlementAmount is > 0, valuationViewParty receives
     * can be called only when ProcessState = ValuationAndSettlement
     */
    function performSettlement(int256 settlementAmount, string memory _settlementData) external override onlyWhenValuation {
        require(msg.sender == valuationProvider, "Only valuation provider");
        int256 cappedSettlementAmount = capSettlementAmount(settlementAmount);
        settlementData.push(_settlementData);
        settlementAmounts.push(cappedSettlementAmount);

        // The original ID uses the valuation sign even when the buffer caps the payment at zero.
        address settlementPayer = settlementAmount > 0 ? otherParty(receivingParty) : receivingParty;
        uint256 transferAmount = uint256(abs(cappedSettlementAmount));
        uint256 transactionID = uint256(keccak256(abi.encodePacked(settlementPayer, otherParty(settlementPayer), transferAmount, block.timestamp)));
        address[] memory from = new address[](1);
        address[] memory to = new address[](1);
        int256[] memory amounts = new int256[](1);
        from[0] = otherParty(receivingParty); to[0] = receivingParty; amounts[0] = cappedSettlementAmount;
        emit SettlementDetermined(settlementInitiator, settlementAmount, _settlementData);
        setTradeState(TradeState.InTransfer);
        requestBatch(from, to, amounts, transactionID);
    }

    /*
    * afterTransfer processes SDC depending on success of the respective payment and depending on the current trade state
    * Good Case: state will be settled, failed settlement will trigger the pledge balance transfer and termination
    */
    function afterTransfer(bool success, uint256 transactionID, string memory transactionData) external override  {
        require(msg.sender == address(settlementToken), "Only settlement token may call afterTransfer");
        require(transactionID != 0 && transactionID == pendingTransferID, "Unexpected transfer ID");
        delete pendingTransferID;
        if (success) emit TransferSucceeded(transactionID, transactionData);
        else emit TransferFailed(transactionID, transactionData);

        if (inStateConfirmed()) {
            if (success) {
                setTradeState(TradeState.Settled);
                emit TradeActivated(getTradeID());
                emit SettlementAwaitingInitiation("Awaiting Initiation of Settlement");
            }
            else {
                setTradeState(TradeState.Terminated);
                emit TradeTerminated(tradeID, "Upfront Transfer Failure");
            }
        }
        else if (inStateTransfer()) {
            if (success) {
                setTradeState(TradeState.Settled);
                emit SettlementTransferred(transactionID, transactionData);
            }
            else {  // Settlement & Pledge Case: transferAmount is transferred from SDC balance (i.e. pledged balance).
                setTradeState(TradeState.InTermination);
                emit SettlementFailed(transactionID, transactionData);
                processTerminationWithPledge();
            }
            this.afterSettlement();
        }
        else if( inStateTermination() ){
            if (success){
                setTradeState(TradeState.Terminated);
                emit TradeTerminated(tradeID, payingFromPledge ? "Pledge Transfer" : "Mutual Termination");
            }
            else {
                processTerminationWithPledge();
            }
        }
        else
            revert("Trade State does not allow to call 'afterTransfer'");
    }

    /*
     * afterSettlement - time tricker to verify that the contract has been prepared for the next settlement.
     */
    function afterSettlement() external override {
        if (inStateSettled()) {
            emit SettlementAwaitingInitiation("Awaiting Initiation of next Settlement");
        }
    }

    /// @dev Cap before taking the magnitude, including for int256.min.
    function capSettlementAmount(int256 amount) internal view returns (int256) {
        int256 lower = -int256(marginRequirements[receivingParty].buffer);
        int256 upper = int256(marginRequirements[otherParty(receivingParty)].buffer);
        return max(lower, min(amount, upper));
    }

    function processTradeAfterConfirmation(int256 signedPayment, string memory initialSettlementData) override internal {
        settlementAmounts.push(0);
        settlementData.push(initialSettlementData);
        transferWithPledges(signedPayment, false);
    }

    function processTradeAfterMutualTermination(int256 signedPayment, string memory terminationData) override internal {
        settlementAmounts.push(0); // termination payment is saved separately
        settlementData.push(terminationData);
        transferWithPledges(signedPayment, true);
    }

    function pledge(address party) private view returns (int256) {
        MarginRequirement storage margin = marginRequirements[party];
        return int256(margin.buffer + margin.terminationFee);
    }

    function requestBatch(address[] memory from, address[] memory to, int256[] memory amounts, uint256 transactionID) private {
        pendingTransferID = transactionID;
        settlementToken.transferBatchFromAndCallback(from, to, amounts, transactionID, this);
    }

    /// @dev Funding and release use the same parties, with opposite pledge signs.
    function transferWithPledges(int256 payment, bool release) private {
        address[] memory from = new address[](3);
        address[] memory to = new address[](3);
        int256[] memory amounts = new int256[](3);
        from[0] = party1;                     to[0] = address(this);  amounts[0] = release ? -pledge(party1) : pledge(party1);
        from[1] = party2;                     to[1] = address(this);  amounts[1] = release ? -pledge(party2) : pledge(party2);
        from[2] = otherParty(receivingParty); to[2] = receivingParty; amounts[2] = payment;
        requestBatch(from, to, amounts, pledgeBatchID(payment, release));
    }

    /// @dev Packed arrays encode each element in 32 bytes, without lengths.
    /// Reproduce the original from[], to[], amounts[] before signing the legs.
    function pledgeBatchID(int256 payment, bool release) private view returns (uint256) {
        address payer = payment > 0 ? otherParty(receivingParty) : receivingParty;
        return uint256(keccak256(abi.encode(
            release ? address(this) : party1, release ? address(this) : party2, payer,
            release ? party1 : address(this), release ? party2 : address(this), otherParty(payer),
            pledge(party1), pledge(party2), abs(payment)
        )));
    }

    /// @dev On failure the SDC pays the capped amount and the defaulting party's
    ///      fee, returns the other pledge and releases the unused buffer.
    function processTerminationWithPledge() private {
        // Retry a reported failure automatically, but bound nested synchronous failures.
        require(!retryingPledge, "Repeated synchronous pledge failure");
        retryingPledge = payingFromPledge;
        payingFromPledge = true;
        // Mutual termination appends a zero entry. A periodic default retains its capped amount on retry.
        int256 payment = settlementAmounts[settlementAmounts.length - 1];
        if (payment == 0) payment = getTerminationPayment();
        address payer = payment > 0 ? otherParty(receivingParty) : receivingParty;
        address receiver = otherParty(payer);
        uint256 amount = uint256(abs(capSettlementAmount(payment)));
        MarginRequirement storage margin = marginRequirements[payer];
        address[] memory from = new address[](3);
        address[] memory to = new address[](3);
        int256[] memory amounts = new int256[](3);
        from[0] = from[1] = from[2] = address(this);
        to[0] = receiver; amounts[0] = int256(amount + margin.terminationFee);
        to[1] = receiver; amounts[1] = pledge(receiver);
        to[2] = payer;    amounts[2] = int256(margin.buffer - amount);
        uint256 transactionID = uint256(keccak256(abi.encodePacked(to, amounts)));
        requestBatch(from, to, amounts, transactionID);
        retryingPledge = false;
    }
}
