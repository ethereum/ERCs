---
eip: 8582
title: Token-Agnostic Credential Verification
description: Interfaces for issuing account credentials and verifying them against governed issuer lists, independent of any token.
author: Innolab - Bank of Taiwan <botservice@mail.bot.com.tw>, Hung-Chih Chen (@hcchen-bankoftaiwan)
discussions-to: https://ethereum-magicians.org/t/erc-token-agnostic-credential-verification/30937
status: Draft
type: Standards Track
category: ERC
created: 2026-12-24
requires: 712, 721, 1271, 5192
---

## Abstract

This ERC defines a credential verification layer that works alongside any token without modifying it. It lets applications reuse identity checks already performed by regulated institutions to verify their counterparties on-chain. Such applications include liquidity pools, lending markets and vaults, and merchants that accept payment in a token.

It specifies three interfaces:

- **Credential Registry**: records non-transferable credentials that issuers bind to accounts with the account holder's signed consent.
- **Issuer List Registry**: holds lists of trusted issuers, and each list is maintained by a governor.
- **Policy Engine**: lets an application define a profile, which states the lists it accepts and the credential level it requires for each type of subject, and exposes a single call, `verify(account, profileId)`, that an application uses to decide whether to interact with an account.

Verification does not depend on any token contract. Each application chooses whether to apply it, and applications that do not are unaffected.

## Motivation

Some tokens are meant to circulate without transfer restrictions. Some applications that use them still need to know that their counterparties have been identified by a regulated institution, and, if a problem arises later, which institution that was.

The need arises wherever an application chooses its counterparties:

- **Pooled funds.** In liquidity pools, lending markets and vaults, users' funds are held by a contract, and every user's counterparty is that contract. A regulated institution that issues a token or puts funds into such an application needs to know that every other participant has been identified. A token's own allowlist, if it has one, cannot tell the institution that: the allowlist sees the contract and not the accounts that use it. Allowlisting the contract lets anyone use it, and leaving it out makes the token unusable there. The application has to verify its users itself.
- **Payments.** A merchant accepts payment only from verified payers. A payer pays only verified payees, for example through an account that runs the check before it sends.

Off-chain, money moves through regulated institutions, and an assurance comes with it: the payer in a bank transfer, or the other participants in a fund or a market, are customers that an institution has identified. On-chain, a token moves the money, but that assurance does not come with it. This ERC supplies the missing piece. A bank issues a credential to its customer's account, and an application checks for that credential. The application learns that a listed institution has identified the account holder, and can look up which institution that is. It does not learn who the holder is.

Standards that combine identity with tokens, such as [ERC-3643](./eip-3643.md), enforce identity rules inside one token. An application that handles several tokens, or a token with no rules of its own, needs a source of identity that is not tied to any token.

In this ERC, each application chooses which lists of trusted issuers it accepts and what credential level it requires. The token makes none of these choices and is not modified, and applications that do not check are unaffected.

Three things are needed:

1. Credentials that an issuer binds to an account with the account holder's signed consent.
2. Shared lists of trusted issuers that applications can rely on without maintaining them themselves, for example a list of banks in one jurisdiction.
3. Profiles, which state the credential conditions an application requires, and one verification call that an application can make for any account. An application creates its own profile or uses one that someone else has published.

This ERC standardizes these three pieces. What an application does with the verification result, and any further conditions it applies, are outside its scope.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "NOT RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in RFC 2119 and RFC 8174.

### Overview

The standard has three components, deployed together:

- **Credential Registry**: stores credentials. Each credential records which issuer issued it to which holder, together with its status, expiry time, subject type and level. It has no issuer allowlist and no verification rules.
- **Issuer List Registry**: stores lists of trusted issuers. Each list has one governor.
- **Policy Engine**: stores profiles and answers verification queries. It is bound to one Credential Registry and one Issuer List Registry.

Roles:

