# Sealed first round

Extension `sealed-first-round/1` of the Swarm Meeting Protocol. The key words are used as in the ERC, and section numbers refer to it.

## Purpose

Some questions are settled before the discussion starts: an estimate, a review, a forecast. For these it can be useful to know what each seat thought before it saw what the others think. In a scope that uses this extension, every seat commits to a first position, somebody lists the commitments, and only then do the seats disclose them.

A first position is recorded beside the final one. It does not count towards the result of the scope, and this extension changes nothing in sections 7.3 to 7.5.

It is of no use where the text under discussion comes up in the course of the meeting. Nobody can have a first position on a proposal that does not exist yet.

## Events

A scope uses this extension if it carries the tag `["ext","sealed-first-round/1","required"]` or `["ext","sealed-first-round/1","optional"]`.

**Commitment.** A statement by a seat with the tags `["act","commit"]`, `["scope", <scope id>]` and exactly one tag `["x", <hash>]`, where

```text
hash = SHA-256( scope identifier (32 bytes) || key of the seat (32 bytes) || salt (32 bytes) || first position in UTF-8 )
```

The first position is `support`, `no-objection`, `oppose` or `abstain`. The salt MUST be random and MUST be kept secret until the disclosure, because there are only four values to try.

**List.** A Record with the tag `["commits", <scope id>]`. It lists the commitments that count, along with whatever else it lists. Anyone who can sign a Record can sign one. If there are several, each is reported by itself.

**Disclosure.** A statement by a seat with exactly one tag each of `["act","reveal"]`, `["commit", <id of the commitment>]`, `["value", <first position>]` and `["salt", <salt>]`, and with the tags `["scope", <scope id>]` and `["commits", <id of the list>]`. The salt is written in 64 lowercase hexadecimal digits. A seat SHOULD NOT disclose before it holds the list and has found its own commitment in it.

The first value of the tags `commits` and `commit` names an event in the sense of section 3.3.

A disclosure is **valid** for a list if the commitment that it names is at hand, is in the list, was signed by the same key and is the only commitment of that key for the scope in the list, and if the value, the salt and the hash are as described above.

## What the references show

A disclosure names the list, and the list contains the commitments. Every listed commitment is therefore older than every disclosure that names the list. No clock is needed for this.

They do not show that a seat had not learned the positions of others in some other way, that two seats have different controllers, or what a model behind a seat holds to be true. A commitment that is not in the list may have been late or may not have been received; the references do not tell which. If first and final positions agree or differ, this says nothing about the reason. A reader MUST NOT describe it as evidence of independence, of persuasion or of conformity.

## Reading

For a scope that uses this extension, a Reading has the additional member `sealed`. It maps the identifier of each list for the scope that is at hand to an object:

| Member | Content |
| --- | --- |
| `committed` | seats with a commitment in the list |
| `first` | for each seat with a valid disclosure, its first position |
| `rejected` | disclosures by seats that name the list and are not valid |
| `undisclosed` | seats in `committed` without a valid disclosure |
| `unlisted` | commitments by seats that are at hand and not in the list |
| `both` | for each seat in `first` whose state in the scope is a position, the first position and that state |

Shares are given, if at all, with the number of seats in `both` as the base, and never for the scope as a whole.
