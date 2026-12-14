---
authors: [ivanzzeth]
created: 2026-12-15
status: stable
description: "交易所手续费模块"
---

# 交易所手续费模块（FeeModule 与 NegRiskFeeModule）

> 上一章：[NegRisk 多结果市场](06-neg-risk.md)。Exchange 本体与订单签名见前面章节（含 [签名与 Safe 校验](05-signatures-safe.md)）。
>
> 以本地克隆为准：`exchange-fee-module` @ `1a3c31c`（路径前缀 `exchange-fee-module/src/`）；`ctf-exchange` @ `ed5c770`（前缀 `ctf-exchange/src/exchange/`）；`neg-risk-ctf-adapter` @ `f78b35b`。neg-risk 仓库 submodule 锁定的 FeeModule 提交是 `9abb8cd`，**现已取到并 diff**（lab-report §7 第 1 条），与本章版本**不一致**，见下面的版本差异框。
>
> **⚠️ 版本差异（务必看）**
>
> - **本章的七参数签名 `matchOrders(takerOrder, makerOrders, takerFillAmount, takerReceiveAmount, makerFillAmounts, takerFeeAmount, makerFeeAmounts)` 只对新版 `exchange-fee-module@1a3c31c` 成立。**
> - **NegRisk 仓库钉的旧版 `exchange-fee-module@9abb8cd`**：`matchOrders(takerOrder, makerOrders, takerFillAmount, makerFillAmounts, makerFeeRate)`，**只有一个费率参数 `makerFeeRate`**；**没有** `takerReceiveAmount`、`takerFeeAmount`、`makerFeeAmounts`，**没有** `Collector`（也没有 `NegRiskFeeModule.sol`，后者在 neg-risk 仓库自己的 `src/` 里）。
> - 旧版接的 `ctf-exchange@2745c30` 还没有 `POLY_1271`（见 [06 章开头的版本差异框](06-neg-risk.md)）。
> - 所以"意图费 / 退款"的七参数模型、下面 §四 的数字与 Foundry 实测，都是**新版**的行为；对 NegRisk 实际部署的旧版（只有 `makerFeeRate`）不能照搬。线上用的是哪一版，本地资料里**未能核实**。

## 0. 钩子：订单里签的费率，运营方想少收怎么办？

CTFExchange 的订单里有一个字段 `feeRateBps`，用户签名时就定死了，Exchange 链上按它收费（上限 `MAX_FEE_RATE_BIPS = 1000`，即 10%，`Fees.sol:8`）。但运营方想灵活定价：不同市场、不同用户、做市商返佣、活动期间减免。难道每次都让用户重签订单？

FeeModule 的 README 第 3 行就一句话：「proxies the Exchange's `matchOrders` function and refunds orders' fees if they are charged more than the operator's intent」。思路：**链上按订单签的最大费率先收，运营方事后把多收的退回去**。退完之后留在模块里的才是实际收入。

## 一、直觉

订单里的 `feeRateBps` 是用户同意的**上限**，不是实际费率。FeeModule 是 Exchange 的 operator：Exchange 把费用付给 `msg.sender`，也就是 FeeModule；FeeModule 再按运营方给的「意图费用」把差额退给下单人。

```
实际净收 = min(Exchange 按签名费率算出的费, 运营方意图费)
退款     = max(0, Exchange 费 − 运营方意图费)
```

用户永远不会被多收：退款只会让他付得更少，而且最大值被自己签的费率封顶。

## 二、从零推导

**2.1 费用怎么算（链上公式）。** 价格 `p`，手续费率 `r = feeRateBps / 10000`：

- 买单，费用以**拿到的代币**计：`fee = r × min(p, 1−p) × tokens / p`
- 卖单，费用以**拿到的抵押品**计：`fee = r × min(p, 1−p) × tokens`

`min(p, 1−p)` 的含义：费用在 p=0.5 最大，向两端对称变小，价格越确定费越少。这是源码的实际形状，设计动机仓库没写，不下断言。

**2.2 谁拿到费。** Exchange 撮合时，费用从成交所得里扣出，转给调用者（`msg.sender`，即 operator），注释写「Fees are collected by the Operator implicitly」。operator 换成 FeeModule 合约后，费用先落在 FeeModule。

**2.3 退款怎么算。** 模块用 Exchange 同一套公式重算「Exchange 实际收了多少」，减去运营方给的意图费，若为正就退给下单人，若 ≤ 0 退 0。所以运营方想多收也收不到，封顶是 Exchange 按订单签名费率算的数。

## 三、对照源码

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

## 四、带数字走一遍（脚本验算）

6 位精度，签名费率 200bps（2%）。数字来自文末 `<details>` 里的脚本，它是 `CalculatorHelper` 的整数版复刻。

