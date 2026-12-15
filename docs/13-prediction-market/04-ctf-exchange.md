---
authors: [ivanzzeth]
created: 2026-12-15
status: stable
description: "CTFExchange 原理与架构:订单是签名消息,撮合在链下,成交才上链;买 YES 遇上买 NO 也能成交(MINT),两个卖单也能(MERGE)。含可玩的撮合判定原型。"
---

# CTFExchange 原理与架构:链下撮合、链上结算

你想买 YES,挂了一张"0.60 买 100 份"。另一个人想买 NO,挂了"0.40 买 100 份"。两个人都是**买单**,按常理永远成交不了——可这家交易所偏偏把你们撮合上了,而且没有任何一个卖家。

这是怎么做到的?订单到底在不在链上?交易所能不能偷偷改你的价?这一篇把这几件事一件一件讲清楚,最后让你自己摆订单,看合约怎么判。

## 一、先看全局:订单是签名,成交才上链

三句话:

1. **订单是一条签了名的消息**,不是一笔交易。挂单、撤单、改价都在链下的撮合引擎里发生,零 gas、毫秒级。
2. **只有成交才上链**。链上合约(Exchange)只做三件事:验签名、按签名里写死的价格记账、原子地交换资产。
3. **合约不托管你的钱**。资金一直在你自己的钱包里,运营商(operator)只能拿着你签过名的订单去调 `matchOrders`,价格、数量、费率上限都被你的签名钉死。

```mermaid
flowchart LR
  U1["用户 A 钱包<br/>签名订单"] -->|"提交签名订单"| ME["链下撮合引擎<br/>订单簿 风控 撤单"]
  U2["用户 B 钱包<br/>签名订单"] -->|"提交签名订单"| ME
  ME -->|"撮合结果"| OP["Operator 账户<br/>onlyOperator"]
  OP -->|"matchOrders"| EX["CTFExchange"]
  AD["Admin<br/>暂停 注册 设工厂 增删角色"] -.->|"配置"| EX
  EX -->|"MINT 调 splitPosition<br/>MERGE 调 mergePositions"| CTF["ConditionalTokens"]
  EX -->|"transferFrom<br/>safeTransferFrom"| W["用户钱包资产<br/>USDC 与 ERC1155"]
```

为什么不用 AMM(曲线定价),也不把订单簿整个放链上?

| 方案 | 好处 | 代价 |
|---|---|---|
| AMM(曲线定价) | 随时有对手方,不需要做市商在线 | 大单滑点;预测市场终局价格 0 或 1,流动性提供者面对"知情交易者"风险高 |
| 全链上订单簿 | 完全透明 | 每次挂单、改价、撤单都是交易;做市商要高频改价,gas 与出块延迟让撤单追不上成交 |
| 链下撮合 + 链上结算(本合约) | 挂撤单免费,深度好;成交原子、非托管 | 撮合顺序、是否撮合由运营商决定(要信任运营商的活性与公平,见折叠块「角色与信任边界」) |

> 上表是通用架构比较;"某产品最初用过 AMM"之类历史说法**未能在本地源码核实**,别当事实讲。

## 二、一张订单到底签了什么

先用一个小例子:你想用 50 USDC 买 100 份 YES。你签的不是"我要买 100 份",而是一句话:

> **我最多付出 50 USDC,至少要换回 100 份 YES。**

价格 = 付出 ÷ 得到 = 50 ÷ 100 = 0.50。卖单反过来:"给出 100 份,至少换回 45 USDC",价格 = 45 ÷ 100 = 0.45。

一笔成交只需要满足三件事,**用户保护完全来自这三条**,运营商没有别的杠杆:

1. 双方价格"交叉"(买方愿出的不低于卖方要的);
2. 成交量不超过订单的剩余额度;
3. 你实际收到的不少于签名价隐含的数量(向下取整)。

带数字:订单"付 50 要 100"(价格 0.5),成交 33 份对应你付出 `33 × 50 ÷ 100 = 16.5`,向下取整成 16。合约里的整数除法永远往不利于运营商撮合的方向舍,用户每笔最多少拿 1 个最小单位。

订单里的字段(价格、数量、过期时间、nonce、费率上限、签名类型……)都是为了防"被篡改、被重复吃掉、被重放、乱收费"设计的。逐字段的表放在折叠块里,想对照源码再展开。

<details>
<summary>展开:Order 结构逐字段、一条订单要防哪些事(含 `文件:行号`)</summary>


用户签的不是"我要买 100 份",而是一句话:**我最多付出 `makerAmount` 个 makerAsset,至少要换回 `takerAmount` 个 takerAsset。** 于是:

- BUY:makerAsset = 抵押品(id 记 0),takerAsset = 该 tokenId 的份额。价格 = 付出 ÷ 得到 = `makerAmount / takerAmount`。
- SELL:makerAsset = 该 tokenId 的份额,takerAsset = 抵押品。价格 = 得到 ÷ 付出 = `takerAmount / makerAmount`。
- 价格统一缩放到 1e18(`ONE`),所以 0.5 就是 `5e17`。

一笔成交只需满足三件事:① 双方价格"交叉"(`isCrossing`);② 成交量不超过订单剩余 `remaining`;③ 实际收到 ≥ 签名价隐含的数量(`taking = making × takerAmount ÷ makerAmount`,向下取整)。**用户保护完全来自这三条**,运营商没有别的杠杆。

#### 2.2 一条订单要防哪些事 → 设计出哪些字段

| 要防的事 | 对策 | 落在哪 |
|---|---|---|
| 被篡改(改价、改数量、改手续费) | EIP-712 对全部字段签名 | `Hashing.sol:19-39` |
| 同一订单被多次吃掉 | `orderStatus[hash]` 记 `remaining`,吃完置 `isFilledOrCancelled` | `Trading.sol:347-369` |
| 用户反悔 | 链上 `cancelOrder` / `incrementNonce`;或设 `expiration` | `Trading.sol:54-63`,`NonceManager.sol:9-19` |
| 签名被拿到别的链、别的合约重放 | EIP-712 域含 chainId 与 verifyingContract | `Hashing.sol:13`(OZ `EIP712`) |
| 运营商乱收费 | 费率入签名,且不得超过 `MAX_FEE_RATE_BIPS` | `Fees.sol:8`,`Trading.sol:73` |
| 两张价格不匹配的单被硬凑 | `isCrossing` | `CalculatorHelper.sol:63-84` |

#### 3.2 Order 结构逐字段(`OrderStructs.sol:8-37`)

| 字段 | 含义与源码要点 |
|---|---|
| `salt` | 纯熵:让参数相同的两张订单 hash 不同;无链上校验,只入哈希 |
| `maker` | **资金来源**:转账的 from/to 都是它(`Trading.sol:100,103,144`)。Proxy/Safe 用户这里是钱包地址 |
| `signer` | 签名者。EOA 时必须等于 maker;钱包类型时是钱包背后的 EOA(第 5 章) |
| `taker` | 0 表示公开单;非 0 则只有该地址能作为 operator 调用,否则 `NotTaker`(`Trading.sol:335-337`)。注意比较的是 `msg.sender`(operator) |
| `tokenId` | 买/卖的 ERC1155 代币 id。BUY 时它是 takerAsset,SELL 时是 makerAsset(`Trading.sol:281-284`) |
| `makerAmount` | 最多付出量,**单位是 makerAsset 的最小单位**(抵押品 6 位小数;CTF 份额与抵押品同精度,见 `docs/mixins/Trading.md` 开头) |
| `takerAmount` | 最少收到量,单位是 takerAsset。`takerAmount == 0` 的"市价式"订单被允许(`CalculatorHelper.sol:64`,测试 `MatchOrders.t.sol:647`) |
| `expiration` | 0 = 永不过期;`>0` 且 `< block.timestamp` 则 `OrderExpired`(`Trading.sol:67`);恰等于当前时间戳仍有效 |
| `nonce` | 必须**恰好等于** `nonces[maker]`(`NonceManager.sol:17-19`,`Trading.sol:82`),不是"≥" |
| `feeRateBps` | 签名内的费率上限基点,`> 1000`(10%)即 `FeeTooHigh`(`Fees.sol:8`,`Trading.sol:73`) |
| `side` | BUY=0,SELL=1(`OrderStructs.sol:50-55`) |
| `signatureType` | 0 EOA,1 POLY_PROXY,2 POLY_GNOSIS_SAFE,**3 POLY_1271**(`:39-48`),详见 [下一章](05-signatures-safe.md) |
| `signature` | **不入哈希**(`ORDER_TYPEHASH` 只有前 12 个字段,`:4-6`) |

> 版本提示:`POLY_1271 = 3` 只在 `ed5c770` 里有;`2745c30`(neg-risk 钉的版本)的 `SignatureType` 只有前三种、`Signatures.sol` 里没有 1271 校验(lab-report §7 第 1 条,已 diff)。


</details>

## 三、互补性:买 YES 的人和买 NO 的人,其实是一对

[上一章讲过](02-conditional-tokens.md):1 个 YES(记作 A)+ 1 个 NO(记作 A')= 1 USDC 抵押品。所以价格满足 `p(A) + p(A') = 1`。

带数字:

- "买 A @0.60"在经济上等价于"卖 A' @0.40"——你愿意为 YES 付 0.60,就等于你愿意把 NO 以 0.40 卖出。
- 有人**买 A @0.60**,另一人**买 A' @0.40**:0.60 + 0.40 = 1.00,刚好凑够 1 USDC。不需要任何卖家,合约拿这 1 USDC 去 `split`,铸出一对 (A, A'),一人一个。这叫 **MINT**。
- 有人**卖 A @0.40**,另一人**卖 A' @0.60**:合约把两人的代币 `merge` 回 1 USDC,各分一份。这叫 **MERGE**。
- 一买一卖、同一种代币(买 A 遇卖 A):双方直接对换,不碰抵押品。这叫 **NORMAL**。

没有 MINT/MERGE,买 YES 的人只能等卖 YES 的人,NO 簿里的流动性完全帮不上忙。有了它,**YES 簿与 NO 簿是同一本簿的两个视角**,价差更窄,成交更多。

```mermaid
flowchart TD
  S["taker 与 maker 的 side"] --> Q1{"side 相同吗"}
  Q1 -->|"一买一卖"| N["NORMAL<br/>tokenId 必须相同<br/>直接对换"]
  Q1 -->|"都是 BUY"| M["MINT<br/>tokenId 互为 complement<br/>买价之和不小于 1"]
  Q1 -->|"都是 SELL"| G["MERGE<br/>tokenId 互为 complement<br/>卖价之和不大于 1"]
  M --> Sp["splitPosition<br/>抵押品变一对代币"]
  G --> Mg["mergePositions<br/>一对代币变抵押品"]
