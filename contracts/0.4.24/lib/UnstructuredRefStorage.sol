// SPDX-FileCopyrightText: 2026 Quoti <info@quoti.org>
// SPDX-License-Identifier: MIT
pragma solidity 0.4.24;

/// @dev Assembly-based slot-access helpers for UnstructuredStorage-keyed
///      mappings. Solidity 0.4.24 does not allow returning `mapping storage`
///      references from functions, so reads/writes must go through assembly.
///
///      For a mapping at base slot B, the EVM slot of mapping[key] is
///      keccak256(abi.encode(key, B)) — the standard EIP-1967-compatible
///      formula. For nested mappings mapping[k1][k2], the slot is
///      keccak256(abi.encode(k2, keccak256(abi.encode(k1, B)))).
///
///      All functions are `internal` so they are inlined by the compiler —
///      no external call overhead.
library UnstructuredRefStorage {
    /// @dev Read mapping(address => uint256) at base slot `_position` for key `_key`.
    function storageMapAddressUint256Read(bytes32 _position, address _key)
        internal view returns (uint256 v)
    {
        bytes32 slot = keccak256(abi.encode(_key, _position));
        assembly { v := sload(slot) }
    }

    /// @dev Write mapping(address => uint256) at base slot `_position` for key `_key`.
    function storageMapAddressUint256Write(bytes32 _position, address _key, uint256 _value)
        internal
    {
        bytes32 slot = keccak256(abi.encode(_key, _position));
        assembly { sstore(slot, _value) }
    }

    /// @dev Read mapping(address => mapping(address => uint256)) at base slot `_position`
    ///      for keys `_k1`, `_k2`.
    function storageMapAddressMapAddressUint256Read(
        bytes32 _position, address _k1, address _k2
    ) internal view returns (uint256 v) {
        bytes32 inner = keccak256(abi.encode(_k1, _position));
        bytes32 slot = keccak256(abi.encode(_k2, inner));
        assembly { v := sload(slot) }
    }

    /// @dev Write mapping(address => mapping(address => uint256)) at base slot `_position`
    ///      for keys `_k1`, `_k2`.
    function storageMapAddressMapAddressUint256Write(
        bytes32 _position, address _k1, address _k2, uint256 _value
    ) internal {
        bytes32 inner = keccak256(abi.encode(_k1, _position));
        bytes32 slot = keccak256(abi.encode(_k2, inner));
        assembly { sstore(slot, _value) }
    }
}
