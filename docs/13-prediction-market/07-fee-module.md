---
authors: [ivanzzeth]
created: 2026-12-15
status: stable
description: "交易所手续费模块:订单签的费率是上限,运营方事后把多收的退回去;含 NegRisk 版的授权差异"
---

# 交易所手续费模块（FeeModule 与 NegRiskFeeModule）

> 上一章：[NegRisk 多结果市场](06-neg-risk.md)。订单签名见 [签名与 Safe 校验](05-signatures-safe.md)，撮合本体见 [CTF Exchange](04-ctf-exchange.md)。

## 一、钩子：用户签的费率，运营方想少收怎么办？

订单里有个字段 `feeRateBps`，用户签名那一刻就定死了。Exchange 按它收费，上限 `MAX_FEE_RATE_BIPS = 1000`，即 10%。

问题来了：运营方想灵活定价。不同市场不同价，做市商要返佣，活动期间要减免。难道每次都让用户重签一遍订单？

一句话答案：**不重签。链上先按用户签的最大费率收，运营方事后把多收的差额退回去。** 退完之后留在模块里的，才是真正的收入。这个"退款人"就是 FeeModule。

## 二、先看一个数字

> 名词先放这里：`bps` (basis points，基点) 是万分之一，200bps = 2%。

小明挂了一张买单：买 100 份 YES，价格 0.40，花 40 USDC。他签的费率是 200bps。

1. Exchange 按签名费率收：**2.0 份 YES**（怎么算出 2.0，下一节讲）。
2. 运营方这笔只想收 **1.5 份**（这叫"意图费"，intent fee）。
3. FeeModule 退给小明 **0.5 份**。小明最终拿到 98.5 份，FeeModule 净收 1.5 份。

```mermaid
flowchart LR
  OPR["运营方<br/>撮合 + 报意图费 1.5"] --> FM["FeeModule"]
  FM -->|"matchOrders"| EX["Exchange"]
  EX -->|"按签名费率收 2.0 份<br/>付给调用者"| FM
  FM -->|"退差额 0.5 份"| U["下单人小明"]
  FM -.->|"净收 1.5 份<br/>留在模块里"| BANK["待提取的收入"]
```

关键在箭头方向：Exchange 把费用付给**调用它的人**（`msg.sender`），而调用它的正是 FeeModule，所以费用先落在 FeeModule 手里，再由它退差额。

用两个公式记住这件事：

```
退款     = max(0, Exchange 费 − 运营方意图费)
实际净收 = min(Exchange 费, 运营方意图费)
```

小明永远不会被多收：退款只会让他付得更少，而最多的上限是他自己签的费率。

> ⚖️ **这条的边界**：「用户永远不会被多收」的前提是：用户签的 `feeRateBps` 已经是他愿意付的最大值。FeeModule 只保证实际净收不超过签名费率，不保证签名费率本身合理。

## 三、Exchange 的费到底怎么算

先给结论，再用小明的例子验证。价格记为 `p`（0 到 1 之间），费率记为 `r`（200bps 就是 0.02）。

- **买单**：费用以**拿到的代币**计，`fee = r × min(p, 1−p) × 份数 / p`
- **卖单**：费用以**拿到的 USDC** 计，`fee = r × min(p, 1−p) × 份数`

代入小明：买单 `0.02 × min(0.4, 0.6) × 100 / 0.4 = 0.02 × 0.4 × 100 / 0.4 = 2` 份。

再看一张卖单：卖 100 份，价格 0.70，得 70 USDC，仍是 200bps。`0.02 × min(0.7, 0.3) × 100 = 0.02 × 0.3 × 100 = 0.6` USDC。

**`min(p, 1−p)` 是什么形状？** 它在 p=0.5 最大，往两端对称变小。同样卖 100 份、200bps：

| 价格 | 0.05 | 0.25 | 0.50 | 0.75 | 0.95 |
|---|---|---|---|---|---|
| 费（USDC） | 0.1 | 0.5 | 1.0 | 0.5 | 0.1 |

