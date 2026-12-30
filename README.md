# 🧮 M3tering Rollup · Dénoncer

A meter signs its lifetime account. Ethereum stores the greatest accepted total rounded down to a multiple of 256 mWh. Anyone can submit a reading directly or prove many readings together using the [Prover](https://github.com/M3tering/Prover/tree/denoncer). Missing intermediate readings never block an update.

This branch requires a new deployment. The existing Sepolia deployment and previous measurements use a different format.

## Signed data

Ed25519 authenticates exactly nine raw bytes. The first byte is format `0x00`. The remaining eight bytes encode an unsigned big-endian cumulative mWh total. For 1,250 mWh the message is `0000000000000004e2`. Both submission paths store the top seven bytes of the total. For 1,250 mWh this gives a raw count of 4 and a settled account of 1,024 mWh. The next reading includes the fraction because the meter keeps accumulating in mWh. Allocate a new prefix for each incompatible format. Unknown prefixes fail closed.

The relay supplies the meter ID separately. The contract selects the signing key with `publicKey(id)`. The signature carries no independent device identity, deployment or time information. Dedicate each key to this protocol and maintain the same association across forks. See the [signed test vector](test/fixtures/account.json).

## State and keys

- `account(uint64 id)` returns the settled total in mWh as a uint64. No conversion is needed. The maximum signed total of 2⁶⁴ − 1 mWh settles to 2⁶⁴ − 256 mWh. Zero is the empty state. Meters must persist their account across resets and key changes. A lower total cannot reset the account.
- `words(id / 4)` holds four uint56 accounts. Each count represents 256 mWh. Decode a lane in Solidity with `uint64(uint56(word >> (56 * (id % 4)))) << 8` to obtain mWh. Widen before shifting. The high 32 bits hold the latest key rotation or revocation block. Check `wordCount()` before calling this array getter. A uint32 slot index supports meter IDs 0 through 17,179,869,183.
- The current M3ter NFT owner can call `setPublicKey(id,key)`. Zero revokes access. `m3terId(key)` returns the first ID associated with a key on this Rollup, even after rotation or revocation. Zero and unknown keys revert. Meter ID zero is valid. A signing key remains reserved for its first ID even after revocation, preventing reuse of its evidence on another ID within this deployment. Registration assumes owners associate keys honestly. The contract cannot infer which physical device belongs to an NFT.
- **Authorization.** Earlier builds reverted on retired keys. The ABI is unchanged, so update callers before switching deployments. For a known nonzero key, require `publicKey(id) == key` before accepting it as active. For historical authorization, read the forward mapping at the relevant block or replay `KeyChanged` events in order. A fork starts with empty key mappings.
- Protect the account from accidental jumps. A valid excessively large total can permanently block smaller readings.

## Submission

`submitReading(id,message,r,s)` accepts the nine-byte message and the two 32-byte halves of its Ed25519 signature in wire order. Anyone can pay gas. A valid reading that advances the settled total changes only that lane. Repeated and lower totals revert. A successful call emits `StateCommitted` with the full updated word.

The Solidity verifier is adapted from [mel-project/ed25519-sol](https://github.com/mel-project/ed25519-sol/tree/3b36ec8c361c8fe29e6eff10019521454f888ff5) under the bundled Apache 2.0 license. It uses internal linkage. The Rollup checks compressed point encodings and excludes small-order points. This implementation requires independent review before production use.

### Concurrent batches

`commitState(uint64 anchor, bytes updates, bytes proof)` takes a recent block height and strictly ascending, unique **32-byte** records. Each record contains a big-endian uint32 slot and four packed uint56 claims in 256 mWh units. Lane zero occupies the low seven bytes. A zero lane makes no claim. The contract rejects an empty batch or a record with four zero lanes.

The SP1 guest verifies the block header, Rollup account path, and one public key storage path and signature per claimed meter. It authenticates the key in `publicKey` at mapping slot 1 against the state root at the end of the anchor block. The paths stay off chain. The guest emits one Keccak-256 digest.

```text
chainId[32] || rollup[20] || anchorHash[32] || (slot[4] || claims[28]) ...
```

The Rollup resolves the anchor hash with `BLOCKHASH` or [EIP-2935](https://eips.ethereum.org/EIPS/eip-2935) for up to 8,191 previous blocks. A rotation or revocation stores the current block number in the affected word. First registration and unchanged keys leave the checkpoint alone. If the checkpoint is newer than the anchor, the entire word stays unchanged, including neighbors whose keys are still valid. At equality the proof already sees the block’s final keys. Rotation fails closed past block 4,294,967,295. An invalid proof reverts even if every word was skipped.

The contract reads each word once and stores the larger value in each lane. For example, in meter ID order, stored totals of `[80, 90, 60, 10]` and claims of `[100, 70, 0, 15]` produce `[100, 90, 60, 15]`. The same result follows if the batches arrive in reverse order with unchanged keys. A competing direct submission can advance an account without invalidating the rest of the batch. Verification failure reverts every provisional write, including array growth.

If any account advances, `StateCommitted(bytes updates)` contains the complete **post-merge words** for all submitted slots, including covered and skipped slots. Each event record is **36 bytes**, a four-byte slot and a full 32-byte word. Key changes emit `KeyChanged` separately. Indexers tracking checkpoints must also observe rotations and revocations. Indexers should read the event because the calldata can contain lower or omitted readings. A valid batch already covered in full succeeds without a write or event.

### Capacity

With the Glamsterdam schedule, each changed word costs 12,200 regular gas for a cold read and warm write under [EIP-8038](https://eips.ethereum.org/EIPS/eip-8038). Creating a nonzero slot adds 97,920 state gas under [EIP-8037](https://eips.ethereum.org/EIPS/eip-8037). The first array length write also creates state.

The [Sepolia measurements](benchmarks/sepolia.jsonl) use block 12,423,290, a 200M block gas limit, a digest-checking verifier override and 356 bytes of nonzero proof calldata. They exercise the compiled contract and validate the event. They exclude real SP1 verification. Consecutive slots start at zero and use high-byte-density claims to stress calldata costs.

| Workload | Regular gas with verifier override | Words | Meter claims |
| --- | ---: | ---: | ---: |
| Existing, three higher lanes kept | 12,190,470 | 891 | 3,564 |
| Existing, all four advance | 12,174,432 | 891 | 3,564 |
| Existing, three kept, mock ceiling | 16,771,069 | 1,226 | 4,904 |
| Existing, all advance, mock ceiling | 16,776,257 | 1,228 | 4,912 |

### Operating target

The [Prover](https://github.com/M3tering/Prover/tree/denoncer) targets **1,200 words or up to 4,800 signatures**. It budgets 325,000 regular gas plus 13,700 per word. It adds 20% to total gas for funding and the transaction gas limit. The regular gas cap applies separately.

We repeated the simulation at Sepolia block 12,423,470. With the digest check, 1,200 fully advancing words used 16,393,578 regular gas. Keeping three higher lanes per word used 16,415,178. The Prover tests the execution cap before requesting a proof by substituting a 260,000-gas loop for the verifier in a read-only simulation. The same workloads with that loop used **16,653,557** and **16,675,157** gas. The loop models cost only. The transaction always calls the real verifier.

The 170M default total budget accommodates the projected 1,200 fresh writes with headroom on a sufficiently large block and RPC. A 50M RPC ceiling limited this test to **366 fresh words** after live estimation, residual allowance and headroom. The fourth benchmark argument enables the loop. A configured Sepolia RPC and ethers v6 are required.

```sh
node scripts/benchmark.cjs '[[1200,"dense","simulate",true],[1200,"overlap","simulate",true],[366,"fresh","estimate",true]]'
```

### Guest capacity

The [SP1 6.3.1 execution test](https://github.com/M3tering/Prover/actions/runs/52138591928/job/161222334863) authenticated 4,800 distinct Ed25519 signatures against a synthetic Ethereum trie. The storage paths referenced 22,813 nodes, of which 6,573 were distinct. The guest validated the public digest against the host in about 179 seconds on the CI runner. This measures local execution. Proof generation, auction time and network fees are separate.

| Guest workload | Cycles | PGU |
| --- | ---: | ---: |
| 32 signatures [before caching](https://github.com/M3tering/Prover/actions/runs/52114387233/job/161144509284) | 5,725,368 | 6,210,967 |
| 32 signatures with caching | 4,197,748 | 4,805,116 |
| 4,800 signatures with caching | 622,558,549 | 713,333,853 |
| 4,800 including the Prover's 10% margin | 684,814,404 | 784,667,239 |

The two billion cycle and PGU ceilings leave room for deeper key tries. Per-batch preflight measures both before a paid request. The [matching Prover release](https://github.com/M3tering/Prover/tree/881b1fe4e9ccb9f3bdc8efb33189490bb300724c/release) pins the ELF and verification key.

### What a real verifier adds

Replaying a [previous Sepolia proof](https://sepolia.etherscan.io/tx/0xbee788bf3711adb7184eeb06b8b304841d907bf1ecf434ae6644c544cff555ce) on the same Groth16 gateway route cost 229,402 gas inside a test relay, versus 3,053 for the digest check. Adding the difference of 226,349 gas to the batch simulations gives these **estimated** limits with no safety margin. This calibration uses a different guest with the same public-value and proof sizes. A different verifier, anchor age, slot pattern or calldata distribution can shift the boundary.

| Workload | Estimated words | Claims at four per word | Estimated total gas |
| --- | ---: | ---: | ---: |
| Existing, all advance | 1,211 | 4,844 | 16,770,383 |
| Existing, three higher lanes kept | 1,209 | 4,836 | 16,764,897 |
| Fresh, including initial array growth | 1,210 | 4,840 | 135,347,990 |

The fresh estimate takes 16,530,410 regular gas from a 1,210-word existing batch, adds 10,111 for array growth and 226,349 for verification, then adds 97,920 state gas for each of 1,211 slots. The 200M block budget can accommodate this projection. Smaller block or RPC budgets may bind first. These figures describe Ethereum capacity, independent of how many signatures and trie paths a prover can process.

At a fixed 128 words, the [previous contract](https://github.com/M3tering/Rollup/tree/db1a07f) and the new layout gave the following results with the same digest check and nonzero proof calldata. Fresh cases start with an empty array.

| Word type | Claims per word | Previous gas | New gas | Saved |
| --- | ---: | ---: | ---: | ---: |
| Existing | 4 | 2,929,847 | 1,774,075 | 39.4% |
| Existing | 1 | 2,060,855 | 1,744,123 | 15.4% |
| Fresh | 4 | 15,571,638 | 14,415,866 | 7.4% |
| Fresh | 1 | 14,700,342 | 14,383,610 | 2.2% |

After building, run `RPC_URL=... node scripts/benchmark.cjs` with ethers v6 installed. For a boundary check pass e.g. `'[[1226],[1227],[357,"fresh","estimate"]]'`. Expected gas-limit errors mark the failing side. Use `BLOCK=0xbd907a` with an archive RPC to repeat the recorded block. The `sparse` and `fresh-sparse` cases claim only lane zero. Run `RPC_URL=... node scripts/verifier-gas.cjs` to reproduce the verification adjustment.

## Development

```sh
forge soldeer install
forge build --sizes
forge test
```

For a cross-repository check, place the matching Prover checkout beside this repository, build its debug host with `cargo build --locked -p m3tering-prover`, and install ethers v6 or use the Prover services dependencies. With Anvil on your PATH, run the following from the Rollup root.

```sh
NODE_PATH=../Prover/services/node_modules node scripts/check-planner.cjs
```

This starts a private chain and checks 68 signed readings across two EIP-1186 requests, the Rust planner, the Solidity digest, all account lanes and the emitted words. Append `--capacity` to check 4,800 meters across 75 proof requests with 1,200 existing words. Both tests run on Osaka Anvil with a digest-checking mock verifier and require no credentials or proof purchase. Use the Sepolia benchmark for repriced gas and the [Prover guest workflow](https://github.com/M3tering/Prover/blob/denoncer/.github/workflows/guest.yml) for SP1 execution.

Use the SP1 program key derived from the exact guest ELF in the Prover release. Batch tests use a mock verifier and a Rust-generated statement. Direct tests execute the Solidity verifier. The Sepolia-only key setter gives the deployer control over the proof rules on that testnet. Review the verifier, M3ter address and guest key before deploying.

## Forks

Deploy `Rollup` for empty genesis. Anyone can deploy `ForkRollup` using a historical snapshot. The genesis proof binds the parent address, canonical block hash, array length and complete indexed words, including gaps. The constructor never calls the parent or requires its payload format, account width or unit getters. All records must fit one creation transaction.

**The child defines the import rule.** This implementation authenticates the original words, clears the high 32 checkpoint bits and copies the lower 224 bits into storage and the event. It interprets each 56-bit lane as a count of 256 mWh. A parent count of 100 becomes 25,600 mWh here regardless of the parent’s scale. A child that needs energy continuity across different units must define the conversion, rounding and overflow rules in its verified import. A change to the signed payload alone need not affect the import.

Key registrations and reservations start empty. NFT owners opt in again. The parent stays live and applications select their preferred address or ENS record independently. See the [fork CLI](https://github.com/M3tering/Prover/blob/denoncer/README.md#forking-a-rollup).
