---
authors: [ivanzzeth]
created: 2026-12-15
status: stable
description: "Polymarket 合约已披露的漏洞与事故:审计抓出的写错代码、上线后被利用的鬼成交、运维私钥事件;带复现测试与检查清单"
---

# 合约安全:Polymarket 已披露的漏洞与事故

> 上一章:[合约实测报告](08-lab-report.md)。本章把前面讲过的合约放进"出过什么事"的时间线里:[CTFExchange](04-ctf-exchange.md)、[签名校验](05-signatures-safe.md)、[NegRisk](06-neg-risk.md)、[手续费模块](07-fee-module.md)。

## 一、钩子:最危险的洞,往往不在"写错的那一行"

假设你是做市商。链下撮合引擎告诉你"你的 100 份 YES 卖出去了",你立刻去别的平台对冲。几秒后,链上结算那笔交易回滚了,这笔成交从来没有发生过。你的对冲单已经下出去,现在手里只剩一边的仓位。

没有人偷走任何钱,合约也没有"写错"。这是 Polymarket 的 CTFExchange 上线后真实发生、并被学术论文系统测量过的问题。

本章把公开披露的安全信息分成三类,因为它们的教训完全不同:

| 类型 | 例子 | 谁发现的 | 教训 |
|---|---|---|---|
| 写错的代码 | 签名对任何地址都有效、费率没进哈希 | 上线前的审计 | 审计有用,而且要看"修复提交"而不是报告标题 |
| 设计取舍的代价 | 链下撮合、链上结算之间的"鬼成交" | 上线后的研究和攻击者 | 审计看不出来:每一行代码都对,问题在行与行之间的时间差 |
| 运维与密钥 | 内部充值钱包私钥疑似泄露 | 链上追踪者 | 合约再安全,持有权限的钥匙丢了一样出事 |

**先认识这些名字**(本章反复出现,不熟的话先看这张表):

| 名字 | 是什么 |
|---|---|
| Exchange(交易所合约) | 链上负责结算的合约:检查订单、搬运代币。撮合(决定谁和谁成交)不在链上,在链下撮合引擎里做。 |
| operator(运营方) | 链下撮合引擎对应的链上账户,只有它能调用 `matchOrders`,把撮合好的订单提交上链。 |
| maker / taker | 订单的两方:先挂单等人来吃的是 maker,主动吃单的是 taker。 |
| 签名 / 订单哈希 | 用户不把订单发上链,而是对订单签名。订单的**每个字段**都要被"哈希"进签名里,没进哈希的字段,事后别人改了你也发现不了。 |
| `nonce` | 订单里的一个计数。用户调 `incrementNonce()` 把自己的计数器加 1,所有旧计数的订单就同时作废。 |
| 授权(allowance) | 用户允许某个合约"最多替我转走多少代币"。Exchange 能搬你的钱,靠的就是你事先给它的授权。 |
| 回滚(revert) | 交易整体作废,链上状态恢复成没发生过,只白花一笔 gas(手续费)。 |
| ERC-1155 回调 | 把 ERC-1155 代币(头寸就是这种)转给一个**合约**时,标准要求先"敲门":调用对方的 `onERC1155Received`,对方回应同意才转。对方也可以直接 revert 拒收。 |
| 抵押品 | 撑着头寸价值的那种钱(USDC 等),见 [02 章](02-conditional-tokens.md)。 |
| Critical / High / Medium / Low | 审计报告给漏洞的严重度分级,从高到低。Critical 通常指"可以直接造成用户资金损失"。 |

> 范围说明:本章只写**已公开披露**的信息。每条都标了来源和核实程度;没读到一手来源的,写明"未核实"。

## 二、总览:出过什么事

| 时间 | 对象 | 性质 | 严重度 | 现状 | 本站复现 |
|---|---|---|---|---|---|
| 2022-08 至 10 | CTFExchange(ChainSecurity 审计) | 写错的代码 | Critical 2、High 1、Medium 3、Low 13 | 上线前全部修复或处置 | 部分,见第三节 |
| 2023-07 | NegRiskAdapter(OpenZeppelin 审计) | 写错的代码 | Critical 1、High 1、Medium 2、Low 6 | 已修复 | 修复结果已实测 |
| 2025-08 至 2026-08 | CTFExchange V1/V2 | 设计取舍(鬼成交) | 不偷钱,但一年内 200 万笔回滚 | 部分缓解,仍存在 | 4 个向量已复现 |
| 2026-05-22 | 运维充值钱包 | 疑似私钥泄露 | 数十万美元级,用户资金未受影响 | Polymarket 称不是合约漏洞 | 不适用 |

