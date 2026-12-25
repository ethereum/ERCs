# Example documents

Documents of static environments as the transport `https-json`, version 1, serves them. All names, places and texts are invented.

| File | Shows |
|---|---|
| `m1/descriptor.json` | a descriptor document. Its SHA-256 digest is `0x120c1e164d400a9a73fa84cf5b262581877dba828f8a442609b9a8e288a3f0b6` |
| `m1/entry.json` | a query-free entry: a showcase batch that is complete |
| `m1/place/front.json` | a place that only leads on |
| `m1/place/sample-street.json` | content, and a link into another environment |
| `m1/place/artist-vale.json`, `m1/place/artist-vale.exits.2.json` | a list of links in two pages of one view, and a relation type given as a URI |
| `m2/descriptor.json`, `m2/entry.json` | a second environment in the same resolver; its entry is a sample |
| `m2/place/map-1908.json` | the target of the link from `m1`, a link back, and a hint where to ask about posting |
| `m2/place/reading-room.json` | a readable summary, a restricted body and a visible exit together |
| `m4/place/stale.json`, `m4/place/stale.exits.2.json` | two pages that belong to different views: the list is discarded |
| `m4/place/empty-sample.json` | an empty sample: nothing can be concluded about exits |
| `m4/place/closed-stack.json` | a place that needs admission |

The environments `m1` and `m2` share a resolver. `m4` is published in another resolver.