直觉：价格越接近 0 或 1，结果越"确定"，费就越少；最不确定的 0.5 收得最多。这是源码的实际形状，设计动机仓库里没写，这里不下断言。

**买单和卖单的一个重要区别：收的东西不一样。**

| | 买单 | 卖单 |
|---|---|---|
| 费用单位 | 拿到的**代币**（YES/NO 份） | 拿到的 **USDC** |
| 退款单位 | 代币（`id = order.tokenId`） | USDC（`id = 0`） |
| 小明的例子 | 收 2.0 份 | 收 0.6 USDC |

```mermaid
flowchart TB
  ORD{"订单方向"} -->|"买单"| B["费用从成交的代币里扣<br/>fee = r·min(p,1-p)·份数/p"]
  ORD -->|"卖单"| S["费用从成交的 USDC 里扣<br/>fee = r·min(p,1-p)·份数"]
  B --> RB["退款是代币"]
  S --> RS["退款是 USDC"]
```

## 四、动手：调费率、看曲线、看退款

```interactive type="fee-curve-lab"
```

**试一试：**

1. 保持默认（买单、200bps、价格 0.40、100 份、意图费 1.5），读右下角四个数：Exchange 收 2、退 0.5、净收 1.5。这正是第二节小明的例子。
2. 把意图费拖到 0：退款变成 2，净收 0（全退）。再拖到 2 以上：退款变 0，出现"被封顶"的提示，净收停在 2，多报的收不到。
3. 切到卖单，价格拖到 0.70、意图费 0.4：Exchange 收 0.6 USDC，退 0.2，净收 0.4。然后拖价格，看蓝色曲线在 0.50 最高、两侧对称下降；再把费率拖到 1000，感受上限。
4. 切回买单，对比虚线（折成 USDC 的价值，严格对称）与实线（按代币计，因为除以 p 而不对称）。

## 五、应用

**做市与定价（金融 / 投资）。** 运营方想给做市商返佣，只需把他的意图费报低。同样一笔「买 100 份 @0.40、签名 200bps」，意图费 0 就是全退 2.0 份，等于零费率。普通用户报 1.5，每笔净收 1.5 份、退 0.5 份。如果一天有 1000 笔这样的订单，退款共 500 份，净收共 1500 份。用户端体验是：我只签了一次费率上限，实际付多少由运营方决定，而且不会超过我签的数。

**套利与成本核算（投资）。** 想算一笔买单的真实成本，别忘了费用以代币计：买 100 份 @0.40 付 40 USDC，到手不是 100 份，而是 100 减去实际净费。意图费 1.5 时到手 98.5 份，每份摊下来比 0.40 略高。卖单则从 USDC 里扣，70 USDC 到手 69.6。另外，价格靠近 0.5 时费最高：卖 100 份、1000bps（上限）、价格 0.50，Exchange 费是 5 USDC，这是同样数量下最贵的位置。

**对接与测试（软件工程）。** 对接方要点三条：一，`matchOrders` 与 `withdrawFees` 都是 `onlyAdmin`，调用账号必须是 FeeModule 的 admin；二，FeeModule 本身要被 `exchange.addOperator` 加为 operator，才能调 Exchange；三，意图费作为参数传入，合约不校验来源。测试时把五个表格数字当断言（Exchange 收多少、退多少、净收多少），再加上"意图费高于签名上限，退 0"这个边界。

## 六、NegRiskFeeModule：只多了授权

NegRisk 版继承 FeeModule，只在构造里多了两行授权。原因是 NegRisk Exchange 的 `getCtf()` 返回的是 Adapter（见 [06 章 3.8](06-neg-risk.md)），退款和提款的 ERC1155 转账最终走 Adapter 的 `safeTransferFrom`，那里要求 `isApprovedForAll`，而发送方和调用方又都是 FeeModule 自己，所以要自授权。

