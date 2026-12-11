# ERC-8395 test vectors

Section references refer to [ERC-8395](../../ERCS/erc-8395.md).

The fixed private keys are public and must not hold assets:

| Role | Private key | `keyid` |
| --- | --- | --- |
| Root | `0x0000000000000000000000000000000000000000000000000000000000000002` | `eip155:1:0x2b5ad5c4795c026514f8317c7a215e218dccd6cf` |
| Delegate A | `0x0000000000000000000000000000000000000000000000000000000000000003` | `eip155:1:0x6813eb9362372eef6200f3b1dbc3f819671cba69` |
| Delegate B | `0x0000000000000000000000000000000000000000000000000000000000000004` | `eip155:1:0x1eff47bc3a10a45d4b230b5d10e37751fe6aa718` |

The clock is `1700000001`, skew is 30 seconds, the effective origin is `https://api.example`, all three accounts have no code, replay state is empty, scope processing is supported, the route explicitly permits Delegated Request Signatures, accepts Non-Replayable and Replayable signatures, and requires `resource:read`, and Principal policy accepts Root. Neither a route request-validity maximum nor a grant-validity maximum is configured. The registry reports `(false, 7)` for Root and `(false, 3)` for Delegate A.

## EIP-712 grant vectors

JSON grant values below show the full EIP-712 signing data, including fields reconstructed from the chain rather than transmitted in CBOR.

`g0` is Root to Delegate A:

```json
{"issuer":"eip155:1:0x2b5ad5c4795c026514f8317c7a215e218dccd6cf","delegate":"eip155:1:0x6813eb9362372eef6200f3b1dbc3f819671cba69","audienceScopes":[{"audience":"https://api.example","scopes":["resource:read","resource:write"]},{"audience":"https://backup.example","scopes":["resource:read"]}],"id":"0x1111111111111111111111111111111111111111111111111111111111111111","epoch":7,"validAfter":1699999000,"validUntil":1700003600,"maxRequestValiditySeconds":60,"remainingDelegations":2,"delegateProfile":"erc8128","requiredComponents":["@authority"],"parentGrantHash":"0x0000000000000000000000000000000000000000000000000000000000000000"}
```

```text
domainSeparator = 0x81f36502e0c2dc373965d1d7e53c4cd7a15510bd26a776749142c2e6a1b29ecf
structHash_g0 = 0x529983268ec163a9437017cd804e3cba723dd7c57e612b1f44f9e7b4361283cd
B_g0 = 0x190181f36502e0c2dc373965d1d7e53c4cd7a15510bd26a776749142c2e6a1b29ecf529983268ec163a9437017cd804e3cba723dd7c57e612b1f44f9e7b4361283cd
digest_g0 = 0x06918bd1558aa49f9829121b7a9386d14b71f66fc7227c00e29c5418cf5eae34
signature_g0 = 0x3dd9adfb608ec0466b61389b3931deac2a58499d5359a2cebb22e2c7f5bc6fd8249ab8d5a1f8249930ed98aecf28b0739ce4a0c4d8fad095a76e60a7bc7e73a21b
```

`g1` is Delegate A to Delegate B:

```json
{"issuer":"eip155:1:0x6813eb9362372eef6200f3b1dbc3f819671cba69","delegate":"eip155:1:0x1eff47bc3a10a45d4b230b5d10e37751fe6aa718","audienceScopes":[{"audience":"https://api.example","scopes":["resource:read"]}],"id":"0x2222222222222222222222222222222222222222222222222222222222222222","epoch":3,"validAfter":1699999500,"validUntil":1700001800,"maxRequestValiditySeconds":60,"remainingDelegations":1,"delegateProfile":"erc8128","requiredComponents":["@method"],"parentGrantHash":"0x06918bd1558aa49f9829121b7a9386d14b71f66fc7227c00e29c5418cf5eae34"}
```

```text
structHash_g1 = 0xa124ff109bae3bf1045ee8264d8673eb037fcd241c7c8c5458db53e6dc155b70
B_g1 = 0x190181f36502e0c2dc373965d1d7e53c4cd7a15510bd26a776749142c2e6a1b29ecfa124ff109bae3bf1045ee8264d8673eb037fcd241c7c8c5458db53e6dc155b70
digest_g1 = 0xb2a886440edfd6e8c409fdd888b647692b2b42853c8f393bc3a1d974ecde863a
signature_g1 = 0x6689db4093c4c6a2d3e24b7739051ba73a0a35793e0e14f200356ed3c935c2973dc0588e71efb1ca81710f47b64dd841cd4644f0409935549ac79c2edfa32e671c
```

Each mutation of `g0` below yields the listed `structHash`, with arrays hashed in their signed order:

