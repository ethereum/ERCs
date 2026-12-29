import ERC8441.Spec
import ERC8441.EthLib.Sha256
import ERC8441.EthLib.Keccak

/-!
# The hash functions of the ERC

The `Hashes` that ERC-8441 names: SHA-256, SHA3-256 and Keccak-256. SHA-256 and Keccak-256 are
EthLib's, copied in `ERC8441/EthLib/`. EthLib has no SHA3-256: here it is EthLib's sponge with the
suffix byte of SHA3. `Tests.lean` checks the three against known answers.
-/

namespace ERC8441

open EthLib.Cryptography.Hash

/-- `SHA256`: SHA-256 (FIPS 180-4), for messages shorter than 2⁶¹ bytes. -/
def sha256 (msg : Bytes) : Bytes := (Sha256.hash32 ⟨msg.toArray⟩).toList

/-- `SHA3-256` (FIPS 202): the sponge at rate 136 bytes with the suffix byte `0x06`. -/
def sha3_256 (msg : Bytes) : Bytes :=
  (Keccak.Internal.squeeze256 (Id.run (Keccak.Internal.spongeAbsorb
    (fun S => pure (Keccak.keccakF S)) Keccak.RATE_256 0x06 msg.length
    (Keccak.Internal.laneAt ⟨msg.toArray⟩)))).toList

/-- `keccak256`: Ethereum's original Keccak-256. -/
def keccak256 (msg : Bytes) : Bytes := (Keccak.keccak256 ⟨msg.toArray⟩).toList

/-- SHA-256, SHA3-256 and Keccak-256. -/
def hashes : Hashes := ⟨sha256, sha3_256, keccak256⟩

/-- The three digests have 32 bytes, so `Hashes.WellFormed` is not an empty hypothesis. -/
theorem hashes_wellFormed : hashes.WellFormed :=
  ⟨fun _ => Vector.length_toList, fun _ => Vector.length_toList, fun _ => Vector.length_toList⟩

end ERC8441
