# Trade Document Encumbrance Registry: contracts, keys and tests

## Files

- `contracts/ITradeDocumentEncumbranceRegistry.sol`, `contracts/ITradeDocumentEncumbranceTransfer.sol`: the interfaces from the specification.
- `contracts/TradeDocumentEncumbranceRegistry.sol`: a minimal registry with the transfer extension. Open to every caller, no administrator, not upgradeable. Not audited.
- `keys.mjs`: strings and both key schemes.
- `vectors.json`: test vectors, written by `gen-vectors.mjs`. All companies, ships and numbers in it are invented. Its secret key is public and must not be used.
- `test/Registry.t.sol`: the rules of the specification, one by one.
- `test/Attacks.t.sol`: what an attacker may try, and random sequences of calls.
- `test/InvoicePool.sol`: an example of a lending contract that checks, files and pays in one transaction, without reading every record under a key.
- `keys.test.mjs`: tests of the strings and key schemes, including the vectors of RFC 9497.

## Running the tests

The Solidity tests need Foundry and no libraries. The JavaScript tests need Node.js 20 or later and two packages.

```bash
forge test

npm install --no-save @noble/hashes@2.5.1 @noble/curves@2.5.2
node --test keys.test.mjs
```

## Attacks

| Attempt | Result | Test |
| --- | --- | --- |
| File first to block a stranger's deal | Blocks nobody | `testFuzz_FalseRecordCannotBlock` |
| Change, release, offer or take somebody else's record | Refused | `testFuzz_StrangerCannotTouchRecord` |
| Bury a real record under a thousand false ones | One log filter by key and claimant finds it | `testFloodDoesNotHideAKnownLender` |
| File thousands of false records under one key, so that a lending contract runs out of gas | The lending contract compares the number of records and reads again only those that the reviewer names | `testManyFalseRecordsDoNotStopThePool` |
| Make a known lender the claimant of a false record | Needs its acceptance | `testRecordCannotBeForcedOnAnAccount` |
| Add a stranger's document to a record just before it is accepted | Acceptance fails | `testKeysAddedBeforeAcceptanceStopIt` |
| Take money from two lenders at the same moment | At least one sees the other if both file before they look | `testFuzz_FileThenCheckLeavesNoGap` |
| Show the same cargo under a new invoice number | Found by the transport document or an indicator, if the first lender filed it | `testPoolPaysOnceForOneCargo`, `keys.test.mjs` |
| Sell the claim to an unknown account, or wait until its end date has passed | The lending contract still stops | `testPoolSeesSoldOldAndUnknownRecords` |
| Sell a record to a real lender after it was reviewed and dismissed | The lending contract stops, if it was told to read the record again | `testPoolStopsWhenAReviewedRecordIsSold` |
| Show a copy of the invoice dated in January | Found by looking one year back | `testPoolLooksOneYearBack`, `keys.test.mjs` |
| Spell the number or the company's tax number differently, or type it with look-alike letters | Same string | `keys.test.mjs` |
| Print a short transport number with and without the code of the carrier | One common string | `keys.test.mjs` |
| Answer with a different secret key | Rejected by the proof | `keys.test.mjs` |
| Close two of five services that hold a split key | The other three still answer and can hand the key to new holders | `keys.test.mjs` |

## Known limits, also covered by tests

| Limit | Test |
| --- | --- |
| A complete set of forged documents is not found | `testForgedSetIsNotCaught` |
| A borrower that files the record can release it | `testBorrowerAsClaimantCanRelease` |
| Junk delays a payment until somebody has looked at it | `testReviewedJunkDoesNotStopThePool` |
| Junk before every attempt stops a contract that does all in one transaction | `testJunkBeforeEveryAttemptStopsThePool` |
| The sale of a record that the lending contract was not told to read again is not seen | `testSaleOfARecordNotReadAgainIsNotSeen` |
| A key added after payment warns nobody in time | `testKeyAddedAfterPaymentWarnsNobodyInTime` |
| Lenders that share none of the numbers of a company do not meet | `keys.test.mjs` |
| Zeros inside a number, and letters of another alphabet after its first digit, give another string | `keys.test.mjs` |
| Invoice numbers can be guessed in the open scheme | `keys.test.mjs` |
| The holder of the whole secret key can test guesses alone | `keys.test.mjs` |

## Gas

`fileEncumbrance` with the optimizer on, Solidity 0.8.26, first use of every key: 204,000 for one document key, 419,000 for four and 1,011,000 for twelve.