| Mutation of `g0` | `structHash` |
| --- | --- |
| Give the `https://backup.example` entry no tokens; an empty array hashes as `keccak256("")` | `0x3db0a1d57435745537de56bc08e34efd0682166e4cee6f34e3233e847fc262ab` |
| Append a third entry, `https://third.example` with no tokens | `0x935aafae84d18d17004ccd475d2cc2c5739507cff4f39251a0fb818af2a63b20` |
| Place that third entry first, before the two entries of `g0` | `0x02b233d67019685e26d05d3eaf3184ec9ec9bb10dd51e3dc0ff8dc06a2429a8f` |
| Swap the two tokens of the `https://api.example` entry | `0xe64c9d5a959a828e7e755a53d7c88e7b0642b058a4931d0e1d99c04b253e100e` |
| Give `requiredComponents` no entries | `0xbbe5ff4ae9aa964a98f15c830d02d8ef75913cc60ceb6f64680d76afc96d7491` |
| Hashing only, as such a grant is invalid: one entry whose `audience` and only token are empty strings, and one empty-string required component | `0xdd228e3ae13d11ce2a9aa74a23bb5073a2afd236c7c6a751d28f43aae3f016f1` |

## Single-link request vector

The `g0` Byte Sequence is 333 bytes. Its exact uninterrupted base64 value is:

```text
jHgzZWlwMTU1OjE6MHgyYjVhZDVjNDc5NWMwMjY1MTRmODMxN2M3YTIxNWUyMThkY2NkNmNmeDNlaXAxNTU6MToweDY4MTNlYjkzNjIzNzJlZWY2MjAwZjNiMWRiYzNmODE5NjcxY2JhNjmCgnNodHRwczovL2FwaS5leGFtcGxlgm1yZXNvdXJjZTpyZWFkbnJlc291cmNlOndyaXRlgnZodHRwczovL2JhY2t1cC5leGFtcGxlgW1yZXNvdXJjZTpyZWFkWCAREREREREREREREREREREREREREREREREREREREREREQcaZVPtGBplU/8QGDwCZ2VyYzgxMjiBakBhdXRob3JpdHlYQT3ZrftgjsBGa2E4mzkx3qwqWEmdU1mizrsi4sf1vG/YJJq41aH4JJkw7Ziuzyiwc5zkoMTY+tCVp25gp7x+c6Ib
```

For readability, `<G0>` in the following HTTP and signature-base blocks means the exact base64 bytes above. It must be substituted before parsing, transmission, hashing, or signing; the angle brackets are not part of the vector.

The complete request is:

```http
GET /resource?x=1 HTTP/1.1
Host: api.example
ERC-8128-Delegation: g0=:<G0>:
Signature-Input: request=("@scheme" "@authority" "@method" "@path" "@query" "erc-8128-delegation";sf);created=1700000000;expires=1700000060;nonce="ASNFZ4mrze8QMlR2mLrc_g";keyid="eip155:1:0x6813eb9362372eef6200f3b1dbc3f819671cba69";tag="erc8128-delegated"
Signature: request=:Rtcx69BudfJo1+NA13iVFz6crsN4V4n0nRYZ/eTnyt4XRCc31Y8vIOBNTWixsai0TydFT6222YvheGHC/k3mSxw=:
```

The exact 818-byte signature base is:

```text
"@scheme": https
"@authority": api.example
"@method": GET
"@path": /resource
"@query": ?x=1
"erc-8128-delegation";sf: g0=:<G0>:
"@signature-params": ("@scheme" "@authority" "@method" "@path" "@query" "erc-8128-delegation";sf);created=1700000000;expires=1700000060;nonce="ASNFZ4mrze8QMlR2mLrc_g";keyid="eip155:1:0x6813eb9362372eef6200f3b1dbc3f819671cba69";tag="erc8128-delegated"
```

```text
H_request_g0 = 0xd530d9ae0f8380e79fecd4029d5c93da8ebc3cafcd62f0ee84e3c8e8014bd89b
S_request_g0 = 0x46d731ebd06e75f268d7e340d77895173e9caec3785789f49d1619fde4e7cade17442737d58f2f20e04d4d68b1b1a8b44f27454fadb6d98be17861c2fe4de64b1c
```

The expected Principal is Root and Signer is Delegate A. The request is Request-Bound and Non-Replayable, and only Delegate A's nonce is consumed.

## Depth-two request vector

The `g1` Byte Sequence is 257 bytes. Its exact uninterrupted base64 value is:

```text
jHgzZWlwMTU1OjE6MHgxZWZmNDdiYzNhMTBhNDVkNGIyMzBiNWQxMGUzNzc1MWZlNmFhNzE4gYJzaHR0cHM6Ly9hcGkuZXhhbXBsZYFtcmVzb3VyY2U6cmVhZFggIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIDGmVT7wwaZVP4CBg8AWdlcmM4MTI4gWdAbWV0aG9kWCAGkYvRVYqkn5gpEht6k4bRS3H2b8cifADinFQYz16uNFhBZonbQJPExqLT4kt3OQUbpzoKNXk+DhTyADVu08k1wpc9wFiOce+xyoFxD0e2TdhBzUZE8ECZNVSax5wu36MuZxw=
```

This vector uses the exact `g0` Byte Sequence above, followed by `g1`. In the following blocks, `<G0>` and `<G1>` must be substituted with their exact displayed base64 bytes before processing.

