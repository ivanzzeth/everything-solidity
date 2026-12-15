---
authors: [ivanzzeth]
created: 2026-12-15
status: stable
description: "多结果市场怎么在链上保证「至多一个赢家」,以及 convertPositions 如何把 m 个 NO 换成 (m−1) 份 USDC 加其余 YES。含可玩的转换实验与逐行源码走读。"
---

# NegRisk 多结果市场

> 上一章：[签名与 Safe 校验](05-signatures-safe.md)。基础见 [ConditionalTokens 框架](02-conditional-tokens.md) 与 [Oracle 与 UMA 适配器](03-oracle-uma.md)。

## 钩子：谁赢总统选举？

候选人 A、B、C，只有一个会赢。最朴素的做法：每人开一个「会赢吗」的二元市场，各有一对 YES/NO。看起来没毛病，其实有四个洞：

1. **三个 YES 的价格之和没人保证等于 1**。比如 YES(A)=0.52、YES(B)=0.35、YES(C)=0.18，加起来 1.05（假设价格，仅说明）。三个市场互不相干，只能靠套利者慢慢抹平。
2. **套利要锁钱**。想吃掉 1.05 这一档，得买齐所有 NO，然后等到所有问题都结算才能拿回钱。
3. **「只能有一个赢家」不在链上**。三个问题各问一次预言机，完全可能两个都答 YES。
4. **NO(A) 的意思悬空**。直觉上 NO(A) 就是「B 或 C 赢」，但独立市场里这只是一句话，不是合约里能兑换的等式。

NegRisk 的做法：仍然用 N 个二元市场，在外面套一层 Adapter（适配器合约），做两件事：（a）在链上强制**至多一个 YES**；（b）提供 `convertPositions`，把若干 NO 换成互补的 YES 加 USDC。

## 一、直觉：NO(A) 和「YES(B)+YES(C)」是同一件事

### 先看收益表

每份代币到期兑付多少 USDC（A、B、C 分别表示谁赢）：

| 持仓 | A 赢 | B 赢 | C 赢 |
|---|---|---|---|
| 1 NO(A) | 0 | 1 | 1 |
| 1 YES(B) + 1 YES(C) | 0 | 1 | 1 |
| 1 NO(A) + 1 NO(B) | 1 | 1 | 2 |
| 1 USDC + 1 YES(C) | 1 | 1 | 2 |

两两相等。把每一行读成一个「收益向量」：NO(A) 是 (0,1,1)，YES(B)+YES(C) 也是 (0,1,1)。**敞口 (exposure) 就是这个向量**，convert 做的是「保持向量不变，换一种持有形式」。

> 📌 **类比到此为止**：「换零钱」在「总价值不变、面额变了」上成立。但换零钱永远等价，而 convert 在一个角落并不等价：没人赢的那一格，见第四节。

### 恒等式

持有 S 个候选人的 NO，每个 1 份，共 m 个。设赢家是 w：这堆 NO 里恰好少付了「w 在 S 里」那一份，所以

```
m 个 NO  =  (m−1) 份 USDC  +  S 之外每个候选人的 YES 各 1 份
```

用 A、B、C 带数字验：m=2（NO(A)+NO(B)）→ 1 USDC + YES(C)，就是上表最后一行。m=1 时 USDC 是 0：一个 NO 直接等于「其余所有 YES」。

```mermaid
flowchart LR
  S["你交出 m 个 NO"] --> C{"convertPositions"}
  C --> U["(m−1) 份 USDC"]
  C --> Y["其余 N−m 个候选人的 YES 各 1 份"]
  C --> B["交出的 NO 被转入销毁地址"]
```

## 二、一步步走：100 份 NO(A) 能换到什么

设 3 个候选人，你手里有 100 份 NO(A)。选哪些 NO 去换，结果如下（USDC 与代币同精度，不计 gas）：

| 交出的 NO | 位掩码 indexSet | 拿到 USDC | 拿到的 YES |
|---|---|---|---|
| NO(A) ×100 | `0b001` | 0 | YES(B)=100, YES(C)=100 |
| NO(A)+NO(B) 各 ×100 | `0b011` | 100 | YES(C)=100 |
| NO(A)+NO(B)+NO(C) 各 ×100 | `0b111` | 200 | 无 |

USDC 就是 `(m−1) × 份数`：m=1→0，m=2→100，m=3→200。**位掩码** indexSet 只是把「换哪几个」写成一个数：第 i 位为 1 表示换第 i 个候选人的 NO，A 是第 0 位。

**为什么 CTF 自己做不到？** [ConditionalTokens 框架](02-conditional-tokens.md) 里 token 只有两条出路：成对 merge 回抵押品，或结算后 redeem。「拿出 USDC 却不销毁完整的一组」它没有。NegRisk 的解法是把抵押品换成一个 Adapter 能直接铸造、也能直接放出真 USDC 的**包装抵押 (WrappedCollateral, WCOL)**，这样 Adapter 能凭空多铸一部分 YES，再把 `(m−1)` 份真 USDC 发给你。逐行细节在文末折叠块。

**手续费**：费率 feeBips=100（1%），换 NO(A)+NO(B)，100 份。`fee = 100×100/10000 = 1`，你拿 99 USDC + 99 YES(C)，Vault（收费账户）拿 1 USDC + 1 YES(C)。

## 三、试一试：自己换一次

```interactive type="negrisk-convert-lab"
```

试一试：

1. 保持 N=3，只勾选 NO(A)，点 convert：USDC 是 0，拿到 YES(B)、YES(C) 各 100；表里单一赢家那几行的「差」全是 0，只有「无人赢」一行是 -100。
2. 再勾上 NO(B)：USDC 变成 100，只剩 YES(C)；表里「无人赢」仍是 -100，还是只少一份。
3. 把 N 拉到 6、全部勾选：USDC = (6−1)×100 = 500，没有 YES，仍然是单一赢家差 0、无人赢差 -100。再把费率调到 100，看差为负的部分就是交给 Vault 的手续费。

## 四、唯一不等价的格子：无人赢

表里最后一行：转换前 NO(A) 在「无人赢」时照样兑付 100（因为 A 没赢，NO 值 1），转换后的 YES(B)+YES(C) 一个都没赢，是 0。

| 赢家 | 原样持 NO(A) | 转换后 YES(B)+YES(C) |
|---|---|---|
| A | 0 | 0 |
| B | 100 | 100 |
| C | 100 | 100 |
| 无人 | 100 | **0** |

收益向量（结局顺序 A,B,C,无人）：NO(A)=(0,1,1,1)，转换后 (0,1,1,0)；差向量永远是 (0,0,0,1)。换 m 个 NO 时同理：无人赢时转换者**恰好少 1 份**（每份）USDC。所以用 convert 的前提是「候选名单完备，一定有人赢」，这是**市场设计假设**，合约不替你保证。

```mermaid
flowchart TD
  W{"结算结果"} -->|"某个候选人赢"| E["转换前后兑付相同"]
  W -->|"无人赢 如全报 NO"| L["转换者少 1 份<br/>该份留在 WCOL 里取不出"]
```

> ⚖️ **这条的边界**：「NegRisk 保证多结果市场不会出错」不成立，它保证的是「至多一个 YES」，不保证「恰好一个」。完备性与可结算性由市场创建者负责；一旦失败，只能靠管理员的 flag + emergencyResolve 解决，那就是信任管理员。

## 五、应用

