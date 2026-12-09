---
authors: [ivanzzeth]
created: 2021-11-16
status: stable
description: "什么是智能合约，以及 2026 年的学习路线"
---

# 智能合约入门

## 什么是智能合约

以太坊区块链被称为世界计算机，其最重要的特点就是在去信任的情况下，正确执行程序代码，这些代码就被称为**智能合约**。

智能合约你可以理解为是法律合同。

在以前，两个人之间要达成某些协议，就需要签订合同，一旦有人违法了合同中的约定，就会受到法律的制裁，例如，罚款。但是合同可能被损毁，因为违约，双方打官司时，审判权在法院手中，传统的合同并不能有效的避免此类情况的发生。

而现在，有了智能合约，一些合同中的条款可以搬到智能合约中，智能合约让其公开透明、不可篡改，合约不会在你不知情的情况下被恶意销毁，合约的审判者不是法官，而是一段计算机程序（代码），这段程序在你们"签"下智能合约的时候就已经确定了，它的审判标准对任何人都是公开透明的，因此任何的违约，都会触发智能合约的惩罚条件，受到侵害的一方可以通过智能合约直接惩罚违约者，而不需要法律仲裁。

代码即法律，在你签定的那刻起，没有任何人能够修改这个法律。

> [!NOTE]
> **类比的边界**："代码即法律"指的是**执行**不可篡改，不代表代码写的就是你以为的意思：有 bug 的代码同样会被"严格执行"（The DAO 事件）。另外，可升级合约（见[面试题 · 可升级合约](../12-interview/README.md#开发)）意味着管理员**可以**改规则，"没有任何人能修改"并不总是成立。

## 学习路线

原始路线（2021 年整理）中的条目，按 2026 年的现状更新：

| 阶段 | 学什么 | 2026 推荐 |
| --- | --- | --- |
| 语法 | 合约结构、类型、可见性、事件、错误 | [Solidity 官方文档](https://docs.soliditylang.org/) |
| 框架 | 编译、测试、部署 | **Foundry** 为主，Hardhat 为辅（Truffle 已停止维护），见[工具链](../02-toolchain/README.md) |
| 单元测试 | 单测、模糊测试、不变量测试 | `forge test` |
| 底层 | 存储布局、ABI、汇编、EVM | 本仓 [04](../04-storage-and-memory/README.md)～[07](../07-evm/README.md) 章 |
| 安全 | 常见漏洞与工具 | [安全](../09-security/README.md)；Slither、[Ethernaut](https://ethernaut.openzeppelin.com/) 实战 |
| Gas 优化 | 省 gas 技巧、编译优化 | [Gas 优化](../08-gas-optimization/README.md) |
| 可升级合约 | 代理模式 | [OpenZeppelin Upgrades](https://docs.openzeppelin.com/upgrades-plugins/) |
| 标准 | ERC20 / 721 / 1155 / 712 / 4626 | [代币标准](../11-token-standards/README.md) |
| 与合约交互 | 前端/后端调用合约 | 前端 viem / ethers v6；Go 用 abigen；TS 类型生成用 TypeChain 或 wagmi CLI |
| 事件监听 | 索引链上事件 | The Graph Subgraph、Ponder、自建索引 |
| 发布 | 源码验证 | `forge verify-contract`、Etherscan / Sourcify |

### 原始路线中的资料链接

- 安全
  - [An Introduction to Smart Contract Security](https://www.getastra.com/blog/security-audit/an-introduction-to-smart-contract-security/)
  - [Slither](https://github.com/crytic/slither/wiki/Detector-Documentation)
  - [Manticore](https://github.com/trailofbits/manticore)（已归档，不再维护）
- Gas
  - [Solidity gas optimization tips](https://mudit.blog/solidity-gas-optimization-tips/)
  - [How to optimize gas cost in a Solidity smart contract? 6 tips](https://eattheblocks.com/how-to-optimize-gas-cost-in-a-solidity-smart-contract-6-tips/)
- [EIP 列表](https://eips.ethereum.org/all)
- 交互库：[web3.js](https://web3js.readthedocs.io/)（2025 年起停止维护）、[web3.py](https://web3py.readthedocs.io/)、[TypeChain](https://github.com/dethcrypto/TypeChain)
- 事件：[Subgraph](https://thegraph.com/docs/)
- 发布：[在 Etherscan 上验证源码](https://forum.openzeppelin.com/t/how-to-verify-with-hardhat-or-truffle-a-smart-contract-using-openzeppelin-contracts/4119)
- 视频：[How to Become a Smart Contract Engineer - Roadmap 2020](https://www.youtube.com/watch?v=wNhAVahE-jk)
- 练手项目：DEX（[Uniswap](https://uniswap.org/)、[PancakeSwap](https://pancakeswap.finance/)）、[Ocean](https://market.oceanprotocol.com/)、多签钱包（[Safe](https://safe.global/)）、[元交易](https://docs.openzeppelin.com/contracts/api/metatx)

## 示例合约（待写）

- 盲盒
- 多重签名钱包
- 元交易：已有，见[签名与元交易](../10-signatures/README.md)
