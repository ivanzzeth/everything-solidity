---
authors: [ivanzzeth]
created: 2022-03-25
status: stable
description: "EVM 章节索引"
---

# EVM

合约最终都跑在 EVM 上。这一章从"状态机"的视角看以太坊，并整理合约开发必须掌握的操作码。

| 篇 | 讲什么 |
| --- | --- |
| [EVM 概览](./evm.md) | 从账本到状态机，状态转移函数，以及 geth 里 `Call` / `DelegateCall` / `StaticCall` 的实现 |
| [操作码](./opcodes.md) | `CREATE` / `CREATE2` / `CALL` / `DELEGATECALL` / `STATICCALL` 的栈参数与语义 |

完整操作码表和交互式演示：[evm.codes](https://www.evm.codes/)。
