---
authors: [ivanzzeth]
created: 2022-03-06
status: stable
description: "Foundry / Hardhat / Remix 怎么选，以及用 abigen 生成 Go 绑定"
---

# 工具链

## IDE 与开发框架

| 工具 | 适合 | 特点 |
| --- | --- | --- |
| **Foundry** | 大多数合约项目（主流） | 测试用 Solidity 写，编译和测试都很快；自带 fuzz / invariant 测试，以及 `cast`（命令行调链）、`anvil`（本地节点）、`chisel`（Solidity REPL） |
| **Hardhat 3** | 重度依赖 TypeScript 的项目 | 插件生态丰富，脚本和测试可以用 TS 写；3.x 起也支持 Solidity 测试 |
| **Remix** | 快速验证、入门 | 浏览器里直接写、编译、部署，不用装任何东西，对新手最友好 |

编辑器用 VS Code 或 Cursor 加 Solidity 插件即可。

早年常见的 **Truffle** 已于 2023 年停止维护，老项目里还能见到 `truffle-config.js`，新项目不要再用。

## 用 solc + abigen 生成 Go 绑定

> 基于 solidity 0.7.0 版本

**1. 编写合约**

```solidity
pragma solidity >=0.6.0 <0.8.0;

/**
 * @title Storage
 * @dev Store & retrieve value in a variable
 */
contract Storage {

    uint256 number;

    /**
     * @dev Store value in variable
     * @param num value to store
     */
    function store(uint256 num) public {
        number = num;
    }

    /**
     * @dev Return value 
     * @return value of 'number'
     */
    function retrieve() public view returns (uint256){
        return number;
    }
}
```

**2. 从 solidity 文件生成 ABI 与 bin**

```bash
# solc -o . --abi xxx.sol
solc -o . --abi Storage.sol
# solc -o . --bin xxx.sol
solc -o . --bin Storage.sol
```

**3. 生成 Go 文件**

只需要用 Go 与合约交互时：

```bash
# example 是包名，按需替换
# abigen --abi=xxx.abi --pkg=example --out=xxx.go
abigen --abi=Storage.abi --pkg=Storage --out=Storage.go
```

还需要用 Go 部署合约时，把 bin 也带上：

```bash
# abigen --bin=xxx.bin --abi=xxx.abi --pkg=example --out=xxx.go
abigen --bin=Storage.bin --abi=Storage.abi --pkg=example --out=Storage.go
```

### 在 Foundry 项目里生成

Foundry 项目不用单独装 solc。`forge build` 会产出 `out/Storage.sol/Storage.json`，从里面拆出 abi 和 bin，再交给 abigen：

```bash
forge build
jq '.abi' out/Storage.sol/Storage.json > Storage.abi
jq -r '.bytecode.object' out/Storage.sol/Storage.json > Storage.bin
abigen --bin=Storage.bin --abi=Storage.abi --pkg=storage --out=Storage.go
```

需要 Rust 绑定的话，`forge bind` 可以直接生成。
