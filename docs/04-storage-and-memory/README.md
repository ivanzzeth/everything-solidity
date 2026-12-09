---
authors: [ivanzzeth]
created: 2022-03-25
status: stable
description: "数据位置总览：storage、memory、calldata 各管什么"
---

# 存储与内存布局

理解数据在 EVM 里**放在哪、怎么排**，是读懂 gas 优化、代理升级、汇编以及一大批 Ethernaut 关卡（Vault、Privacy、Preservation、Alien Codex……）的前提。

| 篇 | 讲什么 |
| --- | --- |
| [存储布局](./storage-layout.md) | 状态变量怎么打包进 32 字节的槽，映射和动态数组的槽位怎么算，继承时的变量顺序，怎么读出 `private` 数据 |
| [内存与 Calldata 布局](./memory-and-calldata.md) | memory 的保留区与空闲指针，和 storage 布局的差异，calldata 布局，`delete` 清除变量 |

> 大部分译自 Solidity 官方文档 [Layout of State Variables in Storage](https://docs.soliditylang.org/en/latest/internals/layout_in_storage.html)，不准确处以原文为准。
