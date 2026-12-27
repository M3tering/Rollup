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

    constructor(address parent, uint256 blockNumber, uint256 length, bytes memory records, bytes memory proof) {
        // Both the signed format and the storage layout must match.
        if (
            Rollup(parent).FORMAT() != FORMAT || Rollup(parent).ACCOUNT_BITS() != ACCOUNT_BITS
                || Rollup(parent).ACCOUNT_UNIT_MWH() != ACCOUNT_UNIT_MWH
        ) {
            revert InvalidEncoding();
        }
        bytes32 blockHash = _blockHash(blockNumber);
        if (blockHash == 0) revert InvalidForkBlock();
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
                // Parent key checkpoints have no authority over the new deployment.
                let ptr := add(add(records, 36), offset)
                value := and(mload(ptr), shr(32, not(0)))
                mstore(ptr, value)
            }
            words[slot] = value;
        }
        emit Forked(parent, blockNumber, blockHash);
        emit StateCommitted(records);
    }
}
