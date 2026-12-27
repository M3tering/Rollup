// SPDX-License-Identifier: MIT
pragma solidity ^0.8.37;
import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {Rollup} from "../src/Rollup.sol";
import {TestM3ter, TestVerifier} from "./Rollup.t.sol";

contract RollupHandler is Test {
    Rollup public r;
    uint64[32] public accounts;

    uint256 public commits;

    constructor(Rollup target) {
        r = target;
    }

    function update(uint8 rawMeter, uint56 units) external {
        uint64 id = rawMeter % 32;
        uint64 slot = id / 4;
        uint256 shift = 56 * (id % 4);
        uint64 total = units == 0 ? 1 : units;
        uint224 value = uint224(uint256(total) << shift);
        bytes32 commitment = keccak256(abi.encodePacked(block.chainid, address(r), blockhash(42), uint32(slot), value));
        r.commitState(42, abi.encodePacked(uint32(slot), value), abi.encodePacked(commitment));
        if (total > accounts[id]) accounts[id] = total;
        ++commits;
    }
}

contract RollupInvariantTest is StdInvariant, Test {
    Rollup r;
    RollupHandler h;

    function setUp() public {
        vm.roll(43);
        vm.setBlockhash(42, keccak256("fixture"));
        r = new Rollup();
        vm.etch(address(r.VERIFIER()), address(new TestVerifier()).code);
        h = new RollupHandler(r);
        bytes4[] memory selectors = new bytes4[](1);
        selectors[0] = h.update.selector;
        targetSelector(FuzzSelector(address(h), selectors));
        targetContract(address(h));
    }

    function invariantMatchesIndependentMeterModel() public view {
        for (uint64 m; m < 32; ++m) {
            assertEq(r.account(m), h.accounts(m) * 256);
        }
        assertLe(r.wordCount(), 8);
        assertEq(r.account(32), 0);
    }
}
