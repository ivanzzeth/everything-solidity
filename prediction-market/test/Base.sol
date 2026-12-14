// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import {Test} from "forge-std/Test.sol";
import {IConditionalTokens} from "../src/IConditionalTokens.sol";

/// @notice 所有实验共用的基类:部署真实的 0.5.10 ConditionalTokens 字节码 + 一些常量。
abstract contract Base is Test {
    /// Hardhat 公开测试账户 #1,手册里作示例 oracle(只用地址,不涉及私钥)
    address internal constant ORACLE = 0x70997970C51812dc3A010C7d01b50e0d17dc79C8;
    /// Polygon USDC.e,手册里算 positionId 用的抵押品地址(只当一个地址常量,链上没有它)
    address internal constant USDC_E = 0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174;

    /// 部署由 solc 0.5.10 编译的真实 Gnosis ConditionalTokens(artifact 由 scripts/build-ctf.mjs 生成)
    function deployCTF() internal returns (IConditionalTokens) {
        return IConditionalTokens(deployCode("artifacts/ctf/ConditionalTokens.json"));
    }

    /// 单元素/双元素/三元素数组的小工具
    function arr(uint256 a, uint256 b) internal pure returns (uint256[] memory r) {
        r = new uint256[](2);
        r[0] = a;
        r[1] = b;
    }

    function arr(uint256 a, uint256 b, uint256 c) internal pure returns (uint256[] memory r) {
        r = new uint256[](3);
        r[0] = a;
        r[1] = b;
        r[2] = c;
    }

    function arr(uint256 a) internal pure returns (uint256[] memory r) {
        r = new uint256[](1);
        r[0] = a;
    }
}
