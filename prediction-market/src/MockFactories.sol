// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

/// @notice 极简的 Polymarket Proxy 钱包工厂替身。
/// @dev CTFExchange 只调用 getImplementation() 用来按 CREATE2 公式"推导"代理钱包地址,
///      从不要求该地址真有代码。所以测试里只需一个能返回 implementation 地址的合约。
contract MockProxyFactory {
    address public immutable implementation;

    constructor(address impl) {
        implementation = impl;
    }

    function getImplementation() external view returns (address) {
        return implementation;
    }
}

/// @notice 极简的 Gnosis Safe 工厂替身:CTFExchange 只调用 masterCopy()。
contract MockSafeFactory {
    address public immutable singleton;

    constructor(address master) {
        singleton = master;
    }

    function masterCopy() external view returns (address) {
        return singleton;
    }
}
