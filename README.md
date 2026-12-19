# 🧮 M3tering Rollup · Dénoncer

A meter signs its cumulative energy register. Ethereum stores the greatest accepted value, in milliwatt-hours. Anyone can submit a reading directly or prove many readings together using the [Prover](https://github.com/M3tering/Prover/tree/denoncer). Missing intermediate readings never block an update.

This branch requires a new deployment. The existing Sepolia deployment and previous measurements use a different format.

## Signed data

Ed25519 authenticates exactly nine raw bytes. The first byte is format `0x00`. The remaining eight bytes encode an unsigned big-endian cumulative mWh total. For 600 mWh the message is `000000000000000258`. Allocate a new prefix for each incompatible format. Unknown prefixes fail closed.

The relay supplies the meter ID separately. The contract selects the signing key with `publicKey(id)`. The signature carries no independent device identity, deployment or time information. Dedicate each key to this protocol and maintain the same association across forks. See the [signed test vector](test/fixtures/register.json).

## State and keys

- `account(uint64 id)` returns a uint64 mWh total. Zero is the empty state. Meters must persist their register across resets and key changes. A lower total cannot reset the account.
- `words(id / 4)` holds four registers. Shift right by `64 * (id % 4)` and cast to uint64. Check `wordCount()` before calling this array getter. A uint32 slot index supports meter IDs 0 through 17,179,869,183.
- The current M3ter NFT owner can call `setPublicKey(id,key)`. Zero revokes access. `m3terId(key)` returns the currently active ID or reverts. A signing key remains reserved for its first ID even after revocation, preventing reuse of its evidence on another ID within this deployment. Registration assumes owners associate keys honestly. The contract cannot infer which physical device belongs to an NFT.
- Protect the register from accidental jumps. A valid excessively large total can permanently block smaller readings.

## Submission

`submitReading(id,message,r,s)` accepts the nine-byte message and the two 32-byte halves of its Ed25519 signature in wire order. Anyone can pay gas. A valid higher reading changes only that lane. Repeated and lower totals revert. A successful call emits `StateCommitted` with the full updated word.

The Solidity verifier is adapted from [mel-project/ed25519-sol](https://github.com/mel-project/ed25519-sol/tree/3b36ec8c361c8fe29e6eff10019521454f888ff5) under the bundled Apache 2.0 license. It uses internal linkage. The Rollup checks compressed point encodings and excludes small-order points. This implementation requires independent review before production use.

`commitState(updates, proof)` takes ascending, unique 36-byte records, each a big-endian uint32 slot and uint256 replacement word. SP1 proves the register transition and preservation of unaffected lanes. The public value is the Keccak-256 digest of the following concatenation.

```
chainId[32] || rollup[20] ||
    (slot[4] || oldWord[32] || newWord[32] || keysHash[32]) ...
```

Each keysHash commits to four concatenated public keys in lane order, with zeros for unchanged lanes. Provisional writes roll back if verification fails. A direct update to the same word or rotation of a used key invalidates an in-flight batch. Rebuild it against current state. Events contain the exact committed records.

## Development

```sh
forge soldeer install
forge build --sizes
forge test
```

Use the SP1 program key derived from the exact guest ELF in the Prover release. Batch tests use a mock verifier and a Rust-generated statement. Direct tests execute the Solidity verifier. The Sepolia-only key setter gives the deployer control over the proof rules on that testnet. Review the verifier, M3ter address and guest key before deploying.

## Forks

Deploy Rollup for empty genesis. ForkRollup initializes the same storage layout using a verified historical snapshot of a compatible parent. The constructor checks the parent format marker, canonical block hash, array length and sparse records. The marker alone does not establish trust in the parent's implementation. The genesis guest authenticates parent storage, including zero gaps. All records must fit one creation transaction.

Only energy registers migrate. Key registrations and reservations start empty. NFT owners opt in again. The parent stays live and applications select their preferred address or ENS record independently. See the [fork CLI](https://github.com/M3tering/Prover/blob/denoncer/README.md#forking-a-rollup).