| 场景 | Exchange 收 | 运营方意图费 | 退款 | 净收 |
|---|---|---|---|---|
| 买 100 份 @0.40（花 40 USDC），收代币 | 2.0 份 YES | 1.5 | 0.5 份 | 1.5 份 |
| 同上 | 2.0 份 | 0 | 2.0 份 | 0 |
| 同上 | 2.0 份 | 2.5（高于签名） | 0 | 2.0 份（封顶） |
| 卖 100 份 @0.70（得 70 USDC），收 USDC | 0.6 USDC | 0.4 | 0.2 USDC | 0.4 USDC |
| 同上 | 0.6 USDC | 0.6 | 0 | 0.6 USDC |

手算核对：买单 `200 × 0.4 × 100 / (0.4 × 10000) = 2`；卖单 `200 × 0.3 × 100 / 10000 = 0.6`。形状：卖 100 份、200bps，价格 0.05 / 0.25 / 0.50 / 0.75 / 0.95 的费分别为 0.1 / 0.5 / 1.0 / 0.5 / 0.1 USDC，对称，在 0.5 最大。

> 实测：everything-solidity/prediction-market/test/FeeModule.t.sol::test_refund_makerBuy_intent1_5（买 100 份 @0.40、200bps、意图费 1.5：Exchange 先收 2.0 份，退给 alice 0.5 份，FeeModule 净收 1.5，alice 最终 98.5 份）、test_refund_makerBuy_intent0_refundsAll（意图费 0：全退，alice 100 份）、test_refund_makerBuy_intentAboveSigned_capped（意图费 2.5 > 签名上限：退 0，净收封顶 2.0）、test_refund_takerSell_0_7（卖 100 份 @0.70：Exchange 收 0.6 USDC，意图 0.4，退 0.2，bob 实得 69.6，FeeModule 净收 0.4），forge 输出见 [合约实测报告](08-lab-report.md)。另见 test_onlyAdminCanMatch_andWithdraw（`matchOrders` 与 `withdrawFees` 都是 `onlyAdmin`）。这些测试跑的是新版 FeeModule，不是 NegRisk 钉的旧版；`NegRiskFeeModule` 与 NegRisk Exchange 的联动未实测（工程 README「已知限制」第 2 条）。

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

## 五、NegRiskFeeModule：只多了授权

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

`NegRiskFeeModule`（本仓 `neg-risk-ctf-adapter/src/NegRiskFeeModule.sol:10-15`，`exchange-fee-module/src/NegRiskFeeModule.sol` 内容相同）继承 `FeeModule`，构造函数只多两行：对真 CTF `setApprovalForAll(adapter, true)` 与 `setApprovalForAll(address(this), true)`。原因：`FeeModule` 里 `ctf = exchange.getCtf()`，而 NegRiskCtfExchange 的 `getCtf()` 是 Adapter（见 [06 章 3.8](06-neg-risk.md)），所以退款与提款走的 ERC1155 转账落到 `NegRiskAdapter.safeTransferFrom`：`onlyAdmin`（`NegRiskAdapter.sol:198-207`），并检查 `ctf.isApprovedForAll(_from, msg.sender)`，当 `_from` 与 `msg.sender` 都是 FeeModule 时，要自授权才过。因此部署清单（见 `test/NegRiskFeeModule/NegRiskFeeModuleTestHelper.sol:64-76`）：

1. `NegRiskAdapter.addAdmin(exchange)` 与 `addAdmin(feeModule)`；
2. `exchange.addOperator(feeModule)`；
3. `feeModule.addAdmin(运营账号)`。

USDC 一侧不需要这套，因为 `id == 0` 时直接转 USDC。

## 六、⚖️ 安全与边界

> ⚖️ **这条的边界**：「用户永远不会被多收」成立的前提是：用户签的 `feeRateBps` 已是他愿意付的最大值。FeeModule 只保证实际净收 ≤ 签名费率，不保证签名费率本身合理。

- **意图费是运营方自报的**：`takerFeeAmount`、`makerFeeAmounts` 作为参数传入，合约不校验它们的来源，只靠 `onlyAdmin`（`FeeModule.sol:50`）。运营方可以传 0 全退，也可以传大于签名上限的数（此时退款为 0，实收仍封顶在 Exchange 费）。
- **FeeModule 是 Exchange 的 operator 也是 Adapter 的 admin**，持有这个私钥的账号权限很大，这一点和 06 章 7.6 同一个问题。
- **退款与撮合同一笔交易**，任何一步 revert 整笔回滚；单笔里 maker 越多 gas 越高。
- 部署版本与此处代码是否一致：NegRisk 钉的是旧版（只有 `makerFeeRate` 一个参数），与本章新版**不一致**（见开头版本差异框）；线上实际用哪版，未能核实。

## 主旨

用户签一个费用上限，运营方用 FeeModule 事后退到它想收的数；NegRisk 版只是让这一切在「ctf 是 Adapter」的前提下还能转账。

读完你现在能做的：口算一笔订单的 Exchange 费与退款，说清 NegRisk 版部署需要哪几条授权。接下来回到全局：[06 NegRisk 多结果市场](06-neg-risk.md)。
