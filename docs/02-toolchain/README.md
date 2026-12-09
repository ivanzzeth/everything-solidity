# 工具链

## IDE 与开发框架

> [!NOTE]
> **2026 更新**：下面的对比写于 2022 年。现在的格局是：**Foundry** 是主流（测试用 Solidity 写，速度快，自带 fuzz/invariant 测试、`cast`、`anvil`、`chisel`）；**Hardhat 3** 适合 TypeScript 生态的项目；**Remix** 仍然适合快速验证；**Truffle 已于 2023 年停止维护**。编辑器用 VS Code / Cursor 加 Solidity 插件即可。

### 目前主流的 IDE（2022）

- **Remix**
- **Truffle**
- **Hardhat**

Remix 没有太多依赖项，适合快速验证原型，**对新手入门非常友好**。Truffle 的 console 让你更容易与合约交互，Boxes 生态有助于快速构建 DApp，是**快速开发 DApp 的不错选择**。Hardhat 有丰富的插件体系、更好的类型支持（TypeScript），**更适合专业人士使用**。

参考：[Hardhat vs Truffle vs Remix - Which is the best for blockchain development?](https://theblockchainguy.dev/hardhat-vs-truffle-vs-remix)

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

> [!NOTE]
> **2026 补充**：在 Foundry 项目里不用单独装 solc。`forge build` 会产出 `out/Storage.sol/Storage.json`，用 `jq '.abi' …` 和 `jq -r '.bytecode.object' …` 拆出 abi 和 bin，再交给 abigen 即可。另外 `forge bind` 能直接生成 Rust 绑定。
