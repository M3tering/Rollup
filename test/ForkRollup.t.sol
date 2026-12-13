// SPDX-License-Identifier: MIT
pragma solidity ^0.8.37;

import {Test} from "forge-std/Test.sol";
import {ForkRollup} from "../src/ForkRollup.sol";
import {Rollup} from "../src/Rollup.sol";
import {ISP1Verifier} from "../src/interfaces/ISP1Verifier.sol";
import {TestM3ter} from "./Rollup.t.sol";

/// @dev Checks the SP1 Solidity boundary; the guest tests check the actual Ethereum trie.
contract ForkTestVerifier is ISP1Verifier {
    function verifyProof(bytes32 vkey, bytes calldata values, bytes calldata proof) external pure {
        require(keccak256(proof) == keccak256(abi.encode(vkey, values)), "invalid proof");
    }
}

contract ForkRollupTest is Test {
    address constant PARENT = address(0x1234);
    address constant HISTORY = 0x0000F90827F1C53a10cb7A02335B175320002935;
    bytes32 constant BLOCK_HASH = keccak256("parent snapshot");
    bytes32 constant GENESIS_KEY = 0x00c6240dbacc3ac6c03ac2c2d56e5e2f888ec540c0811417d433445926a1582b;
    uint256 constant BLOCK_NUMBER = 300;
    uint256 constant WORD = (uint256(21) << 40) | 12345;
    Rollup config;

    function setUp() public {
        config = new Rollup();
        vm.etch(address(config.VERIFIER()), address(new ForkTestVerifier()).code);
        vm.roll(BLOCK_NUMBER + 5);
        vm.setBlockhash(BLOCK_NUMBER, BLOCK_HASH);
    }

    function proofFor(address parent, bytes32 hash, uint256 length, bytes memory records)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encode(GENESIS_KEY, abi.encode(parent, hash, length, keccak256(records)));
    }

    function testForkHasSparseHistoricalStateAndUsesInheritedTransitions() public {
        bytes memory records = abi.encodePacked(uint32(2), WORD, uint32(9), uint256(42));
        bytes memory proof = proofFor(PARENT, BLOCK_HASH, 12, records);
        ForkRollup child = new ForkRollup(PARENT, BLOCK_NUMBER, 12, records, proof);
        assertEq(child.wordCount(), 12);
        assertEq(child.words(0), 0);
        assertEq(child.words(9), 42);
        assertEq(child.words(11), 0);
        assertEq(child.account(8), 12345);
        assertEq(child.nonce(8), 21);
        assertEq(child.publicKey(8), bytes32(0));

        vm.etch(child.M3ter(), address(new TestM3ter()).code);
        TestM3ter(child.M3ter()).setOwner(address(this));
        bytes32 key = keccak256("meter key");
        child.setPublicKey(8, key);
        assertEq(child.m3terId(key), 8);
        uint256 next = WORD + (uint256(1) << 40) + 10;
        bytes32[4] memory keys;
        keys[0] = key;
        bytes32 digest = keccak256(
            abi.encodePacked(block.chainid, address(child), uint32(2), WORD, next, keccak256(abi.encode(keys)))
        );
        child.commitState(abi.encodePacked(uint32(2), next), abi.encode(child.SP1_PROGRAM_VKEY(), abi.encode(digest)));
        assertEq(child.nonce(8), 22);
        assertEq(child.account(8), 12355);
    }

    function testImportMatchesSepoliaWitness() public {
        string memory fixture = vm.readFile("test/fixtures/fork-genesis.json");
        uint256 height = vm.parseJsonUint(fixture, ".blockNumber");
        vm.roll(height + 1);
        vm.setBlockhash(height, vm.parseJsonBytes32(fixture, ".blockHash"));
        bytes memory records = vm.parseJsonBytes(fixture, ".records");
        ForkRollup child = new ForkRollup(
            vm.parseJsonAddress(fixture, ".parent"),
            height,
            vm.parseJsonUint(fixture, ".length"),
            records,
            abi.encode(GENESIS_KEY, vm.parseJsonBytes(fixture, ".publicValues"))
        );
        assertEq(child.wordCount(), 9);
        assertEq(child.words(0), 0);
        assertEq(child.account(32), 0x429aa);
        assertEq(child.nonce(32), 0x221f);
        assertEq(child.publicKey(32), 0);
    }

    function testProofBindsParentBlockLengthAndExactRecords() public {
        bytes memory records = abi.encodePacked(uint32(2), WORD);
        bytes memory proof = proofFor(PARENT, BLOCK_HASH, 3, records);
        vm.expectRevert("invalid proof");
        new ForkRollup(address(0x5), BLOCK_NUMBER, 3, records, proof);
        vm.expectRevert("invalid proof");
        new ForkRollup(PARENT, BLOCK_NUMBER, 4, records, proof);
        vm.expectRevert("invalid proof");
        new ForkRollup(PARENT, BLOCK_NUMBER, 3, "", proof);
        vm.expectRevert("invalid proof");
        new ForkRollup(PARENT, BLOCK_NUMBER, 3, abi.encodePacked(uint32(2), WORD + 1), proof);
        vm.setBlockhash(BLOCK_NUMBER, bytes32(uint256(1)));
        vm.expectRevert("invalid proof");
        new ForkRollup(PARENT, BLOCK_NUMBER, 3, records, proof);
    }

    function testHistoryWindowAndEmptyGenesis() public {
        vm.roll(BLOCK_NUMBER + 500);
        bytes memory proof = proofFor(PARENT, BLOCK_HASH, 0, "");
        vm.expectRevert(ForkRollup.InvalidForkBlock.selector);
        new ForkRollup(PARENT, BLOCK_NUMBER, 0, "", proof);
        vm.mockCall(HISTORY, abi.encode(BLOCK_NUMBER), abi.encode(BLOCK_HASH));
        ForkRollup child = new ForkRollup(PARENT, BLOCK_NUMBER, 0, "", proof);
        assertEq(child.wordCount(), 0);
    }
}
