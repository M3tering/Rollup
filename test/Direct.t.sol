// SPDX-License-Identifier: MIT
pragma solidity ^0.8.37;
import {Test} from "forge-std/Test.sol";
import {Rollup} from "../src/Rollup.sol";
import {IRollup} from "../src/interfaces/IRollup.sol";
import {TestM3ter, TestVerifier} from "./Rollup.t.sol";

contract DirectTest is Test {
    Rollup target;
    bytes32 key;
    bytes message;
    bytes32 r;
    bytes32 s;
    uint64 constant UNITS = 0xfedcba98765432;

    function setUp() public {
        target = new Rollup();
        vm.etch(target.M3ter(), address(new TestM3ter()).code);
        TestM3ter(target.M3ter()).setOwner(address(this));
        vm.etch(address(target.VERIFIER()), address(new TestVerifier()).code);
        string memory fixture = vm.readFile("test/fixtures/account.json");
        key = vm.parseBytes32(string.concat("0x", vm.parseJsonString(fixture, ".key")));
        message = vm.parseBytes(string.concat("0x", vm.parseJsonString(fixture, ".message")));
        (r, s) = abi.decode(
            vm.parseBytes(string.concat("0x", vm.parseJsonString(fixture, ".signature"))), (bytes32, bytes32)
        );
        target.setPublicKey(7, key);
    }

    function testPermissionlessSubmissionAndReplay() public {
        vm.expectEmit(address(target));
        emit IRollup.StateCommitted(abi.encodePacked(uint32(1), uint256(UNITS) << 168));
        vm.prank(address(0xBEEF));
        target.submitReading(7, message, r, s);
        assertEq(target.account(7), 0xfedcba9876543200);
        assertEq(target.words(0), 0);
        assertEq(target.account(6), 0);
        vm.expectRevert(IRollup.InvalidUpdate.selector);
        target.submitReading(7, message, r, s);
    }

    function testDirectPreservesNeighborAndMergesConcurrentProof() public {
        vm.roll(43);
        vm.setBlockhash(42, keccak256("fixture"));
        bytes memory updates = abi.encodePacked(uint32(1), uint224(50));
        target.commitState(
            42, updates, abi.encode(keccak256(abi.encodePacked(block.chainid, address(target), blockhash(42), updates)))
        );
        uint224 proposed = (uint224(UNITS - 1) << 168) | 51;
        bytes32 digest = keccak256(abi.encodePacked(block.chainid, address(target), blockhash(42), uint32(1), proposed));
        target.submitReading(7, message, r, s);
        vm.expectEmit(address(target));
        emit IRollup.StateCommitted(abi.encodePacked(uint32(1), (uint256(UNITS) << 168) | 51));
        target.commitState(42, abi.encodePacked(uint32(1), proposed), abi.encode(digest));
        assertEq(target.account(4), 51 * 256);
        assertEq(target.account(7), 0xfedcba9876543200);
    }

    function testHistoricalLookupDoesNotAuthorizeRetiredSigner() public {
        target.setPublicKey(7, keccak256("replacement"));
        assertEq(target.m3terId(key), 7);
        vm.expectRevert(IRollup.InvalidSignature.selector);
        target.submitReading(7, message, r, s);
        target.setPublicKey(7, bytes32(0));
        assertEq(target.m3terId(key), 7);
        vm.expectRevert(IRollup.KeyNotFound.selector);
        target.submitReading(7, message, r, s);
        assertEq(target.account(7), 0);
    }

    function testRejectUnauthenticatedData() public {
        vm.expectRevert(IRollup.InvalidEncoding.selector);
        target.submitReading(7, hex"01fedcba9876543210", r, s);
        vm.expectRevert(IRollup.InvalidEncoding.selector);
        target.submitReading(7, hex"fedcba9876543210", r, s);
        vm.expectRevert(IRollup.InvalidSignature.selector);
        target.submitReading(7, hex"00fedcba9876543211", r, s);
        vm.expectRevert(IRollup.InvalidSignature.selector);
        target.submitReading(7, message, r, bytes32(type(uint256).max));
        vm.expectRevert(IRollup.InvalidSignature.selector);
        target.submitReading(7, message, bytes32(bytes1(0x01)), s);
        vm.expectRevert(IRollup.KeyNotFound.selector);
        target.submitReading(6, message, r, s);
        target.setPublicKey(7, bytes32(bytes1(0x01)));
        vm.expectRevert(IRollup.InvalidSignature.selector);
        target.submitReading(7, message, r, s);
        assertEq(target.account(7), 0);
        assertEq(target.words(1) >> 224, block.number);
    }
}