```

类比到此为止:"买 YES = 卖 NO"只在**价格**层面成立;在合约里它们是两种不同的 tokenId、两条不同的账,所以才需要 MINT/MERGE 这套机制把两本簿接起来。

## 四、带数字走一遍三种撮合

约定:份额与 USDC 都写成"整数个"(源码里是 ×1e6)。下面每个例子都在真实合约上用 Foundry 复跑过(见 [合约实测报告](08-lab-report.md))。

### 4.1 NORMAL:买单遇卖单

alice 挂了"买 100 份 A @0.40"(付 40 USDC)。bob 主动来卖 100 份,他签的底价是 0.30。

- 成交价取**挂单的 maker 的价格** 0.40,不是 bob 的 0.30。
- bob 收 100 × 0.40 = 40 USDC;alice 付 40 USDC,得 100 份 A。
- bob 本来最低只要 30,实际多拿了 **10 USDC——这叫价格改善(price improvement),归 taker**。
- 规律:taker 是买方,价格改善表现为**退款**;taker 是卖方,表现为**多收款**。

### 4.2 MINT:两个买单,抵押品 split

alice 买 100 A @0.60,bob 买 100 A' @0.40(bob 是 taker)。0.60 + 0.40 = 1.00,交叉。

1. 两人的 USDC 拉进 Exchange:60 + 40 = 100。
2. `splitPosition` 用 100 USDC 铸出 100 个 A 和 100 个 A'。
3. 100 A 发给 alice,100 A' 发给 bob。
4. 100 USDC 现在锁在 CTF 里,支撑这 100 对代币。

价格改善版:bob 愿意付 0.65(65 买 100 A'),alice 付 0.40。bob 实际只需付 `1 − 0.40 = 0.60`,即 60,**多的 5 USDC 退给 bob**。

### 4.3 MERGE:两个卖单,merge 回抵押品

alice 挂"卖 100 A @0.40",bob 主动卖 100 A',底价 0.50。0.40 + 0.50 = 0.90 ≤ 1,交叉。

1. 两人的代币拉进 Exchange:100 A 和 100 A'。
2. `mergePositions` 把 100 对代币合回 100 USDC。
3. alice 按自己的价拿 40;剩下 60 给 bob。
4. bob 底价是 50,实收 60,**多得 10,是价格改善**。

### 4.4 什么时候撮合不上

- 一买一卖:买价必须 ≥ 卖价。BUY 0.60 遇 SELL 0.65 → 不交叉。
- 两个买(MINT):买价之和必须 ≥ 1。0.60 + 0.35 = 0.95 → 不交叉。
- 两个卖(MERGE):卖价之和必须 ≤ 1。0.45 + 0.60 = 1.05 → 不交叉。
- 代币对不上:买 A 遇卖 A'(NORMAL 要同一种代币),或两个买单买同一种代币(MINT 要一边 A 一边 A'),都不行。

```mermaid
flowchart LR
  subgraph NORMAL["NORMAL 直接对换"]
    n1["买方 USDC"] --> n2["卖方"]
    n3["卖方的 A"] --> n4["买方"]
  end
  subgraph MINT["MINT 抵押品 split"]
    m1["买 A 的人 USDC"] --> mx["Exchange"]
    m2["买 A' 的人 USDC"] --> mx
    mx -->|"split"| mc["CTF 锁住抵押品"]
    mc --> m3["A 发给前者<br/>A' 发给后者"]
  end
  subgraph MERGE["MERGE 抵押品 merge"]
    g1["卖 A 的人的 A"] --> gx["Exchange"]
    g2["卖 A' 的人的 A'"] --> gx
    gx -->|"merge"| gc["CTF 释放抵押品"]
    gc --> g3["USDC 分给两人"]
  end
```

### 手续费为什么是"山形":先看图,推导在第七节

手续费不是"按成交额固定收几个点",而是**价格越接近 50%(胜负越不确定)收得越多,越接近 0 或 1 收得越少**。把"每笔收费的权重"`min(价格, 1−价格)` 画出来(条越长,收费越重;完整推导在第七节折叠块):

| 价格 `p` | 权重 `min(p, 1−p)` | 形状 |
|---|---|---|
| 0.05 | 0.05 | ██ |
| 0.10 | 0.10 | ████ |
| 0.20 | 0.20 | ████████ |
| 0.30 | 0.30 | ████████████ |
| 0.40 | 0.40 | ████████████████ |
| 0.50 | 0.50 | ████████████████████ |
| 0.60 | 0.40 | ████████████████ |
| 0.70 | 0.30 | ████████████ |
| 0.80 | 0.20 | ████████ |
| 0.90 | 0.10 | ████ |
| 0.95 | 0.05 | ██ |

像一座以 0.50 为峰顶的山。为什么必须是对称的山?因为同一个价格位置有两种写法,撮合时可能走 NORMAL,也可能走 MINT / MERGE,收费必须一样,否则用户会专挑便宜的写法:

```mermaid
flowchart LR
  subgraph one["同一个价格位置"]
    S["卖 A @0.99<br/>收到的是 USDC"]
    B["买 A' @0.01<br/>收到的是 A' 代币"]
  end
  S -->|"费 2% x 0.01 x 100 份 = 0.02 USDC"| V["价值都是 0.02 USDC"]
  B -->|"费 2 份 A' x 每份 0.01 = 0.02 USDC"| V
```

两种写法只是"用 USDC 付"还是"用代币付"的区别,折回价值一模一样。这个对称性就是公式的来历,第七节折叠块会一步步推出来。

## 五、动手玩:撮合判定实验室

下面的原型把上面的规则全部写成了代码。左边是 taker,右边是 maker,先点上方的"一键示例"看文章里的三个例子,再自己改。

```interactive type="exchange-match-lab"
```

试一试:

1. 点"MINT:买 A 遇买 A'",再把 taker 的价格从 0.40 拉到 0.65:合计要付的 USDC 变多了吗?看"taker 价格改善"变成 5.00,CTF 里抵押品仍是 100.00,多出来的被退回。
2. 点"MERGE",把 maker 的价格从 0.40 拉到 0.60:0.60 + 0.50 > 1,判定变成"不能撮合"。再把 taker 底价降到 0.30,又能成交了。
3. 点"NORMAL",把 taker 的代币改成 A':判定变成"不能撮合"(卖 A' 遇买 A 不是同一本账)。再把 maker 也改成卖单:变成 MERGE,因为 0.30 + 0.40 = 0.70 ≤ 1。
4. 把两边份数改成不同(例如 taker 100、maker 70):成交份数取较小者,余额变化按 70 算。

校验行永远显示合计 0:**钱和代币只是换了位置,MINT/MERGE 只是把抵押品在"USDC"和"一对代币"之间转换。**

## 六、应用:做市、套利、对接、测试

### 做市(金融/投资)

做市商同时在 YES 簿和 NO 簿挂单。假设 YES 的公允价 0.60:挂"买 A @0.58"和"买 A' @0.38"。若两边都被吃掉,合计付 0.58 + 0.38 = 0.96,拿到一对价值恒为 1 的 (A, A'),每对赚 0.04。反过来挂"卖 A @0.62"和"卖 A' @0.42",合计收 1.04,merge 后只需还 1,赚 0.04。MINT/MERGE 让两本簿的流动性能合起来用,做市商不必在单本簿上承担库存风险。

### 套利(投资)

若 YES 簿最优买价 0.62、NO 簿最优买价 0.41,合计 1.03 ≥ 1:任何人只要能让这两张订单被 MINT 撮合,就是用 1 USDC 换来 1.03 的订单价值,差价 0.03 就是套利空间。撮合引擎的职责之一就是发现并撮合这种跨簿机会,所以买卖价之和长期被压在 1 附近。

### 对接合约与测试(软件工程)

- 对接:用户要先 `USDC.approve(exchange)` 和 `CTF.setApprovalForAll(exchange)`;取消订单要用**钱包地址**调 `cancelOrder`/`incrementNonce`;后端"撤单成功"只是后端承诺,想硬取消要上链(见折叠块)。
- 测试:写撮合测试要断言"Exchange 事后不持有任何资产"和"抵押品守恒"。本章每个数字例子在 `everything-solidity/prediction-market/test/Exchange.t.sol` 里都有对应用例。

## 七、进阶:对照源码(折叠,不挡主线)

<details>
<summary>手续费为什么是 min(p, 1−p)(从零推导)</summary>

这一节回答一个问题:**手续费公式里为什么会出现 `min(价格, 1−价格)` 这么一个奇怪的东西?** 我们不直接给答案,而是自己把它推出来。

**先认识这些符号**:

| 符号 | 是什么 | 例子 |
|---|---|---|
| `A` | 某个问题的 Yes 头寸(一种 ERC-1155 代币) | "BTC 年底破 10 万"的 Yes |
| `A'` | `A` 的**互补**头寸,即 No。关键性质:`1 份 A + 1 份 A' = 1 USDC`(可以合并、也可以由 1 USDC 拆出来,见 [02 章](02-conditional-tokens.md)) | |
| `p` | `A` 的价格,0 到 1 之间,表示"一份 A 值多少 USDC" | `p = 0.99` |
| `1 − p` | `A'` 的价格。因为 A + A' = 1 USDC,A 值 0.99,A' 就值 0.01 | 0.01 |
| `t` | 成交的**份数** | 100 份 |
| `r` | **费率**,一个固定比例,由运营方设置。本节用 `r = 2%` | 0.02 |
| `g(p)` | 一个**待定的函数**:输入价格 `p`,输出一个 0 到 1 之间的数,决定"这个价格下该收多重的费"。**整个推导就是要把 g 找出来** | 现在还不知道 |
| 价值型费用 | 把费用换算成 USDC 价值之后的数。我们要求它等于 `r × g(p) × t` | |

**第一步:为什么要对称?**

因为 `A + A' = 1 USDC`,所以"A 值 0.99"和"A' 值 0.01"说的是**同一件事**。一个人想卖出 `A`(价格 0.99),和另一个人想买入 `A'`(价格 0.01),在撮合引擎看来是同一个价格位置的两种写法,撮合时可能走 NORMAL,也可能走 MINT / MERGE(见前面第四节)。

