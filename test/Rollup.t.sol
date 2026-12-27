// SPDX-License-Identifier: MIT
pragma solidity ^0.8.37;
import {Vm} from "forge-std/Vm.sol";
import {Test} from "forge-std/Test.sol";
import {Rollup} from "../src/Rollup.sol";
import {IRollup} from "../src/interfaces/IRollup.sol";
import {ISP1Verifier} from "../src/interfaces/ISP1Verifier.sol";

contract TestVerifier is ISP1Verifier {
    function verifyProof(bytes32, bytes calldata values, bytes calldata proof) external pure {
        require(values.length == 32 && keccak256(values) == keccak256(proof), "statement mismatch");
    }
}

contract TestM3ter {
    address public owner;

    function setOwner(address next) external {
        owner = next;
    }

    function ownerOf(uint256) external view returns (address) {
        return owner;
    }
}

contract MutatingVerifier {
    function verifyProof(bytes32, bytes calldata, bytes calldata) external {
        assembly { sstore(0, 1) }
    }
}

abstract contract RollupBase is Test {
    Rollup r;

    function setUp() public {
        vm.roll(43);
        vm.setBlockhash(42, keccak256("anchor"));
        r = Rollup(deployCode("Rollup.sol:Rollup"));
        vm.etch(address(r.VERIFIER()), address(new TestVerifier()).code);
        vm.etch(r.M3ter(), address(new TestM3ter()).code);
        TestM3ter(r.M3ter()).setOwner(address(this));
    }

    function proofFor(bytes memory updates) internal view returns (bytes memory) {
        return abi.encodePacked(keccak256(abi.encodePacked(block.chainid, address(r), blockhash(42), updates)));
    }

    function commit(uint32 slot, uint256 value) internal {
        bytes memory updates = abi.encodePacked(slot, uint224(value));
        r.commitState(42, updates, proofFor(updates));
    }
}

