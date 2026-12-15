---
authors: [ivanzzeth]
created: 2026-12-15
status: stable
description: "预测市场合约原理:ConditionalTokens、CTFExchange、NegRisk、UMA 适配器,配 Foundry 实测"
---

# 预测市场合约原理

从"价格为什么是概率"一路讲到 Polymarket 一套合约的链上实现:

```mermaid
flowchart LR
  A["01 直觉"] --> B["02 ConditionalTokens"]
  B --> C["03 Oracle / UMA"]
  B --> D["04 CTFExchange"]
  D --> E["05 签名与 Safe"]
  D --> F["07 手续费模块"]
  B --> G["06 NegRisk"]
  D -.实测.-> H["08 Foundry 实测报告"]
  D --> I["09 合约安全:已披露的漏洞与事故"]
```

| # | 篇 | |
| --- | --- | --- |
| 1 | [预测市场直觉:价格为什么是概率](./01-intuition.md) |
| 2 | [ConditionalTokens 框架](./02-conditional-tokens.md) |
| 3 | [Oracle 与 UMA 适配器](./03-oracle-uma.md) |
| 4 | [CTFExchange 原理与架构](./04-ctf-exchange.md) |
| 5 | [签名类型与 Safe / ERC-1271 校验](./05-signatures-safe.md) |
| 6 | [NegRisk 多结果市场](./06-neg-risk.md) |
| 7 | [交易所手续费模块](./07-fee-module.md) |
| 8 | [合约实测报告(Foundry)](./08-lab-report.md) |
| 9 | [合约安全:已披露的漏洞与事故](./09-security-history.md) |

每章按"直觉 → 从零推导 → 对照源码 → 带数字走一遍 → 结构图"组织。带数字的例子都用 Python 验算过,并在 `prediction-market/` 里用真实合约源码跑 Foundry 测试复核。源码以仓库内 `prediction-market/lib/` 的固定提交为准。