```mermaid
flowchart LR
  OPR["运营方"] -->|"matchOrders 带意图费"| FM["NegRiskFeeModule"]
  FM -->|"matchOrders"| EX["NegRiskCtfExchange"]
  EX -->|"费用付给 msg.sender"| FM
  FM -->|"退差额"| MK["下单人"]
  FM -->|"withdrawFees"| TR["Collector 与金库"]
  EX -->|"ctf 即 Adapter"| NRA["NegRiskAdapter"]
  FM -->|"代币转账经 Adapter"| NRA
```

部署清单只有三条：

1. `NegRiskAdapter.addAdmin(exchange)` 与 `addAdmin(feeModule)`；
2. `exchange.addOperator(feeModule)`；
3. `feeModule.addAdmin(运营账号)`。

USDC 一侧不需要这套授权，因为 `id == 0` 时直接转 USDC。

## 七、边界（务必看）

- **意图费是运营方自报的**：`takerFeeAmount`、`makerFeeAmounts` 作为参数传入，合约只靠 `onlyAdmin` 把关。运营方可以传 0 全退，也可以传大于签名上限的数（此时退款为 0，实收仍封顶在 Exchange 费）。
- **权限集中**：FeeModule 既是 Exchange 的 operator，又是 Adapter 的 admin，持有对应私钥的账号权限很大，这与 06 章 7.6 是同一个问题。
- **退款与撮合在同一笔交易**：任何一步 revert 整笔回滚；单笔里 maker 越多 gas 越高。
- **版本问题**：本章七参数签名只对新版成立，NegRisk 仓库钉的是旧版（只有 `makerFeeRate` 一个参数）。线上实际用哪版，本地资料里**未能核实**，详见下面的折叠块。

<details>
<summary>版本差异详情（务必看）</summary>

以本地克隆为准：`exchange-fee-module` @ `1a3c31c`（路径前缀 `exchange-fee-module/src/`）；`ctf-exchange` @ `ed5c770`（前缀 `ctf-exchange/src/exchange/`）；`neg-risk-ctf-adapter` @ `f78b35b`。neg-risk 仓库 submodule 锁定的 FeeModule 提交是 `9abb8cd`，**现已取到并 diff**（lab-report §7 第 1 条），与本章版本**不一致**。

- **本章的七参数签名 `matchOrders(takerOrder, makerOrders, takerFillAmount, takerReceiveAmount, makerFillAmounts, takerFeeAmount, makerFeeAmounts)` 只对新版 `exchange-fee-module@1a3c31c` 成立。**
- **NegRisk 仓库钉的旧版 `exchange-fee-module@9abb8cd`**：`matchOrders(takerOrder, makerOrders, takerFillAmount, makerFillAmounts, makerFeeRate)`，**只有一个费率参数 `makerFeeRate`**；**没有** `takerReceiveAmount`、`takerFeeAmount`、`makerFeeAmounts`，**没有** `Collector`（也没有 `NegRiskFeeModule.sol`，后者在 neg-risk 仓库自己的 `src/` 里）。
- 旧版接的 `ctf-exchange@2745c30` 还没有 `POLY_1271`（见 [06 章开头的版本差异框](06-neg-risk.md)）。
- 所以"意图费 / 退款"的七参数模型、本章的数字与 Foundry 实测，都是**新版**的行为；对 NegRisk 实际部署的旧版（只有 `makerFeeRate`）不能照搬。

</details>

<details>
<summary>合约源码走读与 Foundry 实测（文件:行号）</summary>

**`FeeModule.sol`**（`exchange-fee-module/src/`）