**金融 / 投资：用 convert 做套利，不锁钱。** 假设（非行情）10 个候选人的 YES 价格之和为 1.05。买齐 10 个 NO 的成本是每组 `10 − 1.05 = 8.95`，买 100 组花 895。独立市场里这 895 要锁到全部结算；NegRisk 里调一次 `convertPositions(marketId, 0b1111111111, 100)`，m=10，立刻收回 `(10−1)×100 = 900` USDC，仓位清零。不计滑点和手续费，账面差 5。只能做 ΣYES>1 这一侧：ΣYES<1 时买齐 YES 到期固定兑付 1，但 Adapter 里没有「把一整组 YES 换回 USDC」的函数，只能持有到结算。

**投资：一份钱覆盖多个结局。** N=10，投入 100 USDC split 出 YES(A)+NO(A)，再 convert NO(A)（m=1，不需要抵押）换成 YES(B)…YES(J)。你持有 10 种 YES 各 100，却只投入了 100 USDC；独立市场里等价头寸要 1000 USDC。不论谁赢，这套 YES 到期恰好兑付 100。

**软件工程：对接合约与写测试。** ① 调用前先 `ctf.setApprovalForAll(adapter, true)`，否则 Adapter 拉不动你的 token。② indexSet 必须满足 `1 ≤ indexSet < 2^questionCount`，前端先校验。③ gas 随 N 线性增长（仓库测试上限 32）。④ 测试断言可直接用上面的表：m=2、100 份应得 100 USDC + 100 YES；feeBips=100 应得 99；份数 99 时手续费向下取整为 0。⑤ 先建完所有问题再开放转换：若转换之后才加入新候选人，旧的 YES 组合不包含他。

## 六、结构图

```mermaid
flowchart LR
  U["用户或 Exchange"] -->|"split merge convert redeem"| NRA["NegRiskAdapter"]
  OP["NegRiskOperator"] -->|"prepare 与 reportOutcome"| NRA
  UMA["UmaCtfAdapter"] -->|"reportPayouts"| OP
  NRA -->|"ERC1155 oracle 是 Adapter"| CTF["ConditionalTokens"]
  NRA -->|"wrap unwrap mint release"| WC["WrappedCollateral"]
  CTF -->|"以 WCOL 为抵押"| WC
  WC -->|"持有真 USDC"| USDC["USDC"]
  NRA -->|"手续费 USDC 与 YES"| V["Vault"]
```

## 主旨

NegRisk 的本质是把「互斥」写进链上，并用一个可铸造的包装抵押品让 `m 个 NO = (m−1) USDC + 其余 YES` 成为一步原子操作；它省的是资金占用，代价是偿付靠 Adapter 自己记账，以及对「结果集恰好一个赢家」的信任。

**你现在能做什么**：在白板上推出 convert 的恒等式，算出任意 m 个 NO 能换回多少 USDC 和哪些 YES，指出无人赢时会少 1 份，并算出一次 10 候选人套利占用的资金。

**通向哪篇**：下一步看手续费怎么算、怎么收：[交易所手续费模块](07-fee-module.md)；想核对本章所有数字的合约实测：[合约实测报告](08-lab-report.md)。

---

下面是进阶内容，主线读完可以直接跳过。

<details>
<summary>版本锚点与版本差异（务必看）</summary>

> 上一章：[签名与 Safe 校验](05-signatures-safe.md)。基础见 [ConditionalTokens 框架](02-conditional-tokens.md) 与 [Oracle 与 UMA 适配器](03-oracle-uma.md)。
>
> **版本锚点**（以本地克隆为准，不联网）：`neg-risk-ctf-adapter` @ `f78b35b`（2026-01-08，"Remove Delay Period"）；`ctf-exchange` @ `ed5c770`；`exchange-fee-module` @ `1a3c31c`；`uma-ctf-adapter` @ `8b76cc9`。neg-risk 仓库用 submodule 锁定的 `ctf-exchange`/`exchange-fee-module` 提交是 `2745c30` / `9abb8cd`，**现已取到并 diff**（lab-report §7 第 1 条），与上述版本的差异见下面的「版本差异」框。
>
> **⚠️ 版本差异（务必看）**
>
> - **NegRisk 仓库钉的 `ctf-exchange@2745c30` 比独立仓库的 `ed5c770` 老**：`SignatureType` 只有 `EOA / POLY_PROXY / POLY_GNOSIS_SAFE` 三种，**没有 `POLY_1271`**，`Signatures.sol` 里也没有 1271 校验。
> - **NegRisk 仓库钉的 `exchange-fee-module@9abb8cd` 比 `1a3c31c` 老**：旧版 `matchOrders(takerOrder, makerOrders, takerFillAmount, makerFillAmounts, makerFeeRate)` **只有一个费率参数 `makerFeeRate`**，没有 `takerReceiveAmount`、`takerFeeAmount`、`makerFeeAmounts`，也没有 `Collector`。
> - 所以 [06b](07-fee-module.md) 描述的**七参数 `matchOrders` 只对新版成立**，不能直接套到 NegRisk 部署上；"NegRisk 版 Exchange / FeeModule"实际接的是更老的接口。本章 3.8 里 `NegRiskCtfExchange` 继承的是 `../lib/ctf-exchange` 即老版本；用 `diff -rq` 比较了两版 `ctf-exchange/src`，除 `OrderStructs.sol`、`Signatures.sol`（以及测试与 dev 脚本）外文件逐字相同，所以 `Trading.sol` 的撮合与 `CalculatorHelper.sol` 的费用公式两版一致，差别只在签名类型。费用模块一侧老版本的 `FeeModule.sol`、`CalculatorHelper.sol`、`Structs.sol` 等多个文件与新版都有差异，仅核对了 `matchOrders` 签名，其余**未逐一核对**。
> - 实际线上 NegRisk 部署用的是哪个提交，本地资料里**未能核实**。

</details>

<details>
<summary>从零推导：恒等式、位掩码、WCOL 与销毁地址</summary>

## 二、从零推导

**2.1 恒等式。** 设市场有 n 个问题，恰好一个赢家 w。对问题 i：NO(i) 在 `w≠i` 时兑付 1，即 `1[w≠i]`；YES(i) 兑付 `1[w=i]`。取下标集合 S，`|S| = m`，持有每个 NO(i)（i∈S）各 1 份，兑付：

```
Σ_{i∈S} 1[w≠i] = m − 1[w∈S]
```

右边改写成 `(m−1) + 1[w∉S]`。而 `1[w∉S] = Σ_{j∉S} 1[w=j]`，正好是 S 补集里每个 YES(j) 各 1 份的兑付。于是：

```
m 个 NO(i∈S)  ≡  (m−1) USDC  +  每个 j∉S 的 YES(j) 各 1 份
```

