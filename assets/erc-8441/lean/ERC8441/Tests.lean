import ERC8441.Concrete
import ERC8441.Hex

/-!
# Known answers

Each `#guard` runs when this file is built, and the build fails if one is false. The rows named
`V1-…` and `V3-…` are from the ERC's `vectors/section-1.json` and `vectors/section-2.json`; the
`replay` program runs every row of both files.
-/

namespace ERC8441.Tests

/-! ## SHA-256 (FIPS 180-4) -/

#guard hex (sha256 []) = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
#guard hex (sha256 (ascii "abc")) =
  "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
#guard hex (sha256 (ascii "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")) =
  "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
#guard hex (sha256 (List.replicate 55 0x61)) =
  "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318"
#guard hex (sha256 (List.replicate 64 0x61)) =
  "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb"
#guard hex (sha256 (List.replicate 200 0x61)) =
  "c2a908d98f5df987ade41b5fce213067efbcc21ef2240212a41e54b5e7c28ae5"

/-! ## SHA3-256 (FIPS 202) -/

#guard hex (sha3_256 []) = "a7ffc6f8bf1ed76651c14756a061d662f580ff4de43b49fa82d80a4b80f8434a"
#guard hex (sha3_256 (ascii "abc")) =
  "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532"
#guard hex (sha3_256 (List.replicate 135 0x61)) =
  "8094bb53c44cfb1e67b7c30447f9a1c33696d2463ecc1d9c92538913392843c9"
#guard hex (sha3_256 (List.replicate 136 0x61)) =
  "3fc5559f14db8e453a0a3091edbd2bc25e11528d81c66fa570a4efdcc2695ee1"
#guard hex (sha3_256 (List.replicate 200 0x61)) =
  "cce34485baf2bf2aca99b94833892a4f52896d3d153f7b840cc4f9fe695f1387"

/-! ## Keccak-256 -/

#guard hex (keccak256 []) = "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470"
#guard hex (keccak256 (ascii "abc")) =
  "4e03657aea45a94fc7d47ba826c8d667c0d1e6e33a64a036ec44f58fa12d6c45"

/-! ## secp256k1 -/

#guard mul 1 G = G
#guard mul n G = none
#guard (mul 2 G).map compress =
  some (unhex "02c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5")
#guard G.bind (fun P => decompress (compress P)) = G
#guard decompress (unhex "02c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5") =
  mul 2 G

/-! ## Domain separators -/

#guard DS.length = 28
#guard DS_offset.length = 20
#guard DS_view_tag.length = 22

/-! ## Section 1 -/

/-- The `ss` of V1-01 and V1-07. -/
def ss₁ : Bytes := unhex "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"

-- V1-01, V1-02
#guard hex (sha256 (DS_offset ++ ss₁)) =
  "d8b37e9fb5fd784cc30b719589811092fce202abc0f500d6609a2f69f78b171f"
#guard (H hashes ss₁).map (be 32) =
  some (unhex "d8b37e9fb5fd784cc30b719589811092fce202abc0f500d6609a2f69f78b171f")
-- V1-03, V1-04, V1-05
#guard offset (be 32 0) = none
#guard offset (be 32 n) = none
#guard offset (be 32 (n - 1)) = some (n - 1)
-- V1-07
#guard view_tag hashes ss₁ = [0xfe]

/-! ## Section 2 -/

-- V3-04
#guard (decompress (unhex "023c72addb4fdf09af94f0c94d7fe92a386a7e70cf8a1d85916386bb2535c7b1b1")).bind
    (ecdh_x (u256be (unhex "2222222222222222222222222222222222222222222222222222222222222222"))) =
  some (unhex "9110f8760a37d96052e3dcaf14862a147654f49f722cf213568ccef1eca2ec71")

/-- The `ss` of V3-16. -/
def ss₁₆ : Bytes := unhex "36d2e223ec5427f889e1fb976edd11fd0643fbdcb005305c31c3372a466a4a8b"

/-- The `spending_sk` of V3-16. -/
def spending_sk : Nat := 0x1111111111111111111111111111111111111111111111111111111111111111

/-- The `spending_pk` of V3-16. -/
def spending_pk : Option (Nat × Nat) :=
  decompress (unhex "034f355bdcb7cc0af728ef3cceb9615d90684bb5b2ca5f859ab0f0b704075871aa")

-- V3-16
#guard mul spending_sk G = spending_pk
#guard (H hashes ss₁₆).map (be 32) =
  some (unhex "77a1eb0808fc3ffc86822d9e2515e1554f4b3304208bf3f54a72d46c424f89b7")
#guard (do let S ← spending_pk; let h ← H hashes ss₁₆; (stealth_pk S h).map compress) =
  some (unhex "02f9a19084947b2e9d7ff76e2fe04657f7add01b6816cf5cf904064459e2d677df")
#guard (H hashes ss₁₆).map (fun h => be 32 (stealth_sk spending_sk h)) =
  some (unhex "88b2fc191a0d510d97933eaf3626f266605c4415319d05065b83e57d53609ac8")
#guard (do
    let S ← spending_pk
    let h ← H hashes ss₁₆
    pure (decide (mul (stealth_sk spending_sk h) G = stealth_pk S h))) = some true
#guard (H hashes ss₁₆).map (fun h => be 32 (stealth_sk (n - 1) h)) =
  some (unhex "77a1eb0808fc3ffc86822d9e2515e1554f4b3304208bf3f54a72d46c424f89b6")
-- V3-13, V3-16
#guard spending_pk.bind (fun S => stealth_address hashes S ss₁₆) =
  some (unhex "ab406ee684c8c7c1df9bc48f1704a1de3cc0b5b7")

end ERC8441.Tests