- `:42-59` `matchOrders(takerOrder, makerOrders, takerFillAmount, takerReceiveAmount, makerFillAmounts, takerFeeAmount, makerFeeAmounts)`，`onlyAdmin`：先 `exchange.matchOrders(...)`（四参），再 `_refundTakerFees`、`_refundMakerFees`。README 里的函数签名少了 `takerReceiveAmount`，与代码不一致，以代码为准。
- `:75-82` taker 退款（注释写明"The refund for the taker order is calculated using actual match price"：用 `takerReceiveAmount` 还原**实际成交价**，这正是新版要多一个 `takerReceiveAmount` 参数的原因；maker 退款则按 maker 自己签名的价，与 Exchange 侧一致，见 [04 章 §3.4 的实测补充](04-ctf-exchange.md)）：买单退的是**代币**（`id = order.tokenId`），卖单退的是 USDC（`id = 0`）。买单计算费用时 `outcomeTokens` 用 `receiveAmount`，卖单用 `fillAmount`（`:117`）。
- `:88-101`、`:128-143` maker 退款：先用 `calculateTakingAmount` 把成交量换算成对手量，再算。
- `:151-158` 只有 `refund > 0` 才转，并发 `FeeRefunded`。
- `:64-68` `withdrawFees(to, id, amount)`：`id == 0` 取 USDC，否则取 CTF 代币，`onlyAdmin`。
- 构造：`collateral = exchange.getCollateral()`，`ctf = exchange.getCtf()`（`:28-32`），所以它自动跟随 Exchange 的资产配置。

**`CalculatorHelper.sol`**：`calculateExchangeFee`（`:58-79`）是对 `ctf-exchange/.../CalculatorHelper.sol:27-48`（`calculateFee`）的逐行复刻，注释写「executes the onchain fee calculation done on the CTF Exchange」；`calculateRefund`（`:20-35`）；价格 `_calculatePrice`（`:85-88`）。

**`Collector.sol`**（26 行）：`withdrawFees(WithdrawOpts[])`，`onlyAdmin`，批量调 `feeModule.withdrawFees`。要先把 Collector 加为 FeeModule 的 admin（`test/dev/CollectorTestHelper.sol:24`）。它只是批量提款的壳。

**Exchange 侧的配合**（`ctf-exchange/src/exchange/mixins/Trading.sol`）

- `:93-108` `fillOrder`：`fee` 从 taking 里扣，「Fees are collected by the Operator implicitly」。
- `:150-160` taker：`_chargeFee(address(this), msg.sender, takerAssetId, fee)`；`:200-206,269-272` maker 同理，费用转给 `msg.sender`。
- `:339-345` `_chargeFee` 只在 `fee > 0` 时转账并发 `FeeCharged`。
- 调用 `matchOrders` 要有 `onlyOperator`（`CTFExchange.sol`），所以部署时要 `exchange.addOperator(feeModule)`（`test/dev/FeeModuleTestHelper.sol` 的设置段）。

**NegRisk 版授权的源码位置**：`NegRiskFeeModule`（本仓 `neg-risk-ctf-adapter/src/NegRiskFeeModule.sol:10-15`，`exchange-fee-module/src/NegRiskFeeModule.sol` 内容相同）构造函数对真 CTF 做 `setApprovalForAll(adapter, true)` 与 `setApprovalForAll(address(this), true)`；`NegRiskAdapter.safeTransferFrom` 是 `onlyAdmin`（`NegRiskAdapter.sol:198-207`），并检查 `ctf.isApprovedForAll(_from, msg.sender)`。部署清单见 `test/NegRiskFeeModule/NegRiskFeeModuleTestHelper.sol:64-76`。

> 实测：everything-solidity/prediction-market/test/FeeModule.t.sol::test_refund_makerBuy_intent1_5（买 100 份 @0.40、200bps、意图费 1.5：Exchange 先收 2.0 份，退给 alice 0.5 份，FeeModule 净收 1.5，alice 最终 98.5 份）、test_refund_makerBuy_intent0_refundsAll（意图费 0：全退，alice 100 份）、test_refund_makerBuy_intentAboveSigned_capped（意图费 2.5 > 签名上限：退 0，净收封顶 2.0）、test_refund_takerSell_0_7（卖 100 份 @0.70：Exchange 收 0.6 USDC，意图 0.4，退 0.2，bob 实得 69.6，FeeModule 净收 0.4），forge 输出见 [合约实测报告](08-lab-report.md)。另见 test_onlyAdminCanMatch_andWithdraw（`matchOrders` 与 `withdrawFees` 都是 `onlyAdmin`）。这些测试跑的是新版 FeeModule，不是 NegRisk 钉的旧版；`NegRiskFeeModule` 与 NegRisk Exchange 的联动**未实测**（工程 README「已知限制」第 2 条）。