```http
GET /resource?x=1 HTTP/1.1
Host: api.example
ERC-8128-Delegation: g0=:<G0>:, g1=:<G1>:
Signature-Input: request=("@scheme" "@authority" "@method" "@path" "@query" "erc-8128-delegation";sf);created=1700000000;expires=1700000060;nonce="RERERERERERERERERERERA";keyid="eip155:1:0x1eff47bc3a10a45d4b230b5d10e37751fe6aa718";tag="erc8128-delegated"
Signature: request=:AzDuQjk6Jpdh5G/O5bhzAyNSKjSi582wQoy5tlsVm7AHHTxExugfufQOZA0et7nExkudKWl8fJkYG4uZlOkXKhs=:
```

The exact 1169-byte signature base is:

```text
"@scheme": https
"@authority": api.example
"@method": GET
"@path": /resource
"@query": ?x=1
"erc-8128-delegation";sf: g0=:<G0>:, g1=:<G1>:
"@signature-params": ("@scheme" "@authority" "@method" "@path" "@query" "erc-8128-delegation";sf);created=1700000000;expires=1700000060;nonce="RERERERERERERERERERERA";keyid="eip155:1:0x1eff47bc3a10a45d4b230b5d10e37751fe6aa718";tag="erc8128-delegated"
```

```text
H_request_g1 = 0xf5dd34561b768c530a690753d5ba78a674b2d908165eefcf5a046512b182f360
S_request_g1 = 0x0330ee42393a269761e46fcee5b8730323522a34a2e7cdb0428cb9b65b159bb0071d3c44c6e81fb9f40e640d1eb7b9c4c64b9d29697c7c99181b8b9994e9172a1b
```

The expected Principal is Root and Signer is Delegate B. Effective Audience is `https://api.example`, Effective Scopes at `https://api.example` contain `resource:read`, Effective Components contain `@authority` and `@method`, and only Delegate B's nonce is consumed.

## P-256 leaf vector

This vector requires Section 3.5 support and an explicitly enabled delegated route. It uses the same clock, Root, and registry state as above. The public fixture private key is `0x0000000000000000000000000000000000000000000000000000000000000006` on P-256 (not secp256k1). Its public JWK is the RFC 7638 thumbprint input:

```json
{"crv":"P-256","kty":"EC","x":"sBoXKnakYCyS0yQsuJfd4wJMdA3rshW0xrCq6Twikak","y":"6FwQdDI32tVv7A4t-6cDeRwA93Acfha9_XxIU4_Hf-I"}
```

Its SHA-256 JWK Thumbprint URI is:

```text
urn:ietf:params:oauth:jwk-thumbprint:sha-256:uhdbksqePVMcTx2Fvr5RY78RjuSE2bd16nNAkdfZ36I
```

The grant `p0` is signed by Root:

```json
{"issuer":"eip155:1:0x2b5ad5c4795c026514f8317c7a215e218dccd6cf","delegate":"{\"crv\":\"P-256\",\"kty\":\"EC\",\"x\":\"sBoXKnakYCyS0yQsuJfd4wJMdA3rshW0xrCq6Twikak\",\"y\":\"6FwQdDI32tVv7A4t-6cDeRwA93Acfha9_XxIU4_Hf-I\"}","audienceScopes":[{"audience":"https://api.example","scopes":["resource:read"]}],"id":"0x3333333333333333333333333333333333333333333333333333333333333333","epoch":7,"validAfter":1699999000,"validUntil":1700003600,"maxRequestValiditySeconds":60,"remainingDelegations":2,"delegateProfile":"ecdsa-p256-sha256","requiredComponents":["@authority"],"parentGrantHash":"0x0000000000000000000000000000000000000000000000000000000000000000"}
```

```text
structHash_p0 = 0xb0ccd0687c8d924044182cfc99fd150500e143578f236ca69fe2c773a8e5add6
B_p0 = 0x190181f36502e0c2dc373965d1d7e53c4cd7a15510bd26a776749142c2e6a1b29ecfb0ccd0687c8d924044182cfc99fd150500e143578f236ca69fe2c773a8e5add6
digest_p0 = 0x9076f9d9e2fa7fb6129100dc1d14718da13940627aa8eca15c02c1dca3693a37
signature_p0 = 0xc16401336e5d01df839c789a369e5e1958f851a352795f4fd59ed7ef8ad63ade49728343ded128b2430985fa22e888aaee0e7098f711853cbc9f63a901f8c4a11c
```

Its 364-byte CBOR link has this exact base64 encoding; `<P0>` below must be replaced with this value:

```text
jHgzZWlwMTU1OjE6MHgyYjVhZDVjNDc5NWMwMjY1MTRmODMxN2M3YTIxNWUyMThkY2NkNmNmeH57ImNydiI6IlAtMjU2Iiwia3R5IjoiRUMiLCJ4Ijoic0JvWEtuYWtZQ3lTMHlRc3VKZmQ0d0pNZEEzcnNoVzB4ckNxNlR3aWthayIsInkiOiI2RndRZERJMzJ0VnY3QTR0LTZjRGVSd0E5M0FjZmhhOV9YeElVNF9IZi1JIn2BgnNodHRwczovL2FwaS5leGFtcGxlgW1yZXNvdXJjZTpyZWFkWCAzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMwcaZVPtGBplU/8QGDwCcWVjZHNhLXAyNTYtc2hhMjU2gWpAYXV0aG9yaXR5WEHBZAEzbl0B34OceJo2nl4ZWPhRo1J5X0/VntfvitY63klyg0Pe0SiyQwmF+iLoiKruDnCY9xGFPLyfY6kB+MShHA==
```

