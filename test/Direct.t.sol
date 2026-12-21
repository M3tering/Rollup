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
    uint64 constant TOTAL = 0xfedcba9876543210;

    function setUp() public {
        target = new Rollup();
        vm.etch(target.M3ter(), address(new TestM3ter()).code);
        TestM3ter(target.M3ter()).setOwner(address(this));
        vm.etch(address(target.VERIFIER()), address(new TestVerifier()).code);
        string memory fixture = vm.readFile("test/fixtures/register.json");
        key = vm.parseBytes32(string.concat("0x", vm.parseJsonString(fixture, ".key")));
        message = vm.parseBytes(string.concat("0x", vm.parseJsonString(fixture, ".message")));
        (r, s) = abi.decode(
            vm.parseBytes(string.concat("0x", vm.parseJsonString(fixture, ".signature"))), (bytes32, bytes32)
        );
        target.setPublicKey(7, key);
    }

    function testPermissionlessSubmissionAndReplay() public {
        vm.expectEmit(address(target));
        emit IRollup.StateCommitted(abi.encodePacked(uint32(1), uint256(TOTAL) << 192));
        vm.prank(address(0xBEEF));
        target.submitReading(7, message, r, s);
        assertEq(target.account(7), TOTAL);
        assertEq(target.words(0), 0);
        assertEq(target.account(6), 0);
        vm.expectRevert(IRollup.InvalidUpdate.selector);
        target.submitReading(7, message, r, s);
    }

    function testDirectPreservesNeighborAndMergesConcurrentProof() public {
        uint256 old = 50;
        bytes32 empty = keccak256(new bytes(128));
        target.commitState(
            abi.encodePacked(uint32(1), old),
            abi.encodePacked(keccak256(abi.encodePacked(block.chainid, address(target), uint32(1), old, empty)))
        );
        uint256 proposed = (uint256(TOTAL - 1) << 192) | 51;
        bytes32 digest = keccak256(
            abi.encodePacked(
                block.chainid,
                address(target),
                uint32(1),
                proposed,
                keccak256(abi.encode(bytes32(0), bytes32(0), bytes32(0), key))
            )
        );
        target.submitReading(7, message, r, s);
        vm.expectEmit(address(target));
        emit IRollup.StateCommitted(abi.encodePacked(uint32(1), (uint256(TOTAL) << 192) | 51));
        target.commitState(abi.encodePacked(uint32(1), proposed), abi.encode(digest));
        assertEq(target.account(4), 51);
        assertEq(target.account(7), TOTAL);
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
        assertEq(target.wordCount(), 0);
    }
}
