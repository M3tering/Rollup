// SPDX-License-Identifier: MIT
pragma solidity ^0.8.37;
import {IRollup, IM3ter} from "./interfaces/IRollup.sol";
import {ISP1Verifier} from "./interfaces/ISP1Verifier.sol";

import {Ed25519} from "./vendor/ed25519/Ed25519.sol";

/// @notice Four cumulative uint64 mWh registers per word. Lane zero is least significant.
contract Rollup is IRollup {
    uint256[] public words;
    mapping(uint64 => bytes32) public publicKey;
    ISP1Verifier public constant VERIFIER = ISP1Verifier(0x397A5f7f3dBd538f23DE225B51f532c34448dA9B);
    // Sepolia testing only. Rebuild/re-derive this key when changing the guest.
    bytes32 public SP1_PROGRAM_VKEY = 0x00f0262d00a4eae03893e29d03126ca6cec41f5dbe5221abadc3a2e83225eb9f;
    address public immutable VKEY_ADMIN = msg.sender;
    address public constant M3ter = 0x2c0008b6ea87802fc729A8f34B534F9D90d7Ac53;
    uint8 public constant FORMAT = 0;
    uint256 public constant MAX_SLOT = type(uint32).max;
    // ID + 1 distinguishes meter 0 from an unregistered key; zero keys are never indexed.
    mapping(bytes32 => uint64) private _m3terIdPlusOne;

    /// @dev Records: uint32 slot (BE), uint256 claims (BE), strictly ascending.
    /// Transcript: chainId(32), this(20), then slot(4), claims(32), usedKeysHash(32).
    /// Verification is STATICCALL; failure atomically rolls back provisional writes.
    function commitState(bytes calldata updates, bytes calldata proof) external {
        if (updates.length == 0 || updates.length % 36 != 0) revert InvalidEncoding();
        uint256 count = updates.length / 36;
        bytes memory transcript = new bytes(52 + 68 * count);
        bytes memory applied = updates;
        uint256 baseSlot;
        assembly ("memory-safe") {
            mstore(add(transcript, 32), chainid())
            mstore(add(transcript, 64), shl(96, address()))
            mstore(0, words.slot)
            baseSlot := keccak256(0, 32)
        }
        bool advanced;
        uint256 previous;
        for (uint256 i; i < count; ++i) {
            uint256 slot;
            uint256 value;
            uint256 old;
            assembly ("memory-safe") {
                let record := add(updates.offset, mul(i, 36))
                slot := shr(224, calldataload(record))
                value := calldataload(add(record, 4))
                old := sload(add(baseSlot, slot))
            }
            if ((i != 0 && slot <= previous) || value == 0) revert InvalidUpdate();
            previous = slot;
            bytes32 keysHash = _keysHash(slot, value);
            assembly ("memory-safe") {
                let dest := add(add(transcript, 84), mul(i, 68))
                mstore(dest, shl(224, slot))
                mstore(add(dest, 4), value)
                mstore(add(dest, 36), keysHash)
                // Compare unsigned lanes separately. Copy only the bits of a
                // higher stored register, including any lane the proof omitted.
                function preserve(stored, proposed, mask) -> result {
                    result := proposed
                    if gt(and(stored, mask), and(proposed, mask)) {
                        result := xor(proposed, and(xor(proposed, stored), mask))
                    }
                }
                let lane := 0xffffffffffffffff
                value := preserve(old, value, lane)
                value := preserve(old, value, shl(64, lane))
                value := preserve(old, value, shl(128, lane))
                value := preserve(old, value, shl(192, lane))
                mstore(add(add(applied, 36), mul(i, 36)), value)
                if iszero(eq(value, old)) {
                    advanced := 1
                    sstore(add(baseSlot, slot), value)
                }
            }
        }
        if (previous >= words.length) {
            assembly ("memory-safe") { sstore(words.slot, add(previous, 1)) }
        }
        // ISP1Verifier declares verifyProof view: compiler emits STATICCALL, with a code-existence check.
        VERIFIER.verifyProof(SP1_PROGRAM_VKEY, abi.encodePacked(keccak256(transcript)), proof);
        if (advanced) emit StateCommitted(applied);
    }

    /// @notice Any relayer can submit the signed format and register without an SP1 proof.
    function submitReading(uint64 id, bytes calldata message, bytes32 r, bytes32 s) external {
        if (message.length != 9 || uint8(message[0]) != FORMAT) revert InvalidEncoding();
        bytes32 key = publicKey[id];
        if (key == 0) revert KeyNotFound();
        uint64 total = uint64(bytes8(message[1:]));
        uint256 slot = id / 4;
        uint256 shift = 64 * (id % 4);
        uint256 old = slot < words.length ? words[slot] : 0;
        if (total <= uint64(old >> shift)) revert InvalidUpdate();
        if (!_validEncoding(key) || !_validEncoding(r) || !Ed25519.verify(key, r, s, message)) {
            revert InvalidSignature();
        }
        uint256 updated = (old & ~(uint256(type(uint64).max) << shift)) | (uint256(total) << shift);
        if (slot >= words.length) {
            assembly ("memory-safe") { sstore(words.slot, add(slot, 1)) }
        }
        words[slot] = updated;
        emit StateCommitted(abi.encodePacked(uint32(slot), updated));
    }

    function setPublicKey(uint64 id, bytes32 key) external {
        if (id / 4 > MAX_SLOT) revert InvalidUpdate();
        if (IM3ter(M3ter).ownerOf(id) != msg.sender) revert Unauthorized();
        bytes32 previousKey = publicKey[id];
        if (key != previousKey) {
            if (key != bytes32(0)) {
                if (_m3terIdPlusOne[key] != 0 && _m3terIdPlusOne[key] != id + 1) revert KeyAlreadyRegistered();
                _m3terIdPlusOne[key] = id + 1;
            }
            // Never reassign a signing identity. The meter ID is outside the signed bytes.
            publicKey[id] = key;
        }
        emit KeyChanged(id, key);
    }

    /// @notice Test-only authority; disabled on every chain except Ethereum Sepolia.
    function setProgramVKey(bytes32 newVKey) external {
        if (block.chainid != 11155111 || msg.sender != VKEY_ADMIN) revert Unauthorized();
        if (newVKey == bytes32(0)) revert InvalidUpdate();
        bytes32 previousVKey = SP1_PROGRAM_VKEY;
        SP1_PROGRAM_VKEY = newVKey;
        emit ProgramVKeyChanged(previousVKey, newVKey);
    }

    function wordCount() external view returns (uint256) {
        return words.length;
    }

    /// @notice Look up the meter using a currently registered, nonzero public key.
    function m3terId(bytes32 key) external view returns (uint64) {
        uint64 encoded = _m3terIdPlusOne[key];
        if (encoded == 0 || publicKey[encoded - 1] != key) revert KeyNotFound();
        return encoded - 1;
    }

    function account(uint64 id) external view returns (uint64) {
        uint256 slot = id / 4;
        return slot < words.length ? uint64(words[slot] >> (64 * (id % 4))) : 0;
    }

    function _keysHash(uint256 slot, uint256 claims) private view returns (bytes32 hash) {
        // Reuse temporary memory instead of allocating 128 bytes on every iteration.
        // slot is decoded as uint32, so all four meter IDs fit safely in uint64.
        assembly ("memory-safe") {
            let first := mul(slot, 4)
            let buffer := mload(0x40)
            mstore(buffer, 0)
            mstore(add(buffer, 32), 0)
            mstore(add(buffer, 64), 0)
            mstore(add(buffer, 96), 0)
            mstore(32, publicKey.slot)
            if and(claims, 0xffffffffffffffff) {
                mstore(0, first)
                mstore(buffer, sload(keccak256(0, 64)))
            }
            if and(shr(64, claims), 0xffffffffffffffff) {
                mstore(0, add(first, 1))
                mstore(add(buffer, 32), sload(keccak256(0, 64)))
            }
            if and(shr(128, claims), 0xffffffffffffffff) {
                mstore(0, add(first, 2))
                mstore(add(buffer, 64), sload(keccak256(0, 64)))
            }
            if shr(192, claims) {
                mstore(0, add(first, 3))
                mstore(add(buffer, 96), sload(keccak256(0, 64)))
            }
            hash := keccak256(buffer, 128)
        }
    }

    /// @dev Canonical compressed y and small-order exclusions for both A and R.
    /// The sign bit is in the last byte. The verifier checks the curve equation and S.
    function _validEncoding(bytes32 point) private pure returns (bool) {
        bytes32 y = point & ~bytes32(uint256(0x80));
        // y is little-endian. p-1 and larger have all remaining 247 bits set.
        if (uint8(y[0]) >= 0xec && uint248(uint256(y)) == type(uint248).max - 0x80) return false;
        return y != 0 && y != bytes32(bytes1(0x01))
            && y != 0x26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc05
            && y != 0xc7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac037a;
    }
}