```http
GET /resource?x=1 HTTP/1.1
Host: api.example
ERC-8128-Delegation: g0=:<P0>:
Signature-Input: request=("@scheme" "@authority" "@method" "@path" "@query" "erc-8128-delegation";sf);created=1700000000;expires=1700000060;nonce="VVVVVVVVVVVVVVVVVVVVVQ";keyid="urn:ietf:params:oauth:jwk-thumbprint:sha-256:uhdbksqePVMcTx2Fvr5RY78RjuSE2bd16nNAkdfZ36I";tag="erc8128-delegated"
Signature: request=:pPv30AltqdJ+kzOFaXi1khdFjyuwrb6ZsHwOAZgD+uMcyt5UFs7jA+xlvmsdWvm9JvROSqI8mXQJNZwAQHSEaw==:
```

The exact 899-byte signature base, with LF separators and no trailing LF, is:

```text
"@scheme": https
"@authority": api.example
"@method": GET
"@path": /resource
"@query": ?x=1
"erc-8128-delegation";sf: g0=:<P0>:
"@signature-params": ("@scheme" "@authority" "@method" "@path" "@query" "erc-8128-delegation";sf);created=1700000000;expires=1700000060;nonce="VVVVVVVVVVVVVVVVVVVVVQ";keyid="urn:ietf:params:oauth:jwk-thumbprint:sha-256:uhdbksqePVMcTx2Fvr5RY78RjuSE2bd16nNAkdfZ36I";tag="erc8128-delegated"
```

```text
SHA256_request_p0 = 0xdd31a5d523cd004778b97006db09b229c783a2580dc4403f618073de91dbba9c
S_request_p0 = 0xa4fbf7d0096da9d27e9333856978b59217458f2bb0adbe99b07c0e019803fae31ccade5416cee303ec65be6b1d5af9bd26f44e4aa23c997409359c004074846b
```

The expected Principal is Root; the Signer is identified by the displayed JWK Thumbprint URI. Only its nonce is consumed. Grant-proof verification and registry status checks remain required; the leaf requires no Account classification or callback.

| Mutation or state | Expected result |
| --- | --- |
| Present the vector to a verifier without P-256 support | `unsupported_delegate_profile` before cryptography |
| Supply non-canonical JWK serialization, duplicate or additional members, private key material, or a key inconsistent with its algorithm | `bad_delegation_field` |
| Use a malformed request `keyid` | `invalid_keyid` |
| Use a JWK as `g0.issuer` | `bad_delegation_field` |
| Use a symmetric algorithm or key | `bad_delegation_field` |
| Name an unsupported registered asymmetric algorithm or key type | `unsupported_delegate_profile` |
| Supply a non-String `alg` or name a different algorithm | `unsupported_algorithm`; no Ethereum fallback |
| Add `alg="ecdsa-p256-sha256"` to this request and re-sign it | Valid; the grant already supplies the same algorithm |
| Add `alg="ecdsa-p256-sha256"` to an Ethereum Account leaf candidate | `unsupported_algorithm`; no P-256 fallback |
| Replace request `keyid` with a different valid JWK Thumbprint URI | `delegate_mismatch` |
| Replace the grant's delegate key and update the request `keyid` accordingly, re-sign the grant, and retain the original request signature | `bad_signature` |
| Supply DER encoding, append a recovery byte, or sign an ERC-191 hash or a double SHA-256 hash instead of `M` under Section 3.5 | `bad_signature` |
| Replace the valid request signature's `s` with `n - s`, where `n` is the P-256 group order | Valid proof; the same nonce still authenticates at most once |
| Submit the vector concurrently twice | Exactly one request authenticates; the other yields `nonce_reused` |
| Revoke `p0.id` or advance Root's epoch | `authorization_revoked` or `authorization_epoch_mismatch` |

For Replayable coverage, re-sign the request without `nonce`: it authenticates as Replayable, and no nonce is consumed.

For early-invalidation coverage under Section 4.3, reissue `p0` with `maxRequestValiditySeconds=300` and re-sign it, then sign the request without `nonce` and with `expires=1700000300`. The verifier accepts Replayable signatures valid for up to 300 seconds and implements both ERC-8128 mechanisms. Each invalidation request below is sent to the verifier's invalidation endpoint at `https://api.example` and, unless stated, carries a Request-Bound Delegated Request Signature by the same key under the reissued `p0`. Each row starts from empty invalidation state.

