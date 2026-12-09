# 智能合约面试题

> 原题来自笔记里的面试题清单（智能合约部分）。原来有答案的保留原文，用 **A：** 标出；原来空着的已补上答案，用 **A（补）：** 标出，方便区分。
> 区块链底层（UTXO、共识、密码学）和 IPFS、DeFi 应用相关的题，之后会归到对应专栏。

## 开发

**Q：分别讲一讲 storage、memory、calldata 这几个存储位置**

A（补）：

- **storage**：合约的持久化状态，存在链上（SLOAD/SSTORE），读写最贵。状态变量都在这里，mapping 只能放在 storage。
- **memory**：函数执行期间的临时区域，可读写，调用结束就清空。按 32 字节扩展，扩展得越大，单位成本越高（二次增长）。
- **calldata**：调用的输入数据，只读、不拷贝，最省 gas。0.6.9 起任何函数的参数都能声明为 `calldata`。
- 引用类型（数组、struct、`bytes`/`string`）必须写明数据位置。把 storage 赋给 memory 是**拷贝**，把 storage 赋给 storage 局部变量是**引用**。
- 另外还有栈（值类型局部变量），以及 Cancun 引入的 **transient storage**（EIP-1153，0.8.24 起 `transient` 关键字）：只在一笔交易内有效，常用于重入锁。

详见 [存储布局](../04-storage-and-memory/storage-layout.md)、[内存与 Calldata 布局](../04-storage-and-memory/memory-and-calldata.md)。

**Q：call、delegate_call、static_call、call_code 你的理解是？**

A（补）：

| 调用 | 在谁的存储上执行 | msg.sender | msg.value | 能否改状态 |
| --- | --- | --- | --- | --- |
| `call` | 目标合约 | 当前合约 | 可附带 | 能 |
| `delegatecall` | **当前合约** | 保持原调用者 | 保持原值 | 能（改的是当前合约） |
| `staticcall` | 目标合约 | 当前合约 | 不能附带 | 不能，写状态会 revert |
| `callcode`（已废弃） | 当前合约 | 当前合约 | 可附带 | 能 |

`delegatecall` 是代理合约、库合约的基础；`staticcall` 用于从外部调用 view/pure 函数。详见 [操作码](../07-evm/opcodes.md)。

**Q: fallback 和 receive 函数的区别？**

A: 如果是一个没有 calldata 的调用，将执行 receive 函数，其专门用于接收以太。如果没有 receive 函数，但存在 payable 修饰的 fallback 函数，则同样可以接收以太。如果两者都不存在，且该调用的目标函数不是一个payable函数的话，将无法接收以太。在其余任何没有匹配的函数时，都会执行 fallback 函数。最糟糕的情况下，两者可能都仅收到 2300 gas（当使用 `send` 和 `transfer` ），除触发事件之外的其他操作可能导致"out of gas"。

**Q：如何实现一个 Iterable Mapping？**

A（补）：在 mapping 之外再维护一个 key 数组，加一个 `key → 下标+1` 的索引 mapping（用 +1 区分"不存在"）。删除时把末尾元素换到被删位置再 `pop`（swap-and-pop），这样增、删、查都是 O(1)，代价是遍历顺序不稳定。现成实现可以用 OpenZeppelin 的 `EnumerableSet` / `EnumerableMap`。

**Q：send()、transfer()的区别与联系**

A: 使用 transfer 函数可以进行ETH的转账，如果余额不足或被收款方拒绝，transfer 将抛出异常。如果收款方的 receive 或 fallback 函数存在，会执行它。send 函数是 transfer 的低级版本，并且执行失败不会抛出异常，只是单纯的用 false 返回值来标记。这两个函数均只转发 2300 gas 用于执行ETH转账，目的是防止重入。

