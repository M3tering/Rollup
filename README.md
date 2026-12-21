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

### Concurrent batches

`commitState(updates, proof)` takes strictly ascending, unique 36-byte records. Each record contains a big-endian uint32 slot and four packed uint64 claims. A zero lane makes no claim. The contract rejects an empty batch or a record with four zero lanes.

The SP1 guest verifies one signature per claimed meter. Its public value is the Keccak-256 digest of this concatenation.

```
chainId[32] || rollup[20] ||
    (slot[4] || claims[32] || keysHash[32]) ...
```

For each slot, `keysHash` is Keccak-256 of four 32-byte keys in lane order, starting with meter `4 * slot`. Unclaimed lanes contribute 32 zero bytes. Every claimed lane binds its current key even if a competitor has already covered the claim. Revoking or rotating that key makes the original proof unusable while the key differs.

The contract reads each word once and stores the larger value in each lane. For example, in meter ID order, stored totals of `[80, 90, 60, 10]` and claims of `[100, 70, 0, 15]` produce `[100, 90, 60, 15]`. The same result follows if the batches arrive in reverse order with unchanged keys. A competing direct submission can advance a register without invalidating the rest of the batch. Verification failure reverts every provisional write, including array growth.

If any register advances, `StateCommitted(bytes updates)` contains the complete **post-merge words** for all submitted slots, including any fully covered slots. Indexers should read the event because the calldata can contain lower or omitted readings. A valid batch already covered in full succeeds without a write or event.

### Capacity

Under the Prover's default 15 million gas budgets for the current schedule, the initial admission limits are 647 reused words or 322 fresh words. A full word carries four meter claims. Live estimates, proof costs and local execution limits can reduce the batch.

The [local measurements](benchmarks/transaction-gas-worst.json) use Anvil Osaka, a 16,777,216 gas cap, a digest-checking mock verifier and a 32-byte mock proof. With all claim bytes nonzero and four key reads per slot, 647 reused words cost 10,049,098 gas and 322 fresh words cost 10,533,425 gas. The reused case keeps three higher registers per slot. The mock ceilings exclude real SP1 verification and proof calldata. Reproduce both datasets after building with `python3 scripts/benchmark.py` and `WORST_WORD=1 python3 scripts/benchmark.py`.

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