| Request or state | Expected result |
| --- | --- |
| Present the 300-second Replayable request to a verifier that implements no early invalidation | `request_validity_too_long` |
| Send `{"message_hash": H}`, where `H` is the ERC-8128 hash of the Replayable request's signature base | HTTP 200; the Replayable request then yields `signature_invalidated`, also with its `s` replaced by `n - s` |
| Send `{"not_before": 1700000001}` | HTTP 200; the Replayable request then yields `signature_invalidated` |
| Send `{"not_before": 1700000001}` with a signature that omits `content-digest` | `insufficient_coverage`; the Replayable request still authenticates |
| Send `{"not_before": 1700000001}` after `p0.id` is revoked | `authorization_revoked`; invalidation state is unchanged |
| Send `{"not_before": 1700000001}` in a direct ERC-8128 request signed by Root | HTTP 200; the Replayable request still authenticates, as its `keyid` is the Delegate's |

## JWK redelegation vector

This chain uses the existing `p0` as `g0`: Root → Delegate C (P-256) → Delegate D (Ed25519) → Delegate E (P-256). Delegate C uses the P-256 private scalar from the preceding vector; Delegate D uses the 32-byte seed `0x0000000000000000000000000000000000000000000000000000000000000007`; Delegate E uses P-256 private scalar `0x0000000000000000000000000000000000000000000000000000000000000008`. All fixture keys are public. Clock, route, Root, and registry state match the previous vectors. Both child grants inherit Root as their Revocation Account and epoch 7.

`q1` is issued by Delegate C, using the profile and key authorized in `p0`:

```json
{"issuer":"urn:ietf:params:oauth:jwk-thumbprint:sha-256:uhdbksqePVMcTx2Fvr5RY78RjuSE2bd16nNAkdfZ36I","delegate":"{\"crv\":\"Ed25519\",\"kty\":\"OKP\",\"x\":\"PuKopyg8sv1yiUPaoSfvCeSDBxqLS8aZukUi8JsUz94\"}","audienceScopes":[{"audience":"https://api.example","scopes":["resource:read"]}],"id":"0x4444444444444444444444444444444444444444444444444444444444444444","epoch":7,"validAfter":1699999000,"validUntil":1700003600,"maxRequestValiditySeconds":60,"remainingDelegations":1,"delegateProfile":"ed25519","requiredComponents":["@authority"],"parentGrantHash":"0x9076f9d9e2fa7fb6129100dc1d14718da13940627aa8eca15c02c1dca3693a37"}
```

```text
structHash_q1 = 0x86ba1938980ad82fc24ba9ce7a85c5de39ccfe97cded6fa6b09968273f2c145e
B_q1 = 0x190181f36502e0c2dc373965d1d7e53c4cd7a15510bd26a776749142c2e6a1b29ecf86ba1938980ad82fc24ba9ce7a85c5de39ccfe97cded6fa6b09968273f2c145e
digest_q1 = 0x0e9b33ebb4e37986b080424da47f55718839f411978283645b486d221e3f1779
signature_q1 = 0xce02f19dac426b63cf4e1d8d7bc0f78e58e4117c211b2d882af3d4765fc310e0af7f5fe51d1f31afd1107f8b6c281461a5c3f92be60c3e5388a8a6c87ffa26aa
registryHandle_q1 = 0x040f13b368887c459cf2f985b1bc73446ec246a83c23037979987a87dcbf2ccc
```

Its 286-byte CBOR link has the following exact base64 value, substituted for `<Q1>` below:

```text
i3hPeyJjcnYiOiJFZDI1NTE5Iiwia3R5IjoiT0tQIiwieCI6IlB1S29weWc4c3YxeWlVUGFvU2Z2Q2VTREJ4cUxTOGFadWtVaThKc1V6OTQifYGCc2h0dHBzOi8vYXBpLmV4YW1wbGWBbXJlc291cmNlOnJlYWRYIEREREREREREREREREREREREREREREREREREREREREREGmVT7RgaZVP/EBg8AWdlZDI1NTE5gWpAYXV0aG9yaXR5WCCQdvnZ4vp/thKRANwdFHGNoTlAYnqo7KFcAsHco2k6N1hAzgLxnaxCa2PPTh2Ne8D3jljkEXwhGy2IKvPUdl/DEOCvf1/lHR8xr9EQf4tsKBRhpcP5K+YMPlOIqKbIf/omqg==
```

`q2` is issued by Delegate D, using the profile and key authorized in `q1`:

```json
{"issuer":"urn:ietf:params:oauth:jwk-thumbprint:sha-256:ts1eTI_oZYXecqXBULbizrUm9_vtL32WjRh2-lHeOZ8","delegate":"{\"crv\":\"P-256\",\"kty\":\"EC\",\"x\":\"Ytl3nb7psFNAQnQtOrVMrcHSOJgPzpfbtN2dwdtvs5M\",\"y\":\"rVrMvZHp2CRP8V13EWfO4KLtUfa752p42lQKag8JlX4\"}","audienceScopes":[{"audience":"https://api.example","scopes":["resource:read"]}],"id":"0x5555555555555555555555555555555555555555555555555555555555555555","epoch":7,"validAfter":1699999000,"validUntil":1700003600,"maxRequestValiditySeconds":60,"remainingDelegations":0,"delegateProfile":"ecdsa-p256-sha256","requiredComponents":["@authority"],"parentGrantHash":"0x0e9b33ebb4e37986b080424da47f55718839f411978283645b486d221e3f1779"}
```