下面逐类展开。

## 三、上线前被审计抓出来的:ChainSecurity 审计 CTFExchange

ChainSecurity 在 2022 年 8 月到 10 月之间审计了四个版本的 Exchange(报告写明提交 `a642080` 起,共 4 个版本)。结论是"代码库提供了较高水平的安全性",但过程中抓到 2 个 Critical、1 个 High、3 个 Medium。它们都发生在**版本 1**,也就是第一版代码里。

先看一张图:一张订单要被接受,要同时过哪几关。下面每个洞,都是其中某一关写错了。

```mermaid
flowchart LR
  O["订单 + 签名"] --> H["① 哈希:订单每个字段都进哈希吗"]
  H --> S["② 验签:签名者真的是 maker 吗"]
  S --> T["③ 订单类型:只允许合法的组合吗"]
  T --> F["④ 费用:从哪扣、扣多少"]
  F --> X["成交"]
```

### 3.1 Critical:EOA 签名对"任何地址"都有效

- **错在哪**:验签时,代理钱包类型会检查"maker 属于签名者"。但 EOA 类型没检查。任何人可以用自己的私钥签一张订单,订单里却写别人的地址当 maker。
- **后果**:用户下单时已经把代币授权给 Exchange。攻击者拿用户的授权,伪造一张"对攻击者更有利的价格"的订单,Exchange 照样会执行,而用户从未同意过。
- **怎么修**:新增 `verifyEOASignature`,要求 `Order.maker == Order.signer`。
- **本站验证**:`Exchange.t.sol` 的 `test_revert_invalidSignature_signerNotMaker_EOA` 和 `test_revert_invalidSignature_wrongKey`。

> 一个提醒:这条也是读任何 Exchange 分叉时最先该看的地方。分叉版本如果在这一步放宽(例如只做 ECDSA 恢复、不比较 maker),就等于重新引入这个 Critical。见 [04 章对 Opinion 的说明](04-ctf-exchange.md)。

### 3.2 Critical:`ORDER_TYPEHASH` 写错

EIP-712 里,`ORDER_TYPEHASH` 必须和哈希里真正编码的字段逐一对上。旧版不一致,于是"按规范正确签名"的订单反而验不过。修复:改成编译期由正确的结构签名字符串直接算出。本站在 [04 章](04-ctf-exchange.md) 用 Python 手算和真实合约对照了这个哈希(`test_eip712_realContract`)。

### 3.3 High:费率没进哈希

- **错在哪**:订单哈希里漏了 `feeRateBps`。
- **后果**:用户签的是"不含费率"的东西,运营方可以在提交时把费率改成上限 `MAX_FEE_RATE_BIPS`。
- **带数字走一遍**:买 100 份、价格 0.50,按 [07 章](07-fee-module.md) 的买单公式,费用 = `费率 × min(p,1−p) × 份数 ÷ p`。费率 1000 bps(10%)时:`1000 × 0.5 × 100 ÷ (0.5 × 10000) = 10` 份。也就是说用户本该拿 100 份,被运营方悄悄拿走 10 份。
- **怎么修**:`feeRateBps` 进哈希。
- **本站复现**:`SecurityHistory.t.sol` 的 `test_cs_feeRateIsHashed`。签名后把 `feeRateBps` 改成 1000,撮合报 `InvalidSignature`。

### 3.4 三个 Medium

| 问题 | 错在哪 | 修复 |
|---|---|---|
| 费用需要额外授权 | 收费靠从收款人账户再转一笔,逼用户额外授权收到的那种代币 | 费用直接从成交额里扣,不再拉取 |
| 可能出现不该有的订单类型 | `side`、`makerAssetId`、`takerAssetId` 三个字段有 8 种组合,只有 2 种合法 | 两个资产字段合并为单个 `tokenId` |
| 零地址 signer 被当成有效 | `SilentECDSA.recover` 出错时返回 0,而 signer 恰好填 0 就"验过了" | 改用 OpenZeppelin 的 `ECDSA`,非法签名直接回滚 |

