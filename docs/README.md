# Solidity 知识库 · 复习目录

按"入门 → 语言 → 底层 → 工程 → 安全 → 应用 → 面试"排序。复习时可以直接从[面试题](./12-interview/README.md)倒查：每道题都链接回对应章节。

| # | 章 | 内容 |
| --- | --- | --- |
| 01 | [智能合约入门](./01-smart-contract-basics/README.md) | 什么是智能合约，学习路线（2026 版） |
| 02 | [工具链](./02-toolchain/README.md) | Foundry / Hardhat / Remix，solc + abigen 生成 Go 绑定 |
| 03 | [NatSpec 注释](./03-natspec/README.md) | 文档注释标签、继承、用户/开发者文档输出 |
| 04 | [存储与内存布局](./04-storage-and-memory/README.md) | storage 槽位计算、memory / calldata 布局 |
| 05 | [ABI 规范](./05-abi/README.md) | 函数选择器、参数编码、事件与错误、packed 编码 |
| 06 | [内联汇编与 Yul](./06-inline-assembly/README.md) | `assembly {}` 用法、约定、Yul 语法 |
| 07 | [EVM](./07-evm/README.md) | 状态机视角、`CALL` / `DELEGATECALL` / `CREATE2` 等关键操作码 |
| 08 | [Gas 优化](./08-gas-optimization/README.md) | 变量打包、减少存储写入、编译优化 |
| 09 | [安全](./09-security/README.md) | 漏洞清单、检测技术、安全开发建议 |
| 10 | [签名与元交易](./10-signatures/README.md) | ecrecover、EIP-712、ERC-2771 元交易三部曲 |
| 11 | [代币标准](./11-token-standards/README.md) | ERC-20 / 721 / 1155 与常用 ERC 清单 |
| 12 | [面试题](./12-interview/README.md) | 智能合约开发、测试、部署、优化、安全、标准 |

## 阅读约定

- `> [!NOTE] 2026 更新`：原笔记写于 2021–2023 年，已经过时或不准确的地方用这种注释标出，原文保留。
- 面试题里 **A：** 是原答案，**A（补）：** 是整理时补的答案。
- 标注"译自官方文档"的章节，以 [Solidity 官方文档](https://docs.soliditylang.org/) 原文为准。