```text
structHash_q2 = 0x4a5407e38317052ca05370e5e700ef1d7fbba931830ba81f6e6a1858d77c7481
B_q2 = 0x190181f36502e0c2dc373965d1d7e53c4cd7a15510bd26a776749142c2e6a1b29ecf4a5407e38317052ca05370e5e700ef1d7fbba931830ba81f6e6a1858d77c7481
digest_q2 = 0x1b2f4af9518d96861567ebd0cf309df2f75db25d17e68789d68cb96e859aa5ca
signature_q2 = 0x89825a7f77bcdc1753655ab38b697107f4f2f5787760d3d9358b10ecb67a091acfb5d5c0215bb519db7ae6026b4427ec39fb8d959765c4d9864aa2ce07fa6c09
registryHandle_q2 = 0xb263dc754057d67f6634bcdefdebb8433b88e7942dc91d2d728184d458a0e62f
```

Its 343-byte CBOR link has the following exact base64 value, substituted for `<Q2>` below:

```text
i3h+eyJjcnYiOiJQLTI1NiIsImt0eSI6IkVDIiwieCI6Ill0bDNuYjdwc0ZOQVFuUXRPclZNcmNIU09KZ1B6cGZidE4yZHdkdHZzNU0iLCJ5IjoiclZyTXZaSHAyQ1JQOFYxM0VXZk80S0x0VWZhNzUycDQybFFLYWc4SmxYNCJ9gYJzaHR0cHM6Ly9hcGkuZXhhbXBsZYFtcmVzb3VyY2U6cmVhZFggVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVUaZVPtGBplU/8QGDwAcWVjZHNhLXAyNTYtc2hhMjU2gWpAYXV0aG9yaXR5WCAOmzPrtON5hrCAQk2kf1VxiDn0EZeCg2RbSG0iHj8XeVhAiYJaf3e83BdTZVqzi2lxB/Ty9Xh3YNPZNYsQ7LZ6CRrPtdXAIVu1Gdt65gJrRCfsOfuNlZdlxNmGSqLOB/psCQ==
```

`<P0>` retains the exact encoding from the P-256 leaf vector. Delegate E signs the HTTP request covering the complete chain:

```http
GET /resource?x=1 HTTP/1.1
Host: api.example
ERC-8128-Delegation: g0=:<P0>:, g1=:<Q1>:, g2=:<Q2>:
Signature-Input: request=("@scheme" "@authority" "@method" "@path" "@query" "erc-8128-delegation";sf);created=1700000000;expires=1700000060;nonce="ZmZmZmZmZmZmZmZmZmZmZg";keyid="urn:ietf:params:oauth:jwk-thumbprint:sha-256:dua6RYkNcqxX7xRiMQ5XZyMedBizg7y9jkqbcMKgldM";tag="erc8128-delegated"
Signature: request=:y8NPgflU9l+h6deZeRpy4ISq5DyKDfa4epHv5P+VMAmuvGu5WdkSAORqblGB5pxDRWPzC+ZNYADPWK71xPYn5w==:
```

The exact 1757-byte signature base uses LF separators and no trailing LF:

```text
"@scheme": https
"@authority": api.example
"@method": GET
"@path": /resource
"@query": ?x=1
"erc-8128-delegation";sf: g0=:<P0>:, g1=:<Q1>:, g2=:<Q2>:
"@signature-params": ("@scheme" "@authority" "@method" "@path" "@query" "erc-8128-delegation";sf);created=1700000000;expires=1700000060;nonce="ZmZmZmZmZmZmZmZmZmZmZg";keyid="urn:ietf:params:oauth:jwk-thumbprint:sha-256:dua6RYkNcqxX7xRiMQ5XZyMedBizg7y9jkqbcMKgldM";tag="erc8128-delegated"
```

```text
SHA256_request_q2 = 0x5294d565fba8859deab1b938600e8b6c598293a0a49f98ff50800a4157921da3
S_request_q2 = 0xcbc34f81f954f65fa1e9d799791a72e084aae43c8a0df6b87a91efe4ff953009aebc6bb959d91200e46a6e5181e69c434563f30be64d6000cf58aef5c4f627e7
```

The expected Principal is Root, and the Signer is identified by Delegate E's JWK Thumbprint URI. Only Delegate E's nonce is consumed. The registry checks Root's status at `p0.id`, `registryHandle_q1`, and `registryHandle_q2`; each reports `(false, 7)`. No JWK issuer requires Account classification.