如果这两种写法收的费不一样,聪明的用户就会**永远选便宜的那种写法下单**,等于绕过收费。所以规则是:**同一个价格位置的两种写法,必须交同样价值的费**。这就是"对称费"(见仓库内 `lib/ctf-exchange/docs/Overview.md` 的 Fees 一节)。

**第二步:把"两种写法各收多少"用 `r`、`g`、`p`、`t` 写出来**

规则先定:**费用收在你"收到的那种资产"上**(收到什么就扣什么)。

- **卖 `A`,价格 `p`**:你收到的是 USDC。费用直接按价值型费用收:
  `费用 = r × g(p) × t`,单位是 USDC。
- **买 `A'`,价格 `1−p`**:你收到的是 `A'` 代币。费用以**代币**计,设为 `x` 份代币。这 `x` 份代币值多少钱?每份值 `1−p`,所以价值是 `x × (1−p)`。要让它等于"价值型费用"`r × g(1−p) × t`(注意这一边的价格是 `1−p`,所以 g 里放的是 `1−p`),就得
  `x × (1−p) = r × g(1−p) × t`,
  即 `x = r × g(1−p) × t ÷ (1−p)`(单位:代币份数)。

**第三步:让两边价值相等,得到条件**

两边价值相等,就是 `r × g(p) × t = r × g(1−p) × t`,约掉相同的 `r` 和 `t`,得到:

**`g(p) = g(1−p)`**

也就是:这个函数必须"关于 0.5 左右对称"。

**第四步:找一个最简单的 g**

- 试 `g(p) = p`?不行。`g(0.99) = 0.99`,但 `g(0.01) = 0.01`,两边不相等。带数字看:`r = 2%`、`t = 100`,卖 A @0.99 收 `0.02 × 0.99 × 100 = 1.98` USDC;而对称的另一写法只收 `0.02 × 0.01 × 100 = 0.02` USDC,差了 99 倍,一定有人去钻这个空子。
- 试 `g(p) = min(p, 1−p)`(取 `p` 和 `1−p` 中较小的那个)。这样 `g(0.99) = min(0.99, 0.01) = 0.01`,`g(0.01) = min(0.01, 0.99) = 0.01`,**相等**。对任意 `p` 都有 `min(p, 1−p) = min(1−p, p)`,所以条件永远满足。

而且它的形状很合理:`p` 接近 0 或 1 时,赢面几乎已经确定,`g` 接近 0,收费很低;`p = 0.5`(最不确定)时 `g = 0.5`,收费最高。

**带数字验证**(`r = 2%`,`t = 100`):

| 价格 `p` | 卖 `A` @p:收 USDC,费用 = `r·min(p,1−p)·t` | 买 `A'` @(1−p):收代币,费用 = `r·min(p,1−p)·t ÷ (1−p)` | 代币费折回价值 |
|---|---|---|---|
| 0.5 | 0.02 × 0.5 × 100 = **1.00 USDC** | 0.02 × 0.5 × 100 ÷ 0.5 = 2 份 | 2 × 0.5 = **1.00 USDC** |
| 0.7 | 0.02 × 0.3 × 100 = **0.60 USDC** | 0.02 × 0.3 × 100 ÷ 0.3 = 2 份 | 2 × 0.3 = **0.60 USDC** |
| 0.99 | 0.02 × 0.01 × 100 = **0.02 USDC** | 0.02 × 0.01 × 100 ÷ 0.01 = 2 份 | 2 × 0.01 = **0.02 USDC** |

