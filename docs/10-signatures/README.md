---
authors: [ivanzzeth]
created: 2021-11-16
status: stable
description: "签名与元交易章节索引"
---

# 签名与元交易

| 篇 | 讲什么 |
| --- | --- |
| [ecrecover 与签名](./ecrecover.md) | 把 65 字节签名拆成 (r, s, v)，用 `ecrecover` 恢复签名者，以及前端怎么做 personal sign |
| [元交易系列一：什么是元交易](./meta-tx-1.md) | 为什么用户可以不付 gas |
| [元交易系列二：合约实现](./meta-tx-2.md) | Hash、ECDSA、EIP-712 前置知识，Forwarder 与 ERC-2771 |
| [元交易系列三：前端发起元交易](./meta-tx-3.md) | 部署合约，前端签名并通过中继提交 |

相关标准：[EIP-191](https://eips.ethereum.org/EIPS/eip-191)（签名数据格式）、[EIP-712](https://eips.ethereum.org/EIPS/eip-712)（结构化数据签名）、[EIP-1271](https://eips.ethereum.org/EIPS/eip-1271)（合约钱包签名验证）、[EIP-2771](https://eips.ethereum.org/EIPS/eip-2771)（元交易）、[EIP-2612](https://eips.ethereum.org/EIPS/eip-2612)（Permit）。