| Mutation or state | Expected result |
| --- | --- |
| Replace Root with a JWK issuer | `bad_delegation_field` |
| Sign a child with its own recipient key rather than its parent's delegate key | `bad_grant_signature` |
| Use a JWK delegate's private key to sign `D` or its hex text instead of the 66-byte `B` | `bad_grant_signature` |
| Alter the parent profile or key without renewing its proof | Rejected; child metadata cannot replace parent authorization |
| Insert a child under another parent and re-sign the HTTP request | `delegation_chain_discontinuous` |
| Change that child's parent digest to match the new parent without renewing the child proof; use the same issuer key and compatible authority, and re-sign the request | `bad_grant_signature` |
| Sign the root proof with a different domain chain ID or `verifyingContract`, or omit `verifyingContract` | `bad_grant_signature` |
| Broaden a child's scopes or window, or fail to decrease remaining delegations | `delegation_attenuation_violation` |
| Revoke `registryHandle_q1` under Root | `authorization_revoked` for this chain and descendants of `q1`; a sibling with a distinct handle is unaffected |
| Revoke `p0.id` or advance Root's epoch | All descendants reject with `authorization_revoked` or `authorization_epoch_mismatch` |
| Substitute a grant's proof with another valid encoding over the same input and re-sign the HTTP request | Parent digests and registry handles remain unchanged |

## Account-code change vector

Start from the single-link request vector at a verifier that caches grant proofs. Each later request is re-signed with a new nonce at the stated time; `g0` and its proof are unchanged.

| Root's state and verifier | Expected result |
| --- | --- |
| No code; the verifier stores the `g0` proof result | Authenticates |
| Root then sets an EIP-7702 delegation to code without `isValidSignature`; a verifier without an entry | `bad_grant_signature` |
| Same, the verifier with the entry, less than 60 seconds after storing it | Authenticates |
| Same verifier, more than 60 seconds after storing it | `bad_grant_signature` |
| Root instead delegates to code whose ERC-1271 accepts the Root key's signature over `D` | Authenticates, with or without an entry |
| Depth-two vector, with Delegate A instead delegated to code without `isValidSignature` | `bad_grant_signature` for `g1`, unless an entry for its proof is less than 60 seconds old |

## Authority metadata vectors

The following authority challenge metadata is valid; `future` is ignored:

```http
WWW-Authenticate: ERC8128 error="insufficient_scope", scope="orders:create resource:read", audience="https://merchant.example", max_grant_validity_sec="3600", max_depth="2", future="ignored"
Accept-Signature: delegated=("@scheme" "@authority" "@method" "@path" "@query" "content-digest" "content-type" "erc-8128-delegation";sf);keyid;created;expires;tag="erc8128-delegated";nonce
```

| Challenge mutation | Expected client result |
| --- | --- |
| Set `scope` to an empty value, include more than 32 values, repeat a value, make a value longer than 256 bytes, use invalid separators, or include a value that is not an RFC 9651 Token | Ignore all ERC-8395 authority metadata in the challenge |
| Set `audience` to `http://merchant.example`, `https://merchant.example/`, a wildcard, or another non-canonical origin | Ignore all ERC-8395 authority metadata in the challenge |
| Set `max_grant_validity_sec` or `max_depth` to `0`, `01`, `-1`, `+1`, `1.0`, `9007199254740992`, or an unquoted token value | Ignore all ERC-8395 authority metadata in the challenge |
| Repeat any recognized ERC-8395 auth-param | Ignore all ERC-8395 authority metadata in the challenge |
| Add an unrecognized auth-param with a valid quoted-string value | Ignore only that parameter and retain the valid ERC-8395 authority metadata |
| Add ERC-8128's `max_validity_sec="60"` | It bounds the request's validity window under ERC-8128; the ERC-8395 authority metadata is unchanged |
| Include a delegated `Accept-Signature` member with `alg="ecdsa-p256-sha256"` or `alg="ed25519"` | Advertise the named registered algorithm; an existing grant authorizing another profile cannot be reused |
| Retain `max_depth` but remove every `Accept-Signature` member that covers the delegation field | Do not infer runtime Delegated Request Signature support |

For discovery, a recognized member with a wrong type, an out-of-range integer, a non-Token scope, or a non-canonical Audience is ignored independently; an invalid `max_depth` does not advertise delegation support. A top-level `scopes` member with a name that is not an RFC 9651 Token or a value that is not a non-empty string is ignored as a whole, as is a top-level `delegation` member that lacks `max_depth` or `registry_chains` or holds an invalid value for either.

## Negative and classification vectors

Each mutation starts from the applicable positive vector, leaves all signatures unchanged unless stated, and uses fresh replay state.

For the three-link rows, implementers extend the depth-two chain with a valid attenuated `g2` from Delegate B to private key `0x0000000000000000000000000000000000000000000000000000000000000005`, Account `eip155:1:0xe1ab8145f7e55dc933d51a18c793f901a3a0b276`. They set `g2.remainingDelegations=0`, sign `g2` with Delegate B and construct the corresponding leaf request signature with private key `0x...05`.