> [!NOTE]
> **2026 更新**：现在两者都不推荐了。EIP-1884 提高了部分操作码的 gas 价格，固定只给 2300 gas 可能让合约钱包收款失败。推荐写法是 `(bool ok, ) = to.call{value: amount}(""); require(ok);`，再配合检查-效果-交互模式和重入锁来防重入。

**Q：讲一讲你对 private 关键字的理解？**

A（补）：`private` 只是 **Solidity 语言层面**的可见性：不生成 getter，其他合约和子合约都不能直接访问。但链上数据对所有人公开，任何人都能用 `eth_getStorageAt` 按槽位把它读出来（见[存储布局 · 从私有数据中读取信息](../04-storage-and-memory/storage-layout.md)，Ethernaut 的 Vault 关考的就是这个）。

**Q：private 修饰的状态变量无法直接调用接口获取到，因此存储一些敏感数据是安全的。这句话是对还是错？**

A（补）：**错。** 理由同上，`private` 不等于保密。敏感数据要么不上链，要么只上链它的哈希或承诺值（commit-reveal），要么在链下加密。

**Q：require、assert、revert 的作用分别是什么？**

A: [参考](https://medium.com/blockchannel/the-use-of-revert-assert-and-require-in-solidity-and-the-new-revert-opcode-in-the-evm-1a3a7990e06e)。

A（补）：

- `require(cond, msg)`：校验输入、外部返回值、前置条件，失败时抛出 `Error(string)`。
- `assert(cond)`：检查**不应该发生**的内部不变量，失败时抛出 `Panic(uint256)`（0.8 之前会耗尽全部 gas）。
- `revert()`：无条件回滚。推荐配合自定义错误使用，比如 `error InsufficientBalance(uint256 have, uint256 want);`，然后 `revert InsufficientBalance(a, b);`，比字符串更省 gas，还能携带参数。

**Q：external 函数与 public 函数的区别与联系？**

A（补）：`public` 既能内部调用，也能外部调用；`external` 只能外部调用，合约内部要调用只能写 `this.f()`，这样会走一次真正的消息调用。0.6.9 之后两者的参数都可以用 `calldata`，gas 差异主要看参数是不是被拷贝进了 memory。`public` 状态变量会自动生成一个 external 的 getter。

**Q：合约如何接收 Ether 转入**

A（补）：主动接收有三种：`receive() external payable`、`payable` 的 `fallback`、任意 `payable` 函数。被动接收（不执行任何代码）的情况有：别的合约 `selfdestruct` 时把 ETH 转过来，作为区块提议者的手续费或提款（withdrawals）的接收地址，以及在合约部署之前就有人往这个地址转了 ETH。所以不要假设 `address(this).balance` 只能通过你自己的函数增加。

**Q：了解过汇编吗？**

A（补）：Solidity 里用 `assembly { ... }` 写 Yul，可以直接读写任意存储槽（`sload`/`sstore`），手动操作 memory，以及做极致的 gas 优化。代价是绕过了类型检查和安全检查，可读性差，很容易出错。详见 [内联汇编与 Yul](../06-inline-assembly/README.md)。

**Q：合约地址是如何得出的？**

A（补）：

- `CREATE`：`address = keccak256(rlp([sender, nonce]))[12:]`，取决于部署者地址和它的 nonce。
- `CREATE2`：`address = keccak256(0xff ++ sender ++ salt ++ keccak256(init_code))[12:]`，部署前就能算出来，常用于工厂合约和反事实部署。

**Q：对 abi 了解多少？**

A（补）：函数选择器是 `keccak256("transfer(address,uint256)")` 的前 4 字节。参数按 32 字节一格做 head/tail 编码：静态类型直接放在 head 里，动态类型在 head 里放偏移量，真正的数据放到 tail。`abi.encodePacked` 是紧凑编码，相邻两个动态类型拼在一起可能产生哈希碰撞，拿来做签名或哈希的输入时要特别小心。事件和自定义错误也遵循 ABI 编码。详见 [ABI 规范](../05-abi/README.md)。

**Q：你能实现一个安全的随机数合约吗？**

A（补）：只靠链上数据（`block.timestamp`、`blockhash`、`block.prevrandao`）做不到安全，这些值要么可预测，要么提议者能施加偏置。可行的方案有：

1. Chainlink VRF 这类可验证随机函数。
2. commit-reveal：参与者先提交随机数的哈希，之后再揭示原值，注意要处理"揭示前退出"的情况。

**Q：事件加 index 与不加有什么区别？什么情况该加，什么情况不加？**

A（补）：`indexed` 参数放进 topics（普通事件最多 3 个，匿名事件最多 4 个），可以用 `eth_getLogs` 按 topic 过滤；不加的参数做 ABI 编码后放进 data，不能过滤，但更省 gas，也能保留原值。注意动态类型（`string`、`bytes`、数组）加了 `indexed` 后，topic 里存的是它的 `keccak256` 哈希，原值就拿不到了。需要按它查询的字段（地址、tokenId 等）加；需要读原值的大块数据不加。

**Q：列举一下哪些情况下，合约调用会失败。**

A（补）：

- `require` / `revert` / `assert` 失败，或自定义错误被抛出。
- gas 不足（包括循环过长超过区块 gas 上限）。
- 调用了不存在的函数，而且合约没有 fallback。
- 向非 payable 函数转 ETH。
- 0.8 起算术溢出、除以零、数组越界、枚举越界都会触发 Panic。
- 调用深度超过 1024。
- 高级调用的目标地址没有代码（编译器会检查 extcodesize）。
- 在 `staticcall` 上下文里修改状态。
- 返回数据 ABI 解码失败（比如接口声明有返回值，实际却没返回）。

**Q：了解过 opcode 吗？**

A（补）：合约开发需要重点掌握的操作码见 [操作码](../07-evm/opcodes.md)，完整列表见 [evm.codes](https://www.evm.codes/)。

**Q：如何实现可升级合约？**

A（补）：用代理加 `delegatecall`。代理合约保存状态，再把调用转发给实现合约，升级时替换实现合约的地址。常见模式：

- **Transparent Proxy**：升级逻辑放在代理里，管理员和普通用户的调用分开处理。
- **UUPS（ERC-1822）**：升级逻辑放在实现合约里，代理更轻。
- **Beacon**：多个代理共用一个实现地址。
- **Diamond（ERC-2535）**：多个实现合约分别处理不同的函数。

要点：

- 实现合约的地址存在 ERC-1967 规定的固定槽里，避免和业务变量冲突。
- 实现合约用 `initializer` 代替构造函数，并在实现合约自己的构造函数里调用 `_disableInitializers()`。
- 升级时只能在末尾追加状态变量，也可以用 ERC-7201 命名空间存储。

**Q：如何实现 Proxy？**

A（补）：最小实现是在 `fallback` 里用汇编把 calldata 原样 `delegatecall` 给实现合约，再把返回数据或 revert 原样透传回去。只要部署同一份代码的多个副本，用 EIP-1167 最小代理（OpenZeppelin `Clones`）即可；需要可升级就用上一题的几种模式。

**Q：delegate_call 的主要作用是什么？**

A：让逻辑层与存储层分离，从而实现合约可升级，以及最小化部署。最小化部署指的是，如果你有一份合约想多次部署，可以使用 delegate_call 去调用实际的逻辑合约，从而减少部署成本。

**Q：讲一讲 event 的 topics 机制**

A（补）：`topics[0]` 是事件签名的哈希，比如 `keccak256("Transfer(address,address,uint256)")`（匿名事件没有这一项）；`topics[1..3]` 依次是 `indexed` 参数。每个区块头里都有一个日志 bloom filter，节点靠它快速排除不包含目标 topic 的区块（见下面"没有 indexed 的 event 怎么查"那题）。

**Q：如果说一个普通的钱包，比如 Metamask 如何调用智能合约？**

A（补）：dApp 通过 EIP-1193 provider（`window.ethereum`）请求钱包，现在常用 viem 或 ethers v6。读操作用 `eth_call`，不需要签名；写操作由钱包组装交易：`to` 填合约地址，`data` 填 ABI 编码后的调用数据，再加上 `value`、gas 估算和 EIP-1559 费用参数。用户确认后钱包签名并广播。

**Q：合约调用时的 data 是如何构造的？**

A（补）：4 字节函数选择器加上 ABI 编码的参数。比如 `transfer(0xAbC…, 1)`，选择器是 `0xa9059cbb`，后面跟 32 字节左补零的地址，再跟 32 字节的数量 `1`。Solidity 里可以直接写 `abi.encodeCall(IERC20.transfer, (to, 1))`，类型安全。

**Q：Uniswap V2 中的 `swap` 函数与 `UniswapV2Call` 函数的作用。**

A（补）：`swap(amount0Out, amount1Out, to, data)` 采用"先转出、后校验"：先把代币乐观地转给 `to`；如果 `data` 非空，就回调 `to` 的 `uniswapV2Call`，这就是闪电兑换/闪电贷，调用方可以在回调里拿着这笔钱做套利，再把钱还回来。回调结束后，合约检查扣除 0.3% 手续费后的余额是否仍满足 `x·y ≥ k`，不满足就整笔回滚。

**Q：一个交易在钱包中确认后，背后发生了什么？**

A（补）：钱包签名后通过 RPC 广播，交易进入内存池（mempool）。区块构建者挑选交易打包（PBS 机制下由 builder 构建、proposer 提议），EVM 依次执行并修改世界状态，生成收据（状态、gas 消耗、日志）。区块上链之后，大约经过 2 个 epoch（约 13 分钟）达到最终确定性（finality）。

**Q：web3.js 与 web3.py 的实现原理？**

A（补）：它们本质上是 JSON-RPC 客户端的封装，负责 ABI 编解码、交易签名（本地私钥或交给钱包）、调用节点的 `eth_*` 方法，以及解析返回值和日志。2026 年前端主流是 viem / ethers v6，Python 侧仍然是 web3.py。

**Q：如果一个 event 中没有加任何 indexed，你如何快速查找到它？（言外之意是，无法使用 eth 支持的 filterLogs类接口去查询）**

A：

简单的想法：根据当时发生的大概时间点，推算该 event 发生的区块的区间。将这一段区间的区块获取后，进行解析，拿到对应的 events，这样就可以与自己期望的 event 做一个匹配，看是否相等。

利用 bloomFilter：通过它可以加速 event 的精确匹配。因为 bloomFilter 可以快速查询一个 key  是否大概率在里面，如果 bloomFilter 在查询时返回 false，那就一定不在。每 4098 个区块共有一个组 bloomFilter，通过它可以快速缩小范围，确定大致范围后，遍历这 4098 个区块去相应的区块 bloomFilter 查询，就能够确定是哪一个区块产生了该 event。

> [!NOTE]
> **2026 补充**：没有 indexed 参数，topics 里也仍然有 `topics[0]`，也就是事件签名哈希，所以可以直接用 `eth_getLogs` 按合约地址加 `topics[0]` 过滤，再在本地解码 data 做匹配。geth 的分段 bloom 是 4096 个区块一段（原文写的 4098 应为笔误）。

**Q：如果知道一个时间点，如何计算它所对应的区块号？**

A：(当前区块时间 - 已知时间点时间) / 出块速度 这能够得到这段时间大致产生了多少区块。再用当前区块号减去已产生的区块数，就能够**估算**出对应的区块号。区块链的出块速度是不确定的，因此只能大致估算。

> [!NOTE]
> **2026 补充**：要精确定位，就按 `block.timestamp` 在区块号上做二分查找，只需 O(log n) 次 RPC。合并后以太坊主网每 12 秒一个 slot，但 slot 可能空缺（没出块），所以估算仍然只是近似。

**Q：假设有一个函数 `function removeArrayLastElement(uint[] memory array) public pure returns (uint[] memory)` 用途是删除 memory 数组的最后一个元素并返回，能做到时间复杂度为 O(1) 的实现吗（意味着你无法批量移动/复制元素）？如果是移除第一个元素呢？**

A：通过内联汇编来实现。

```solidity
function removeArrayLastElement(uint[] memory array) public pure returns (uint[] memory) {
	assembly {
		let length := mload(array)
		mstore(array, sub(length, 1))
	}
	return array;
}

function removeArrayFisrtElement(uint[] memory array) public pure returns (uint[] memory) {
	assembly {
		let length := mload(array)
		array := add(array, 0x20)
		mstore(array, sub(length, 1))
	}
	return array;
}
```

原理：memory 数组的布局是 `[length][e0][e1]…`。删除末尾元素只需把 length 减 1。删除首元素时，把数组指针后移 32 字节，让原来 `e0` 的位置变成新的长度字段，新数组就是 `[length-1][e1][e2]…`。注意空数组时 `sub(0, 1)` 会下溢，调用前要保证 `length > 0`。

## 测试

**Q：你有为合约编写过测试吗？你是如何进行测试的？**

A（补）：主力用 Foundry：用 Solidity 写单元测试，`testFuzz_` 做模糊测试，`invariant_` 做不变量测试，用 `vm.createSelectFork` 在主网分叉上测真实协议的交互，用 `forge coverage` 看覆盖率。另外用 Slither 做静态分析；关键协议还可以用 Halmos / Certora 做形式化验证。Hardhat + TypeScript 适合和前端共用测试脚本的场景。

## 部署

**Q：你如何部署你的合约的？**

A（补）：用 `forge script script/Deploy.s.sol --rpc-url $RPC --broadcast --verify`，脚本化、可复现。私钥放在硬件钱包或 `cast wallet` 的加密 keystore 里；关键权限转给多签（Safe）。用 CREATE2 可以在多条链上部署到相同地址。

**Q：如果你确信你的合约没有 bug，部署脚本也没有问题，什么情况可能会导致部署失败（部署时提示 XXX ran out of gas）**

A（补）：最常见的原因是运行时字节码超过 **24,576 字节**（EIP-170 合约大小上限）。解决办法：开启优化器、把逻辑拆成库或多个合约、缩短 revert 字符串（或改用自定义错误）。其他可能：构造函数里有大循环或外部调用，gas limit 估算偏低，或者目标链的区块 gas 上限比较小。

**Q：知道如何验证合约吗？**

A（补）：把源码和编译参数（编译器版本、优化次数、EVM 版本、构造参数）提交给 Etherscan 或 Sourcify，由它们重新编译并比对字节码。Foundry 里用 `forge verify-contract`，或者部署时加 `--verify`。

## 优化

**Q：你了解过合约优化吗？一般的优化思路是什么？**

A（补）：核心是少碰 storage：变量打包，多次读同一个变量时先缓存到局部变量，最后一次性写回。其他手段：参数用 `calldata`，用自定义错误代替字符串，确定安全的循环计数用 `unchecked`，部署多个副本用最小代理，开启优化器并按调用频率调整 runs。改动前后用 `forge test --gas-report` / `forge snapshot` 量化对比。

[优化详情](../08-gas-optimization/README.md)

## 安全性

**Q：什么是重入攻击？**

A（补）：合约在更新自身状态之前就调用了外部地址（转账也算），对方在回调里再次进入合约，利用尚未更新的状态重复提款。防御办法：检查-效果-交互（先改状态再外部调用），重入锁（`ReentrancyGuard`，或基于 transient storage 的锁），以及用拉取式支付代替推送式支付。另外要留意跨函数重入、跨合约重入和只读重入。Ethernaut 的 Re-entrancy 关就是这个原理。

**Q：如何避免整数溢出？**

A（补）：0.8 起编译器自带溢出检查，溢出会 Panic；`unchecked { }` 块里需要自己保证不会溢出。0.8 之前要用 SafeMath。注意**显式类型收窄不会检查**，比如 `uint8(x)` 会直接截断，要用 OpenZeppelin 的 `SafeCast`。

**Q：你用过哪些安全检测工具？**

A（补）：静态分析用 Slither、Aderyn；符号执行用 Mythril、Halmos；模糊测试用 Foundry fuzz/invariant、Echidna、Medusa；形式化验证用 Certora。详见 [漏洞检测技术](../09-security/detection.md)。

[安全性详情](../09-security/README.md)

## 标准与协议

### ERC20

**Q：你知道 ERC20 是什么吗？**

A（补）：同质化代币标准，接口包括 `totalSupply`、`balanceOf`、`transfer`、`transferFrom`、`approve`、`allowance`，事件有 `Transfer` 和 `Approval`；`name`、`symbol`、`decimals` 是可选的。

**Q：你一般如何使用 `transfer` 函数（如何使用更安全）？**

A：在调用该函数前，需要遵循 Checks-Effects-Interactions 原则。由于标准的定义，`transfer` 函数有一个返回值，来返回 token 是否转移成功。判断该返回值，若为 false，则需要 revert。同时，你最好在调用后，手动检查余额变动。

> [!NOTE]
> **2026 补充**：有些主流代币（比如 USDT）的 `transfer` **不返回 bool**，直接按接口声明解码会 revert。统一用 OpenZeppelin 的 `SafeERC20`（`safeTransfer` / `safeTransferFrom`）。转账时会扣手续费的代币要以余额差为准，"手动检查余额变动"就是为此。

**Q：你对 ERC20 的一些扩展了解多少？**

A：ERC20Permit，允许使用签名的方式进行 `approve` 。ERC20Votes，允许记录和查询历史持币数量，以便用于 DAO 投票治理。

**Q：对任意 ERC20 合约调用 name()、symbol()、decimals() 是什么现象？**

A：一部分合约的返回值是正常的，一部分是异常的。因为这三个接口并不是必定会实现的，因此，假设你使用 js 调用这些函数，而目标合约并未实现时，可能会抛出异常。

[ERC20详情](../11-token-standards/erc20.md)

### ERC721

**Q：ERC721 标准中的 tokenUri 决定了其元数据存储位置，能讲讲为什么不直接存储在链上吗？常见的数据存储方式有哪些？它们各自的优点以及缺点？**

A：由于链上的所有数据，所有全节点都会存储，存储成本高昂，NFT 往往有大量的描述性数据，因此往往存储在链下。一般来说，有三种方式：1. 存储在中心化服务器中，例如 google 空间 2. 存储在 IPFS 中 3. 存储在 arweave 链上。中心化服务器成本低，方便修改元数据，但有单点故障、恶意篡改等风险。IPFS是分布式存储，根据内容寻址，因此不用担心元数据被篡改，但它本身没有激励层，不能保证它存储的数据不会丢弃。arweave 链采用 Proof of Access 共识，实现了数据永久存储。

### ERC1155

**Q：ERC1155 和 ERC20 / ERC721 有什么不同？**

A（补）：一个合约就能管理多种代币（按 `id` 区分），每种既可以是同质化的也可以是非同质化的。支持批量转账 `safeBatchTransferFrom`，适合游戏道具这类场景。接收方如果是合约，必须实现 `onERC1155Received` / `onERC1155BatchReceived`；这个回调也是重入的入口，要小心。

### EIP712

**Q：EIP-712 解决什么问题？**

A（补）：让签名的内容**结构化、对人可读**，钱包会把字段逐个展示给用户，而不是一串十六进制。签名摘要是 `keccak256("\x19\x01" ‖ domainSeparator ‖ hashStruct(message))`，其中 domain 包含 `name`、`version`、`chainId`、`verifyingContract`，用来防止跨链、跨合约重放。Permit 和元交易都建立在它之上，见 [元交易系列二](../10-signatures/meta-tx-2.md)。

## 工程

**Q：你有使用过哪些 Solidity 开发框架？你一般使用什么框架，为什么？（它们的优点与缺点？）**

A：主要使用的框架是 Truffle 与 Hardhat。Truffle 的 console 让你更容易与合约交互，Boxes 生态有助于快速构建 DApp，是**快速开发 DApp 的不错选择**。Hardhat 有丰富的插件体系、更好的类型支持（TypeScript），**更适合专业人士使用**。小型的合约项目，我一般使用 Truffle，更复杂的项目，优先选用 Hardhat。

> [!NOTE]
> **2026 更新**：Truffle 已于 2023 年停止维护。现在的主流是 **Foundry**：用 Solidity 写测试，编译和测试都很快，自带 fuzz/invariant 测试和 `cast`/`anvil` 工具链。Hardhat 3 仍适合重度依赖 TypeScript 的项目。见 [工具链](../02-toolchain/README.md)。

**Q：当你在 mainnet 使用合约 call （而不是transact）时，发现总是 revert，你确信合约代码没错，那么可能是什么原因导致的以及如何解决？**

A：首先确定你使用 call 操作时，from 指定的地址是什么，查询其 ETH 余额是否足够一次 call 调用。如果余额不足，call 会由于 gas 不够而失败。两种办法：1. 给该地址转足够的 ETH 2. 如果这个 call 的结果跟 from 无关的话，可以在 etherscan 上找到一个有足够余额的地址，替换原来的 from 即可

**Q：你在有的链上调用合约失败会带有 require 函数中的提示信息，而有的链没有，这是为什么以及如何解决？**

A：考虑是目标链版本过低，这是曾经的一个 go-ethereum 的 [issue 为21083](https://github.com/ethereum/go-ethereum/pull/21083) ，并在该 [commit](https://github.com/ethereum/go-ethereum/commit/0b3f3be2b5dde72c6292bfb16915ad763d4aa0bd) 中被修复。原因是老版本不支持返回 revert 时的错误信息。

**Q：在智能合约中实现一个安全的随机数是很困难的，目前有解决方案吗？**

A：Chainlink VRF（Verifiable Random Function可验证随机函数）是为智能合约设计的可证明公平和可验证的随机性来源。

**Q：EVM 链的智能合约不能在任意时间或任意条件下触发或执行自己的函数。只有当另一个帐户发起交易（例如用户、oracle或合约）时才会发生状态更改。如何才能做到让智能合约在任意时间或任意条件下触发或执行自己的函数？**

A：直接参见 [Chainlink Keepers](https://docs.chain.link/docs/chainlink-keepers/introduction/) 文档。

> [!NOTE]
> **2026 更新**：Chainlink Keepers 已更名为 **Chainlink Automation**。也可以用 Gelato，或者自己跑一个链下 bot 定时发交易。

**Q：truffle 出现错误 "Transaction exited with an error (status 0) after consuming all gas" 如何解决？**

A：[参考](https://ethereum.stackexchange.com/questions/71481/transaction-exited-with-an-error-status-0-after-consuming-all-gas)，硬编码 gas、gasPrice 值。

**Q：solidity（智能合约） 有什么缺陷？**

A（补）：

- 部署后不能直接打补丁，只能靠代理升级，这又会引入新的复杂度和信任问题。
- 存储昂贵，单笔交易受 gas 上限约束，合约字节码有 24KB 上限。
- 没有浮点数，定点运算和舍入方向都要自己处理。
- 任何外部调用都会把控制权交出去，重入风险贯穿始终。
- 没有原生定时器，需要外部触发。
- 所有数据公开，没有原生隐私。