零地址那条本站复现了:`test_cs_zeroAddressSigner`,signer 填 0、签名乱填,撮合以 `ECDSA: invalid signature` 回滚。

### 3.5 报告里没修的:Risk Accepted

有一条 Low 是"误转进 Exchange 的代币无法取回,而且会被下一个 taker 订单收走"。Polymarket 的回复是:要取回就得加一个有权限的 `withdrawTokens`,"这引入的信任假设大到不可接受",所以**接受这个风险**。

本站复现了它:`test_cs_accidentalTransferGoesToNextTaker`。有人手滑把 10 份 A 转给 Exchange,下一个 taker(买 100 份)实际收到 110 份。

> 这个取舍值得学:**不是所有发现都该修**。加一个管理员取回函数,是用一个确定的信任风险换另一个偶发的用户失误。

## 四、上线前被审计抓出来的:OpenZeppelin 审计 NegRisk

OpenZeppelin 在 2023 年 7 月 17 日到 28 日审计了 `neg-risk-ctf-adapter`(提交 `fda8085`),报告日期 2023-08-16,共 20 项(Critical 1、High 1、Medium 2、Low 6、提示 10)。

### 4.1 Critical:抵押品可被完全抽干

要看懂这条,先回顾 [06 章](06-neg-risk.md) 的 `convertPositions`:把一组 NO 换成"互补的一组 YES",必要时还放出抵押品。

- **错在哪**:转换时,适配器会铸出新的 WCOL 并 split 成 YES 和 NO。YES 给了用户,**NO 却留在了适配器里**。之后任何人调 `redeemPositions`,适配器会把攒下的 NO 一并赎回。
- **带数字走一遍**:三个问题 Q1、Q2、Q3。用户用 100 份 NO(Q1) 和 100 份 NO(Q2) 换 100 份 YES(Q3) 加 100 USDC。适配器里多出 100 份 NO(Q3)。如果 Q3 最终判 NO,这 100 份 NO(Q3) 又能赎回 100 USDC。结果是:合法放出的 100 USDC 之外,又有一份本不该存在的 100 可以被多赎回,抵押池被多抽走 100。
- **谁能利用**:报告写明不依赖 Polymarket 自己的市场。任何人自建市场、自己上报结果,重复这个过程,就能抽干撑着所有市场的抵押品,让它们全部资不抵债。
- **怎么修**:转换后把这些 NO 转到一个销毁地址 `NO_TOKEN_BURN_ADDRESS`,永远不能赎回。
- **本站验证**:`NegRisk.t.sol` 的 `test_convert_table_100usdc` 在每一种转换后都断言适配器自己不留任何条件代币和 WCOL(`_assertAdapterEmpty`),并断言被交出的 NO 到了销毁地址。

### 4.2 其余几条

| 级别 | 问题 | 修复 |
|---|---|---|
| High | 有人抢先在 CTF 上用同一个 `questionId` 直接 `prepareCondition`,适配器就再也无法添加新问题,市场被卡死 | 市场和问题在一笔原子交易里准备好 |
| Medium | 上报结果后只等 2 小时就能传给 CTF,管理员来不及发现错误 | 当时建议加长延迟 |
| Medium | 平局或无法判定时,`convertPositions` 的等价假设不成立 | README 里写明:市场不允许出现平局或未决状态 |

关于那条延迟,有一个**需要如实说的现状**:当前固定提交里的 `DELAY_PERIOD` 是 0,原文档仍写着一小时(见 [06 章](06-neg-risk.md) 对 NegRiskOperator 的走读)。也就是说,审计当年提醒过的这道缓冲,在现在的代码里不存在;错误的上报可以立刻生效,管理员的 flag 机制只能在上报之前使用。这只是读代码的事实,并不是指控:它把正确性的赌注更重地压在了 UMA 预言机的结果上。

