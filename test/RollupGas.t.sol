// SPDX-License-Identifier: MIT
pragma solidity ^0.8.37;
import {Test} from "forge-std/Test.sol";
import {Rollup} from "../src/Rollup.sol";
import {TestVerifier} from "./Rollup.t.sol";

contract RollupGasTest is Test {
    function testGas4096WorstCase() public {
        benchmark(4096, false, 4);
    }

    function testGas128Reused() public {
        benchmark(128, false, 4);
    }

    function testGas512Reused() public {
        benchmark(512, false, 4);
    }

    function testGas768Reused() public {
        benchmark(768, false, 4);
    }

    function testGas1024Reused() public {
        benchmark(1024, false, 4);
    }

    function testGas128Fresh() public {
        benchmark(128, true, 4);
    }

    function testGas512Fresh() public {
        benchmark(512, true, 4);
    }

    function testGas512OneMeter() public {
        benchmark(512, false, 1);
    }

    function benchmark(uint256 count, bool fresh, uint256 changedMeters) internal {
        Rollup target = new Rollup();
        vm.etch(address(target.VERIFIER()), address(new TestVerifier()).code);
        vm.roll(43);
        vm.setBlockhash(42, keccak256("fixture"));
        bytes memory payload = new bytes(32 * count);
        uint256 old;
        uint256 value;
        for (uint256 p; p < 4; ++p) {
            old |= uint256(10000) << (56 * p);
            if (p < changedMeters) value |= uint256(10001) << (56 * p);
        }
        if (count == 4096) value = type(uint224).max;
        uint256 base = uint256(keccak256(abi.encode(uint256(0))));
        for (uint256 i; i < count; ++i) {
            if (!fresh) vm.store(address(target), bytes32(base + i), bytes32(old));
            assembly { mstore(add(add(payload, 32), mul(i, 32)), or(shl(224, i), value)) }
        }
        if (!fresh) vm.store(address(target), bytes32(0), bytes32(count));
        bytes memory transcript = abi.encodePacked(block.chainid, address(target), blockhash(42), payload);
        measure(target, payload, abi.encodePacked(keccak256(transcript)), count);
    }

    function measure(Rollup target, bytes memory payload, bytes memory proof, uint256 count) internal {
        bytes memory callData = abi.encodeCall(target.commitState, (42, payload, proof));
        uint256 intrinsic = 21000;
        for (uint256 i; i < callData.length; ++i) {
            intrinsic += callData[i] == 0 ? 4 : 16;
        }
        vm.cool(address(target));
        vm.cool(address(target.VERIFIER()));
        uint256 beforeGas = gasleft();
        target.commitState(42, payload, proof);
        uint256 used = beforeGas - gasleft();
        emit log_named_uint("words", count);
        emit log_named_uint("execution (mock verifier, includes CALL overhead)", used);
        emit log_named_uint("intrinsic calldata gas (32-byte mock proof)", intrinsic);
        emit log_named_uint("execution plus intrinsic", used + intrinsic);
        emit log_named_uint("payload bytes", payload.length);
    }
}
