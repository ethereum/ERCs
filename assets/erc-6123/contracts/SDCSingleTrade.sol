// SPDX-License-Identifier: CC0-1.0
pragma solidity >=0.7.0;

import "./ISDC.sol";
import "./TradeIdGenerator.sol";
import {IAsyncTransfer} from "./IAsyncTransfer.sol";



/**
 * @title Reference Implementation of ERC6123 - Abstract Class for OTC Derivatives
 * @notice This reference implementation is based on a finite state machine with predefined trade and process states (see enums below)
 * Some comments on the implementation:
 * - trade and process states are used in modifiers to check which function is able to be called at which state
 * - each participant can appoint one revocable delegate for this contract
 * - trade data are stored in the contract
 * - trade data matching is done in incept and confirm routine (comparing the hash of the provided data)
 * - A Settlement Token (based on ERC20) is used for settlement able to process batched transfers
 * - upon termination all remaining 'locked' amounts will be transferred back to the counterparties
*/

abstract contract SDCSingleTrade is ISDCTrade, TradeIdGenerator {
    /*
     * Trade States
     */
    enum TradeState {

        /*
         * State before the trade is incepted.
         */
        Inactive,

        /*
         * Incepted: Trade data submitted by one party. Market data for initial valuation is set.
         */
        Incepted,

        /*
         * Confirmed: Trade data accepted by other party.
         */
        Confirmed,

        /*
         * Valuation Phase: The contract is awaiting a valuation for the next settlement.
         */
        Valuation,

        /*
         * Token-based Transfer is in Progress. Contracts awaits termination of token transfer (allows async transfers).
         */
        InTransfer,

        /*
         * Settlement is Completed.
         */
        Settled,

        /*
         * Termination is in Progress.
         */
        InTermination,
        /*
         * Terminated.
         */
        Terminated
    }

    /*
    * Modifiers serve as guards whether at a specific process state a specific function can be called
    */

    modifier onlyWhenTradeInactive() {
        require(tradeState == TradeState.Inactive, "Trade state is not 'Inactive'."); _;
    }

    modifier onlyWhenTradeIncepted() {
        require(tradeState == TradeState.Incepted, "Trade state is not 'Incepted'."); _;
    }

    modifier onlyWhenSettled() {
        require(tradeState == TradeState.Settled, "Trade state is not 'Settled'."); _;
    }

    modifier onlyWhenValuation() {
        require(tradeState == TradeState.Valuation, "Trade state is not 'Valuation'."); _;
    }

    modifier onlyWhenInTermination () {
        require(tradeState == TradeState.InTermination, "Trade state is not 'InTermination'."); _;
    }

    mapping(address => address) public tradeDelegate;
    event TradeDelegateSet(address indexed participant, address indexed delegate);

    /// @notice Appoint a delegate for this contract or revoke by setting delegate to zero.
    /// @dev Only the principal can grant authority. Delegates cannot appoint others.
    function setTradeDelegate(address participant, address delegate) external {
        require(participant == party1 || participant == party2, "Invalid trade party");
        require(msg.sender == participant, "Only the participant can appoint a delegate");
        tradeDelegate[participant] = delegate;
        emit TradeDelegateSet(participant, delegate);
    }

    function requireAuthorizedParty(address participant) internal view {
        require(participant == party1 || participant == party2, "Invalid trade party");
        require(msg.sender == participant || msg.sender == tradeDelegate[participant],
            "Caller must be the trade party or its delegate");
    }

    TradeState private tradeState;

    address internal party1;
    address internal party2;
    address internal receivingParty;

    string internal tradeID;
    string internal tradeData;
    mapping(uint256 => address) internal pendingRequests; // Stores open request hashes for several requests: initiation, update and termination
    int256 terminationPayment;
    int256 upfrontPayment;

    /*
     * SettlementToken holds:
     * - balance of party1
     * - balance of party2
     * - balance for SDC
     */
    IAsyncTransfer internal immutable settlementToken;


    constructor(
        address _party1,
        address _party2,
        address _settlementToken
    ) {
        require(_party1 != address(0) && _party2 != address(0) && _party1 != _party2, "Invalid trade parties");
        terminationPayment = 0;
        upfrontPayment = 0;
        party1 = _party1;
        party2 = _party2;
        require(_settlementToken != address(0), "Invalid settlement token");
        settlementToken = IAsyncTransfer(_settlementToken);
        tradeState = TradeState.Inactive;
    }

    /*
     * generates a hash from tradeData and generates a map entry in openRequests
     * emits a TradeIncepted
     * can be called only when TradeState = Incepted
     */
    function inceptTrade(address _inceptor, address _counterparty, string memory _tradeData, int256 _position, int256 _paymentAmount, string memory _initialSettlementData) external override onlyWhenTradeInactive returns (string memory) {
        require(_counterparty == otherParty(_inceptor), "Invalid trade parties");
        requireAuthorizedParty(_inceptor);
        require(_position == 1 || _position == -1, "Position can only be +1 or -1");
        require(_paymentAmount != type(int256).min, "Payment amount cannot be int256 minimum");
        tradeID = _newTradeId();
        tradeState = TradeState.Incepted; // Set TradeState to Incepted
        uint256 transactionHash = uint256(keccak256(abi.encode(tradeID,_inceptor,_counterparty,_tradeData,_position,_paymentAmount,_initialSettlementData)));
        pendingRequests[transactionHash] = _inceptor;
        receivingParty = _position == 1 ? _inceptor : _counterparty;
        upfrontPayment = _position == 1 ? _paymentAmount : -_paymentAmount; // upfrontPayment is saved with view on the receiving party
        tradeData = _tradeData; // Set trade data to enable querying already in inception state
        emit TradeIncepted(_inceptor, _counterparty, tradeID, _tradeData, _position, _paymentAmount, _initialSettlementData);
        return tradeID;
    }

    /*
     * generates a hash from tradeData and checks whether an open request can be found by the opposite party
     * if so, data are stored and open request is deleted
     * emits a TradeConfirmed
     * can be called only when TradeState = Incepted
     */
    function confirmTrade(string memory _tradeId, address _inceptor, address _counterparty, string memory _tradeData, int256 _position, int256 _paymentAmount, string memory _initialSettlementData) external override  onlyWhenTradeIncepted {
        require(_counterparty == otherParty(_inceptor), "Invalid trade parties");
        requireAuthorizedParty(_counterparty);
        address inceptingParty = _inceptor;
        uint256 transactionHash = uint256(keccak256(abi.encode(_tradeId,_inceptor,_counterparty,_tradeData,_position,_paymentAmount,_initialSettlementData)));
        require(pendingRequests[transactionHash] == inceptingParty, "Confirmation fails due to inconsistent trade data or wrong party address");
        delete pendingRequests[transactionHash]; // Delete Pending Request
        tradeState = TradeState.Confirmed;
        emit TradeConfirmed(_counterparty, tradeID);
        processTradeAfterConfirmation(upfrontPayment, _initialSettlementData);
    }

    /*
      * generates a hash from tradeData and checks whether an open request can be found by the opposite party
      * if so, the open request is deleted, can only be called by the inceptor or its delegate.
      * emits a TradeCanceled
      * can be called only when TradeState = Incepted
      */
    function cancelTrade(string memory _tradeId, address _inceptor, address _counterparty, string memory _tradeData, int256 _position, int256 _paymentAmount, string memory _initialSettlementData) external override  onlyWhenTradeIncepted {
        require(_counterparty == otherParty(_inceptor), "Invalid trade parties");
        requireAuthorizedParty(_inceptor);
        address inceptingParty = _inceptor;
        uint256 transactionHash = uint256(keccak256(abi.encode(_tradeId,_inceptor,_counterparty,_tradeData,_position,_paymentAmount,_initialSettlementData)));
        require(pendingRequests[transactionHash] == inceptingParty, "Cancellation fails due to inconsistent trade data or wrong party address");
        delete pendingRequests[transactionHash]; // Delete Pending Request
        tradeState = TradeState.Inactive;
        emit TradeCanceled(_inceptor, tradeID);
    }

    /*
    * Can be called by a party for mutual termination
    * Hash is generated an entry is put into pendingRequests
    * TerminationRequest is emitted
    * can be called only when ProcessState = Funded and TradeState = Active
    */
    function requestTradeTermination(string memory _tradeId, address _requestingParty, int256 _terminationPayment, string memory terminationTerms) external override onlyWhenSettled {
        requireAuthorizedParty(_requestingParty);
        require(keccak256(abi.encodePacked(tradeID)) == keccak256(abi.encodePacked(_tradeId)), "Trade ID mismatch");
        require(_terminationPayment != type(int256).min, "Payment amount cannot be int256 minimum");
        uint256 hash = uint256(keccak256(abi.encode(_tradeId, "terminate", _requestingParty, _terminationPayment, terminationTerms)));
        pendingRequests[hash] = _requestingParty;
        emit TradeTerminationRequest(_requestingParty, _tradeId, _terminationPayment, terminationTerms);
    }

    /*
     * Same pattern as for initiation
     * confirming party generates same hash, looks into pendingRequests, if entry is found with correct address, tradeState is put to terminated
     * can be called only when ProcessState = Funded and TradeState = Active
     */
    function confirmTradeTermination(string memory _tradeId, address _requestingParty, int256 _terminationPayment, string memory terminationTerms) external override onlyWhenSettled {
        address confirmer = otherParty(_requestingParty);
        requireAuthorizedParty(confirmer);
        address pendingRequestParty = _requestingParty;
        uint256 hashConfirm = uint256(keccak256(abi.encode(_tradeId, "terminate", _requestingParty, _terminationPayment, terminationTerms)));
        require(pendingRequests[hashConfirm] == pendingRequestParty, "Confirmation of termination failed due to wrong party or missing request");
        delete pendingRequests[hashConfirm];

        terminationPayment = _requestingParty == receivingParty ? _terminationPayment : -_terminationPayment; // termination payment will be provided in view of receiving party

        emit TradeTerminationConfirmed(confirmer, _tradeId, _terminationPayment, terminationTerms);
        /* Trigger Termination Payment Amount */
        setTradeState(TradeState.InTermination);
        processTradeAfterMutualTermination(terminationPayment, terminationTerms);

    }

    /*
     * Same pattern as for initiation
     * confirming party generates same hash, looks into pendingRequests, if entry is found with correct address, tradeState is put to terminated
     * can be called only when ProcessState = Funded and TradeState = Active
     */
    function cancelTradeTermination(string memory _tradeId, address _requestingParty, int256 _terminationPayment, string memory terminationTerms) external override onlyWhenSettled {
        requireAuthorizedParty(_requestingParty);
        address pendingRequestParty = _requestingParty;
        uint256 hashConfirm = uint256(keccak256(abi.encode(_tradeId, "terminate", _requestingParty, _terminationPayment,terminationTerms)));
        require(pendingRequests[hashConfirm] == pendingRequestParty, "Cancellation of termination failed due to wrong party or missing request");
        delete pendingRequests[hashConfirm];
        emit TradeTerminationCanceled(_requestingParty, _tradeId, terminationTerms);
    }

    /*
     * Booking of the upfrontPayment and implementation specific setups of margin buffers / wallets.
     */
    function processTradeAfterConfirmation(int256 signedPayment, string memory initialSettlementData) virtual internal;

    /*
     * Booking of the terminationAmount and implementation specific cleanup of margin buffers / wallets.
     */
    function processTradeAfterMutualTermination(int256 signedPayment, string memory terminationData) virtual internal;

    /*
     * Management of Trade States
     */
    function    inStateIncepted()    public view returns (bool) { return tradeState == TradeState.Incepted; }
    function    inStateConfirmed()   public view returns (bool) { return tradeState == TradeState.Confirmed; }
    function    inStateSettled()     public view returns (bool) { return tradeState == TradeState.Settled; }
    function    inStateTransfer()    public view returns (bool) { return tradeState == TradeState.InTransfer; }
    function    inStateTermination() public view returns (bool) { return tradeState == TradeState.InTermination; }
    function    inStateTerminated()  public view returns (bool) { return tradeState == TradeState.Terminated; }

    function getTradeState() public view returns (TradeState) {
        return tradeState;
    }

    function setTradeState(TradeState newState) internal {
        if ( newState == TradeState.Incepted && tradeState != TradeState.Inactive)
            revert("Provided Trade state is not allowed");
        if ( newState == TradeState.Confirmed && tradeState != TradeState.Incepted)
            revert("Provided Trade state is not allowed");
        if ( newState == TradeState.InTransfer && !(tradeState == TradeState.Confirmed || tradeState == TradeState.Valuation) )
            revert("Provided Trade state is not allowed");
        if ( newState == TradeState.Valuation && tradeState != TradeState.Settled)
            revert("Provided Trade state is not allowed");
        if ( newState == TradeState.InTermination && !(tradeState == TradeState.InTransfer || tradeState == TradeState.Settled ) )
            revert("Provided Trade state is not allowed");
        tradeState = newState;
    }

    /*
     * Upfront and termination payments.
     */

    function getReceivingParty() public view returns (address) {
        return receivingParty;
    }

    function getUpfrontPayment() public view returns (int) {
        return upfrontPayment;
    }

    function getTerminationPayment() public view returns (int) {
        return terminationPayment;
    }

    /*
     * Trade Specification (ID, Token, Data)
     */

    function getTradeID() public view returns (string memory) {
        return tradeID;
    }

    function getTokenAddress() public view returns(address) {
        return address(settlementToken);
    }

    function getTradeData() public view returns (string memory) {
        return tradeData;
    }

    /*
     * Utilities (internal)
     */

    /**
     * Other party
     */
    function otherParty(address party) internal view returns (address) {
        require(party == party1 || party == party2, "Invalid trade party");
        return (party == party1 ? party2 : party1);
    }

    /**
     * Maximum value of two integers
     */
    function max(int a, int b) internal pure returns (int256) {
        return a > b ? a : b;
    }

    /**
    * Minimum value of two integers
    */
    function min(int a, int b) internal pure returns (int256) {
        return a < b ? a : b;
    }

    /**
     * Absolute value of an integer
     */
    function abs(int x) internal pure returns (int256) {
        return x >= 0 ? x : -x;
    }
}