那条"抢先 `prepareCondition`"的 High 值得单独记住:`conditionId` 只由预言机地址、问题 ID、结果数三个值决定,而 `prepareCondition` 没有权限限制,所以谁先调用,谁就占住了这个 ID。这个模式在 [02 章](02-conditional-tokens.md) 讲过,还有一份 2025 年 1 月的赏金报告声称同样的手法能让 UMA 适配器的 `initialize` 回滚(该报告是研究者的单方分析,没有链上证据,也没有看到 Polymarket 的回应,所以**未核实**)。

## 五、上线后被利用的:鬼成交

前两节的问题,审计都在上线前抓到了。下面这个不一样。

### 5.1 机制:撮合和结算之间有一段"空窗"

```mermaid
sequenceDiagram
  participant A as 攻击者(maker)
  participant E as 链下撮合引擎
  participant O as operator
  participant C as 链上 Exchange
  A->>E: 签名下单(nonce = N)
  E->>A: 链下成交,通知双方
  E->>O: 请把这笔结算上链
  O-->>C: matchOrders(...)(进入内存池,尚未打包)
  Note over A: 此刻结果对攻击者不利
  A->>C: incrementNonce()(高 gas,抢先)
  C-->>A: nonce 变成 N+1
  O-->>C: matchOrders(...) 被打包执行
  C-->>O: 检查 nonce:N != N+1,InvalidNonce,整笔回滚
```

关键是"链下通知成交"之后、"结算被打包"之前的这段窗口:**撮合时订单是有效的,结算时订单所依赖的链上状态已经被订单的主人改掉了。** 对手方得到的是"链下已成交",链上却什么都没发生,这就是鬼成交(ghost fill)。operator 还要白付这笔回滚交易的 gas。

结算时 `matchOrders` 要重新检查四件事,每一件都是订单主人在窗口内能改的:

| # | 结算时的检查 | 窗口内主人怎么破坏 | 本站复现 |
|---|---|---|---|
| 1 | 订单的 nonce 等于主人当前 nonce(仅 V1) | 调 `incrementNonce()` | `test_ghost_nonceBump` |
| 2 | 主人的授权足够 | 把授权清零 | `test_ghost_allowanceRevoke` |
| 3 | 主人的余额足够 | 把钱转走 | `test_ghost_balanceDrain` |
| 4 | 收货方接受 ERC-1155 回调 | 用一个收货时 `revert` 的合约钱包 | `test_ghost_receiverTrap` |

四个复现测试都做了**对照**:先证明回滚时双方资金分文未动,再把条件恢复(授权授回来、钱转回来、钱包不再拒收),同一笔撮合立刻成功。这样才能确认回滚确实是那一个原因造成的。其中 nonce 一项在 V1 上用 `incrementNonce` 直接复现;V2 已经去掉了 nonce,这个向量随之消失。

### 5.2 为什么有人这么做:签名下单等于送了对方一个免费期权

链下撮合时,订单是"一份限价单"。但攻击者可以在窗口里观察结果:对自己有利就让成交,不利就破坏掉它。这是一个不花成本的期权。这一段是我的推理,不是论文原话。论文也归纳了攻击者的几类策略(其中有"无风险预测"),细节我没有逐项核对。

### 5.3 公开的测量结果

一篇 2026 年的学术论文(arXiv:2606.16852,v2 日期 2026-10-10,作者来自中山大学和浙江大学)系统测量了 2025-08-15 到 2026-08-15 一整年的 Polymarket 链上数据。以下数字取自摘要与引言的原文:

| 指标 | 数值 |
|---|---|
| 回滚的 `matchOrders` 交易 | 2,037,304 笔,涉及 261,156 个不同参与者 |
| 其中可归因于攻击 | 994,196 笔(48.8%) |
| 攻击变体 | 37 种 |
| 单日峰值回滚率 | 8.5% |
| 单小时峰值 | 24.3%(论文称"事实上的拒绝服务") |
| 涉及的抵押品 | 18.3 亿美元;攻击把 14.6 亿美元置于风险中 |
| operator 为回滚白付的 gas | 236 万 POL(其中攻击造成 217 万 POL,约 16.2 万美元) |

论文列出四种向量:Nonce Bump、Allowance Revoke、Balance Drain、Proxy Trap(上表第 4 行)。论文写明 Proxy Trap 的主流做法是:攻击者保留官方 Safe 代理和单例合约,只把**回退处理器**换成一个"收货回调永远失败"的合约。

