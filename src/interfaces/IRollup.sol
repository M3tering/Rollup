// SPDX-License-Identifier: MIT
pragma solidity ^0.8.37;

interface IM3ter {
    function ownerOf(uint256 id) external view returns (address);
}

interface IRollup {
    error InvalidEncoding();
    error InvalidUpdate();
    error InvalidSignature();
    error Unauthorized();
    error KeyAlreadyRegistered();
    error KeyNotFound();
    event KeyChanged(uint64 indexed id, bytes32 key);
    /// @notice Complete post-merge words for all submitted slots when any account advances.
    event StateCommitted(bytes updates);
    event ProgramVKeyChanged(bytes32 previousVKey, bytes32 newVKey);

    /// @notice Merge sorted slot/claim records by lane. A zero lane makes no claim.
    /// A valid proof already covered in full succeeds silently.
    function commitState(uint64 anchor, bytes calldata updates, bytes calldata proof) external;
    function submitReading(uint64 id, bytes calldata message, bytes32 r, bytes32 s) external;
    function setPublicKey(uint64 id, bytes32 key) external;
    function setProgramVKey(bytes32 newVKey) external;

    function ACCOUNT_BITS() external view returns (uint8);
    /// @notice Number of mWh represented by one unit in a packed account.
    function ACCOUNT_UNIT_MWH() external view returns (uint16);
    function FORMAT() external view returns (uint8);
    /// @notice Raw word with four uint56 counts (256 mWh each) below a uint32 key checkpoint.
    function words(uint256 slot) external view returns (uint256);
    function wordCount() external view returns (uint256);
    function publicKey(uint64 id) external view returns (bytes32);
    function m3terId(bytes32 key) external view returns (uint64);
    /// @notice Settled lifetime account in mWh, rounded down to a multiple of 256 mWh.
    function account(uint64 id) external view returns (uint64);
}