完整数字表（200bps，6 位精度）：

| 场景 | Exchange 收 | 运营方意图费 | 退款 | 净收 |
|---|---|---|---|---|
| 买 100 份 @0.40（花 40 USDC），收代币 | 2.0 份 YES | 1.5 | 0.5 份 | 1.5 份 |
| 同上 | 2.0 份 | 0 | 2.0 份 | 0 |
| 同上 | 2.0 份 | 2.5（高于签名） | 0 | 2.0 份（封顶） |
| 卖 100 份 @0.70（得 70 USDC），收 USDC | 0.6 USDC | 0.4 | 0.2 USDC | 0.4 USDC |
| 同上 | 0.6 USDC | 0.6 | 0 | 0.6 USDC |

<details>
<summary>验算脚本与输出（Python）</summary>

```python
ONE, BPS = 10**18, 10_000
def price(mk, tk, side): return (mk * ONE // tk if tk else 0) if side == "BUY" else (tk * ONE // mk if mk else 0)
def exchange_fee(bps, tokens, mk, tk, side):      # CalculatorHelper.calculateExchangeFee
    p = price(mk, tk, side)
    if not bps or not (0 < p <= ONE): return 0
    m = min(p, ONE - p)
    return bps * m * tokens // (p * BPS) if side == "BUY" else bps * m * tokens // (BPS * ONE)
def refund(bps, op_fee, tokens, mk, tk, side):    # CalculatorHelper.calculateRefund
    f = exchange_fee(bps, tokens, mk, tk, side); return (0 if f <= op_fee else f - op_fee), f
M = 10**6
for op in (1_500_000, 0, 2_500_000):              # BUY:40 USDC 买 100 份(价 0.40)
    r, f = refund(200, op, 100 * M, 40 * M, 100 * M, "BUY")
    print(f"BUY  p=0.40 交易所收 {f/M} | 意图 {op/M} -> 退 {r/M}, 净收 {(f-r)/M}")
for op in (400_000, 600_000):                     # SELL:卖 100 份换 70 USDC(价 0.70)
    r, f = refund(200, op, 100 * M, 100 * M, 70 * M, "SELL")
    print(f"SELL p=0.70 交易所收 {f/M} | 意图 {op/M} -> 退 {r/M}, 净收 {(f-r)/M}")
for p in (5, 25, 50, 75, 95):
    print(f"SELL 200bps 价 0.{p:02d}: 费 {exchange_fee(200, 100*M, 100*M, p*M, 'SELL')/M}")
```

```
BUY  p=0.40 交易所收 2.0 | 意图 1.5 -> 退 0.5, 净收 1.5
BUY  p=0.40 交易所收 2.0 | 意图 0.0 -> 退 2.0, 净收 0.0
BUY  p=0.40 交易所收 2.0 | 意图 2.5 -> 退 0.0, 净收 2.0
SELL p=0.70 交易所收 0.6 | 意图 0.4 -> 退 0.2, 净收 0.4
SELL p=0.70 交易所收 0.6 | 意图 0.6 -> 退 0.0, 净收 0.6
SELL 200bps 价 0.05/0.25/0.50/0.75/0.95: 费 0.1 / 0.5 / 1.0 / 0.5 / 0.1
```

</details>

</details>

<details>
<summary>Opinion 链上 FeeManager:和 Polymarket 公式差在哪(据链上已验证源码)</summary>

Opinion 在 BNB Chain 上部署了一个独立的 `CTFExchangeFeeManager`,源码已在区块浏览器验证(合约地址以 `0xC9063D…` 开头)。它和上面讲的 Polymarket 方案是**同一个问题的两种解法**:Polymarket 让订单签一个费率上限、运营方事后退款;Opinion 把费率配置、折扣、返佣都放在链上合约里。

