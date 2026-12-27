// SPDX-License-Identifier: MIT
pragma solidity ^0.8.37;
import {IRollup, IM3ter} from "./interfaces/IRollup.sol";
import {ISP1Verifier} from "./interfaces/ISP1Verifier.sol";

import {Ed25519} from "./vendor/ed25519/Ed25519.sol";

/// @notice One uint32 key checkpoint and four uint56 lifetime accounts in 256 mWh units per word. Lane zero is least significant.
contract Rollup is IRollup {
    uint256[] public words;
    mapping(uint64 => bytes32) public publicKey;
    ISP1Verifier public constant VERIFIER = ISP1Verifier(0x397A5f7f3dBd538f23DE225B51f532c34448dA9B);
    // Sepolia testing only. Rebuild/re-derive this key when changing the guest.
    bytes32 public SP1_PROGRAM_VKEY = 0x00804d34d464bb9145c6a5b3eaa07b8df52229d2b7aacc051ff2dd9a797d997f;
    address public immutable VKEY_ADMIN = msg.sender;
    address public constant M3ter = 0x2c0008b6ea87802fc729A8f34B534F9D90d7Ac53;
    uint8 public constant FORMAT = 0;
    uint8 public constant ACCOUNT_BITS = 56;
    uint16 public constant ACCOUNT_UNIT_MWH = 256;
    address private constant HISTORY = 0x0000F90827F1C53a10cb7A02335B175320002935;
    uint256 public constant MAX_SLOT = type(uint32).max;
    // ID + 1 distinguishes meter 0 from an unregistered key; zero keys are never indexed.
    mapping(bytes32 => uint64) private _m3terIdPlusOne;

    /// @dev Records: uint32 slot (BE), uint224 claims (BE), strictly ascending.
    /// Transcript: chainId(32), this(20), anchorHash(32), then the raw records.
    /// Verification is STATICCALL; failure atomically rolls back provisional writes.

    function commitState(uint64 anchor, bytes calldata updates, bytes calldata proof) external {
        if (updates.length == 0 || updates.length % 32 != 0) revert InvalidEncoding();
        bytes32 anchorHash = _blockHash(anchor);
        if (anchorHash == bytes32(0)) revert InvalidUpdate();
        uint256 count = updates.length / 32;
        bytes memory transcript = abi.encodePacked(block.chainid, address(this), anchorHash, updates);
        bytes memory applied = new bytes(count * 36);
        uint256 baseSlot;
        assembly ("memory-safe") {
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
                let record := add(updates.offset, mul(i, 32))
                slot := shr(224, calldataload(record))
                value := and(calldataload(record), shr(32, not(0)))
                old := sload(add(baseSlot, slot))
            }
            if ((i != 0 && slot <= previous) || value == 0) revert InvalidUpdate();
            previous = slot;
            assembly ("memory-safe") {
                mstore(add(add(applied, 32), mul(i, 36)), shl(224, slot))
                // The header authenticates end-of-block state. Equality is safe.
                switch gt(shr(224, old), anchor)
                case 1 { value := old }
                default {
                    value := or(value, shl(224, shr(224, old)))
                    // Select the larger account independently in each lane.
                    let mask := 0xffffffffffffff
                    let keep := 0
                    if gt(and(old, mask), and(value, mask)) { keep := mask }
                    mask := shl(56, mask)
                    if gt(and(old, mask), and(value, mask)) { keep := or(keep, mask) }
                    mask := shl(56, mask)
                    if gt(and(old, mask), and(value, mask)) { keep := or(keep, mask) }
                    mask := shl(56, mask)
                    if gt(and(old, mask), and(value, mask)) { keep := or(keep, mask) }
                    value := xor(value, and(xor(value, old), keep))
                }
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

    /// @notice Any relayer can submit the signed lifetime account without an SP1 proof.
    function submitReading(uint64 id, bytes calldata message, bytes32 r, bytes32 s) external {
        if (id / 4 > MAX_SLOT) revert InvalidUpdate();
        if (message.length != 9 || uint8(message[0]) != FORMAT) revert InvalidEncoding();
        bytes32 key = publicKey[id];
        if (key == 0) revert KeyNotFound();
        // Authenticate all nine bytes below. The upper seven account bytes encode full 256 mWh units.
        uint56 total = uint56(bytes7(message[1:8]));
        uint256 slot = id / 4;
        uint256 shift = 56 * (id % 4);
        uint256 old = slot < words.length ? words[slot] : 0;
        if (total <= uint56(old >> shift)) revert InvalidUpdate();
        if (!_validEncoding(key) || !_validEncoding(r) || !Ed25519.verify(key, r, s, message)) {
            revert InvalidSignature();
        }
        uint256 updated = (old & ~(uint256(type(uint56).max) << shift)) | (uint256(total) << shift);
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
            // A first registration cannot invalidate a previously proven key.
            if (previousKey != 0) {
                if (block.number > type(uint32).max) revert InvalidUpdate();
                uint256 pos = id / 4;
                if (pos >= words.length) {
                    assembly ("memory-safe") { sstore(words.slot, add(pos, 1)) }
                }
                words[pos] = (block.number << 224) | uint224(words[pos]);
            }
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
        if (slot >= words.length) return 0;
        uint56 units = uint56(words[slot] >> (56 * (id % 4)));
        return uint64(units) << 8;
    }

    /// @dev Recent hashes are available from the opcode. EIP-2935 covers older anchors.
    function _blockHash(uint256 height) internal view returns (bytes32 hash) {
        if (height >= block.number || block.number - height > 8191) return bytes32(0);
        hash = blockhash(height);
        if (hash == 0) {
            (bool ok, bytes memory result) = HISTORY.staticcall(abi.encode(height));
            if (ok && result.length == 32) hash = abi.decode(result, (bytes32));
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