- **Issuer**: an address that issues credentials in its own name, for example a bank.
- **Holder**: the account a credential is bound to, for example a bank customer's account.
- **List governor**: the address that maintains one issuer list, for example an industry body that keeps a list of banks.
- **Profile admin**: the address that created a profile and may update it, for example an application or the operator of a deployment.
- **Application**: a party that calls `verify` on the Policy Engine. It can be a contract, for example a liquidity pool, a vault or a merchant contract, or an off-chain service that calls it through a node. The profile admin and the application are often the same party. They differ when an application uses a profile that someone else published.

Typical flow:

1. A governor adds an issuer to an issuer list.
2. The issuer issues a credential to a holder, with the holder's signed consent.
3. An application creates a profile that accepts the list, or chooses an existing profile.
4. The application calls `verify(account, profileId)` and acts on the result.

### Definitions

Subject type, the kind of entity a credential describes:

| Value | Subject type |
| --- | --- |
| 1 | Individual |
| 2 | Legal entity |
| 3 | AI agent |
| 4 | Contract |

Level is an integer from 1 to 3. A higher level means a stronger identity check by the issuer. What each level means is defined per issuer list, as described under Levels in Rationale.

Credential status:

| Value | Status | Meaning |
| --- | --- | --- |
| 0 | Valid | The credential can pass verification. |
| 1 | Suspended | Temporarily not valid. The issuer can set it back to valid. |
| 2 | Revoked | Final. |
| 3 | Reissued | Final. Replaced by a new credential, usually on another account. |

A credential is *active* while its status is valid or suspended. It stays active until it is revoked or reissued. A suspended credential is active but does not pass verification.

### Credential Registry

A credential is a non-transferable token. A Credential Registry MUST implement [ERC-721](./eip-721.md) and [ERC-5192](./eip-5192.md). `locked` MUST return `true` for every credential. Transfers and approvals MUST revert.

```solidity
interface ICredentialRegistry {
    struct Credential {
        address holder;
        address issuer;      // the issuer's main address
        uint8 status;        // 0 valid, 1 suspended, 2 revoked, 3 reissued
        uint64 expiresAt;
        uint64 issuedAt;
        uint8 subjectType;   // 1 individual, 2 legal entity, 3 AI agent, 4 contract
        uint8 level;         // 1 to 3
        uint256 attrs;       // issuer-defined flags
    }

    struct IssueRequest {
        address holder;
        uint8 subjectType;
        uint8 level;
        uint256 attrs;
        uint64 expiresAt;
        bytes32 requestId;   // bound to the consent signature
        uint64 deadline;     // the consent signature is valid until this time
    }

    event CredentialIssued(
        uint256 indexed tokenId, address indexed holder, address indexed issuer, uint8 subjectType, uint8 level
    );
    event StatusChanged(uint256 indexed tokenId, uint8 status);
    event Renewed(uint256 indexed tokenId, uint64 expiresAt);
    event Reissued(uint256 indexed oldTokenId, uint256 indexed newTokenId);
    event OperatorSet(address indexed issuer, address indexed key, bool enabled);

    function issue(address issuer, IssueRequest calldata r, bytes calldata holderSig)
        external returns (uint256 tokenId);
    function setStatus(uint256 tokenId, uint8 status) external;
    function revoke(uint256 tokenId) external;
    function renew(uint256 tokenId, uint64 expiresAt) external;
    function reissue(uint256 oldTokenId, IssueRequest calldata r, bytes calldata holderSig)
        external returns (uint256 tokenId);
    function setOperator(address key, bool enabled) external;

    function consentDigest(IssueRequest calldata r, address issuer) external view returns (bytes32);
    function requestUsed(address issuer, bytes32 requestId) external view returns (bool);
    function credentialOf(uint256 tokenId) external view returns (Credential memory);
    function isOperator(address issuer, address key) external view returns (bool);
    function activeOf(address account)
        external view returns (uint256[] memory ids, Credential[] memory creds);
    function activeCountOf(address account) external view returns (uint256);
    function activeTokenOf(address account, address issuer) external view returns (uint256);
}
```

**Issuers and operators.** The registry has no issuer allowlist. Any address can issue credentials in its own name. Whether an issuer is trusted is decided at verification, through the Issuer List Registry.