> 核实程度:我读到了论文开头约四成的原文(含摘要、定义、第 2 到 3 节);按向量拆分的细表和附录来自摘要口径,没逐项核对,所以本章**没有引用**。论文称"我们通过三轮负责任披露把证据报告给了 Polymarket";"Polymarket 已经上线缓解措施"(摘要称"部分缓解")。论文写作时鬼成交仍然存在。

两个结论:

- **去掉 nonce 能消灭一个向量,但消灭不了问题。** 论文称 V2 "用基于时间戳的唯一性检查取代了 nonce",`incrementNonce` 这条路随之消失;但摘要只说问题"被部分缓解"。
- **结构性原因没有变。** 论文引言写道,平台已上线的缓解措施"仍受限于混合架构里的时间差":只要"撮合"和"结算"分在两个时刻,窗口就在。根治思路(论文建议,我据摘要口径转述)是在撮合时就锁定结算前置条件,例如在下单时托管抵押品。

### 5.4 同类问题在别家

Opinion 公开审计里的 INM-1(`incrementNonce` 无限制,令 `matchOrders` 回滚,Medium,已修)是同一个向量的变种,见 [04 章](04-ctf-exchange.md) 的 Opinion 部分。这印证了它是 fork 这类架构的共性问题,而不是某一家写错了。论文还提到,他们在 167 个类似 Polymarket 的合约部署里确认了其中四个存在鬼成交。

## 六、不是合约漏洞:2026-05-22 的运维钱包事件

2026 年 5 月 22 日,链上追踪者 ZachXBT 等人标出 Polymarket 相关地址有资金被持续转走,最初媒体多把它称为"UMA CTF Adapter 被攻击"。

**Polymarket 自己的说法**(据 The Block 引述其 Discord 消息和工程副总裁 Josh Stevens 的帖子):

- 用户资金和市场结算是安全的。
- 调查指向"一个用于内部充值操作的钱包的私钥可能泄露",而不是合约或核心基础设施被攻破,不是合约被黑。
- 之后一次协同行动冻结了 16.4 万美元(占已转出 57.32 万美元的一部分)。

**各家说法不一致的地方**:

- 金额:52 万、57.32 万、66 万以上、70 万,各媒体数字不同,时间点也不同。我没有看到官方复盘,所以不把任何一个数当结论。
- 定性:个别媒体仍把它写成"合约漏洞";Polymarket 的说法是:不是合约被攻破。
- 该钱包是否同时是适配器的 admin、是否有 `resolveManually` 权限:有分析师这么说,**我没有找到一手证据,未核实**。

**教训只有一条,但很重要**:前面五节的所有安全论证,都假设"有权限的钥匙还在对的人手里"。参见 [03 章](03-oracle-uma.md) 里适配器的管理员路径(flag、`resolveManually`、`pause`):权限设计得再严,钥匙的保管才是最后一道防线。

## 七、应用:拿这些事故做什么

**软件工程:设计 hybrid 交易所前先问五个问题**

| 问题 | 来自哪次事故 |
|---|---|
| 订单的每个字段都进了签名哈希吗?(含费率、nonce、过期) | ChainSecurity High |
| 验签有没有同时确认"签名者就是 maker"? | ChainSecurity Critical |
| 无效签名是回滚,还是静默返回 0 地址? | ChainSecurity Medium |
| 撮合与结算之间,用户还能改变哪些结算前置条件? | 鬼成交 |
| 收货方是不是合约?它拒收时整笔交易会怎样? | 鬼成交(Proxy Trap) |

**金融 / 投资:做市商怎么吸收鬼成交风险**

做市商看到"成交 100 份",立刻去别处对冲,成交却没结算,于是对冲单变成裸头寸。例:对冲仓位 100 份,价格朝不利方向走了 0.10,就亏 `100 × 0.10 = 10` 美元,而这笔风险本不该由你承担。实践上:对冲要等链上结算确认,或者把敞口限额按"可能回滚"的比例折算,或者对反复让你回滚的地址限额拉黑。论文的数据说明,一年里有 261,156 个参与者的订单出现过回滚,这不是少数人的偶发事件。

**数据分析:监控回滚**

