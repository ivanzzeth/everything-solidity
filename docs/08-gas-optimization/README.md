---
authors: [ivanzzeth]
created: 2022-03-06
status: stable
description: "Solidity 省 gas 的常用技巧，以及哪些说法已经过时"
---

# 优化你的 Solidity 代码

## 优化技巧

### 打包你的变量

在以太坊中，你将为你使用的每个 storage slot（存储槽）支付 gas。一个 slot 是 256 位，你可以将许多变量打包到同一个 slot 中。打包由 Solidity 编译器与优化器自动完成，你只需要连续声明可打包的变量。

下面糟糕的示例代码将花费 3 个 slot：

```solidity
uint8 numberOne;
uint256 bigNumber;
uint8 numberTwo;
```

更好的方式是：

```solidity
uint8 numberOne;
uint8 numberTwo;
uint256 bigNumber;
```

 这个小的改动将为你节省大量的 gas，它只需要 2 个 slot 存储变量。另外需要注意，`struct`、`mapping`、`array` 总是会从一个新的 slot 开始。

### uint8 不是总比 uint256 便宜

EVM 一次只对 32 字节 / 256 位操作。这意味着如果你使用 `uint8`，EVM 会先把它转换为 `uint256`，转换操作会花费额外的 gas。如果你要定义单个变量并且不能打包，最好的办法就是使用 `uint256` 而不是 `uint8`。

### Mapping 往往比 Array 更便宜

动态数组在 storage 里是连续的：长度存在槽 `p`，元素从 `keccak256(p)` 起依次排列（见[存储布局](../04-storage-and-memory/storage-layout.md)）。按下标访问时，数组要多读一次长度槽、多做一次越界检查，`push` 还要多写一次长度；mapping 没有这两项开销，所以单点读写通常更便宜。

反过来，数组的元素可以打包：像 `uint8` 这样的小元素，32 个挤在一个槽里，批量读写时数组反而更省。另外 mapping 拿不到长度、也无法遍历全部元素。所以按用例选：只按 key 查找用 mapping，需要遍历或计数就用数组（或 mapping 加一个计数器）。

### 不是所有的元素都可以打包

关键字 `memory` 或 `calldata` 标记的变量不能打包。在函数调用与内存中使用较小的变量不会节省 gas。

### 使用 bytes32 而不是 string/bytes

如果你能把你的数据放进 32 字节，那么你应该使用 `bytes32` 数据类型而不是 `string` 或 `bytes`。因为它在 Solidity 中更便宜。通常，任何固定大小的变量都比可变大小的变量更便宜。

### 做更少的合约调用

每个合约调用会花费大量的 gas。为了优化，可以将你需要的**所有数据**通过**一次合约调用**获取到，而不是分多个合约调用。这跟许多其他语言的优化不太一样，Solidity 是特例。

### 引用类型参数用 calldata

数组、`bytes`、`string`、struct 这类引用类型的参数，如果声明为 `memory`，调用时会把整份数据从 calldata 拷贝进内存，参数越大越贵。函数里只读不改的话，就声明为 `calldata`，直接从调用数据里读，省掉这次拷贝。

早期只有 `external` 函数的参数能用 `calldata`，所以老文章会说"只在外部调用的函数标成 `external` 省 gas"。Solidity 0.6.9 起 `public` 函数的参数也能用 `calldata`，关键在参数的数据位置，用 `external` 还是 `public` 影响不大。

### 删除你不需要的变量

把 storage 槽从非零改回零会退回一部分 gas。不再需要的变量，可以用 `delete` 或赋默认值清掉。

退款的力度在 London 升级（EIP-3529，2021）后大幅缩水：清零一个槽只退 4800 gas，并且单笔交易的总退款不超过实际消耗的 1/5。所以清理存储是"顺手能省一点"，不是能拿来设计的省钱手段；早年靠退款套利的 gas token 也因此失效。

### 充分利用“短路规则”

当使用逻辑或（||）和逻辑与（&&）的时候，如果逻辑或的第一个函数被解析为 true，或逻辑与的第一个函数被解析为 false，那么就不会执行第二个函数，这就会为你节省第二个函数的执行成本。你需要根据函数执行的概率，进行排序，以减少函数执行。

### 减少更改存储数据

**改变存储数据的成本比修改内存或栈数据的成本更高**。所以你应该在计算完后，再更新存储数据，而不是实时更新。下面的示例代码演示了这个过程：