An issuer MAY authorize operator keys with `setOperator`. The caller of `setOperator` is the issuer, so only an issuer can set its own operators. An operator can call `issue`, `setStatus`, `revoke`, `renew` and `reissue` for that issuer only. Credentials always record the issuer's main address, not the operator's.

**Issuance.** `issue` MUST revert unless the caller is `issuer` or an operator of `issuer`. It MUST also revert if any of the following holds:

- `r.holder` is the zero address.
- `r.expiresAt` is not in the future.
- `r.subjectType` is not 1 to 4, or `r.level` is not 1 to 3.
- The current time is after `r.deadline`.
- `r.requestId` has already been used with this issuer. `requestUsed` reports this.
- `holderSig` is not a valid consent signature, as defined below.
- `r.holder` already has an active credential from this issuer that has not expired.

The consent is an [EIP-712](./eip-712.md) signature over:

```text
Consent(address holder,address issuer,uint8 subjectType,uint8 level,bytes32 requestId,uint64 deadline)
```

`consentDigest` returns the digest to be signed. A consent signature is valid in the following cases:

- `holder` has no code, and the signature is a valid ECDSA signature by `holder`.
- `holder` has code, and `holder` validates the signature under [ERC-1271](./eip-1271.md).
- The subject type is 4 (contract), `holder` has code, and the signature is valid, by the two rules above, for the address returned by `holder.owner()`. This lets the party that controls a contract consent on its behalf.

**One credential per issuer.** An account has at most one active credential per issuer. `activeTokenOf` returns its token id, or 0 if there is none. If the holder's active credential from the same issuer has expired, `issue` revokes it and issues the new one. In that case the registry emits `StatusChanged` with status 2 for the old credential, without a separate call to `revoke`.

**Status changes.** `setStatus` switches a credential between valid (0) and suspended (1), and MUST revert for any other value. `revoke` sets it to revoked (2). `renew` sets a new `expiresAt`, and MUST revert unless the new value is in the future and later than the current one. `setStatus`, `revoke`, `renew` and `reissue` MUST revert unless the caller is the credential's issuer or one of its operators, and MUST revert for a credential that is already revoked or reissued.

**Reissue.** `reissue` replaces a credential with a new one, usually on another account, for example after the holder loses access to the original one. The old credential is set to reissued (3) and a new credential is issued to `r.holder`, under the same rules as `issue`, including the consent signature of `r.holder`. `r.subjectType` MUST equal the subject type of the old credential. `r.holder` MAY be the same account as before, which lets an issuer change the level with the holder's fresh consent.

**Attributes.** `attrs` is a set of flags defined by the issuer. This standard does not interpret it, and `verify` does not read it.

### Issuer List Registry

An Issuer List Registry holds issuer lists. Each list has an identifier, a region label, a governor and an active flag. Each issuer entry in a list has a code, a category and a status.

```solidity
interface IIssuerListRegistry {
    event ListCreated(bytes32 indexed listId, bytes2 region, address governor);
    event ListGovernorSet(bytes32 indexed listId, address governor);
    event ListActiveSet(bytes32 indexed listId, bool active);
    event IssuerSet(
        bytes32 indexed listId, address indexed issuer, bytes32 code, uint8 category, uint8 status
    );

    function createList(bytes32 listId, bytes2 region, address governor) external;
    function setListGovernor(bytes32 listId, address governor) external;
    function setListActive(bytes32 listId, bool active) external;
    function setIssuer(bytes32 listId, address issuer, bytes32 code, uint8 category, uint8 status) external;

    function issuerLists(bytes32 listId)
        external view returns (bool exists, bool active, bytes2 region, address governor);
    function issuerStatus(bytes32 listId, address issuer)
        external view returns (bool active, bytes2 region, uint8 category);
    function issuers(bytes32 listId, address issuer)
        external view returns (bytes32 code, uint8 category, uint8 status);
    function issuersOf(bytes32 listId) external view returns (address[] memory);
    function listExists(bytes32 listId) external view returns (bool);
    function lists() external view returns (bytes32[] memory);
}
```

