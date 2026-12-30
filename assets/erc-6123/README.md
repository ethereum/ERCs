# SDC Solidity implementation

## Description

The reference SDC implementation can be unit tested with Hardhat to understand the trade process logic.

The trade interface takes explicit participants. Inception returns a generated
trade ID that is never reused; confirmation and cancellation repeat it with the
original parties, signed amounts and text fields. Termination methods also identify
the requester and retain that requester's payment perspective.

In the single-trade example, each participant can call `setTradeDelegate(participant, delegate)`
to authorize one delegate for this contract. The zero address revokes the grant.
Call `initiateSettlement(initiator)` with the participant's address, even when delegated.
The FX spot example requires direct calls from the participants.

Products that need several operators per participant can inherit the optional
`TradeAuthorizable` helper. A participant grants or revokes each operator on
that contract with `setTradeOperator(operator, approved)`. Call
`_requireTradeAuthorization(party)` for the relevant party on each trade action.
The product must still validate the party, trade terms and lifecycle state.
Token allowances, settlement and callbacks require separate authorization.
This helper leaves `ISDCTrade` and the examples' authorization policies unchanged.

The build uses Solidity 0.8.24.

`FxSpotTrade` represents an FX spot trade with atomic payment-versus-payment (PvP)
settlement. Confirmation exchanges the two currency-token amounts once through a
shared `ERC20PvPSettlementRouter`. Parties approve the router before confirmation.

### Signed transfers in the pledged-balance example

Deploy `ERC20Settlement`, then `SDCSingleTradePledgedBalance(party1, party2, token, buffer, terminationFee, valuationProvider)`.
The token deployer alone can mint tokens and must register the SDC once with `setSDCAddress(sdc.address)`.
Verify its address before registration because it can debit all balances on this example token.
Only the valuation provider may call `performSettlement`.

The SDC uses `transferBatchFromAndCallback` with explicit `from` and `to` addresses,
including one-leg periodic settlements. The token also offers `transferFromAndCallback`
for a single transfer. The shorter methods `transferAndCallback`
and `transferBatchAndCallback` use the registered SDC as `from` on each leg.
All four use signed values. Positive values credit `to`, negative values credit
`from` and zero moves no funds. For bilateral payments the holder of position +1
is always `to`. Request events preserve the original order and sign. ERC-20 events
show the actual payment direction and include zero-value transfers.

The buffer and fee are unsigned and their sum must fit in `int256`. Funding and
release use opposite signs on the same pair. On default the SDC explicitly pays
from its own account. A failed pledge callback automatically resubmits the same
payout. If a synchronous retry also fails within that call, the transaction reverts
to prevent unbounded recursion. Only a successful payout completes termination.

The SDC retains the settlement amount and data history. Transfer IDs follow the
original convention for directed, unsigned amounts. Periodic IDs use the payer
selected by the valuation sign, the payee, the capped magnitude and the block
timestamp. Funding and release IDs use the original `from`, `to` and amount arrays.
Pledge payouts use the payees and amounts. Identical retries reuse the ID, so
the SDC cannot distinguish a delayed duplicate response by ID alone.
Off-chain providers should distinguish requests by transaction hash and log index
and deliver each result once.

### Compile and run tests with Hardhat

We provide the essential steps to compile the contracts and run the provided unit tests.

### Provided Contracts and Tests

#### Interfaces

- `contracts/ISDC.sol` - Interface contract (aggregation of `ISDCTrade`, `ISDCSettlement`, `IAsyncTransferCallback`)
- `contracts/ISDCTrade.sol` - Interface related to trade incept/confirm/terminate
- `contracts/ISDCSettlement.sol` - Interface related to settlement initiate/perform/after
- `contracts/IAsyncTransferCallback.sol` - Interface related to transfer.

- `contracts/IAsyncTransfer.sol` - Signed single and batch transfer requests.

#### Implementations

- `contracts/TradeIdGenerator.sol` - Generates decimal trade identifiers that are never reused
- `contracts/TradeAuthorizable.sol` - Optional per-contract operator approvals for trade actions

- `contracts/SDCSingleTrade.sol` - SDC abstract contract for an OTC Derivative (single trade case only)
- `contracts/SDCSingleTradePledgedBalance.sol` - SDC full implementation for an OTC Derivative (single trade case only)
- `contracts/ERC20Settlement.sol` - Mintable settlement token contract implementing `IAsyncTransfer` for unit tests
- `contracts/examples/FxSpotTrade/FxSpotTrade.sol` - FX spot trade with atomic PvP settlement
- `contracts/examples/FxSpotTrade/FxSpotTradeFactory.sol` - Creates trades and registers them with the shared router
- `contracts/examples/FxSpotTrade/ERC20PvPSettlementRouter.sol` - Settles both token legs atomically using shared token allowances

#### Tests

- `test/SDCTests.js` - Unit tests for the life-cycle of the sdc implementation
- `test/SignedTransferTest.js` - Signed transfers, atomic batches, delegation and callback checks
- `test/TradeContextTest.js` - Explicit participants, exact matching and trade ID replay checks
- `test/FxSpotTradeTest.js` - FX settlement, exact matching and single-use lifecycle checks

### Compile and run tests with Hardhat

Install dependencies:
```shell
npm i
```

Compile:
```shell
npx hardhat compile
```

Run all tests:
```shell
npx hardhat test
```

### Configuration files

- `package.json` - JavaScript package definition.
- `hardhat.config.js` - Hardhat config.

### Used javascript-based testing libraries for solidity

- `ethereum-waffle`: Waffle is a Solidity testing library. It allows you to write tests for your contracts with JavaScript.
- `chai`: Chai is an assertion library and provides functions like expect.
- `ethers`: This is a popular Ethereum client library. It allows you to interface with blockchains that implement the Ethereum API.
- `solidity-coverage`: This library gives you coverage reports on unit tests with the help of Istanbul.

### Packaging

The npm package is built from `assets/erc-6123` in the ERCs repository.
Run `npm pack --dry-run` from this directory to inspect its contents. Contracts,
documentation, tests and configuration are included; generated build and coverage
files are excluded.