> 范围说明:下面只依据这份**已验证的链上源码**。本仓的 Foundry 工程没有收录它,所以本节的数字是**手算**(已用脚本复算),没有在 Opinion 合约上跑过。

**先认识这些名字**(后面的公式和代码里都会出现,先弄清它们是什么):

| 名字 | 是什么 | 例子 |
|---|---|---|
| `feeRateBps` | 费率。bps(basis points,基点)是"万分之一":1 bps = 0.01%。 | 200 bps = 2% |
| `BPS_DIVISOR` | 常数 10000,把"基点"换成"比例":`200 ÷ 10000 = 0.02` | 10000 |
| `price` | 价格,0 到 1 之间,表示"一份头寸值多少钱"。合约里用整数,放大了 `10^18` 倍存储。 | 0.4 存成 `4×10^17` |
| `ONE` | 常数 `10^18`,就是上面的放大倍数,代表"1.0"。 | `10^18` |
| `outcomeTokens` | 这笔成交的**份数**(头寸数量)。链上用最小单位整数,USDC 是 6 位小数,所以 100 份 = `100,000,000`。 | 100 份 |
| `makerAmount` / `takerAmount` | 订单里"我付出多少"和"我想得到多少"(见 [04 章](04-ctf-exchange.md))。价格就是这两个数的比值。 | 付 40 USDC 得 100 份 |
| `tokenId` | 一种头寸(比如某市场的 YES)的编号。 | |
| `minFee` / `minFeeAmount` | 最低费用:折扣打到再低,也至少收这么多。 | |

**1. 费率公式不同**

Polymarket 的 `calculateFee` 买卖两边公式不同(买单收代币、卖单收抵押品,见上文第三节)。Opinion 的 `_calculateBaseFee` 买卖统一成一条:

```solidity start=131
fee = feeRateBps * price * (ONE - price) * outcomeTokens / (BPS_DIVISOR * ONE * ONE);
```

**一个符号一个符号看**:

- `price` 是放大后的价格,所以它等于 `p × ONE`(`p` 是真实价格,比如 0.4)。
- `ONE - price` 就是 `(1 − p) × ONE`,也就是"另一边的价格"(YES 值 0.4,NO 就值 0.6)。
- 两者相乘:`price × (ONE − price) = p × (1−p) × ONE²`。多出来的 `ONE²` 是放大带来的,所以分母里要除掉 `ONE × ONE`。
- 分母里的 `BPS_DIVISOR` 把"基点"换成比例(`200 → 0.02`)。
- 乘 `outcomeTokens` 是因为费用和成交份数成正比。

去掉所有放大倍数,公式就是人话版:**费 = 费率 × p × (1−p) × 份数**。它在 p = 0.5 时最大,往 0 和 1 两端平滑降到 0。Polymarket 用的是 `min(p, 1−p)`,两端是折线,同样在 0.5 达到峰值。

**带数字走一遍整数运算**(费率 200 bps,价格 0.4,成交 100 份):

1. 价格怎么来:订单"付 40 USDC 得 100 份",`price = makerAmount × ONE ÷ takerAmount = 40,000,000 × 10^18 ÷ 100,000,000 = 4×10^17`,即 0.4。
2. `ONE − price = 6×10^17`。
3. 分子:`200 × 4×10^17 × 6×10^17 × 100,000,000 = 4.8×10^39`。
4. 分母:`10000 × 10^18 × 10^18 = 10^40`。
5. 结果 `4.8×10^39 ÷ 10^40 = 0.48`,按最小单位就是整数 `480,000`,即 **0.48 份(抵押品口径 0.48 USDC)**。

和 Polymarket 卖单公式 `费率 × min(p,1−p) × 份数` 对比(都是 200 bps、100 份):

| 价格 p | Opinion `r·p·(1−p)·t` | Polymarket 卖单 `r·min(p,1−p)·t` |
|---|---|---|
| 0.5 | 0.5 | 1.0 |
| 0.4 | 0.48 | 0.8 |
| 0.2 | 0.32 | 0.4 |
| 0.9 | 0.18 | 0.2 |