**Lists.** `createList` creates a list and sets its governor. It MUST revert if `listId` is zero, if the list already exists, or if `governor` is the zero address. Who may call `createList` is left to the implementation. `region` is a two-byte label, for example `"TW"`. It is informational, and `verify` does not read it.

`setListGovernor`, `setListActive` and `setIssuer` MUST revert unless the caller is the governor of that list.

**Issuer entries.** `code` is an identifier the governor assigns to the issuer, for example an institution code. `category` classifies the issuer, for example bank or securities firm, and MUST be from 1 to 15. The meaning of each category is defined by the governor. Issuer status:

| Value | Status |
| --- | --- |
| 0 | Not in the list |
| 1 | Active |
| 2 | Suspended |
| 3 | Removed |

`setIssuer` with status 1 adds an issuer, updates it, or resumes it after suspension. Status 2 suspends it. Status 0 removes it, and the `IssuerSet` event then reports status 3. `setIssuer` MUST revert for any other status value. Removal is final: once an issuer has been removed from a list, `setIssuer` MUST revert for that issuer in that list. On removal, the `code` and `category` in the event are the values passed by the caller and carry no meaning.

`issuerStatus` MUST return `active = true` only when the issuer's status is active and the list itself is active. `issuersOf` returns the issuers currently in the list, including suspended ones. Its order is not guaranteed and can change when an issuer is removed.

### Policy Engine

A Policy Engine is bound to one Credential Registry and one Issuer List Registry. It MUST expose both addresses through `credential()` and `issuerListRegistry()`, so that an application can check which registry and which lists a `verify` call reads.

```solidity
interface IPolicyEngine {
    struct SubjectRule {
        bool allowed;
        uint8 minLevel;
    }

    struct Profile {
        address admin;             // zero if the profile does not exist
        uint32 version;
        uint16 categoryMask;       // 0 accepts any category; otherwise bit (1 << category)
        bytes32[] acceptedLists;   // at least one
        SubjectRule[4] rules;      // indexed by subject type minus 1
    }

    event ProfileCreated(bytes32 indexed profileId, address indexed admin, bytes32 name);
    event ProfileUpdated(bytes32 indexed profileId, uint32 version);
    event ProfileAdminSet(bytes32 indexed profileId, address indexed admin);

    function credential() external view returns (ICredentialRegistry);
    function issuerListRegistry() external view returns (IIssuerListRegistry);

    function profileIdOf(address creator, bytes32 name) external pure returns (bytes32);
    function createProfile(
        bytes32 name, bytes32[] calldata acceptedLists, uint16 categoryMask, SubjectRule[4] calldata rules
    ) external returns (bytes32 profileId);
    function updateProfile(
        bytes32 profileId, bytes32[] calldata acceptedLists, uint16 categoryMask, SubjectRule[4] calldata rules
    ) external;
    function setProfileAdmin(bytes32 profileId, address admin) external;
    function profileOf(bytes32 profileId) external view returns (Profile memory);

    function verify(address account, bytes32 profileId)
        external view returns (bool ok, bytes32 code, uint8 subjectType);
}
```

**Profiles.** A profile states which credentials an application accepts:

- `acceptedLists`: the issuer lists whose issuers are accepted. There MUST be at least one, and each list MUST exist.
- `categoryMask`: which issuer categories are accepted. Zero accepts every category.
- `rules`: one rule per subject type. `allowed` says whether that subject type is accepted at all. `minLevel` is the lowest credential level accepted for it.

For example, a profile may accept individuals at level 2 or above and legal entities at level 3 or above, and accept neither AI agents nor contracts.

Anyone can create a profile. `profileId` is `keccak256(abi.encode(creator, name))`, and the creator becomes the profile admin. `version` starts at 1. `updateProfile` and `setProfileAdmin` MUST revert unless the caller is the profile admin, and `updateProfile` MUST increase `version` by 1.

`verify` can be called with any `profileId`, not only by the profile's creator. A deployment can therefore publish a profile for applications to adopt, and an application that wants different conditions creates its own.

**Verification.** `verify(account, profileId)` returns `ok = true` if `account` holds at least one credential that passes all of the following checks:

1. Its status is valid.
2. It has not expired.
3. Its issuer is active in one of the profile's accepted lists, as reported by `issuerStatus`.
4. The profile allows its subject type.
5. If `categoryMask` is not zero, the issuer's category in that list is in the mask.
6. Its level is at least the `minLevel` for its subject type.

Issuer lists are read at the time of the call. A change to a list therefore applies at once to every profile that accepts it.

`code` is one of the following values, encoded as a short string in `bytes32`:

| Code | Meaning |
| --- | --- |
| `OK` | A credential passed. |
| `NO_CREDENTIAL` | The account has no active credential. This is checked first, before the profile is looked up. |
| `NOT_VALID` | The credential is suspended. |
| `EXPIRED` | The credential has expired. |
| `ISSUER_NOT_AUTHORIZED` | No credential comes from an issuer that is active in an accepted list. |
| `SUBJECT_NOT_ALLOWED` | The profile does not allow the credential's subject type. |
| `POLICY_MISMATCH` | The account has an active credential, and either the profile does not exist, or the issuer category or the level does not meet the profile. |

When several credentials fail, `code` reports the failure of the credential that passed the most checks. `subjectType` is the subject type of the credential that passed. A caller MUST NOT rely on `subjectType` when `ok` is `false`.

### Examples (non-normative)

Example 1: A vault that accepts deposits only from verified accounts and only for verified accounts. The check runs on every deposit and mint. `ERC4626` is OpenZeppelin's implementation of the [ERC-4626](./eip-4626.md) tokenized vault, and `IERC20` is the [ERC-20](./eip-20.md) interface.

```solidity
contract VerifiedVault is ERC4626 {
    IPolicyEngine public immutable engine;
    bytes32 public immutable profileId;

    constructor(IERC20 asset_, IPolicyEngine engine_, bytes32 profileId_)
        ERC20("Verified Vault", "vVLT")
        ERC4626(asset_)
    {
        engine = engine_;
        profileId = profileId_;
    }

    // Assumes the caller is the depositor itself, not a router.
    // See "Intermediated calls" in Security Considerations.
    function _deposit(address caller, address receiver, uint256 assets, uint256 shares)
        internal
        override
    {
        (bool callerOk,,) = engine.verify(caller, profileId);
        require(callerOk, "caller not verified");
        (bool receiverOk,,) = engine.verify(receiver, profileId);
        require(receiverOk, "receiver not verified");
        super._deposit(caller, receiver, assets, shares);
    }
}
```

The vault verifies both the account that pays in and the account that receives the shares. This example does not check share transfers or withdrawals.

Example 2: An account module that pays only verified payees. The check runs in the contract, so whoever chooses the payee cannot bypass it.

```solidity
contract GuardedPayer {
    IPolicyEngine public immutable engine;
    bytes32 public immutable profileId;
    address public immutable owner;

    constructor(IPolicyEngine engine_, bytes32 profileId_, address owner_) {
        engine = engine_;
        profileId = profileId_;
        owner = owner_;
    }

    function pay(IERC20 token, address payee, uint256 amount) external {
        require(msg.sender == owner, "not owner");
        (bool ok,,) = engine.verify(payee, profileId);
        require(ok, "payee not verified");
        require(token.transfer(payee, amount), "transfer failed");
    }
}
```

To check a payer instead, a contract calls `verify(msg.sender, profileId)` in the same way.

Example 3: An off-chain service that checks an account before serving it. `verify` is a view function, so the service calls it through a node and sends no transaction. The service first has the user prove control of the account by signing a challenge. The example uses the ethers library.

```javascript
import { Contract, JsonRpcProvider, getAddress, verifyMessage } from "ethers";

const engine = new Contract(
  ENGINE_ADDRESS,
  ["function verify(address account, bytes32 profileId) view returns (bool ok, bytes32 code, uint8 subjectType)"],
  new JsonRpcProvider(RPC_URL)
);

// `challenge` is a one-time message that the service issued to the user.
// This check is for an externally owned account. A contract account
// would be checked with ERC-1271.
async function signIn(account, challenge, signature) {
  if (verifyMessage(challenge, signature) !== getAddress(account)) {
    throw new Error("signature does not match account");
  }
  const [ok] = await engine.verify(account, PROFILE_ID);
  if (!ok) throw new Error("account not verified");
  return issueSession(account); // for example, a signed token such as a JWT
}
```