| Mutation or state | Expected result |
| --- | --- |
| Present the single-link candidate to a verifier that recognizes but does not implement this extension | `unsupported_delegation` |
| Remove `g0`, use `g01`, skip an index, add another member, corrupt CBOR or UTF-8, append trailing bytes, use a non-shortest CBOR head, or use an indefinite-length item | `bad_delegation_field` before cryptography |
| Send a valid candidate to a route with no explicit delegated-access policy | `unsupported_delegation` before cryptography |
| Remove `resource:read` from the child's `https://api.example` entry, leaving it empty, and re-sign the child and request on the `resource:read` route | authenticated `insufficient_scope`; omitted scopes are not inherited |
| Set a parent `remainingDelegations=0` with a child, or give a child a value at least its parent's, and re-sign affected material | `delegation_attenuation_violation` |
| Use a link with an incorrect element count | `bad_delegation_field` before cryptography |
| Give a grant no `audienceScopes` entries, repeat an entry's `audience`, or put a value that is not an RFC 9651 Token in an entry, and re-sign the grant | `bad_delegation_field` before cryptography |
| Give an entry a non-canonical `audience`, such as `https://api.example:443`, `https://api.example/`, an IDNA U-label, a trailing-dot host, userinfo, a query, a fragment, or a wildcard, and re-sign the grant | `bad_delegation_field` before cryptography |
| Send the single-link field as `g0=:AAAA:, g0=:<G0>:` | Accepted as the single-link vector: RFC 9651 keeps the last `g0`, and the strictly serialized delegation-field component contains only it |
| Send the single-link field as `g0=:<G0>:, g0=:AAAA:` | `bad_delegation_field`; the surviving last `g0` is not a Delegation Link |
| Sign the single-link request for `https://backup.example/resource?x=1` instead | Accepted; Effective Scopes at `https://backup.example` contain `resource:read` |
| Sign the single-link request for `https://backup.example/resource?x=1` on a route that requires `resource:write` | authenticated `insufficient_scope`; `g0` grants `resource:write` only at `https://api.example` |
| Exceed an extension entry, token, or text-string limit | `delegation_too_large` with 400 before cryptography |
| Remove or alter `;sf` on delegation coverage | `delegation_not_covered` |
| Change request `keyid` to differ from the Leaf Delegate's Delegate ID | `delegate_mismatch` |
| Configure maximum depth one and use the depth-two vector | `delegation_chain_too_long` with 400 |
| Include a child `issuer`, a JWK-issued child `epoch`, or a root `parentGrantHash` in a CBOR link | `bad_delegation_field` |
| Sign a grant with an issuer, inherited epoch, or root parent digest different from its reconstructed value, then re-sign the request over that proof | `bad_grant_signature` |
| Give `g1` an entry for a new Audience, `resource:admin` at `https://api.example`, an entry for `https://backup.example` holding `resource:write`, a wider window, or `maxRequestValiditySeconds=61` | `delegation_attenuation_violation` |
| With `now=1699999469`, use the depth-two vector | `grant_not_yet_valid` |
| With `now=1700001831`, use the depth-two vector | `grant_expired` |
| Configure a 3599-second maximum window for any individual grant and use `g0`, whose window is 4600 seconds | `grant_validity_too_long` |
| With no per-grant maximum configured, configure a 2299-second route Effective Grant Window maximum and use the depth-two vector, whose Effective Grant Window is 2300 seconds | `grant_validity_too_long` |
| With `now=1700001771`, re-sign the request with `created=1700001741` and `expires=1700001801`, using the depth-two chain | `request_outside_grant_window` |
| Set request `expires-created` to 61 | `delegation_request_validity_exceeded` |
| Put an unsupported derived identifier in `requiredComponents` and re-sign the grant | `delegation_components_unsupported` |
| Add supported `content-type` to `requiredComponents`, re-sign, and omit it from request coverage | `delegation_components_uncovered` |
| Re-sign either positive request without `nonce` | Accepted as Replayable; no nonce is consumed |
| Re-sign either positive request without `nonce` on a route that accepts only Non-Replayable signatures | `nonce_required` |
| Use either positive request on a route that accepts only Replayable signatures | `nonce_not_supported` |
| Change Effective Audience to exclude `https://api.example` | `audience_mismatch` |
| Use a verifier without scope processing for either positive vector | `unsupported_scopes` |
| Use a verifier without scope processing on a route that requires none, with `g0` re-signed to hold no tokens at `https://api.example` and the request re-signed | Accepted; tokens granted only at `https://backup.example` need no processing for this request |
| Require `resource:write` on the depth-two route | authenticated `insufficient_scope` with 403 |
| Flip one grant-signature bit and re-sign the request over the mutated field | `bad_grant_signature` after leaf proof |
| Make grant-issuer account classification unavailable | `grant_verification_unavailable` with 503 |
| Return `isRevoked=true` for `g1` | `authorization_revoked` |
| Return epoch 8 for Root or 4 for Delegate A | `authorization_epoch_mismatch` |
| Make registry state unavailable with no live positive entry | `revocation_unavailable` with 503 |
| Revoke the middle link in the three-link derived chain | `authorization_revoked` |
| Advance the middle link issuer's epoch in the three-link derived chain | `authorization_epoch_mismatch` |
| Put a well-formed failing Delegated candidate before either positive candidate | the later candidate wins; the failed nonce remains unused |