contract RollupTest is RollupBase {
    function testVKeyUpdatesOnlyByDeployerOnSepolia() public {
        bytes32 beforeKey = r.SP1_PROGRAM_VKEY();
        vm.chainId(1);
        vm.expectRevert(IRollup.Unauthorized.selector);
        r.setProgramVKey(bytes32(uint256(2)));
        vm.chainId(11155111);
        vm.prank(address(0xBAD));
        vm.expectRevert(IRollup.Unauthorized.selector);
        r.setProgramVKey(bytes32(uint256(2)));
        vm.expectRevert(IRollup.InvalidUpdate.selector);
        r.setProgramVKey(bytes32(0));
        assertEq(r.SP1_PROGRAM_VKEY(), beforeKey);
        vm.expectEmit(address(r));
        emit IRollup.ProgramVKeyChanged(beforeKey, bytes32(uint256(2)));
        r.setProgramVKey(bytes32(uint256(2)));
        assertEq(r.SP1_PROGRAM_VKEY(), bytes32(uint256(2)));
        assertEq(r.VKEY_ADMIN(), address(this));
    }

    function testOwnerAuthorityAndFullKeyPersistence() public {
        r.setPublicKey(0, bytes32(uint256(123)));
        commit(0, uint256(1));
        assertEq(r.publicKey(0), bytes32(uint256(123)));
        TestM3ter(r.M3ter()).setOwner(address(99));
        vm.expectRevert(IRollup.Unauthorized.selector);
        r.setPublicKey(0, bytes32(0));
        vm.prank(address(99));
        r.setPublicKey(0, bytes32(0));
        assertEq(r.publicKey(0), bytes32(0));
    }

    function testSkipOnlyRotatedWordAndAcceptSameBlockAnchor() public {
        r.setPublicKey(0, bytes32(uint256(1)));
        commit(0, 3);
        bytes memory updates = abi.encodePacked(uint32(0), uint224(4), uint32(100), uint224(1));
        bytes memory proof = proofFor(updates);
        r.setPublicKey(0, bytes32(uint256(2)));
        uint256 previous = (uint256(43) << 224) | 3;
        vm.expectEmit(address(r));
        emit IRollup.StateCommitted(abi.encodePacked(uint32(0), previous, uint32(100), uint256(1)));
        r.commitState(42, updates, proof);
        assertEq(r.words(0), previous);
        assertEq(r.account(400), 1 * 256);
        vm.roll(44);
        vm.setBlockhash(43, keccak256("rotation"));
        r.commitState(
            43,
            updates,
            abi.encodePacked(keccak256(abi.encodePacked(block.chainid, address(r), blockhash(43), updates)))
        );
        assertEq(r.words(0), previous + 1);
    }

    function testAnchorExpiryAndReorg() public {
        bytes memory updates = abi.encodePacked(uint32(0), uint224(1));
        bytes memory proof = proofFor(updates);
        bytes32 hash = blockhash(42);
        vm.setBlockhash(42, keccak256("other"));
        vm.expectRevert("statement mismatch");
        r.commitState(42, updates, proof);
        assertEq(r.wordCount(), 0);
        vm.roll(42 + 8191);
        vm.mockCall(0x0000F90827F1C53a10cb7A02335B175320002935, abi.encode(uint256(42)), abi.encode(hash));
        r.commitState(42, updates, proof);
        vm.roll(42 + 8192);
        vm.expectRevert(IRollup.InvalidUpdate.selector);
        r.commitState(42, updates, proof);
    }

    function testFirstRegistrationAndDisjointCommitDoNotInvalidateProof() public {
        bytes memory updates = abi.encodePacked(uint32(0), uint224(1));
        bytes memory proof = proofFor(updates);
        r.setPublicKey(1, bytes32(uint256(10)));
        commit(1, uint256(1));
        assertEq(r.wordCount(), 2);
        r.commitState(42, updates, proof);
        assertEq(r.account(0), 1 * 256);
        assertEq(r.account(4), 1 * 256);
    }

    function testPartiallyCoveredProofEmitsMergedWordsAndReplayIsSilent() public {
        bytes memory updates = abi.encodePacked(uint32(0), uint224(2), uint32(9), uint224(1));
        bytes memory proof = proofFor(updates);
        commit(0, uint256(1));
        commit(9, uint256(3));
        vm.expectEmit(address(r));
        emit IRollup.StateCommitted(abi.encodePacked(uint32(0), uint256(2), uint32(9), uint256(3)));
        r.commitState(42, updates, proof);
        vm.recordLogs();
        r.commitState(42, updates, proof);
        assertEq(vm.getRecordedLogs().length, 0);
        assertEq(r.words(0), 2);
        assertEq(r.words(9), 3);
        vm.expectRevert("statement mismatch");
        r.commitState(42, updates, hex"");
    }

    function testRevocationSkipsNeighborButStillChecksProof() public {
        r.setPublicKey(0, bytes32(uint256(1)));
        bytes memory updates = abi.encodePacked(uint32(0), uint224(1) | (uint224(3) << 56));
        bytes memory proof = proofFor(updates);
        commit(0, 2);
        r.setPublicKey(0, bytes32(0));
        vm.expectRevert("statement mismatch");
        r.commitState(42, updates, "");
        r.commitState(42, updates, proof);
        assertEq(r.account(0), 2 * 256);
        assertEq(r.account(1), 0);
        assertEq(r.words(0) >> 224, 43);
    }

    function testFuzzCommutativeMerge(uint224 a, uint224 b) public {
        vm.assume(a != 0 && b != 0);
        commit(0, a);
        commit(0, b);
        commit(1, b);
        commit(1, a);
        assertEq(r.words(0), r.words(1));
        for (uint64 lane; lane < 4; ++lane) {
            uint64 x = uint56(a >> (56 * lane));
            uint64 y = uint56(b >> (56 * lane));
            assertEq(r.account(lane), (x > y ? x : y) * 256);
        }
    }
}

