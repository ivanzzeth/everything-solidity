# everything-solidity

Solidity 的一切：知识笔记、可运行的示例与解题代码。

## 目录

| 目录 | 内容 | 状态 |
| --- | --- | --- |
| [`docs/`](./docs/README.md) | Solidity 知识笔记（语言、存储布局、ABI、汇编、EVM、Gas、安全、签名、标准、面试题） | ✅ 已整理 |
| [`prediction-market/`](./prediction-market/README.md) | 预测市场合约实测:用真实的 Gnosis CTF / Polymarket Exchange / NegRisk / FeeModule 源码跑 Foundry 测试,复现手册里的带数字例子 | ✅ 可运行 |
| `ethernaut/` | [Ethernaut](https://ethernaut.openzeppelin.com/) 逐关讲解、解法与可运行测试 | 🚧 计划中 |

## 与 everything-ai 的关系

本仓库以 git submodule 的形式挂进 [everything-ai](https://github.com/ivanzzeth/everything-ai)，由它负责展示和交互动效；**代码的编译、测试和运行都在本仓库内完成**，本仓库可以独立使用。

文档写法：

- 每个目录的 `README.md` 是这一节的首页，GitHub 上可以直接阅读。
- 目录名的数字前缀（`01-`、`02-`……）表示阅读顺序。
- 提示框统一用 GitHub alert 语法（`> [!NOTE]`）。

## License

[MIT](./LICENSE)
