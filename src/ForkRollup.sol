// SPDX-License-Identifier: MIT
pragma solidity ^0.8.37;

import {Rollup} from "./Rollup.sol";

/// @notice A Rollup initialized with a complete historical snapshot of the parent's words.
/// @dev Key registration and all post-genesis transitions use the inherited Rollup implementation.
contract ForkRollup is Rollup {
    error InvalidForkBlock();
    event Forked(address indexed parent, uint256 indexed blockNumber, bytes32 indexed blockHash);

    // Derived from the locked SP1 program in M3tering/Prover (genesis/).
    bytes32 private constant GENESIS_VKEY = 0x00c6240dbacc3ac6c03ac2c2d56e5e2f888ec540c0811417d433445926a1582b;
    address private constant HISTORY = 0x0000F90827F1C53a10cb7A02335B175320002935;

    constructor(address parent, uint256 blockNumber, uint256 length, bytes memory records, bytes memory proof) {
        // Old words mix nonce and Wh. They cannot be treated as mWh registers.
        if (Rollup(parent).FORMAT() != FORMAT) revert InvalidEncoding();
        bytes32 blockHash = blockhash(blockNumber);
        if (blockHash == 0) {
            (bool ok, bytes memory result) = HISTORY.staticcall(abi.encode(blockNumber));
            if (!ok || result.length != 32) revert InvalidForkBlock();
            blockHash = abi.decode(result, (bytes32));
            if (blockHash == 0) revert InvalidForkBlock();
        }
        VERIFIER.verifyProof(GENESIS_VKEY, abi.encode(parent, blockHash, length, keccak256(records)), proof);

        // The guest authenticates the length and sorted, nonzero 36-byte records.
        assembly ("memory-safe") {
            sstore(words.slot, length)
        }
        for (uint256 offset; offset < records.length; offset += 36) {
            uint256 slot;
            uint256 value;
            assembly ("memory-safe") {
                slot := shr(224, mload(add(add(records, 32), offset)))
                value := mload(add(add(records, 36), offset))
            }
            words[slot] = value;
        }
        emit Forked(parent, blockNumber, blockHash);
        emit StateCommitted(records);
    }
}