contract RollupEncodingTest is RollupBase {
    function testChainAndDeploymentBound() public {
        bytes memory updates = abi.encodePacked(uint32(0), uint224(1));
        bytes memory proof = proofFor(updates);
        vm.chainId(block.chainid + 1);
        vm.expectRevert("statement mismatch");
        r.commitState(42, updates, proof);
        Rollup other = Rollup(deployCode("Rollup.sol:Rollup"));
        proof = proofFor(updates);
        vm.expectRevert("statement mismatch");
        other.commitState(42, updates, proof);
    }

    function testVerifierCannotMutateAndFailureRollsBack() public {
        vm.etch(address(r.VERIFIER()), address(new MutatingVerifier()).code);
        vm.expectRevert();
        r.commitState{gas: 500000}(42, abi.encodePacked(uint32(10), uint224(1)), "");
        assertEq(r.wordCount(), 0);
        assertEq(r.account(40), 0);
    }

    function testMissingVerifierFailsClosed() public {
        vm.etch(address(r.VERIFIER()), hex"");
        vm.expectRevert();
        r.commitState{gas: 500000}(42, abi.encodePacked(uint32(10), uint224(1)), "");
        assertEq(r.wordCount(), 0);
    }

    function testFramingDuplicatesDescendingAndNoop() public {
        vm.expectRevert(IRollup.InvalidEncoding.selector);
        r.commitState(42, "", "");
        vm.expectRevert(IRollup.InvalidEncoding.selector);
        r.commitState(42, hex"01", "");
        vm.expectRevert(IRollup.InvalidUpdate.selector);
        r.commitState(42, abi.encodePacked(uint32(1), uint224(1), uint32(1), uint224(2)), "");
        vm.expectRevert(IRollup.InvalidUpdate.selector);
        r.commitState(42, abi.encodePacked(uint32(1), uint224(1), uint32(0), uint224(2)), "");
        vm.expectRevert(IRollup.InvalidUpdate.selector);
        r.commitState(42, abi.encodePacked(uint32(0), uint224(0)), "");
        assertEq(r.wordCount(), 0);
    }

    function testMaxSlotAndGetterBounds() public {
        commit(type(uint32).max, uint256(7) << 168);
        assertEq(r.wordCount(), uint256(1) << 32);
        assertEq(r.account((uint64(1) << 34) - 1), 7 * 256);
        assertEq(r.words(0), 0);
        vm.expectRevert();
        r.words(uint256(1) << 32);
        vm.expectRevert(IRollup.InvalidUpdate.selector);
        r.setPublicKey(uint64(1) << 34, bytes32(uint256(1)));
    }

    function testFreshEventContainsCompleteWords() public {
        bytes memory updates = abi.encodePacked(uint32(0), uint224(1), uint32(8), uint224(2));
        bytes memory proof = proofFor(updates);
        vm.recordLogs();
        r.commitState(42, updates, proof);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1);
        assertEq(logs[0].topics[0], keccak256("StateCommitted(bytes)"));
        assertEq(abi.decode(logs[0].data, (bytes)), abi.encodePacked(uint32(0), uint256(1), uint32(8), uint256(2)));
    }

    function testGetterWidensBeforeConversionAndIgnoresCheckpoint() public {
        assertEq(r.ACCOUNT_UNIT_MWH(), 256);
        r.setPublicKey(0, bytes32(uint256(1)));
        commit(0, type(uint224).max);
        r.setPublicKey(0, bytes32(0));
        assertEq(r.words(0) >> 224, 43);
        for (uint64 id; id < 4; id++) {
            assertEq(r.account(id), type(uint64).max - 255);
        }
    }

    function testFuzzPacking(uint56 accountValue, uint8 rawLane) public {
        uint64 lane = rawLane % 4;
        uint256 pair = uint256(accountValue);
        vm.assume(pair != 0);
        commit(0, pair << (56 * lane));
        assertEq(r.account(lane), uint64(accountValue) * 256);
        assertEq(r.account((lane + 1) % 4), 0);
    }

    function testFourByteSlotAboveOldBoundary() public {
        uint32 slot = 0x01020304;
        commit(slot, uint256(1));
        assertEq(r.words(slot), uint256(1));
        assertEq(r.account(uint64(slot) * 4), 1 * 256);
        assertEq(r.wordCount(), uint256(slot) + 1);
        vm.expectRevert(IRollup.InvalidEncoding.selector);
        r.commitState(42, abi.encodePacked(uint24(1), uint224(1)), "");
    }

    function testRustFixture() public {
        string memory f = vm.readFile("test/fixtures/statement.json");
        address target = address(0x1111111111111111111111111111111111111111);
        vm.etch(target, address(r).code);
        vm.chainId(1);
        vm.store(target, bytes32(0), bytes32(uint256(2)));
        vm.store(target, keccak256(abi.encode(uint256(0))), bytes32(uint256(30000)));
        vm.setBlockhash(42, vm.parseJsonBytes32(f, ".blockHash"));
        Rollup(target)
            .commitState(42, vm.parseJsonBytes(f, ".payload"), abi.encodePacked(vm.parseJsonBytes32(f, ".commitment")));
        assertEq(Rollup(target).account(0), 30000 * 256);
        assertEq(Rollup(target).account(3), 99840);
        assertEq(Rollup(target).account(4), 1536);
    }
}