这就是源码 `NegRiskAdapter.sol:237` 注释的那句「collateral proportional to (# of no positions − 1)」。m=1 时抵押品为 0，即「1 个 NO 等于其余所有 YES」。

**2.2 用 index set 位掩码表示 S。** `_indexSet` 第 i 位为 1 表示「转换第 i 个问题的 NO」（`NegRiskAdapter.sol:241-242`）。三个候选人 A=bit0, B=bit1, C=bit2：`0b001` = NO(A)，`0b011` = NO(A)+NO(B)，`0b111` = 三个 NO 全换。合法范围 `1 ≤ indexSet < 2^questionCount`（`:250-251`）。

**2.3 为什么直接用 CTF 做不到。** 在 [ConditionalTokens 框架](02-conditional-tokens.md) 里，token 只有两条出路：配对 merge 回抵押品，或结算后 redeem。「换出 USDC 但不销毁任何一个 condition 的完整集」是 CTF 没有的操作。而恒等式要求：换出 `(m−1)` USDC，同时凭空多出 `n−m` 个 YES，这些 YES 必须有抵押。

**2.4 解法：把抵押品换成一个可由 Adapter 铸造的包装币。** `WrappedCollateral`（WCOL）：真 USDC 存在 WCOL 合约里；WCOL 本身是 ERC20，被拿去当 CTF 的抵押品。Adapter 是 WCOL 的 owner，可以不经 USDC 直接 `mint`（给合成出来的 YES 上抵押），也可以不销毁 WCOL 直接 `release` 真 USDC（把 `(m−1)` 份发给用户）。这样 CTF 内部的 WCOL 数量与 WCOL 合约里的 USDC 数量在转换后**不再相等**，由 Adapter 自己保证偿付（见 7.1 与 4.4 的证明）。README 第 10 行的原话是同样的意思：一旦抵押品被 split，只有 merge 与 redeem 两条路，所以用 WCOL 让 Adapter 能单独管理 USDC。

**2.5 被换进去的 NO 怎么办。** 转换产生的 NO（用户交出的，以及 Adapter 为造 YES 而 split 出的配对 NO）不能再被兑付，否则抵押被重复领取。源码把它们转进一个没人控制的地址 `NO_TOKEN_BURN_ADDRESS`（`:315-328`）。

</details>

<details>
<summary>合约源码逐行走读（ID 编码、split/merge、convertPositions、Operator、Exchange 差别）</summary>

## 三、对照源码

### 3.1 ID 编码（`libraries/NegRiskIdLib.sol`）

- `marketId = keccak256(abi.encode(oracle, feeBips, metadata)) & MASK`，`MASK` 清掉最后 8 位（`:11,19`）。
- `questionId = marketId + questionIndex`，最后一个字节就是 index（`:33-37`）；`getMarketId(questionId) = questionId & MASK`（`:25-27`）；`getQuestionIndex = uint8(questionId)`（`:42-44`）。
- 所以一个 market 最多编码 256 个 index；`MarketData.questionCount` 放在 bytes32 的最高字节（`types/MarketData.sol:7-12`），`incrementQuestionCount` 是 `+ 1<<248`（`:22,41`）的受检加法，到 255 再加会算术溢出 revert，所以实际上限 255 个问题（**已实测证实**：everything-solidity/prediction-market/test/NegRisk.t.sol::test_questionLimit_255，第 255 个问题可建，第 256 个 `prepareQuestion` 算术溢出 revert，forge 输出见 [合约实测报告](08-lab-report.md)）。
- 条件 ID：`getConditionId(questionId) = keccak256(abi.encodePacked(address(this), questionId, 2))`（`NegRiskAdapter.sol:82-88`），**oracle 恒为 Adapter 自己**，outcome 数恒为 2。CTF 靠 `msg.sender` 参与哈希来认 oracle（`conditional-tokens-contracts/contracts/ConditionalTokens.sol:82`），所以只有 Adapter 能给这些 condition 报结果。
- 仓位 ID：`getPositionId(questionId, outcome)`，YES 的 indexSet=1，NO 的 indexSet=2，抵押品填的是 **WCOL 地址**不是 USDC（`:94-103`）。这意味着同一个 questionId 下的 positionId 与普通 CTF+USDC 的完全不同，Exchange 注册 token 时必须用 Adapter 算出来的 id。

> 实测：everything-solidity/prediction-market/test/NegRisk.t.sol::test_ids_marketAndQuestionEncoding（marketId `0x48a8e31b…e200`；A/B/C 的 questionId 末字节 0/1/2；`NO_TOKEN_BURN_ADDRESS` = `0xa5Ef39C3…2966`），forge 输出见 [合约实测报告](08-lab-report.md)。

`MarketData` 一个 bytes32 打包整个市场状态（`types/MarketData.sol:7-12`）：`[0]` questionCount，`[1]` determined，`[2]` result（赢家 index），`[3:4]` feeBips，`[12:32]` oracle。

### 3.2 prepareMarket / prepareQuestion

- `prepareMarket(feeBips, metadata)`（`NegRiskAdapter.sol:369-375`）→ `_prepareMarket`（`modules/MarketDataManager.sol:59-68`）：**oracle = msg.sender**；相同 `(oracle, feeBips, metadata)` 二次调用 revert `MarketAlreadyPrepared`；`feeBips > 10_000` revert。
- `prepareQuestion(marketId, metadata)`（`:385-397`）→ `_prepareQuestion`（`MarketDataManager.sol:74-84`）：只有该 market 的 oracle 能调（`:79`）；index = 当前 questionCount，然后 count+1；再在 CTF 上 `prepareCondition(address(this), questionId, 2)`（`NegRiskAdapter.sol:390-392`）。
- 注意 `_prepareQuestion` **不检查市场是否已 determined，也不检查是否已有人转换过**，见 7.5。

### 3.3 WrappedCollateral 与 Vault 为什么存在

`WrappedCollateral.sol`：`wrap`（`:69-72`，拉真 USDC 铸 WCOL）、`unwrap`（`:56-59`，任何人销毁自己的 WCOL 取回 USDC）、`mint`（`:84-86`，不收 USDC）、`burn`、`release`（`:92-94`，不销毁 WCOL 转出 USDC）。后四个 `onlyOwner`，owner = Adapter（构造时 `new WrappedCollateral`，`NegRiskAdapter.sol:68`）。`mint` 与 `release` 就是 2.4 说的两个「打破 1:1」的口子。构造函数里 Adapter 把 WCOL 对 CTF 授权、把 USDC 对 WCOL 授权（`:70,72`）。

`Vault.sol`：一个 `onlyAdmin` 的钱包，既能收发 ERC20（`:26-28`）也能收发 ERC1155（`:40-55`），并实现了 `ERC1155TokenReceiver`（`:14`）。它是手续费的收款方：`convertPositions` 的费用 = 一份 USDC + 若干 YES（`NegRiskAdapter.sol:337-349`）。repo 文档只写「holds USDC and Yes tokens which are collected as fees」（`docs/index.md`）；至于为什么单独做一个合约而不放在 Adapter 里，源码没写理由。判断：测试断言转换后 Adapter 自己不留任何条件代币（`test/NegRiskAdapter/ConvertPositions.t.sol:75,90`），费用要放到别处，Vault 是个能接 ERC1155 的账户。这是推断。

### 3.4 split / merge / redeem（`NegRiskAdapter.sol`）

- `splitPosition(conditionId, amount)`（`:124-133`）：`col.safeTransferFrom(user→adapter)` → `wcol.wrap(adapter)` → `ctf.splitPosition(wcol, 0, conditionId, [1,2], amount)` → 把 YES、NO 各 amount 转给用户。
- 另有一个与 CTF **同签名**的外部重载（`:114-119`，参数 `collateralToken, parentCollectionId, conditionId, partition, amount`），忽略 `parentCollectionId` 和 `partition`，只校验 `collateralToken == col`。这是为了让 CTFExchange 不改代码就能把 Adapter 当 CTF 用（`docs/NegRiskAdapter.md:34`）。
- `mergePositions`（`:158-167`）：从用户拉 YES、NO → `ctf.mergePositions` → `wcol.unwrap(user)` 还 USDC。同样有 CTF 同签名重载（`:144-153`）。
- `redeemPositions(conditionId, amounts[2])`（`:218-231`）：拉用户的 YES/NO → `ctf.redeemPositions` → 把拿到的 WCOL 全部 `unwrap` 给用户。
- 用户都需要先 `ctf.setApprovalForAll(adapter, true)`，否则 Adapter 拉不动 token。
- 实测：everything-solidity/prediction-market/test/NegRisk.t.sol::test_adapter_split_merge_redeem（Adapter 的 split / merge / redeem 三个函数），forge 输出见 [合约实测报告](08-lab-report.md)。

### 3.5 convertPositions，逐段对照（`:244-359`）

1. 校验（`:245-251`）：market 已 prepare；`questionCount > 1`；`indexSet != 0`；`indexSet >> questionCount == 0`。`amount == 0` 直接 return（`:254`）。
2. 数位（`:258-269`）：`noPositionCount = m`，`yesPositionCount = n − m`。
3. `wcol.mint(yesPositionCount * amount)`（`:277`）：为接下来要造的 YES 凭空铸抵押。
4. 循环每个问题（`:286-312`）：index 在 S 里 → 记下 NO 的 positionId；不在 S 里 → 记 YES 与 NO 的 positionId，并 `_splitPosition(conditionId, amount)`，Adapter 自己拿到 YES+NO 各 amount。
5. 销毁（`:317-327`）：用户的 m 个 NO、Adapter 刚拆出的 `n−m` 个 NO，都转到 `NO_TOKEN_BURN_ADDRESS`，注释「these must never be redeemed」。
6. 费用（`:330-331`）：`feeAmount = amount * feeBips / 10_000`（向下取整），`amountOut = amount − feeAmount`。
7. 出抵押（`:333-342`）：仅当 `m > 1`：`multiplier = m − 1`，`wcol.release(vault, multiplier*fee)` 与 `wcol.release(user, multiplier*amountOut)`。m=1 时没有抵押品支出。
8. 出 YES（`:344-356`）：费用部分的 YES 转 Vault，其余 `amountOut` 转用户。

`NO_TOKEN_BURN_ADDRESS`（`:54`）= `keccak256("NO_TOKEN_BURN_ADDRESS")` 的前 20 字节，验算值 `0xa5ef39c3d3e10d0b270233af41cac69796b12966`。

### 3.6 NegRiskOperator 与 UMA 的对接（`NegRiskOperator.sol`）

Operator 是 market 的创建者，也就是 Adapter 里记的 oracle（`prepareMarket` 由 Operator 转调，`:98-102`）。UMA 适配器不直接碰 Adapter，而是把 Operator 当 CTF 用：部署时 `UmaCtfAdapter` 的 `ctf` 设成 Operator，`Operator.setOracle(umaCtfAdapter)`（`test/Integration.t.sol:47-50`）。

```mermaid
flowchart TD
  A["UMA OO 出价"] --> B["UmaCtfAdapter.resolve"]
  B --> C["Operator.reportPayouts<br/>只认 onlyOracle"]
  C --> D{"payouts 为 1,0 或 0,1 ?"}
  D -->|"否 如 1,1"| E["revert InvalidPayouts"]
  D -->|"是"| F["记 results 与 reportedAt"]
  F --> G{"被 flag ?"}
  G -->|"否"| H["任何人 resolveQuestion"]
  G -->|"是"| I["admin emergencyResolveQuestion"]
  H --> J["Adapter.reportOutcome"]
  I --> J
  J --> K["CTF.reportPayouts"]
```

逐点：

- `prepareQuestion(marketId, data, requestId)`（`:115-130`）：`onlyAdmin`；同一个 `requestId` 只能绑定一个问题（`:120`）；`requestId` 就是 UMA 那边的 `questionID`，所以 UMA 问题必须**先**建好，再在 Operator 里 prepare（`docs/NegRiskOperator.md`）。
- `reportPayouts(requestId, payouts)`（`:142-170`）`onlyOracle`：长度必须 2（`:143`）；两项之和必须 1（`:150`），所以只接受 `[1,0]` 与 `[0,1]`；`requestId` 要已登记（`:156`）；一个问题只能报一次（`:160`）；只写 `results` 与 `reportedAt`，**不碰 Adapter**。
- `resolveQuestion(questionId)`（`:180-192`）：**无权限限制**，任何人可调，但问题不能被 flag（`onlyNotFlagged`）；要求已有上报；`block.timestamp ≥ reportedAt + DELAY_PERIOD`；然后 `nrAdapter.reportOutcome`。
- **`DELAY_PERIOD = 0`**（`:51`）。`docs/NegRiskOperator.md:5,58` 仍写着「一小时延迟」，但当前代码常量是 0，提交信息是 "Remove Delay Period (#33)"（2026-01-08）。浅克隆里看不到删除前的值，只能说文档说过 1 小时；以代码为准：现在上报后可立刻 resolve，flag 后可立刻 emergency resolve（**已实测**：everything-solidity/prediction-market/test/NegRisk.t.sol 的 `NegRiskOperatorTest`——test_operator_isTheMarketOracle_andDelayIsZero、test_operator_happyPath_reportThenResolveImmediately、test_operator_emergencyResolve_permissions_andNoDelay；UMA 上报后同一区块任何人可 `resolveQuestion`，flag 后同一区块 admin 即可 `emergencyResolveQuestion`，forge 输出见 [合约实测报告](08-lab-report.md)）。审计报告（`audit/` 下的 PDF）对应的是哪个版本，未能核实。
- `flagQuestion`（`:200-203`）/ `unflagQuestion`（`:207-211`）：`onlyAdmin`，用 `flaggedAt` 时间戳（实测：test_operator_flag_blocksResolve_andOnlyAdminCanFlag，被 flag 的问题 `resolveQuestion` 报 `OnlyNotFlagged`；test_operator_setOracle_once_andOnlyAdmin，`setOracle` 只能一次、只能 admin；test_operator_twoYes_secondReverts，第二个 YES 报 `MarketAlreadyDetermined`）。
- `emergencyResolveQuestion(questionId, result)`（`:218-228`）：`onlyAdmin`，必须已 flag，`now ≥ flaggedAt + DELAY_PERIOD`，直接 `reportOutcome(result)`，**不看 UMA 的结果**。
- `prepareCondition`（`:235-237`）空实现，是因为 `UmaCtfAdapter.initialize` 会调 `ctf.prepareCondition`（`UmaCtfAdapter.sol:110`），而这里的 `ctf` 就是 Operator。

`Adapter.reportOutcome`（`NegRiskAdapter.sol:406-412`）→ `_reportOutcome`（`MarketDataManager.sol:92-107`）：msg.sender 必须是 market 的 oracle（Operator，`:100`）；index 不越界；**只有 outcome=true 才写状态**：若 `determined` 已为真 revert `MarketAlreadyDetermined`，否则 `determine(index)`（`:103-106`）；outcome=false 什么状态都不改。随后 `ctf.reportPayouts(questionId, [1,0] 或 [0,1])`。

仓内文档与代码有一处不一致：README 第 19 行说 UmaCtfAdapter 的 `ctf` 要设成 NegRiskAdapter，但 Adapter 没有 `reportPayouts`，集成测试里设的是 `nrOperator`（`Integration.t.sol:47`）。以代码为准。

### 3.7 「Other / 占位」与「全部为 NO」、无效结果

- 合约里**没有** Other 或占位这个概念，只有「第 i 个 question」。仓库 `src/` 与 `docs/` 全文也搜不到 other/placeholder。所以「Other」是上层约定：要让「恰好一个 YES」成立，候选人列表必须**完备**，不在列表里的人只能被一个「Other」问题兜住。这条要求写在 README 第 27 行：「不应出现所有问题都 resolve 成 No 的情况」。线上产品具体怎么做 Other/占位，属于产品层，本地资料里没有，未能核实。
- **全部为 NO**：合约不拦。`reportOutcome(false)` 不改任何状态，`determined` 永远为 false，每个 NO 都可兑付 1；这时 convert 过的仓位比转换前**少值**（`docs/NegRiskAdapter.md:78`）。结果上看是 Adapter 里多出被销毁 NO 对应的 USDC，永远取不出（4.2）。
- **无效结果 `[1,1]`**：`UmaCtfAdapter._constructPayouts` 对价格 0.5 返回 `[1,1]`（`UmaCtfAdapter.sol:461-487`，注释明说「a tie is not a valid outcome when used with the NegRiskOperator」）。Operator 在 `:150` 拒绝。因为 UMA 的 `_resolve` 先 `resolved = true` 再调 `ctf.reportPayouts`（`UmaCtfAdapter.sol:426-436`），整笔交易 revert，所以 `resolved` 回滚、该问题**卡在 UMA 侧反复 revert**，只能走 flag → emergencyResolve。其中"Operator 对 `[1,1]` 直接 revert"已实测（test_operator_reportPayouts_validation：`[1,1]`、`[0,0]`、长度不为 2、未知 requestId、重复上报都 revert）；"UMA 一侧 `resolved` 回滚、问题卡在反复 revert"这条因果链仍是读代码推出的，未跑测试（Foundry 工程未覆盖 UMA 适配器）。
- **两个问题都答 YES**：第二个在 `reportOutcome` 处 revert（`MarketAlreadyDetermined`），Operator 的 `resolveQuestion` 跟着 revert，该问题同样卡住。README 第 27 行把这当作「创建者要保证不发生」的责任。

### 3.8 NegRisk 版 Exchange 与普通 CTFExchange 的差别

`NegRiskCtfExchange.sol` 全文 17 行，**真正不同的只有构造函数**：

| 位置 | 差别 |
|---|---|
| `NegRiskCtfExchange.sol:11-12` | 调父类 `CTFExchange(_collateral, _negRiskAdapter, ...)`：把 Adapter 当作 `ctf` 传进去，抵押品仍是 USDC |
| `:14` | 对**真** CTF 做 `setApprovalForAll(adapter, true)`：Adapter 在 `mergePositions` 里要从 Exchange 拉 token |
| `:15` | 对真 CTF 给自己授权：Adapter 的 `safeTransferFrom` 要求 `ctf.isApprovedForAll(_from, msg.sender)`（`NegRiskAdapter.sol:202`），当 `_from` 是 Exchange 自己时才能过 |

其余全靠 Adapter「长得像 CTF」兼容：

- `ctf-exchange/.../Assets.sol:12-15`：构造时把 USDC `approve(ctf=Adapter)`，所以 Adapter 能拉 Exchange 的 USDC。
- `AssetOperations.sol:38-55` 的 `_mint/_merge` 调 CTF 同签名的 `splitPosition/mergePositions`，落到 Adapter 的同签名重载（`NegRiskAdapter.sol:114,144`），后者忽略 partition 参数。
- `AssetOperations.sol:20,35` 的 `balanceOf` 与 `safeTransferFrom` 落到 Adapter 的代理（`:177-179`，`:198-207`）。后者 `onlyAdmin`，所以部署后要 `NegRiskAdapter.addAdmin(exchange)`（测试 `NegRiskCtfExchangeTestHelper.sol:64`），用户还要同时授权 Exchange 与 Adapter（`docs/NegRiskAdapter.md`「owner must approve this contract and the calling contract」）。
- `Registry.sol:41-51` 的 `registerToken(token0, token1, conditionId)` 注册的是**同一个问题**的 YES/NO 互补对，所以撮合只在单个问题内部做 MINT/MERGE/COMPLEMENTARY（`Trading.sol:275-279`）。Exchange 与 FeeModule 的源码里**没有任何地方调 `convertPositions`**（已 grep 全仓）。跨问题的 NO ↔ YES 转换要用户自己调 Adapter。

手续费模块见 [06b](07-fee-module.md)，`NegRiskFeeModule.sol` 同理：只多两条 `setApprovalForAll`，并要求被加为 Adapter 的 admin。


</details>

<details>
<summary>已核对的数字与实测引用（转换表、四种结局、手续费）</summary>

## 四、带数字走一遍（脚本验算）

设置：3 个候选人 A/B/C，USDC 与代币同精度，不计 gas。用户 U 持有 NO(A)=100。下面所有数字来自下面折叠块里的脚本。它在 Python 里逐行复刻 `splitPosition / convertPositions / reportOutcome / redeemPositions` 的账本变化。

### 4.1 转换会得到什么

| 转换 | indexSet | USDC | 持仓 |
|---|---|---|---|
| NO(A) ×100 | `0b001` | **0** | YES(B)=100, YES(C)=100 |
| NO(A)+NO(B) 各 ×100 | `0b011` | **100** | YES(C)=100 |
| NO(A)+NO(B)+NO(C) 各 ×100 | `0b111` | **200** | 无 |

公式 `(m−1) × amount`：m=1→0，m=2→100，m=3→200 ✓。

> 实测：everything-solidity/prediction-market/test/NegRisk.t.sol::test_convert_table_100usdc（NO(A)→YES(B)=YES(C)=100 且 USDC 0；NO(A)+NO(B)→100 USDC + YES(C)=100；三个 NO→200 USDC；转换后 Adapter 不留条件代币也不留 WCOL，用户交出的 NO 进入 `NO_TOKEN_BURN_ADDRESS`），forge 输出见 [合约实测报告](08-lab-report.md)。另见 test_convert_allNo_returnsNminus1_forN3、test_convert_revert_cases。

### 4.2 敞口等价：四种结局下 U 最终拿到多少 USDC（持有 NO(A) ×100 vs 转换后）

| 赢家 | 原样持 NO(A) | 转换为 YES(B)+YES(C) | WCOL 合约剩余真 USDC |
|---|---|---|---|
| A | 0 | 0 | 0 |
| B | 100 | 100 | 0 |
| C | 100 | 100 | 0 |
| 无人 | 100 | **0** | **100** |

三种单一赢家完全等价，剩余为 0，没有一分钱多出或缺口。「无人赢」是仅有的差异：转换后少 100，这 100 USDC 留在 WCOL 里（对应被销毁的 NO(A)）。与 `docs/NegRiskAdapter.md:78` 的描述一致。

> 实测：everything-solidity/prediction-market/test/NegRisk.t.sol::test_convert_fourOutcomes_payoffComparison（A 赢 0/0/0；B 赢 100/100/0；C 赢 100/100/0；无人赢 原样 100、转换后 0、WCOL 剩余真 USDC 100），forge 输出见 [合约实测报告](08-lab-report.md)。

用收益向量再核一遍（结局顺序 A,B,C,无人）：`NO(A)=(0,1,1,1)`，转换后 `(0,1,1,0)`；`NO(A)+NO(B)=(1,1,2,2)`，转换后 `(1,1,2,1)`；三 NO 全换 `(2,2,2,3)` → `(2,2,2,2)`。差向量永远是 `(0,0,0,1)`，与 2.1 的恒等式一致。

**4.3 手续费**：feeBips=100（1%），换 NO(A)+NO(B)，amount=100。`feeAmount = 100×100/10000 = 1`，`amountOut = 99`，`multiplier = 1`。U 得 99 USDC + 99 YES(C)；Vault 得 1 USDC + 1 YES(C)。脚本输出与手算一致。

> 实测：everything-solidity/prediction-market/test/NegRisk.t.sol::test_convert_fee_100bips（用户 99 USDC + 99 YES(C)，Vault 1 USDC + 1 YES(C)）与 test_convert_fee_roundsDown（amount=99 个原始单位、feeBips=100 时 fee = floor(99×100/10000) = 0，用户全拿），forge 输出见 [合约实测报告](08-lab-report.md)。

**4.4 偿付为什么不会穿底**:先看图,严格证明放折叠。

可以把 WCOL 合约想成一个**保险柜**:柜里的真 USDC 记作 `R`(储备)。赢家揭晓后,所有"到期能兑付"的代币(叫活跃代币)会来柜台取钱,它们的份数总和记作 `claims`(索偿)。只要 `R ≥ claims`,谁来都付得起。

三种操作对"柜里的钱"和"要付的钱"的影响:

```mermaid
flowchart TD
  subgraph a["split:存 100 USDC"]
    A1["柜里 R +100"]
    A2["要付的 claims +100"]
  end
  subgraph b["convert 有赢家:换出 m=2 个 NO"]
    B1["放出 USDC:R -100"]
    B2["销毁 2 个 NO 又做出 1 个 YES:claims -100"]
  end
  subgraph c["convert 无人赢"]
    C1["放出 USDC:R -100"]
    C2["销毁的 NO 全活跃:claims -200"]
  end
  a --> OK1["R - claims 不变"]
  b --> OK2["R - claims 不变"]
  c --> OK3["R - claims 增加 100,只多不少"]
```

结论只有一句:**存钱时柜里的钱和要付的钱同增;转换时两边同减(有赢家)或要付的钱减得更多(无人赢)**,所以柜里永远够付。"无人赢"那一行多出来的 100,就是 4.2 里永久留在 WCOL 里的 100 USDC。

下面折叠块把每个符号(`R`、`claims`、`w`、`S`、`m`……)定义清楚后,再逐步证明这张图。




</details>

<details>
<summary>用「储备 − 活跃索偿」不变量证明</summary>

**这个证明要回答的问题**:转换(`convertPositions`)会把 NO 换成 YES,还会提前放出 USDC。那么不管最后谁赢,WCOL 合约里剩下的真 USDC 够不够付给所有人?我们用一个"账平不平"的不变量来证明。

**先认识这些符号**(沿用本章前面的例子:A、B、C 三个候选人):

| 符号 | 是什么 | 例子 |
|---|---|---|
| `R` | **储备**:WCOL 合约里实际存着的真 USDC 数量。 | 初始 0 |
| `w` | **赢家**:最后判定哪个候选人赢。也可以是"无人赢"(所有问题都判 NO)。 | `w = B` |
| 活跃代币 | 在赢家是 `w` 的前提下,**到期能兑付 1 USDC 的代币**。规则:`YES(i)` 在 `i = w` 时活跃;`NO(i)` 在 `i ≠ w` 时活跃。其余代币到期是废纸。 | `w = B` 时,`YES(B)`、`NO(A)`、`NO(C)` 活跃 |
| `claims(w)` | **活跃索偿**:所有**还没被销毁**的活跃代币的份数总和。就是"赢家是 w 时,全世界一共会来找 WCOL 合约要多少钱"。 | 见下面的数字 |
| 账平指标 `R − claims(w)` | 储备减去总索偿。`= 0` 表示刚好付清;`> 0` 表示有多余;`< 0` 表示**穿底**(不够付)。我们要证明它永远不小于 0。 | |
| `a` | 一次操作的**份数**(`amount`)。 | 100 |
| `S` | 这次 `convertPositions` 里,用户**交出 NO 的那组问题**(用位掩码 indexSet 表示,见 2.2)。 | `S = {A, B}` |
| `m` | `S` 里问题的**个数**。放出的 USDC 是 `(m−1) × a`(见 3 节)。 | `m = 2` |
| `1[w∈S]` | **指示符**:如果赢家 `w` 在 `S` 里,取 1,否则取 0。同理 `1[w∉S]`:`w` 不在 `S` 里取 1,否则取 0。两者加起来恒等于 1。 | `w=B, S={A,B}` 时 `1[w∈S]=1` |

先看"证明目标"。**单一赢家**(某个候选人赢)时,我们证明 `R − claims(w) = 0` 恒成立;**无人赢**时,证明 `R − claims ≥ 0`。

**第一种操作:`split`(用户存入 `a` 个 USDC,拿到一对 YES + NO)**

- `R` 增加 `a`(真 USDC 进了 WCOL 合约)。
- 同时凭空多出 `a` 份 YES 和 `a` 份 NO。这一对里**恰好有一个活跃**:对问题 `i`,若 `i = w`,YES 活跃、NO 不活跃;若 `i ≠ w`,NO 活跃、YES 不活跃。所以 `claims(w)` 也增加 `a`。(无人赢时 YES 都不活跃、NO 活跃,同样增加 `a`。)
- `R` 和 `claims` 都 `+a`,所以 **`R − claims` 不变**。

**第二种操作:`convertPositions`(用户交出 `S` 里的 `m` 个 NO,各 `a` 份)**

先拆开看这一步发生了什么:

1. 用户的 `m` 个 NO(各 `a` 份)被销毁(转到销毁地址)。
2. 适配器为**不在 `S` 里**的每个问题 `j`,凭空做出 `a` 份 YES(`j`)发给用户。(它同时产生的配对 NO 也被立刻销毁,不留在任何人手里,所以不计入索偿。)
3. 放出真 USDC:`(m−1) × a`(包含手续费部分:一部分给用户,一部分给金库)。

现在看 `claims(w)` 怎么变:

- **被销毁的 `m` 个 NO 里,活跃的有 `m − 1[w∈S]` 个**:`S` 里除了 `w` 自己(若 `w` 在 `S` 里)以外的 NO 都是活跃的。索偿减少 `(m − 1[w∈S]) × a`。
- **新增的 YES(`j`)里,活跃的有 `1[w∉S]` 个**:只有 `j = w` 的那一个 YES 才活跃,而这要求 `w` 不在 `S` 里。索偿增加 `1[w∉S] × a`。
- 索偿净变化 `= −(m − 1[w∈S])·a + 1[w∉S]·a`。因为 `1[w∈S] + 1[w∉S] = 1`,所以它等于 **`−(m−1)·a`**。

而储备 `R` 也恰好减少 `(m−1)·a`(上面第 3 步放出的 USDC)。两边同减 `(m−1)·a`,所以 **`R − claims(w)` 不变**。

因为初始 `R = 0`、`claims = 0`,所以单一赢家时,这个指标从头到尾 **恒为 0**:永远刚好付清,不会穿底,也没有多余。

**第三种情形:无人赢(所有问题都判 NO)**

这时没有任何 YES 是活跃的(`YES(i)` 要求 `i = w`,而根本没有 `w`),所有 NO 都活跃。`convertPositions` 时:

- 被销毁的 `m` 个 NO **全是活跃的**,索偿减 `m × a`。
- 新增的 YES **全不活跃**,索偿不增。
- 储备只减 `(m−1) × a`。
- 所以 `R − claims` 每次转换**增加 `a`**(`= m·a − (m−1)·a`),只会多不会少。

**带数字走一遍**(3 个候选人,每次 `a = 100`)。下面每一行,都是"转换前 → 转换后"两个状态的对比:

| 情形 | 转换前的活跃索偿 `claims` | 转换后的活跃索偿 | 放出的 USDC(R 的减少) | `R − claims` 的变化 |
|---|---|---|---|---|
| 交出 NO(A),`S={A}`,`m=1`;赢家 B | 活跃的只有 NO(A) → 100 | NO(A) 销毁;YES(B) 100 活跃,YES(C) 不活跃 → 100 | `(1−1)×100 = 0` | 索偿不变、储备不变,指标不变 |
| 同上;赢家 A | NO(A) 不活跃(A 赢了,NO(A) 作废) → 0 | YES(B)、YES(C) 都不活跃 → 0 | 0 | 索偿不变、储备不变,指标不变 |
| 交出 NO(A)+NO(B),`S={A,B}`,`m=2`;赢家 C | NO(A)、NO(B) 都活跃 → 200 | YES(C) 100 活跃 → 100 | `(2−1)×100 = 100` | 索偿 `−100`,储备 `−100`,不变 |
| 同上;赢家 A(`w∈S`) | NO(B) 活跃 → 100(NO(A) 作废) | YES(C) 不活跃 → 0 | 100 | 索偿 `−100`,储备 `−100`,不变 |
| 交出 NO(A),`S={A}`;**无人赢** | NO(A) 活跃 → 100 | YES(B)、YES(C) 都不活跃 → 0 | 0 | 索偿 `−100`,储备 `−0`:**多出 100** |

最后一行就是 4.2 里"无人赢"那 100 USDC:账不会穿底,只会多出来,而且多出来的部分永久留在 WCOL 里(对应被销毁的 NO(A))。

所以不会出现某个结局下 R 不够付的情况；多出来的部分永久滞留（4.2 里的 100）。脚本另跑了 5000 局随机对局（2~6 个问题、随机 split、随机转移 YES/NO、随机 indexSet 与手续费、随机赢家或无人），每局全部赎回：偿付不足 0 局，USDC 总量每局守恒。这是模型验证，不是对合约字节码的形式化证明；repo 自己的不变量测试也只断言「没有转换时 `usdc.balanceOf(wcol) == wcol.balanceOf(ctf)`」（`test/NegRiskAdapter/NegRiskAdapter.invariant.t.sol:96-99`，注释 "this is only true if no conversions have been made"）。

</details>

<details>
<summary>验算脚本与输出（Python，复刻账本；不依赖链）</summary>

```python
import random
from Crypto.Hash import keccak
def kk(b): h = keccak.new(digest_bits=256); h.update(b); return h.digest()
u = lambda x: x.to_bytes(32, "big")
# ---- A. ID:NegRiskIdLib + CTHelpers.getConditionId ----
MASK = (1 << 256) - (1 << 8)
def market_id(oracle, fee, meta):   # keccak(abi.encode(address,uint256,bytes)) & MASK
    enc = oracle.rjust(32, b"\0") + u(fee) + u(0x60) + u(len(meta)) + meta + b"\0" * (-len(meta) % 32)
    return int.from_bytes(kk(enc), "big") & MASK
oracle, adapter = bytes([0x11]) * 20, bytes([0x22]) * 20   # 假地址
mid = market_id(oracle, 0, b"US-president")
print("marketId =", hex(mid), "末字节 =", mid & 0xff)
for i, n in enumerate("ABC"):
    q = mid + i; c = kk(adapter + u(q) + u(2))
    print(n, "questionId末字节", q & 0xff, "getMarketId(q)==mid", q & MASK == mid, "conditionId", c.hex()[:16] + "..")
print("NO_TOKEN_BURN_ADDRESS = 0x" + kk(b"NO_TOKEN_BURN_ADDRESS")[:20].hex())
# ---- B. 账本模拟:逐行对应 NegRiskAdapter.sol ----
class L:
    def __init__(s, n, fee=0): s.n, s.fee, s.bal, s.usdc, s.res, s.col = n, fee, {}, {}, 0, [0] * n; s.win = None
    def add(s, h, t, a): s.bal[(h, t)] = s.bal.get((h, t), 0) + a
    def take(s, h, t, a): assert s.bal.get((h, t), 0) >= a; s.bal[(h, t)] -= a
    def split(s, who, i, a):                      # splitPosition: USDC -> WCOL(真) -> CTF
        s.usdc[who] -= a; s.res += a; s.col[i] += a; s.add(who, ('Y', i), a); s.add(who, ('N', i), a)
    def convert(s, who, iset, a):                 # convertPositions
        no = [i for i in range(s.n) if iset >> i & 1]; yes = [i for i in range(s.n) if not iset >> i & 1]
        for i in yes: s.col[i] += a; s.add("ADP", ('Y', i), a); s.add("ADP", ('N', i), a)   # wcol.mint + split
        for i in no: s.take(who, ('N', i), a); s.add("BURN", ('N', i), a)
        for i in yes: s.take("ADP", ('N', i), a); s.add("BURN", ('N', i), a)
        fee = a * s.fee // 10_000; out = a - fee
        if len(no) > 1:
            s.res -= (len(no) - 1) * a; s.usdc[who] = s.usdc.get(who, 0) + (len(no) - 1) * out
            s.usdc["VAULT"] = s.usdc.get("VAULT", 0) + (len(no) - 1) * fee
        for i in yes: s.take("ADP", ('Y', i), a); s.add(who, ('Y', i), out); s.add("VAULT", ('Y', i), fee)
    def report(s, i, yes):                        # reportOutcome:第二个 true 直接 revert
        assert not (yes and s.win is not None); s.win = i if yes else s.win
    def redeem_all(s):                            # redeemPositions:赢家侧按 1 兑付
        for (h, (side, i)), v in list(s.bal.items()):
            if h == "BURN" or not v: continue
            if (side == 'Y') == (s.win == i):
                assert s.res >= v, "偿付不足"; s.res -= v; s.usdc[h] = s.usdc.get(h, 0) + v
def noA(n=3, fee=0, extra=()):                    # U 持 NO(A)(及 extra 里的 NO),YES 都给 M
    x = L(n, fee)
    for i in (0, *extra): x.usdc["U"] = x.usdc.get("U", 0) + 100; x.split("U", i, 100); x.take("U", ('Y', i), 100); x.add("M", ('Y', i), 100)
    return x
for iset, name, ex in [(1, "NO(A)", ()), (3, "NO(A)+NO(B)", (1,)), (7, "NO(A)+NO(B)+NO(C)", (1, 2))]:
    x = noA(extra=ex); x.convert("U", iset, 100)
    print(name, "-> USDC", x.usdc["U"], sorted((f"{s}{chr(65+i)}", v) for (h, (s, i)), v in x.bal.items() if h == "U" and v))
for w in (0, 1, 2, None):
    r = []
    for conv in (False, True):
        x = noA(); conv and x.convert("U", 1, 100)
        for i in range(3): x.report(i, w == i)
        x.redeem_all(); r.append((x.usdc["U"], x.res))
    print("赢家", w, "原样", r[0][0], "转换后", r[1][0], "WCOL剩余", r[1][1])
x = noA(fee=100, extra=(1,)); x.convert("U", 3, 100)
print("fee100bps:", x.usdc["U"], x.bal[("U", ('Y', 2))], "vault", x.usdc["VAULT"], x.bal[("VAULT", ('Y', 2))])
x = L(10); x.usdc["U"] = 100; x.split("U", 0, 100); x.convert("U", 1, 100)
print("N=10 持有 YES 种类:", sum(1 for (h, (s, i)), v in x.bal.items() if h == "U" and s == 'Y' and v))
rng = random.Random(7); bad = 0
for _ in range(5000):
    n = rng.randint(2, 6); x = L(n, rng.choice([0, 50, 300])); dep = 0
    for _ in range(rng.randint(3, 12)):
        who = rng.choice("UVW")
        if rng.random() < .55:
            i = rng.randrange(n); a = rng.randint(1, 200); x.usdc[who] = x.usdc.get(who, 0) + a; dep += a; x.split(who, i, a)
            t = rng.choice("UVW"); side = rng.choice("YN"); x.take(who, (side, i), a); x.add(t, (side, i), a)
        else:
            iset = rng.randint(1, (1 << n) - 1); a = min(x.bal.get((who, ('N', i)), 0) for i in range(n) if iset >> i & 1)
            if a: x.convert(who, iset, rng.randint(1, a))
    w = rng.choice([*range(n), None])
    for i in range(n): x.report(i, w == i)
    try: x.redeem_all()
    except AssertionError: bad += 1
    assert sum(x.usdc.values()) + x.res == dep
print("随机压测 5000 局 偿付不足:", bad)
```

关键输出（转换表与四种结局表见 4.1、4.2，脚本输出与之逐行一致）：

```
marketId = 0x48a8e31b491494f78cdd1d84f03de82be4f0b7ffc6c495689cf045c7bf9ae200 末字节 = 0
A/B/C questionId 末字节 0/1/2，getMarketId(q)==mid 均 True
NO_TOKEN_BURN_ADDRESS = 0xa5ef39c3d3e10d0b270233af41cac69796b12966
fee100bps: 99 99 vault 1 1
N=10 持有 YES 种类: 10
随机压测 5000 局 偿付不足: 0
```

示例用假地址（Adapter、oracle 都是占位），只验证编码规则。

</details>

<details>
<summary>资金效率的实测口径与单向性说明</summary>

## 五、为什么能提高资金效率

**例 1：一份钱铸一整组 YES。** N=10 候选人。U 只做两步：`splitPosition(conditionId(A), 100)` 投入 100 USDC，得 YES(A)+NO(A)；再 `convertPositions(marketId, 0b1, 100)`，NO(A) 换成 YES(B)…YES(J)（`m=1`，无抵押品）。脚本验证：U 持有 10 种 YES 各 100，投入只有 100 USDC。独立二元市场里每种 YES 都要单独 split 一次，等价头寸要 1000 USDC。这 10 个 YES 是一整套完备组合，不论谁赢到期都恰好兑付 100（脚本逐个赢家验证过），所以 100 USDC 的价值没有凭空放大，只是**同样的 100 USDC 能同时覆盖 10 个结局**，而不用先去市场上把 10 个 NO 卖掉才能腾出资金。

**例 2：套利不再占着资金。** 假设（非行情）10 个候选人 YES 价格之和为 1.05。买齐 10 个 NO 的成本 `10 − 1.05 = 8.95`。独立市场：这 8.95 要锁到全部结算。NegRisk：一次 `convertPositions(marketId, 0b1111111111, a)`，`m=10`，直接收回 `9a` USDC，仓位清零（脚本：`a=100` 收回 900，持仓空）。省下的是占用的资金时间，不涉及盈亏数字。

> 实测：everything-solidity/prediction-market/test/NegRisk.t.sol::test_convert_N10_oneNoBecomesNineYes 与 test_convert_N10_capitalOccupancy（十个 NO 全换，立刻拿回 (N−1)×100 = 900 USDC；价格 0.895 / 1.05 是本章的假设算例，不属于合约）。**口径提醒**：上面脚本数到"10 种 YES"包含用户自己 split 出来仍持有的 YES(A)；forge 测试里把 YES(A) 先转走了，所以 1 个 NO 转出的是 9 种 YES，两边都对，数的东西不同。forge 输出见 [合约实测报告](08-lab-report.md)。

单向性：上面是 ΣYES>1 那一侧（买 NO → 立即换回现金）。ΣYES<1 那一侧，买齐 YES 到期固定兑付 1，但 Adapter 里没有「把一整组 YES 换回 USDC」的函数，所以只能持有到结算。这是通读全部函数后的结论，源码里没有反向的 `convert`。

</details>

<details>
<summary>安全与边界全文（偿付、互斥性、Operator 权力、questionCount 假定）</summary>

## 七、安全与边界

**7.1 抵押不再 1:1，偿付靠记账。** 转换后 CTF 里的 WCOL 多于 WCOL 合约里的 USDC。靠 4.4 的不变量守住；任何绕过 `convertPositions` 去动 WCOL 的 `mint/release`（只有 Adapter 能）都会破坏它。Adapter 是 WCOL owner，Adapter 的漏洞就是抵押池的漏洞（在 `src/` 下合约里 grep 过，没有 `selfdestruct`、`delegatecall`、升级逻辑；没做完整审计）。

**7.2 无人赢时，转换过的人吃亏。** 若所有问题都被报 NO，m 个 NO 本来兑付 m，转换后只剩 `m−1` 份 USDC，少 1 份（4.2 表最后一行）。所以 Adapter 能不能放心用，取决于「候选集完备」这个**市场设计假设**，合约不执行。

**7.3 互斥性只在 YES 一侧强制。** 第二个 YES 会 revert（`MarketDataManager.sol:104`）；全 NO 与 `[1,1]` 合约不自动处理（3.7）。

> ⚖️ **这条的边界**：「NegRisk 保证多结果市场不会出错」不成立，它保证的是「至多一个 YES」，不保证「恰好一个」。完备性与可结算性由市场创建者负责（README 第 27 行原话）；一旦失败，只能靠 admin 的 flag + emergencyResolve 解决，那就是信任 admin。

**7.4 Operator 的 admin 权力很大，且现在没有延迟。** `flagQuestion` → `emergencyResolveQuestion`（`NegRiskOperator.sol:200-228`）两步可在同一区块内完成，且不看 UMA 结果。`DELAY_PERIOD = 0` 之后，文档里「给 UMA 操纵留的一小时」已不存在；UMA 自己的 liveness（默认 2 小时，`UmaCtfAdapter.sol:85`）与 UMA 侧 `SAFETY_PERIOD = 1 hours`（`:38`）是另一套，只作用于 UMA 适配器自己的人工路径。admin 还能在有人调 `resolveQuestion` 之前 flag 抢先（实测同上：`emergencyResolveQuestion` 只看是否已 flag，不看 UMA 是否上报过，flag 后同一区块即可）。`reportPayouts` 是「首次上报为准」（`:160`），上报错了只能靠 flag 覆盖。

**7.5 转换的等价性假定 questionCount 固定。** `prepareQuestion` 没有任何阶段限制（`MarketDataManager.sol:74-84`）。若有人在你转换**之后**又加了候选人 D，你手里的 YES(B)+YES(C) 不含 YES(D)；D 赢时你拿 0，而原来的 NO(A) 能拿 1。这是根据源码推出的，未写测试验证。工程上要求「先建完所有问题再开放转换」。

**7.6 其他。** convert 对每个 YES 侧问题发一次外部 split，gas 随 n 线性增长（repo 测试上限 32，`ConvertPositions.t.sol:8`）；费用按向下取整，小额可能为 0；Exchange、FeeModule 都要加为 Adapter 的 admin，admin 集合越大攻击面越大。

</details>