**2. 只对"收到抵押品"的一方收费**

买卖双方里,有的人成交后拿到的是**抵押品**(USDC,卖出头寸的人),有的人拿到的是**头寸**(买入的人)。`_estimateMakerFeeWithCollateral` 先判断这位 maker 收到的是什么:收到抵押品才按 maker 费率收费;收到头寸则费用为 0(源码注释:`Maker receives conditional tokens - no fee`)。也就是说费用总是从抵押品这一侧扣,不再出现 Polymarket 那种"买单扣代币"的口径。

**3. 折扣与返佣:先后顺序很重要**

`computeFees(user, baseFee, minFee, adminDiscountBps)` 里,`baseFee` 是上面算出来的"折扣前的基础费",`adminDiscountBps` 是运营方临时给的折扣(单位同样是基点)。它分三步:

1. 先打运营方折扣:`baseFee × (10000 − adminDiscountBps) ÷ 10000`。
2. 再依次叠加**用户等级折扣**和**推荐折扣**(推荐折扣来自"这个用户被某个推荐人拉来"),每次都是"乘以 `(10000 − 折扣bps) ÷ 10000`"。
3. 最后套最低费用保护:`finalFee = 折后金额 < minFee ? minFee : 折后金额`。

**推荐人返佣**(`rebate`)按"折扣后、套最低费用之前"的金额算,返佣率同样用基点表示。

带数字走一遍(基础费 0.48,运营方折扣 0,等级折扣 10%,推荐折扣 5%,返佣率 20%,最低费用 0.5):

| 步骤 | 计算 | 结果(最小单位 → 实际) |
|---|---|---|
| 基础费 | 上面算的 | 480,000 → 0.48 |
| 等级折扣 10% | `480,000 × 9000 ÷ 10000` | 432,000 → 0.432 |
| 推荐折扣 5% | `432,000 × 9500 ÷ 10000` | 410,400 → 0.4104 |
| 最低费用保护 | `0.4104 < 0.5`,取最低费用 | **最终费用 0.5** |
| 推荐人返佣 | `410,400 × 2000 ÷ 10000`(用套最低费用**之前**的 0.4104) | 82,080 → 0.08208 |

注意最后两行:用户实际付 0.5,返佣却只按 0.4104 算,所以"最低费用"这部分差额(0.0896)平台自己留下,不进返佣。

**4. 费率上限从 10% 放宽到 40%**

Polymarket 的 `MAX_FEE_RATE_BIPS = 1000`(1000 bps = 10%);Opinion 的同名常量是 `4000`(40%)。`updateFeeRateSettings` 会拒绝超过这个上限的 maker / taker 费率。

**5. 按 tokenId 配置**

费率存在 `feeRateSettings[tokenId]` 里。这是一张"键 → 值"的表,键是头寸编号,值是一个结构 `{makerFeeRateBps, takerFeeRateBps, enabled, minFeeAmount}`:maker 费率、taker 费率、这项配置是否启用、最低费用。`enabled` 为真时用配置值估算;为假则沿用订单里签的 `feeRateBps`。

**读法提醒**:这是一份"链上费用估算 + 折扣"合约,它怎么接进撮合结算的完整路径(Exchange 主合约如何调用它)不在这份源码里,本节不展开。

</details>

## 主旨

用户签的是费用**上限**，运营方用 FeeModule 事后退到它想收的数；NegRisk 版只是让这一切在「ctf 是 Adapter」的前提下还能转账。

**你现在能做什么**：口算一笔订单的 Exchange 费与退款（买单看代币、卖单看 USDC），判断意图费会不会被封顶，并说清 NegRisk 版部署需要哪几条授权。

**接下来**：回到全局，读 [06 NegRisk 多结果市场](06-neg-risk.md)；想看这些数字的原始 Foundry 输出，读 [合约实测报告](08-lab-report.md)。