The result holds for the block at which it was read. A credential can be suspended or revoked later, so a service that keeps a session open should check again.

The token contract is not involved in any of these checks and needs no change.

### List governance (OPTIONAL)

This standard requires only that each list has one governor address. How that address reaches decisions is left to the deployment. The governor MAY be a contract that several parties control.

The reference implementation includes such a contract, `IssuerListGovernor`. Members vote on changes to a list. A change that tightens the list (suspending or removing an issuer) takes effect as soon as it reaches the threshold. A change that loosens the list (adding or resuming an issuer) waits for a delay after it reaches the threshold, and any member can object during that delay. Any member can also suspend an issuer at once in an emergency, and that suspension lapses unless enough members ratify it within a set period. None of this is part of the required interface.

## Rationale

### Verification outside the token

The token stays unmodified. Each application decides whether to check credentials and which conditions to apply. Two applications can use the same token with different requirements, and an application that needs no check pays no cost for it.

### Separate issuer lists and profiles

An issuer list answers "which issuers are trusted" and is maintained by a governor. A profile answers "what this application accepts". Keeping them apart means that an application can rely on a list it does not manage, for example a list of banks kept by an industry body. When the governor adds or suspends an issuer, every profile that accepts the list follows without any action from the applications.

Issuer lists are kept per jurisdiction or per industry body. An application can accept several lists at once, so that credentials from different jurisdictions are recognized without a single global authority.

### Levels

Levels are comparable only if they mean the same thing. The governor of each issuer list defines what levels 1 to 3 mean for the issuers on that list, and the issuers follow that definition. The definition can be revised over time as identity-checking methods change. How it is agreed and published is outside this standard. As a non-normative guide, levels 1 to 3 correspond broadly to identity assurance levels IAL1 to IAL3 of NIST SP 800-63 and to the low, substantial and high levels of assurance of eIDAS. An application that accepts a list accepts its definition of levels. An application that accepts lists with different definitions can create a separate profile for each.

### Profiles created by applications

This follows the approach of decentralized identity, in which each relying party chooses whom to trust. An application creates a profile and relies on it. Other applications can use the same profile, for example one published for a whole deployment, or create their own if they want different conditions.

Profiles are mutable so that an application can change its requirements, and any contracts that reference the profile do not need to be redeployed. The consequence for applications that use someone else's profile is described in Security Considerations.

### Holder consent at issuance

A credential is public and links an account to an issuer. The consent signature serves two purposes. It shows that the applicant controls the account, so the issuer binds the credential to the right address. And because any address can issue in its own name, it prevents a credential from being attached to an account without its holder taking part.

### Non-transferable tokens

A credential describes one account, so it must not move to another. The registry rejects transfers. It still implements ERC-721 and reports each credential as locked under ERC-5192, so that existing wallets and explorers can display a credential and show that it cannot be transferred.

### Operators

The address on an issuer list identifies the institution. Operator keys do the daily issuing and can be rotated without changing the list.

### Optional governance

The standard requires one governor address per list and nothing more. A single institution, a multi-signature account or a purpose-built voting contract can all fill that role. Deployments differ in who should decide and how, so those rules are left out of the required interface.

### Relation to existing proposals

**ERC-3643.** ERC-3643 binds identity rules to a token and enforces them on every transfer. This proposal takes the same idea of trusted issuers and places it outside any token, so that the check is made by the application and not by the token.

**Ethereum Attestation Service.** EAS is a general store for attestations. It does not say which attesters an application should trust, and it has no shared way to check a holder against a set of requirements. An application that uses it has to decide both for itself.

**[ERC-8419](./eip-8419.md).** ERC-8419 is an assertion framework for AI agents. Anyone can issue, and each relying party chooses which issuers it trusts. This standard has a different focus: identity checks in financial applications. Such applications need an Issuer List Registry, where a governor maintains the list of issuers, so that applications can rely on the same list instead of keeping their own.