每一行两边的价值都相等,对称成立。(表里每一行都已加进 `Exchange.t.sol` 的 `test_fee_symmetryTable`,用真实合约算过:卖 A 的 USDC 费用与上表一致,买 A' 的代币费都是 2 份。)

**第五步:对上源码**

`CalculatorHelper.sol:37-45` 里 BUY 与 SELL 两个分支,正好就是第二步的两个公式:SELL 分支收抵押品,公式是 `费率 × min(价格, 1−价格) × 份数`;BUY 分支收代币,多了一个 `÷ 价格`,正是"代币计价 vs 抵押品计价"的换算。代码里的 `feeRateBps` 是 `r` 用基点(万分之一)表示的写法:`r = 2%` 即 `feeRateBps = 200`。

> 顺带一提:`min(p, 1−p)` 只是满足 `g(p) = g(1−p)` 的**其中一种**选择。Opinion 的 FeeManager 选的是另一种对称函数 `p × (1−p)`(见 [07 章](07-fee-module.md) 的 Opinion 折叠块),同样满足对称,只是两端更平滑地降到 0。

</details>

<details>
<summary>合约怎么拼起来、matchOrders 主干、部分成交、注册/暂停/权限/重入、角色与信任边界(含 `文件:行号`)</summary>

#### 3.1 合约怎么拼起来

`CTFExchange.sol:22-34` 是一堆 mixin 的多重继承:`Auth`(角色)、`Assets`(抵押品与 CTF 地址)、`Fees`、`Pausable`、`AssetOperations`(转账与 split/merge)、`Hashing("Polymarket CTF Exchange","1")`(第 29 行)、`NonceManager`、`Registry`、`Signatures`、`Trading`(撮合核心)。`BaseExchange.sol:7` 继承 `ERC1155Holder`(能接收 ERC1155)和自带的 `ReentrancyGuard`。

三个入口都是 `nonReentrant onlyOperator notPaused`:`fillOrder`(`CTFExchange.sol:61`)、`fillOrders`(`:68`)、`matchOrders`(`:82-89`)。`fillOrder` 是**运营商自己当对手方**(用自己的资产成交,`Trading.sol:89-109`);`matchOrders` 才是用户对用户。

#### 3.2 Order 结构逐字段(`OrderStructs.sol:8-37`)

| 字段 | 含义与源码要点 |
|---|---|
| `salt` | 纯熵:让参数相同的两张订单 hash 不同;无链上校验,只入哈希 |
| `maker` | **资金来源**:转账的 from/to 都是它(`Trading.sol:100,103,144`)。Proxy/Safe 用户这里是钱包地址 |
| `signer` | 签名者。EOA 时必须等于 maker;钱包类型时是钱包背后的 EOA(第 5 章) |
| `taker` | 0 表示公开单;非 0 则只有该地址能作为 operator 调用,否则 `NotTaker`(`Trading.sol:335-337`)。注意比较的是 `msg.sender`(operator) |
| `tokenId` | 买/卖的 ERC1155 代币 id。BUY 时它是 takerAsset,SELL 时是 makerAsset(`Trading.sol:281-284`) |
| `makerAmount` | 最多付出量,**单位是 makerAsset 的最小单位**(抵押品 6 位小数;CTF 份额与抵押品同精度,见 `docs/mixins/Trading.md` 开头) |
| `takerAmount` | 最少收到量,单位是 takerAsset。`takerAmount == 0` 的"市价式"订单被允许(`CalculatorHelper.sol:64`,测试 `MatchOrders.t.sol:647`) |
| `expiration` | 0 = 永不过期;`>0` 且 `< block.timestamp` 则 `OrderExpired`(`Trading.sol:67`);恰等于当前时间戳仍有效 |
| `nonce` | 必须**恰好等于** `nonces[maker]`(`NonceManager.sol:17-19`,`Trading.sol:82`),不是"≥" |
| `feeRateBps` | 签名内的费率上限基点,`> 1000`(10%)即 `FeeTooHigh`(`Fees.sol:8`,`Trading.sol:73`) |
| `side` | BUY=0,SELL=1(`OrderStructs.sol:50-55`) |
| `signatureType` | 0 EOA,1 POLY_PROXY,2 POLY_GNOSIS_SAFE,**3 POLY_1271**(`:39-48`),详见 [下一章](05-signatures-safe.md) |
| `signature` | **不入哈希**(`ORDER_TYPEHASH` 只有前 12 个字段,`:4-6`) |

> 版本提示:`POLY_1271 = 3` 只在 `ed5c770` 里有;`2745c30`(neg-risk 钉的版本)的 `SignatureType` 只有前三种、`Signatures.sol` 里没有 1271 校验(lab-report §7 第 1 条,已 diff)。

#### 3.3 EIP-712 域与 order hash

- 域:`EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)`,name = `Polymarket CTF Exchange`,version = `1`(`CTFExchange.sol:29`,基类是 OZ `draft-EIP712`,`Hashing.sol:4,13`)。
- `hashOrder` = `_hashTypedDataV4(keccak256(abi.encode(ORDER_TYPEHASH, salt, maker, ..., side, signatureType)))`(`Hashing.sol:19-39`);`side`、`signatureType` 是枚举,按 `uint8` 编码成 32 字节。
- 子模块 `lib/openzeppelin-contracts` 在本地**未检出**,所以"OZ 4.x 的 `_domainSeparatorV4` 在 chainId 变化时会重算"这一点据 OZ 公开行为,**未能本地核实**。

脚本(§4.1)的验证链:先用 EIP-712 规范里的 Ether Mail 官方向量证明实现无误 → 用仓库 broadcast 里的真实部署参数(chainId 137、Exchange 地址 `0x4bFb…982E`)算出 domain separator → 构造示例订单算 struct hash 与 order hash → 签名并 `ecrecover` 回签名者。额外交叉验证:计算得到的 `ORDER_TYPEHASH` 作为常量**出现在 broadcast 里的部署字节码中**(`broadcast/ExchangeDeployment.s.sol/137/deployExchange-latest.json`),说明类型串逐字对得上。

#### 3.4 `matchOrders` 主干(`Trading.sol:132-173`)

```text
taker 侧:_performOrderChecks → 把 taker 的 making 拉进 Exchange(:140-144)
对每个 maker:_fillMakerOrder(:175-214)
    → _deriveMatchType:买买=MINT,卖卖=MERGE,其余=COMPLEMENTARY(:275-279)
    → _validateTakerAndMaker:isCrossing;COMPLEMENTARY 要 tokenId 相同,否则要互为 complement(:320-333)
    → 校验 maker 订单、算 taking 与 fee、拉 maker 资产进 Exchange
    → _executeMatchCall:MINT → _mint(taking);MERGE → _merge(making)(:293-315)
    → 要求 Exchange 手里收到的 takerAsset ≥ taking,否则 TooLittleTokensReceived(:266)
    → 把 taking-fee 发给 maker,fee 发给 operator(:269-272)
taker 收尾:taking 改为 Exchange 里该资产的全部余额(:149,371-375)——价格改善归 taker
    → 算 taker 费、发 taker 收益、fee 发 operator(:150-160)
    → 把 Exchange 里剩余的 makerAsset 全部退给 taker(:163-164)
```

要点:

- `_performOrderChecks`(`:224-240`)顺序是:`_validateTaker` → `hashOrder` → `_validateOrder`(过期 → 验签 → 费率上限 → token 已注册 → 未成交未取消 → nonce,`:65-83`)→ 算 `taking` → `_updateOrderStatus`。
- MINT 用 `getConditionId(takerAssetId)`、MERGE 用 `getConditionId(makerAssetId)`(`:308,313`);`split`/`merge` 的 partition 写死 `[1,2]`(`AssetOperations.sol:38-55`),所以**只支持二元条件**。
- 构造函数对 CTF 做了无限额授权 `collateral.approve(ctf, max)`(`Assets.sol:15`),`splitPosition` 才能从 Exchange 拉抵押品。
- "Exchange 是中转站":每次 `matchOrders` 结束时 Exchange 对相关资产的余额应回到 0;因为 `refund` 与 `taking` 都取 `balanceOf(this)`(`:149,163`),**别人误转进来的代币会被下一个 taker 扫走**(代码事实,后果为推断)。

**实测补充两条源码实情(lab-report §7 第 2、3 条;`Trading.sol:132-173`、`:175-214`、`:371-375`)**:

- taker 的手续费按**实际成交价**算,不是按签名价。taker 收尾时先 `_updateTakingWithSurplus` 把 `taking` 改成 Exchange 实际收到的数,再 `calculateFee(takerOrder.feeRateBps, …, making, taking, side)`;而 maker 的费用用的是 maker 自己签名的 `makerAmount / takerAmount`(`:200-206`)。带数字:bob 卖 100 份、签的最低价 0.30,实际与 alice 的 0.40 买单成交,费 = 200bps × min(0.4, 0.6) × 100 = 0.8 USDC(若误按签名价 0.30 会得 0.6)。所以 §4.5 的费率表按"挂单价"算,价格改善时 taker 的数字会不同。
- 校验顺序:taker 的代币先被转进 Exchange(`:144`),之后 `_fillMakerOrder` 才逐个校验 maker(`_validateTakerAndMaker`、`_performOrderChecks`)。所以"taker 余额不足"(ERC1155 的 `SafeMath: subtraction overflow`)会先于 maker 的 `MakingGtRemaining` 触发;买一个未登记的 tokenId 去撮合卖 A,先撞 `MismatchedTokenIds`,而不是 `InvalidTokenId`。写"错误清单"或答"会报什么错"时,顺序要按这个来。

> 实测:everything-solidity/prediction-market/test/Exchange.t.sol::test_fee_normal_200bps(alice 买 100 份 @0.40 收 98 份、operator 得 2 份;bob 收 39.2 USDC、operator 得 0.8 USDC)、test_revert_unregisteredToken(`validateOrder` 直接校验才得到 `InvalidTokenId`)、test_revert_mismatchedTokenIds_andInvalidComplement,forge 输出见 [合约实测报告](08-lab-report.md)。

#### 3.5 部分成交与订单状态

`OrderStatus{isFilledOrCancelled, remaining}`(`OrderStructs.sol:66-69`)。`_updateOrderStatus`(`Trading.sol:347-369`):

- `remaining == 0` 表示"还没成交过",此时取 `order.makerAmount` 作为起点(`:356`)——所以**未成交订单的 `getOrderStatus` 返回 (false, 0),`remaining=0` 不等于没额度**。
- `making > remaining` → `MakingGtRemaining`(`:359`);减完为 0 则置 `isFilledOrCancelled`(`:365`)。
- `fillAmount` 永远以**该订单的 makerAmount 单位**计(BUY 单是抵押品,SELL 单是份额)。

取消:`cancelOrder` 只允许 `order.maker == msg.sender`(`:55`),置位 `isFilledOrCancelled`(`:61`);已成交/已取消再取消会 revert(`:59`)。`incrementNonce()`(`NonceManager.sol:9-15`)让该地址**所有旧 nonce 的订单**同时失效。两者**都不带 `notPaused`**,所以暂停交易后用户仍能取消。

> 钱包用户的坑:`cancelOrder`/`incrementNonce` 的 `msg.sender` 必须是 maker,即**钱包地址**;Safe/Proxy 用户得通过钱包执行这笔交易,不能用背后的 EOA 直接调。
> 另一个坑:**后端里"撤单成功"只是后端承诺**。只要链上订单仍有效且未过期,持有签名的运营商技术上仍能成交它;真要硬取消,得链上取消、nonce 自增或等过期。

#### 3.6 资产注册、暂停、权限、重入

- Registry:`registerToken(token, complement, conditionId)` 仅 admin(`CTFExchange.sol:111`);`_registerToken` 拒绝相等、为 0、已注册(`Registry.sol:41-43`),双向写入(`:45-47`)。`validateTokenId` 用 `complement==0` 判未注册(`:37-39`)。**合约不会去 CTF 核对 tokenId 与 conditionId 是否真对应**——注册靠 admin 正确,属于运维风险。
- Pause:`paused` 只拦三个入口(`Pausable.sol:6-23`)。
- Auth:`admins`/`operators` 两张映射(`Auth.sol:10-13`);构造者自动获得两个角色(`:25-28`);admin 可增删两类角色(`:41-68`);部署脚本先授权给目标 admin 再让部署者 `renounce`(`ExchangeDeployment.s.sol:26-31`)。注意:本仓里 Exchange 用的是 `Auth.sol`;`src/common/auth/Authorized.sol` 在 `src/exchange` 中**没有被继承**(grep 可证)。
- 重入:`ReentrancyGuard.sol:7-18`(Solmate 魔改,`require(locked != 2, "REENTRANCY")`)。为什么需要:转 ERC1155 会触发接收方回调(`TransferHelper.sol:35`),而撮合中途 Exchange 持有用户资金。`cancelOrder` 只写状态,没有加锁。

#### 3.7 角色与信任边界

| 角色 | 能做 | 不能做(代码依据) |
|---|---|---|
| 用户 | 签单;链上取消、`incrementNonce` | 无 |
| Operator | 选择撮合哪些单、顺序、成交量(≤ `remaining`);`fillOrder` 自己当对手方;把费收进自己地址 | 改价(`taking` 由签名价算出,`:236`);超量(`MakingGtRemaining`,测试 `CTFExchange.t.sol:441`);撮合不交叉的单(`NotCrossing`);收超过签名的费率;伪造签名;替用户取消 |
| Operator 的灰区 | 审查、延迟、选择性撮合;看见全部订单流;`taking` 向下取整使用户每笔最多少拿 1 个最小单位 | —— 这些靠合约挡不住,是"信任运营商"的部分 |
| Admin | 暂停/恢复;`registerToken`;增删 admin/operator;`setProxyFactory`/`setSafeFactory`(`CTFExchange.sol:97,103`) | 没有直接动用户资金的入口;但可把自己设为 operator,而 operator 仍受签名约束 |

> Admin 的 `setProxyFactory`/`setSafeFactory` 值得单独讲:工厂地址决定"钱包地址如何推导"(`Signatures.sol:101,117`)。改错或被劫持,现有 Proxy/Safe 用户的订单会全部验签失败(可用性事故);但它**不能**让攻击者冒充某个现成钱包——那需要对 160 位 CREATE2 地址找原像,不可行(推断,见第 5 章)。治理形态(是否多签、时间锁)源码里看不出,**未能核实**。

用户还需要事先授权:`USDC.approve(exchange)` 与 `CTF.setApprovalForAll(exchange)`——都由 maker(钱包)发起。


</details>

<details>
<summary>四节数字例子的逐步调用走读与实测对照(价格换算、交叉判定、matchOrders 参数、手续费表)</summary>

约定:为读数方便,下面的份额与 USDC 都写成"整数个"(源码里是 ×1e6)。费用算例才显式用 ×1e6,因为整数除法会把 0.5 个最小单位截成 0。

#### 4.1 价格换算(脚本输出节选)

| 订单 | price | 说明 |
|---|---|---|
| BUY:付 50 USDC 要 100 份 | 0.5 | 50e18 ÷ 100 |
| SELL:给 100 份要 45 USDC | 0.45 | 45e18 ÷ 100 |
| BUY:付 1 要 3 | 0.333333333333333333 | 整数截断 |

成交量取整:订单 100:50,`making=33` → `taking=33×50÷100=16`(精确 16.5,向下取整)。交叉判定(`CalculatorHelper.sol:69-84`):

| 情形 | 条件 | 例 | 结果 |
|---|---|---|---|
| 一买一卖 | 买价 ≥ 卖价 | BUY 0.60 vs SELL 0.55 / 0.65 | 交叉 / 不交叉 |
| 买买(MINT) | 两个买价之和 ≥ 1 | 0.60 + 0.40 / 0.60 + 0.35 | 交叉 / 不交叉 |
| 卖卖(MERGE) | 两个卖价之和 ≤ 1 | 0.45 + 0.50 / 0.45 + 0.60 | 交叉 / 不交叉 |

> 实测:everything-solidity/prediction-market/test/Exchange.t.sol::test_revert_notCrossing_normal、test_revert_notCrossing_mint、test_revert_notCrossing_merge(BUY 0.60 vs SELL 0.65、MINT 0.60 + 0.35、MERGE 0.45 + 0.60 都报 `NotCrossing`),forge 输出见 [合约实测报告](08-lab-report.md)。

#### 4.2 NORMAL:买单 vs 卖单直接对换

订单(取自 `docs/Overview.md` 场景 1):A 买 100 份 @0.5(`makerAmount=50, takerAmount=100`);B 卖 50 份 @0.5(`makerAmount=50, takerAmount=25`)。

调用:`matchOrders(takerOrder=B卖, makerOrders=[A买], takerFillAmount=50, makerFillAmounts=[25])`。

1. B 的 50 份拉进 Exchange(taker 先入场,`:144`)。
2. A 的订单:`making=25` USDC,`taking=25×100÷50=50` 份;25 USDC 拉进 Exchange,50 份发给 A。
3. B 收尾:`taking` 取 Exchange 里的 USDC 余额 = 25,发给 B。
4. 结果:A 得 50 份、付 25 USDC;B 得 25 USDC;A 的订单 `remaining=25`(未吃完,仍挂着)。

价格改善:若 B 的签名价只要 0.4(`takerAmount=20`),结果不变——B 仍拿到 25,**多出的 5 USDC 归 taker**(脚本里的"NORMAL 价格改善")。退款版本(对应上游测试 `MatchOrders.t.sol:292-316`):taker 愿付 50 买 100 份,maker 卖 100 份只要 40,则 maker 收 40,**10 USDC 退回 taker**。规律:BUY taker 的价格改善表现为退款,SELL taker 的价格改善表现为多收款。

> 实测:everything-solidity/prediction-market/test/Exchange.t.sol::test_normal_buyVsSell(换了一组数:alice 挂买单 0.40 买 100 份、付 40 USDC,bob 主动卖 100 份、最低 0.30;按挂单价 0.40 成交,bob 多得 10 USDC 价格改善,抵押品守恒、交易所事后不持有任何资产),forge 输出见 [合约实测报告](08-lab-report.md)。
> 实测:everything-solidity/prediction-market/test/Exchange.t.sol::test_revert_tooLittleTokensReceived(反例:第一个参数写成买单,taker 要 100 A、maker 只给 25 A,抛 `TooLittleTokensReceived`;正确写法 `matchOrders(卖单, [买单], …)` 成交),forge 输出见 [合约实测报告](08-lab-report.md)。

#### 4.3 MINT:两个买单,互补代币,抵押品 split

A 买 100 份 YES(A) @0.5(`50→100`);B 买 50 份 NO(A') @0.5(`25→50`)。0.5+0.5=1,交叉。调用:`matchOrders(takerOrder=B买A', [A买A], 25, [25])`。

1. B 的 25 USDC 拉进 Exchange。
2. A 的订单:`making=25`,`taking=25×100÷50=50` 份 A;A 的 25 USDC 拉进 Exchange,现有 50 USDC。
3. `_mint(conditionId, 50)`:`splitPosition` 用 50 USDC 铸出 50 个 A 和 50 个 A'。
4. 50 份 A 发给 A;B 收尾取 Exchange 里 A' 的余额 50 发给 B。
5. 结果:A 得 50 份 YES、付 25 USDC;B 得 50 份 NO、付 25 USDC;抵押品 50 USDC 现在锁在 CTF 里支撑这 50 对代币。

价格改善版:B 愿付 0.65(65→100),A 付 0.40(40→100)。合计 105 USDC,但只需 100 去 split,**多的 5 USDC 退给 taker B**(`:163-164`);A 得 100 份 A,B 得 100 份 A'。

> 实测:everything-solidity/prediction-market/test/Exchange.t.sol::test_mint(alice 买 100 A @0.60、bob 买 100 A' @0.40,100 USDC 锁进 CTF)与 test_mint_priceImprovementRefund(bob 愿付 0.65,退回 5.000000 USDC),forge 输出见 [合约实测报告](08-lab-report.md)。

#### 4.4 MERGE:两个卖单,互补代币,merge 回抵押品

A 卖 50 份 YES 要 25 USDC(0.5);B 卖 100 份 NO 要 50 USDC(0.5)。0.5+0.5 ≤ 1 交叉。调用:`matchOrders(takerOrder=A卖, [B卖A'], 50, [50])`。

1. A 的 50 份 A 拉进 Exchange。
2. B 的订单:`making=50` 份 A',`taking=50×50÷100=25` USDC;50 份 A' 拉进 Exchange。
3. `_merge(conditionId, 50)`:50 A + 50 A' → 50 USDC。
4. B 得 25 USDC;A 收尾取 Exchange 余额 25 USDC。
5. 结果:A、B 各得 25 USDC;B 的订单 `remaining=50` 份 A'(没吃完,可继续挂)。

> 实测:everything-solidity/prediction-market/test/Exchange.t.sol::test_merge(换数:alice 卖 100 A @0.40、bob 卖 100 A' 最低 @0.50,merge 出 100 USDC,alice 得 40、bob 得 60——bob 要价 50、多得 10),forge 输出见 [合约实测报告](08-lab-report.md)。

#### 4.5 部分成交与手续费

部分成交:A 买单 (50→100),卖单分别吃 25 USDC、15 USDC,`remaining` 依次为 25、10;第三次想吃 20 > 10,抛 `MakingGtRemaining`。

手续费 `feeRateBps=200`(r=2%),100 份:

| 情形 | 公式 | 费 | 折合价值 |
|---|---|---|---|
| 买 100 A @0.50 | r·min·t/p | 2 个 A | $1.00 |
| 卖 100 A' @0.50 | r·min·t | 1 USDC | $1.00 |
| 买 100 A @0.10 | 同上 | 2 个 A | $0.20 |
| 卖 100 A @0.90 | 同上 | 0.2 USDC | $0.20 |
| 买 100 A @0.90 | 同上 | 0.222222 个 A | $0.20 |
| 卖 100 A' @0.10 | 同上 | 0.2 USDC | $0.20 |

对称性成立:"卖 A @0.90"与"卖 A' @0.10"、"买 A @0.90"同为 $0.20。注意:上表用的是挂单价;taker 一侧实际按成交价算(见 §3.4 的实测补充)。完整成交例(两侧都签 200bps、50 份 @0.5,×1e6 精度):maker(买,收份额)付 1 个 A,taker(卖,收 USDC)付 0.5 USDC,**两笔费折合价值相同**(1 个 A ≈ 0.5 USDC),都转给 operator。

> 实测:everything-solidity/prediction-market/test/Exchange.t.sol::test_fee_symmetryTable(200bps、100 份:买 A @0.50 费 2 份;卖 A' @0.50 费 1 USDC;买 A @0.10 费 2 份;卖 A @0.90 费 0.2 USDC;买 A @0.90 费 0.222222 份;卖 A' @0.10 费 0.2 USDC)与 test_fee_normal_200bps(两侧都签 200bps、成交价 0.40:买方费 2 份折合 0.8 USDC,卖方费 0.8 USDC,两侧同价值),forge 输出见 [合约实测报告](08-lab-report.md)。
> 实测:everything-solidity/prediction-market/test/Exchange.t.sol::test_partialFills_remaining 与 test_revert_takerOverfill(remaining 25 → 10,第 3 笔想吃 20 > 10 抛 `MakingGtRemaining`;吃完后 `isFilledOrCancelled=true`),forge 输出见 [合约实测报告](08-lab-report.md)。
> 实测:everything-solidity/prediction-market/test/Exchange.t.sol::test_cancelOrder、test_nonce_incrementInvalidatesOldOrders、test_expiration、test_revert_feeTooHigh(`OrderFilledOrCancelled` / `InvalidNonce` / `OrderExpired` / `FeeTooHigh`;非 maker 取消 `NotOwner`),forge 输出见 [合约实测报告](08-lab-report.md)。


</details>

<details>
<summary>验算脚本与输出(evmlite / EIP-712 / calc_match)</summary>

### 4.6 脚本与输出

<details>
<summary>evmlite.py(keccak / ABI / secp256k1 最小实现,供各脚本导入)</summary>

```python
# evmlite.py — 最小 EVM 工具箱:keccak / ABI 编码 / secp256k1 签名与恢复(教学用,非生产)
import hmac, hashlib
from Crypto.Hash import keccak
def k256(b: bytes) -> bytes: return keccak.new(digest_bits=256, data=b).digest()
def w(x: int) -> bytes: return x.to_bytes(32, "big")            # uint256 / enum / bool
def a(addr: str) -> bytes: return bytes(12) + bytes.fromhex(addr[2:])  # address 左补零到 32 字节
def hx(b: bytes) -> str: return "0x" + b.hex()
P = 2**256 - 2**32 - 977
N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141
G = (0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798,
     0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8)
def _add(p, q):
    if p is None: return q
    if q is None: return p
    if p[0] == q[0] and (p[1] + q[1]) % P == 0: return None
    m = (3 * p[0] ** 2) * pow(2 * p[1], -1, P) if p == q else (q[1] - p[1]) * pow(q[0] - p[0], -1, P)
    m %= P; x = (m * m - p[0] - q[0]) % P
    return (x, (m * (p[0] - x) - p[1]) % P)
def _mul(k, p):
    r = None
    while k:
        if k & 1: r = _add(r, p)
        p = _add(p, p); k >>= 1
    return r
def addr_of(priv: int) -> str:
    x, y = _mul(priv, G); return "0x" + k256(w(x) + w(y))[12:].hex()
def sign(priv: int, h: bytes):                       # 确定性 k(非 RFC6979,仅为可复现);返回 (r,s,v),已规范为低 s
    k = int.from_bytes(hmac.new(w(priv), h, hashlib.sha256).digest(), "big") % N
    x, y = _mul(k, G); r = x % N; v = 27 + (y & 1)
    s = pow(k, -1, N) * (int.from_bytes(h, "big") + r * priv) % N
    if s > N // 2: s, v = N - s, 55 - v
    return r, s, v
def recover(h: bytes, r: int, s: int, v: int) -> str:   # 即 ecrecover
    x = r; y2 = (pow(x, 3, P) + 7) % P; y = pow(y2, (P + 1) // 4, P)
    if (y & 1) != (v - 27): y = P - y
    ri = pow(r, -1, N); z = int.from_bytes(h, "big")
    pub = _add(_mul(s * ri % N, (x, y)), _mul((-z * ri) % N, G))
    return "0x" + k256(w(pub[0]) + w(pub[1]))[12:].hex()
def demo_key(label: str) -> int: return int.from_bytes(k256(label.encode()), "big") % N   # 演示私钥:由标签哈希派生,仅供复现脚本,无任何资金
```

</details>

<details>
<summary>eip712_order.py 与输出(domain separator、order hash、签名-验签)</summary>

```python
# eip712_order.py — 构造示例订单,算 domain separator / struct hash / order hash,并签名-验签
from evmlite import *
def domain_sep(name, ver, chain_id, verifying):
    t = k256(b"EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)")
    return k256(t + k256(name.encode()) + k256(ver.encode()) + w(chain_id) + a(verifying))
def digest(ds, struct_hash): return k256(b"\x19\x01" + ds + struct_hash)

# 0) 先用 EIP-712 规范里的 Ether Mail 官方向量自检实现没写错
ds0 = domain_sep("Ether Mail", "1", 1, "0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC")
print("自检 Mail domainSeparator =", hx(ds0), "(规范值 0xf2cee375...090f)")
mail_t = k256(b"Mail(Person from,Person to,string contents)Person(string name,address wallet)")
person_t = k256(b"Person(string name,address wallet)")
frm = k256(person_t + k256(b"Cow") + a("0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826"))
to = k256(person_t + k256(b"Bob") + a("0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB"))
dg0 = digest(ds0, k256(mail_t + frm + to + k256(b"Hello, Bob!")))
print("自检 Mail digest          =", hx(dg0), "(规范值 0xbe609aee...7bd2)")
print("自检 规范签名恢复地址     =", recover(dg0, 0x4355c47d63924e8a72e509b65029052eb6c299d53a04e167c5775fd466751c9d,
      0x07299936d304c153f6443dfa05f40ff007d72911b6f72307f996231605b91562, 28), "(应为 Cow 0xCD2a...D826)")

# 1) Polymarket CTF Exchange 的域:name/version 取自 CTFExchange.sol:29;chainId/地址取自 broadcast/.../137/deployExchange-latest.json
EXCHANGE = "0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E"
DS = domain_sep("Polymarket CTF Exchange", "1", 137, EXCHANGE)
print("\nPolygon 主网 Exchange domainSeparator =", hx(DS))

# 2) 订单类型串取自 OrderStructs.sol:4-6(signature 不入哈希)
ORDER_T = ("Order(uint256 salt,address maker,address signer,address taker,uint256 tokenId,uint256 makerAmount,"
           "uint256 takerAmount,uint256 expiration,uint256 nonce,uint256 feeRateBps,uint8 side,uint8 signatureType)")
ORDER_TYPEHASH = k256(ORDER_T.encode()); print("ORDER_TYPEHASH =", hx(ORDER_TYPEHASH))
PK = demo_key("demo-alice"); me = addr_of(PK)        # 演示私钥(标签派生,见 evmlite.demo_key)
TOKEN_YES = int.from_bytes(k256(b"demo-YES-token"), "big")   # 演示用 tokenId(真实的是 CTF positionId)
o = dict(salt=1234567890, maker=me, signer=me, taker="0x" + "00" * 20, tokenId=TOKEN_YES,
         makerAmount=50_000_000, takerAmount=100_000_000, expiration=0, nonce=0, feeRateBps=0, side=0, signatureType=0)
sh = k256(ORDER_TYPEHASH + w(o["salt"]) + a(o["maker"]) + a(o["signer"]) + a(o["taker"]) + w(o["tokenId"]) +
          w(o["makerAmount"]) + w(o["takerAmount"]) + w(o["expiration"]) + w(o["nonce"]) + w(o["feeRateBps"]) +
          w(o["side"]) + w(o["signatureType"]))
oh = digest(DS, sh)
print("maker=signer =", me); print("structHash   =", hx(sh)); print("orderHash    =", hx(oh))
r, s, v = sign(PK, oh); print(f"签名 r={hex(r)}\n     s={hex(s)} v={v}")
print("ecrecover   =", recover(oh, r, s, v), "== signer ?", recover(oh, r, s, v) == me)
print("换一条链(chainId=56)同一订单 hash:", hx(digest(domain_sep("Polymarket CTF Exchange", "1", 56, EXCHANGE), sh)))
```

输出:

```text
自检 Mail domainSeparator = 0xf2cee375fa42b42143804025fc449deafd50cc031ca257e0b194a650a912090f (规范值 0xf2cee375...090f)
自检 Mail digest          = 0xbe609aee343fb3c4b28e1df9e632fca64fcfaede20f02e86244efddf30957bd2 (规范值 0xbe609aee...7bd2)
自检 规范签名恢复地址     = 0xcd2a3d9f938e13cd947ec05abc7fe734df8dd826 (应为 Cow 0xCD2a...D826)

Polygon 主网 Exchange domainSeparator = 0x1a573e3617c78403b5b4b892827992f027b03d4eaf570048b8ee8cdd84d151be
ORDER_TYPEHASH = 0xa852566c4e14d00869b6db0220888a9090a13eccdaea03713ff0a3d27bf9767c
maker=signer = 0x8a4d826711d578fbdfd9b00694a6195ac8f8a480
structHash   = 0xc844b8feb10e48f390cf98fcc96b0d111d41d28730fa9274156cdaed40489ce2
orderHash    = 0x0761aab88399e738e06bf2423f9db0bee2362e97f6ba518a90bce172dbc47272
签名 r=0xe975a5e48fb369ea7d5c2279ea248cf8195ad0dcd4b860bbb8638a9035461a76
     s=0x21077d547c95384c4e0a252fc7963afaa0397d047b8daef2d35a3784cea9598f v=28
ecrecover   = 0x8a4d826711d578fbdfd9b00694a6195ac8f8a480 == signer ? True
换一条链(chainId=56)同一订单 hash: 0x83120ede830cacca0cf26eaa5e6c8945952372747c29e3c1e4c3c8853d2376a4
```

</details>

> 实测:everything-solidity/prediction-market/test/Exchange.t.sol::test_eip712_matchesManualPython 与 test_eip712_realContract(chainId 137 的 domainSeparator `0x1a573e36…51be` 与 ORDER_TYPEHASH `0xa852566c…767c` 与上面脚本输出逐字一致)。**注意口径差异**:forge 测试里的示例订单字段与本章脚本相同,但 maker=signer 取的是 `vm.addr(0xB0B)` = `0x0376…473c`,而本章脚本用的是 `demo_key("demo-alice")` = `0x8a4d…a480`;maker 不同,所以实测的 structHash `0xffca6035…c92a`、orderHash `0x1b7bba06…27e5`、chainId 56 的 orderHash `0xd15398cc…4d32` 与上面输出的 `0xc844b8fe…` / `0x0761aab8…` / `0x83120ede…` 是**两组不同的值**(用 `cast keccak` 复算,maker 换成 `0x8a4d…a480` 得到的正是本章的 `0x0761aab8…`,换成 `0x0376…473c` 得到的正是 `0x1b7bba06…`,两边各自自洽)。lab-report 里把 `0x1b7bba06…` 称作"文中 Python"的值,指的是另一次用 0xB0B 私钥跑的 Python,而不是本章 `<details>` 里的输出。签名字节 (r,s,v) 同理不同,且即使同一个 hash,Foundry 的 `vm.sign` 与 Python 选的随机数 k 也不同;两组签名都能 `ecrecover` 还原出各自的 maker,不算不一致。forge 输出见 [合约实测报告](08-lab-report.md)。

<details>
<summary>calc_match.py 与输出(价格、交叉、三种撮合、部分成交、费用)</summary>

```python
# calc_match.py — 逐行移植 CalculatorHelper.sol + Trading.sol 的整数算术,用来验算"撮合三种模式"的数字
from collections import defaultdict
ONE, BPS = 10**18, 10_000
BUY, SELL = 0, 1
def price(mk, tk, side):                       # CalculatorHelper.sol:58-61
    return (mk * ONE // tk if tk else 0) if side == BUY else (tk * ONE // mk if mk else 0)
def fee(bps, tokens, mk, tk, side):            # CalculatorHelper.sol:27-48
    if bps == 0: return 0
    p = price(mk, tk, side)
    if not (0 < p <= ONE): return 0
    m = min(p, ONE - p)
    return bps * m * tokens // (p * BPS) if side == BUY else bps * m * tokens // (BPS * ONE)
def crossing(a, b):                            # CalculatorHelper.sol:63-84
    if a["tk"] == 0 or b["tk"] == 0: return True
    pa, pb = price(a["mk"], a["tk"], a["side"]), price(b["mk"], b["tk"], b["side"])
    if a["side"] == BUY: return pa + pb >= ONE if b["side"] == BUY else pa >= pb
    return pb >= pa if b["side"] == BUY else pa + pb <= ONE

class Ex:                                      # 只保留算账逻辑;签名/过期/nonce 校验在此省略
    COMP = {"A": "B", "B": "A"}                # registry:A=YES, B=NO(A')
    def __init__(s): s.bal = defaultdict(int); s.status = {}; s.log = []
    def mv(s, f, t, tok, v): assert s.bal[(f, tok)] >= v, f"{f} 的 {tok} 不足"; s.bal[(f, tok)] -= v; s.bal[(t, tok)] += v
    def split(s, n): s.bal[("EX", "C")] -= n; s.bal[("EX", "A")] += n; s.bal[("EX", "B")] += n   # CTF.splitPosition
    def merge(s, n): s.bal[("EX", "A")] -= n; s.bal[("EX", "B")] -= n; s.bal[("EX", "C")] += n   # CTF.mergePositions
    def assets(s, o): return ("C", o["tok"]) if o["side"] == BUY else (o["tok"], "C")      # _deriveAssetIds
    def checks(s, o, making):                  # _performOrderChecks + _updateOrderStatus(Trading.sol:347-369)
        taking = making * o["tk"] // o["mk"]
        st = s.status.setdefault(o["id"], {"done": False, "rem": 0}); assert not st["done"]
        rem = st["rem"] or o["mk"]; assert making <= rem, "MakingGtRemaining"
        st["rem"] = rem - making; st["done"] = st["rem"] == 0
        return taking
    def match(s, T, Ms, tfill, mfills):        # Trading._matchOrders(Trading.sol:132-173)
        making = tfill; taking = taking0 = s.checks(T, making); ma, ta = s.assets(T)
        s.mv(T["maker"], "EX", ma, making)
        for M, f in zip(Ms, mfills): s.fill_maker(T, M, f)
        taking = s.bal[("EX", ta)]                                  # _updateTakingWithSurplus:价格改善归 taker
        assert taking >= taking0, "TooLittleTokensReceived"
        f = fee(T["bps"], taking if T["side"] == BUY else making, making, taking, T["side"])
        s.mv("EX", T["maker"], ta, taking - f); s.mv("EX", "OP", ta, f)
        refund = s.bal[("EX", ma)]
        if refund: s.mv("EX", T["maker"], ma, refund)
        s.log.append(f"taker 收到 {taking - f} {ta}(费 {f};按其签名价最低应得 {taking0},多得 {taking - taking0} 即价格改善),退回 {refund} {ma}")
    def fill_maker(s, T, M, fill):             # Trading._fillMakerOrder + _fillFacingExchange
        mt = "MINT" if T["side"] == M["side"] == BUY else "MERGE" if T["side"] == M["side"] == SELL else "NORMAL"
        assert crossing(T, M), "NotCrossing"
        assert (T["tok"] == M["tok"]) if mt == "NORMAL" else (s.COMP[T["tok"]] == M["tok"])
        taking = s.checks(M, fill); ma, ta = s.assets(M)
        f = fee(M["bps"], taking if M["side"] == BUY else fill, M["mk"], M["tk"], M["side"])
        s.mv(M["maker"], "EX", ma, fill)
        if mt == "MINT": s.split(taking)
        if mt == "MERGE": s.merge(fill)
        assert s.bal[("EX", ta)] >= taking, "TooLittleTokensReceived"
        s.mv("EX", M["maker"], ta, taking - f); s.mv("EX", "OP", ta, f)
        s.log.append(f"[{mt}] maker {M['maker']} 收到 {taking - f} {ta}(费 {f})")
def O(id, maker, side, tok, mk, tk, bps=0): return dict(id=id, maker=maker, side=side, tok=tok, mk=mk, tk=tk, bps=bps)
def run(title, ex, T, Ms, tf, mf):
    ex.match(T, Ms, tf, mf); print(f"\n== {title} =="); [print("  ", l) for l in ex.log]
    print("   余额:", {f"{k[0]}:{k[1]}": v for k, v in sorted(ex.bal.items()) if v}); assert all(v == 0 for k, v in ex.bal.items() if k[0] == "EX")
    print("   状态:", {k: (v["rem"], v["done"]) for k, v in ex.status.items()})
def fund(d): e = Ex(); [e.bal.__setitem__(k, v) for k, v in d.items()]; return e
# 0) 价格换算与 isCrossing(金额按整数 USDC/份额,与 ×1e6 无关)
print("== 价格 / 成交条件 ==")
for nm, side, mk, tk in [("BUY  付 50 USDC 要 100 份", BUY, 50, 100), ("SELL 给 100 份要 45 USDC", SELL, 100, 45),
                         ("BUY  付 1 要 3(整数截断)", BUY, 1, 3)]:
    print(f"  {nm:<22} price = {price(mk, tk, side)}  (= {price(mk, tk, side) / ONE:.6f})")
print("  taking 向下取整: making=33, 订单 100:50 -> taking =", 33 * 50 // 100, "(精确值 16.5)")
Q = lambda side, mk, tk, tok="A": O("q", "x", side, tok, mk, tk)
for nm, a, b in [("BUY A 0.60 vs SELL A 0.55", Q(BUY, 60, 100), Q(SELL, 100, 55)), ("BUY A 0.60 vs SELL A 0.65", Q(BUY, 60, 100), Q(SELL, 100, 65)),
                 ("BUY A 0.60 vs BUY A' 0.40 (MINT)", Q(BUY, 60, 100), Q(BUY, 40, 100, "B")), ("BUY A 0.60 vs BUY A' 0.35 (MINT)", Q(BUY, 60, 100), Q(BUY, 35, 100, "B")),
                 ("SELL A 0.45 vs SELL A' 0.50 (MERGE)", Q(SELL, 100, 45), Q(SELL, 100, 50, "B")), ("SELL A 0.45 vs SELL A' 0.60 (MERGE)", Q(SELL, 100, 45), Q(SELL, 100, 60, "B"))]:
    print(f"  {nm:<36} crossing = {crossing(a, b)}")
# 1) NORMAL(docs/Overview.md 场景1):B 卖 50 A 要 25 C(0.5);A 买 100 A 付 50 C(0.5)。operator 调 matchOrders(B卖, [A买], 50, [25])
bu, se = O("A买", "uA", BUY, "A", 50, 100), O("B卖", "uB", SELL, "A", 50, 25)
run("NORMAL", fund({("uA", "C"): 50, ("uB", "A"): 50}), se, [bu], 50, [25])
# 1b) NORMAL + 价格改善:B 愿意 0.4 卖(50 A 要 ≥20 C),A 出价 0.5 -> 多出的 5 C 归 taker B
run("NORMAL 价格改善", fund({("uA", "C"): 50, ("uB", "A"): 50}), O("B卖", "uB", SELL, "A", 50, 20), [bu], 50, [25])
# 1c) NORMAL 带费率:同一笔,换成真实 6 位小数(×1e6,否则整数除法把 0.5 个最小单位截成 0)。两边都签 feeRateBps=200
u = 10**6   # maker(买,收代币)费从代币扣;taker(卖,收 USDC)费从 USDC 扣;费都进 operator
run("NORMAL 带费率 200bps(×1e6)", fund({("uA", "C"): 50 * u, ("uB", "A"): 50 * u}), O("B卖f", "uB", SELL, "A", 50 * u, 25 * u, 200),
    [O("A买f", "uA", BUY, "A", 50 * u, 100 * u, 200)], 50 * u, [25 * u])
# 2) MINT(场景2):B 买 50 A'(25 C);A 买 100 A(50 C)。matchOrders(B买A', [A买A], 25, [25])
run("MINT", fund({("uA", "C"): 50, ("uB", "C"): 25}), O("B买A'", "uB", BUY, "B", 25, 50), [bu], 25, [25])
# 2b) MINT 价格改善:taker 愿付 0.65(65 C 买 100 A'),maker 付 0.40(40 C 买 100 A)。合计 105 C,只需 100 C 去 split
run("MINT 价格改善", fund({("uA", "C"): 40, ("uB", "C"): 65}), O("B买A'", "uB", BUY, "B", 65, 100),
    [O("A买A", "uA", BUY, "A", 40, 100)], 65, [40])
# 3) MERGE(场景3):A 卖 50 A 要 25 C;B 卖 100 A' 要 50 C。matchOrders(A卖, [B卖], 50, [50])
run("MERGE", fund({("uA", "A"): 50, ("uB", "B"): 50}), O("A卖", "uA", SELL, "A", 50, 25), [O("B卖A'", "uB", SELL, "B", 100, 50)], 50, [50])
# 4) 部分成交:A 买 100 A(50 C),先成交 25 C 再成交 15 C,再超额 -> MakingGtRemaining
e = fund({("uA", "C"): 50, ("uB", "A"): 200}); S = lambda i, n: O(i, "uB", SELL, "A", n, n // 2)
e.match(S("s1", 50), [bu], 50, [25]); print("\n== 部分成交 =="); print("   第1笔后 A买:", e.status["A买"])
e.match(S("s2", 30), [bu], 30, [15]); print("   第2笔后 A买:", e.status["A买"])
try: e.match(S("s3", 20), [bu], 20, [20])
except AssertionError as x: print("   第3笔想成交 20 C > 剩余 10 C ->", x)
# 4b) 反例:把 NORMAL 的调用写成 matchOrders(A买, [B卖], 50, [25]):按源码语义第一个参数才是 taker,逐步推演会怎样?
try: fund({("uA", "C"): 50, ("uB", "A"): 50}).match(bu, [se], 50, [25])
except AssertionError as x: print("\n== 反例 matchOrders(A买,[B卖],50,[25]) ->", x, "(taker 要 100 A,B 只给了 25 A)")
# 4c) 退款(对应上游测试 MatchOrders.t.sol:292-316 testTakerRefund):taker 愿付 50 买 100 份,maker 卖 100 份只要 40
run("NORMAL 退款", fund({("uA", "C"): 50, ("uB", "A"): 100}), bu, [O("B卖", "uB", SELL, "A", 100, 40)], 50, [100])
# 5) 手续费(feeRateBps=200,即 2%):BUY 按收到的代币扣,SELL 按收到的抵押品扣
print("\n== 手续费 baseRate=200bps(金额均以 1e6 为一个整单位显示) ==")
for nm, side, mk, tk, toks in [("买 100 A @0.50", BUY, 50, 100, 100), ("卖 100 A' @0.50", SELL, 100, 50, 100),
        ("买 100 A @0.10", BUY, 10, 100, 100), ("卖 100 A @0.90", SELL, 100, 90, 100),
        ("买 100 A @0.90", BUY, 90, 100, 100), ("卖 100 A' @0.10", SELL, 100, 10, 100)]:
    u = 10**6; f = fee(200, toks * u if side == SELL else toks * u, mk * u, tk * u, side)
    p = price(mk, tk, side) / ONE; val = f / u * (p if side == BUY else 1)
    print(f"  {nm:<16} fee={f/u:<9.6f} {'个代币' if side == BUY else ' USDC '}  折合价值 ${val:.4f}")
```

输出:

```text
== 价格 / 成交条件 ==
  BUY  付 50 USDC 要 100 份 price = 500000000000000000  (= 0.500000)
  SELL 给 100 份要 45 USDC  price = 450000000000000000  (= 0.450000)
  BUY  付 1 要 3(整数截断)     price = 333333333333333333  (= 0.333333)
  taking 向下取整: making=33, 订单 100:50 -> taking = 16 (精确值 16.5)
  BUY A 0.60 vs SELL A 0.55            crossing = True
  BUY A 0.60 vs SELL A 0.65            crossing = False
  BUY A 0.60 vs BUY A' 0.40 (MINT)     crossing = True
  BUY A 0.60 vs BUY A' 0.35 (MINT)     crossing = False
  SELL A 0.45 vs SELL A' 0.50 (MERGE)  crossing = True
  SELL A 0.45 vs SELL A' 0.60 (MERGE)  crossing = False

== NORMAL ==
   [NORMAL] maker uA 收到 50 A(费 0)
   taker 收到 25 C(费 0;按其签名价最低应得 25,多得 0 即价格改善),退回 0 A
   余额: {'uA:A': 50, 'uA:C': 25, 'uB:C': 25}
   状态: {'B卖': (0, True), 'A买': (25, False)}

== NORMAL 价格改善 ==
   [NORMAL] maker uA 收到 50 A(费 0)
   taker 收到 25 C(费 0;按其签名价最低应得 20,多得 5 即价格改善),退回 0 A
   余额: {'uA:A': 50, 'uA:C': 25, 'uB:C': 25}
   状态: {'B卖': (0, True), 'A买': (25, False)}

== NORMAL 带费率 200bps(×1e6) ==
   [NORMAL] maker uA 收到 49000000 A(费 1000000)
   taker 收到 24500000 C(费 500000;按其签名价最低应得 25000000,多得 0 即价格改善),退回 0 A
   余额: {'OP:A': 1000000, 'OP:C': 500000, 'uA:A': 49000000, 'uA:C': 25000000, 'uB:C': 24500000}
   状态: {'B卖f': (0, True), 'A买f': (25000000, False)}

== MINT ==
   [MINT] maker uA 收到 50 A(费 0)
   taker 收到 50 B(费 0;按其签名价最低应得 50,多得 0 即价格改善),退回 0 C
   余额: {'uA:A': 50, 'uA:C': 25, 'uB:B': 50}
   状态: {"B买A'": (0, True), 'A买': (25, False)}

== MINT 价格改善 ==
   [MINT] maker uA 收到 100 A(费 0)
   taker 收到 100 B(费 0;按其签名价最低应得 100,多得 0 即价格改善),退回 5 C
   余额: {'uA:A': 100, 'uB:B': 100, 'uB:C': 5}
   状态: {"B买A'": (0, True), 'A买A': (0, True)}

== MERGE ==
   [MERGE] maker uB 收到 25 C(费 0)
   taker 收到 25 C(费 0;按其签名价最低应得 25,多得 0 即价格改善),退回 0 A
   余额: {'uA:C': 25, 'uB:C': 25}
   状态: {'A卖': (0, True), "B卖A'": (50, False)}

== 部分成交 ==
   第1笔后 A买: {'done': False, 'rem': 25}
   第2笔后 A买: {'done': False, 'rem': 10}
   第3笔想成交 20 C > 剩余 10 C -> MakingGtRemaining

== 反例 matchOrders(A买,[B卖],50,[25]) -> TooLittleTokensReceived (taker 要 100 A,B 只给了 25 A)

== NORMAL 退款 ==
   [NORMAL] maker uB 收到 40 C(费 0)
   taker 收到 100 A(费 0;按其签名价最低应得 100,多得 0 即价格改善),退回 10 C
   余额: {'uA:A': 100, 'uA:C': 10, 'uB:C': 40}
   状态: {'A买': (0, True), 'B卖': (0, True)}

== 手续费 baseRate=200bps(金额均以 1e6 为一个整单位显示) ==
  买 100 A @0.50    fee=2.000000  个代币  折合价值 $1.0000
  卖 100 A' @0.50   fee=1.000000   USDC   折合价值 $1.0000
  买 100 A @0.10    fee=2.000000  个代币  折合价值 $0.2000
  卖 100 A @0.90    fee=0.200000   USDC   折合价值 $0.2000
  买 100 A @0.90    fee=0.222222  个代币  折合价值 $0.2000
  卖 100 A' @0.10   fee=0.200000   USDC   折合价值 $0.2000
```

</details>

</details>

<details>
<summary>引用约定、版本提示与未能核实项</summary>

> 引用约定:`文件:行号` 均指 `prediction-market/lib/ctf-exchange/src/exchange/` 下的文件(仓库 HEAD `ed5c770`,已被官方标记为归档,README 指向 V2,V2 本文档未覆盖)。
> 数字与行为以源码和脚本为准;本章所有数字都由文末 `<details>` 里的脚本验算过,并在真实合约上用 Foundry 复跑了一遍(见各节「实测」行与 [合约实测报告](08-lab-report.md),与 Python 验算无数值不一致)。
> 版本提醒:本章讲的是 `ctf-exchange@ed5c770`(含 `POLY_1271`)。neg-risk 仓库钉的子模块是更老的 `ctf-exchange@2745c30`(只有 EOA / POLY_PROXY / POLY_GNOSIS_SAFE 三种签名类型,无 `POLY_1271`),细节见 [06 章开头的版本差异框](06-neg-risk.md)。

</details>

<details>
<summary>Opinion 的 Exchange:公开资料能确认哪些改动</summary>

> 范围说明:Opinion 的 Exchange 主合约源码,我没有找到可以逐行引用的公开版本,所以这里**不做源码逐行对比**。下面只写三类公开资料能确认的事:链上已验证合约的片段、两家审计机构的公开报告里写明的事实。凡是推断,都标了"推断"。

**先认识这些名字**(本节的表格里反复出现):

| 名字 | 是什么 |
|---|---|
| operator(运营方) | 链下撮合引擎对应的链上账户。只有它能调用 `matchOrders`,把撮合好的订单提交上链结算。 |
| maker / taker | 订单的两方。maker 是先挂在订单簿上等人来吃的一方,taker 是后来主动吃单的一方。 |
| `matchOrders` / `fillOrder` | 前者:operator 把一张 taker 订单和若干 maker 订单撮合并结算。后者:早期版本里"某个人直接对着一张订单成交"的入口,后来被删除。 |
| `makerAmount` / `takerAmount` | 订单里"我最多付出多少"和"我至少要得到多少",两者的比值决定价格。 |
| `nonce` | 一个计数器。订单里签着一个 nonce;用户可以调 `incrementNonce()` 把自己的计数器加 1,这样所有旧 nonce 的订单就同时作废(相当于"一键撤掉全部挂单")。 |
| 回滚(revert) | 交易整体作废,链上状态恢复成没发生过(只花掉 gas)。 |
| 向下取整 | 整数除法会丢掉小数部分,比如 `7 ÷ 2 = 3`。链上没有小数,所以到处都是这种取整。 |
| `SignatureType` | 订单签名的类型:`EOA`(普通钱包私钥直接签)、`PROXY` / `SAFE`(用户的钱包是代理合约或 Gnosis Safe,由其拥有者签)、`1271`(合约钱包自己验签)。详见 [05 章](05-signatures-safe.md)。 |
| `ORDER_TYPEHASH` | EIP-712 签名里,订单"字段清单"的哈希。清单里写了哪些字段,签名就覆盖哪些字段。 |
| diff 审计 | 审计方不审整个项目,只审"和上游版本相比改动了的部分"。 |

**起点是 Polymarket `ctf-exchange` 的哪个版本**

Zellic 2024 年 10 月的报告写明,这是一次 **diff 审计**:把 Opinion 的 `ctf-exchange` 和 Polymarket `ctf-exchange` 的 `2745c30` 提交对照。`2745c30` 就是上文版本提醒里说的"还没有 `POLY_1271` 的那一版"。

所以 Opinion 的 `SignatureType` 只有三种(`EOA`、`OLAB_PROXY`、`OLAB_GNOSIS_SAFE`,见其链上已验证的 `OrderStructs.sol`),缺少 `POLY_1271`,**不是删掉的,而是基线本来就没有**。另外,代理钱包和 Safe 的工厂辅助库换成了自家版本(审计范围清单里的 `OLABProxyLib`、`OLABSafeLib`、`OLABFactoryHelper`)。订单 12 个字段和 `ORDER_TYPEHASH` 与上游一致。

**审计里写明、对应到 Exchange 的改动**

| 来源 | 项 | 内容 | 状态 |
|---|---|---|---|
| ScaleBit 2024-11 | TRA-1(Major) | `fillOrder` 路径下,`makingAmount` 很小时 `takingAmount` 向下取整为 0,maker 付出代币却收不到钱 | 修复方式是**删除 `fillOrder` 入口**,只保留 `matchOrders` |
| ScaleBit 2024-11 | TRA-2(Minor) | 没有检查 `fillAmount > 0`,operator 可能被迫为空成交付 gas | 已修,由链下校验 |
| ScaleBit 2024-11 | CHE-1(Minor) | `feeRateBps == 0` 时整单免费 | 已修,由链下校验最低费率 |
| ScaleBit 2025-10 | INM-1(Medium) | `incrementNonce` 无限制,maker 可在 operator 提交前抬高 nonce,令 `matchOrders` 回滚 | 已修 |
| ScaleBit 2025-10 | TRA-2(Medium) | `taking` 按合约余额回填,maker 订单数组不完整时成交价失真 | 已修 |
| ScaleBit 2025-10 | TRA-3(Medium) | `_validateTaker` 拿 `msg.sender`(此处是 operator)比对 taker,校验对象错位 | 已修 |
| ScaleBit 2025-10 | TRA-4(Minor) | `_executeMatch` 没校验 `makerOrders` 与 `makerFillAmounts` 长度一致 | 已修 |

**TRA-1 带数字走一遍**(这是最容易看不懂的一条):订单是"卖 1 个 18 位小数的代币(`makerAmount = 10^18`),换 3000 USDC(`takerAmount = 3000 × 10^6`,USDC 是 6 位小数)"。成交时,卖家实际交出 `making` 个最小单位,应收 `taking = making × takerAmount ÷ makerAmount`。

如果有人只成交极小的一笔,`making = 333,333,333`(约 3.3 亿个最小单位,远小于 1 个代币):

`taking = 333,333,333 × 3,000,000,000 ÷ 10^18 = 0.999999999`,**向下取整成 0**。

也就是说卖家交出了 333,333,333 个最小单位的代币,一分钱也没收到;攻击者重复这样的小额成交,就能把挂单的代币一点点榨干。修复是直接删掉 `fillOrder` 入口(审计报告原话:"客户已移除 `fillOrder` 函数"),此后只剩 operator 调用的 `matchOrders`。

从这张表能看到一个规律:**`fillOrder`(用户直接对 operator 成交)被删掉后,整个 Exchange 只剩"operator 调 `matchOrders`"这一个入口**。上文第一节讲的"订单是签名、成交才上链"的信任模型,在这个版本里更集中地落在 operator 身上。

**一个值得单独点出来的设计:费用与撮合分离**

[07 章](07-fee-module.md) 里,Opinion 的 `CTFExchangeFeeManager` 把折扣、等级、推荐返佣放在独立合约里。审计范围里的 `UserTierStructs`、`ReferralStructs` 说明这些结构也进了 Exchange 的库代码。这属于 Polymarket 上游没有的功能层。

**为什么这么改(推断)**:删 `fillOrder` 和增加输入校验,是把"用户可以直接调用的入口"收窄到"只有 operator 可以调用",把风险从合约搬到后端校验;换成自家钱包库,是因为用户钱包由 Opinion 自己的工厂部署,地址推导必须和自家工厂的 CREATE2 参数一致。这两条都是根据代码行为的推测,不是官方说明。

**没能核实的**:主网 Exchange 的验签归属校验是否与上游完全一致,我没有主网源码可对。读自家合约时,验签这一步(`verifyEOASignature` 是否同时要求 `signer == maker`;代理钱包与 Safe 是否仍用 CREATE2 反推归属)最值得先看。

</details>

## 八、一句话主旨

Exchange 只做三件事:**验签名、按签名价记账、原子交换**,其余(撮合、排序、撤单)都在链下;MINT/MERGE 靠 A + A' = 1 把 YES 簿和 NO 簿合成一本。

**你现在能做什么**:给定两张订单,判断它会走 NORMAL、MINT 还是 MERGE,算出双方的余额变化和 CTF 里抵押品的流向;能解释价格改善归谁;能对接 Exchange 的授权与取消。

**通向哪篇**:下一章讲订单里 `maker`、`signer`、`signatureType` 怎么让智能钱包用户也能被验证:[下一章:签名与 Safe 校验](05-signatures-safe.md);上一章回顾 [Oracle 与 UMA 适配器](03-oracle-uma.md),后面进入 [NegRisk 多结果市场](06-neg-risk.md)。