```solidity
contract Demo
{
    uint internal counter;
 
    // The below function updates the storage counter every time
    // This is a bad coding practice and should be avoided
    // as updating a storage variable is expensive
    function badFunction() external {
        for (uint i = 0; i < 100; i++){
            counter++;
        }
    }
	
    // This function uses a stack variable, j for calculations
    // and updates the storage variable at the last.
    // it's cheaper as updating a stack variable is almost free
    function betterFunction() external {
        uint j;
        for (uint i = 0; i < 100; i++){
            j++;
        }
        counter = j;
    }
    // I know, you don't need a loop for this :/
}
```

### 最小化链上数据

**当你设计一个 Dapp 时，你需要决定将哪些代码/数据放在链上和链下。你在链上投入的越少，你的 gas 成本就越少。**

那么如何决定将什么上链呢？对你的 Dapp 至关重要的代码和数据通常必须上链：游戏的经济性、学校在区块链成绩单系统中的签名等……通常，这将是你所有代码/数据的一小部分. 可以脱链的是元数据、文件、设置和所有非关键部分。

### 开启 Solidity 编译优化

当你编译 Solidity 智能合约时，你可以指定一个优化标志来告诉 Solidity 编译器生成高度优化的字节码。

优化器试图简化复杂的表达式，从而减少代码大小和执行成本，即，它可以减少合约部署以及对合约的外部调用所需的 gas。

为什么我们需要开启这个优化？不能只是 Solidity 的正常运行模式吗？嗯，它存在的原因是因为这种优化比正常编译需要更长的时间来运行。在开发中，这种较长的编译时间可能会很烦人，因此默认情况下它是关闭的。

Foundry 在 `foundry.toml` 里开启：

```toml
[profile.default]
optimizer = true
optimizer_runs = 200
```

Hardhat 在 `hardhat.config.ts` 里开启：

```typescript
export default {
  solidity: {
    version: "0.8.28",
    settings: { optimizer: { enabled: true, runs: 200 } },
  },
};
```

运行次数 ( `runs`) 大致指定了部署代码的每个操作码在合约生命周期内执行的频率。这意味着它是代码大小（部署成本）和代码执行成本（部署后的成本）之间的权衡参数。`runs` 为 1将产生简短但昂贵的代码。相反，较大的 `runs` 参数将生成更长但更省 gas 的代码。`runs` 的最大值为 `2**32-1` 。

### 常量交给编译器算

能在编译期确定的值，声明成 `constant` 或 `immutable`：它们不占 storage 槽，读取时直接内联进字节码，比普通状态变量便宜得多。

```solidity
bytes32 constant ROLE = keccak256("MINTER_ROLE");
```

早年的建议是把 `keccak256(...)` 手算成字面量再写进代码。现在开启优化器后，solc 会在编译期算好 `constant` 里对字面量的哈希，两种写法差距很小，可读性更重要。拿不准就用 `forge test --gas-report` 实测。

### 用最小代理批量部署同一份合约

合约部署很贵。如果同一份代码要部署很多份（比如每个用户一个金库），可以只部署一次实现合约，再为每份实例部署一个很小的代理合约：代理用 `delegatecall` 调用实现合约的代码，但状态存在代理自己身上。

标准做法是 EIP-1167 最小代理（Minimal Proxy），整个代理只有 45 字节，部署成本远低于完整合约。OpenZeppelin 的 `Clones` 库可以直接用，`cloneDeterministic` 还能借助 CREATE2 预先算出部署地址。代价是每次调用多一次 `delegatecall`（约 2600 gas 冷访问），调用频繁的合约要权衡。

### 使用汇编代码

当你编译一个 Solidity 智能合约时，它会被转换成一系列 EVM（以太坊虚拟机）操作码。我们称之为字节码。Solidity 通常在编写优化的字节码方面做得很好。但有时，您可以通过自己编写字节码来比 Solidity 做得更好。

实际上，没有人直接编写 EVM 字节码。但是你可以做的是使用 [Yul](https://docs.soliditylang.org/en/latest/assembly.html)，一种低级智能合约语言。使用汇编，您可以编写非常接近操作码级别的代码。写这么低级别的代码不是很容易，但好处是可以手动优化操作码，在某些情况下优于 Solidity 字节码。

## 参考

[1] [Solidity gas optimization tips](https://mudit.blog/solidity-gas-optimization-tips/)

[2] [How to optimize gas cost in a Solidity smart contract? 6 tips](https://eattheblocks.com/how-to-optimize-gas-cost-in-a-solidity-smart-contract-6-tips/)

[3] [Solidity: The Optimizer](https://docs.soliditylang.org/en/latest/internals/optimizer.html)