`matchOrders` 回滚率是一个现成的健康指标。V1 上可以直接监控 `incrementNonce` 调用(社区检测工具的作者称这类调用留下了明显的链上指纹)。观察"回滚率突然升高"与"某批地址反复出现",就是论文的核心方法。

**AI**:这些攻击是规则被钻空子,不涉及模型。但"撮合时承诺、结算时兑现"这种两阶段结构,在任何自动化代理下单的系统里都会遇到,同样需要在承诺时锁定前置条件。

## 八、实测:复现了什么,没复现什么

`prediction-market/test/SecurityHistory.t.sol`(7 个测试,与原有的 96 个测试一起共 103 个全部通过):

| 测试 | 对应 |
|---|---|
| `test_ghost_nonceBump` | 向量 1,V1 `incrementNonce` |
| `test_ghost_allowanceRevoke` | 向量 2,附"授权授回来就成交"的对照 |
| `test_ghost_balanceDrain` | 向量 3,附"钱转回来就成交"的对照 |
| `test_ghost_receiverTrap` | 向量 4,同一个钱包 trap 开关前后对照 |
| `test_cs_feeRateIsHashed` | ChainSecurity High |
| `test_cs_zeroAddressSigner` | ChainSecurity Medium |
| `test_cs_accidentalTransferGoesToNextTaker` | ChainSecurity Low(Risk Accepted) |

**没有复现的**:NegRisk 的 High(抢先 `prepareCondition`)和 Medium(延迟、平局)、V2 上的鬼成交、2026-05 的运维钱包事件(不是合约行为)。

> 复现的边界:Proxy Trap 在真实世界里用的是被替换了回退处理器的 Gnosis Safe,本站用一个手写的最小合约钱包(POLY_1271 类型)等价复现"收货时拒收"这一机制,不是复现那 37 种具体变体。

## 九、一句话主旨

审计能抓出写错的那一行,但抓不出"每一行都对、行与行之间有时间差"的问题;而合约再安全,管权限的钥匙丢了也一样出事。

**你现在能做什么**:拿到任何一个 Exchange 或它的分叉,按第七节的五个问题逐条查;看到"链下撮合、链上结算"就问窗口里用户能改什么;读审计报告时,先看修复提交和"Risk Accepted"的理由,而不是只数严重度。

**接下来**:想看这些测试的完整输出,读 [合约实测报告](08-lab-report.md);想看这些问题在分叉版本里的影子,回到 [04 章的 Opinion 部分](04-ctf-exchange.md)。

<details>
<summary>参考资料与核实程度</summary>

| 内容 | 来源 | 核实程度 |
|---|---|---|
| ChainSecurity 对 Exchange 的审计(2022) | 仓库内 `lib/ctf-exchange/audit/ChainSecurity_Polymarket_Exchange_audit.pdf`;公开版 [ChainSecurity 报告](https://reports.chainsecurity.com/Polymarket/ChainSecurity_Polymarket_Exchange_Audit.pdf) | 本地 PDF 全文读过 |
| OpenZeppelin 对 NegRisk 的审计(2023-08-16) | 仓库内 `lib/neg-risk-ctf-adapter/audit/Polymarket Multi-Outcome Markets Audit.pdf` | 全文读过 |
| 鬼成交测量 | [The Ghosts of Polymarket(arXiv:2606.16852)](https://arxiv.org/html/2606.16852) | 读了开头约四成原文,其余为摘要口径,未引用 |
| 2026-05-22 运维钱包事件 | [The Block](https://www.theblock.co/post/402327/zachxbt-flags-suspected-exploit-involving-polymarkets-uma-adapter-contract-on-polygon);[TradingView 转载的澄清](https://www.tradingview.com/news/coinpedia:c208144e4094b:0-polymarket-clarifies-660-000-drain-was-not-a-contract-exploit/) | 两页读过;Polymarket 官方原文未直接取得,经 The Block 转述;金额各家不一;无官方复盘 |
| 2025-01 的 `prepareCondition` 抢先报告 | 一份研究者的公开 gist(赏金报告) | 单方分析,无链上证据,无厂商回应,未核实 |
| Polymarket 官方漏洞披露渠道 | Polymarket 文档指向 Cantina 赏金计划 | 搜索结果摘要,未逐页核对 |

本章不依据任何私有资料。

</details>