**Verifiable credentials.** W3C Verifiable Credentials and OpenID for Verifiable Credentials are presented off-chain and verified by the application, so a contract cannot read them during a transaction. This standard gives contracts a check they can call on-chain. The two are complementary: the same issuer can issue both.

## Backwards Compatibility

No backward compatibility issues were found. Credentials are ERC-721 tokens that report themselves as locked under ERC-5192, so existing wallets and explorers can display them. No change is required to any token contract.

## Reference Implementation

A reference implementation consists of a Credential Registry, an Issuer List Registry, a Policy Engine and a multi-party list governor. It will be added in a later revision under `../assets/eip-####/`.

## Security Considerations

**Identity, not provenance.** `verify` reports that an account holds a credential from a listed issuer. It says nothing about where the account's funds came from. Tokens can pass through accounts that hold no credential before they reach a verified one.

**A credential is not proof of conduct or intent.** A credential shows that a listed institution has identified the account holder. It does not show that the holder acts honestly, or that the holder is the counterparty a user meant to deal with. As with bank accounts, an account that holds a credential can be lent or sold. This standard does not address that.

**Mutable profiles.** A profile is controlled by its admin. An application that relies on someone else's profile trusts that admin not to weaken it. `version` and the `ProfileUpdated` event let an application detect a change. An application that cannot accept this should create its own profile.

**Governor power.** A governor can suspend or remove an issuer, which at once invalidates every credential of that issuer for all profiles that accept the list. A compromised or colluding governor can also add an untrustworthy issuer. Applications should know who governs each list they accept.

**Operator keys.** An operator can issue, suspend and revoke credentials in its issuer's name. If an operator key is compromised, the issuer disables it with `setOperator(key, false)`, and the issuer list does not change. Credentials that the key issued before that remain valid until the issuer revokes them. An operator cannot appoint other operators.

**Scope of consent.** The holder's signature covers the holder, the issuer, the subject type, the level, a request identifier and a deadline. It does not cover `expiresAt` or `attrs`, and it is not required for later changes by the issuer, such as renewal or suspension. A signature cannot be reused: it names one issuer and one request identifier, it expires at the deadline, and the EIP-712 domain binds it to one registry on one chain.

**Reissue.** `reissue` needs no signature from the old account, so that a holder who has lost access can recover. The new account still has to sign consent, as for any issuance. An issuer that reissues wrongly moves an identity to another account. This relies on the issuer's own process.

**Several credentials on one account.** An account can hold credentials from several issuers. `verify` returns the first one that passes, in the order of the profile's accepted lists and of the issuers in each list. The order of issuers in a list can change when an issuer is removed. If those credentials have different subject types, the `subjectType` returned depends on that order, so an application should not assume it is stable.

**Intermediated calls.** When an application is reached through a router or aggregator, `msg.sender` is the intermediary, not the user. An application that verifies `msg.sender` then checks the wrong account. It should verify the account that initiates the action and authenticate how that account is passed to it.

**Changes to level definitions.** A credential's level reflects the definition in force when it was issued. When a governor revises its definition, existing credentials keep their recorded level until the issuer renews, reissues or revokes them. A governor that needs the change to apply at once can require its issuers to reissue affected credentials.

**AI agent credentials.** An issuer SHOULD issue a credential with subject type 3 only to an agent whose responsible party it has identified. The responsible party is not recorded on-chain. The consent signature comes from the agent's own key and does not show that the responsible party agreed. An issuer SHOULD obtain that party's consent through its own channels, and SHOULD suspend or revoke the credential when the party's standing with the issuer changes.

**On-chain data.** Credentials are public. Issuers MUST NOT place personal data in `attrs` or in any other on-chain field.

**Upgradeability.** This standard defines interfaces and does not require upgradeability. A Policy Engine's registry addresses are set once, but if the registries behind those addresses are upgradeable, their behavior can still change. An application that relies on an upgradeable deployment should take into account who can upgrade each component.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
