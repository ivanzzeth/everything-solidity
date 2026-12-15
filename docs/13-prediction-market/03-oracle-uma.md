---
authors: [ivanzzeth]
created: 2026-12-15
status: stable
description: "Oracle 与 UMA 适配器"
---

# Oracle 与 UMA 适配器:谁来调 reportPayouts

> 源码:上游仓库 Polymarket/uma-ctf-adapter,HEAD = `8b76cc9`(合并 `feat/adapter-v4`,2025-09-03),`pragma solidity 0.8.15`。下文行号默认指 `src/UmaCtfAdapter.sol`。
> **范围声明**:`OptimisticOracleV2` 与 DVM 本体的源码**不在素材里**,只有接口(`src/interfaces/IOptimisticOracleV2.sol`)和适配器仓库自带的预编译 OO 字节码(本站测试直接部署它来实测)。凡是只能由 OO 内部实现回答的问题(保证金怎么分、DVM 投票机制细节),我标"未能核实"。

> **实测覆盖说明**:UMA CTF Adapter 已被 everything-solidity/prediction-market 的 Foundry 工程实测覆盖(`test/UmaAdapter.t.sol`,17 个用例):用的是真实的适配器源码、真实的 OptimisticOracleV2 字节码和真实的 CTF,只有 DVM(UMA 持币人投票)用可手动设定结果的替身代替,所以 DVM 的投票过程本身没有实测。折叠块「带数字验算」里的数字仍是 Python 验算;与本章相接的 NegRiskOperator 接 UMA 之后的行为见折叠块「经济学风险清单」第 7 点与 [06 章](06-neg-risk.md)。

## 0. 钩子

[第 2 章](02-conditional-tokens.md)说过:`reportPayouts` 只认"conditionId 里那个 oracle 本人"调用,且只能报一次。Polymarket 每天几百个市场,不可能让一个私钥人工逐个报。那么——

> **oracle 到底是谁?它凭什么相信结果?结果有争议怎么办?管理员能不能改答案?**

答案是一个合约:`UmaCtfAdapter`。它**自己就是 CTF 条件的 oracle**,把"报结果"外包给 UMA 的乐观预言机 (Optimistic Oracle V2,下称 OO),再把 OO 的价格翻译成 `[Yes, No]` 的 payouts。

先看一眼全貌:

```mermaid
flowchart LR
  C["创建者"] -->|"initialize"| AD["UmaCtfAdapter"]
  AD -->|"prepareCondition: oracle = 适配器"| CTF["ConditionalTokens"]
  AD -->|"requestPrice"| OO["Optimistic Oracle V2"]
  PR["提议者与争议者"] -->|"proposePrice / disputePrice"| OO
  OO -->|"priceDisputed 回调"| AD
  OO -.->|"二次争议后升级"| DVM["UMA DVM 投票"]
  ANY["任何人"] -->|"resolve"| AD
  AD -->|"reportPayouts"| CTF
  ADM["admin"] -->|"flag / resolveManually"| AD
```

## 1. 直觉:"先默认你对,有人质疑再升级"

乐观预言机 (Optimistic Oracle) 的核心想法是**把"验证"换成"挑战"**。用一个带数字的小例子走一遍。

假设市场问:"BTC 在 2026-12-31 (UTC) 收盘高于 100000 USD 吗?"并设保证金 (bond) B = 10,000 USDC、奖励 (reward) R = 1 USDC(这组数是示意,不是 Polymarket 实际参数)。

1. 创建者发起问题,**付奖励 R = 1 USDC**;
2. 有人**提议**答案 "Yes",同时**押 B = 10,000 USDC**;
3. 开始计一段**挑战期 (liveness)**,默认 2 小时。期间任何人觉得错了,可以**押同样的 10,000 USDC 发起争议 (dispute)**;
4. 没人争议 → 2 小时后答案生效,提议者拿回 10,000 并领走 1 USDC 奖励;
5. 有人争议 → 升级给 **DVM**(UMA 持币人投票)裁决,输的一方的保证金被罚。

大多数问题没有争议,所以平时又快又便宜;只有真有分歧才走慢而贵的投票。

> 类比到此为止:这不是"法院先默认你无罪"。乐观预言机**不判断真假**,只判断"在经济激励下有没有人愿意花钱挑战"。它的安全性 = 挑战者愿意盯着 + 挑战者出得起保证金 + 最终投票裁决没被操纵。三者任何一个失效,安全性就掉。

## 2. 一件一件讲:适配器夹在中间做什么

### 2.1 它只做"翻译"和"守门",不判断真假

提议与争议**不经过适配器**:提议者、争议者直接调 OO(`proposePrice` / `disputePrice`)。适配器只做三件事:**开题**(`initialize`)、**听到争议时的自动处置**(`priceDisputed` 回调)、**把 OO 的价格翻译成 payouts**(`resolve`)。`resolve` 谁都能调。

### 2.2 价格怎么变成 payouts

OO 的答案是一个数:0、0.5 或 1。适配器把它翻译成第 2 章讲过的 `[Yes, No]` 向量:

| OO 价格 | 含义 | payouts `[Yes, No]` | 持 100 份 Yes 能换 | 持 100 份 No 能换 |
|---|---|---|---|---|
| 0 | No 赢 | `[0, 1]` | 0 | 100 |
| 0.5 | 无法分出胜负,50/50 | `[1, 1]` | 50 | 50 |
| 1 | Yes 赢 | `[1, 0]` | 100 | 0 |
| 其他任何值 | 无效 | 不结算,`resolve` revert | - | - |

(持 100 份换多少,按第 2 章"赎回 = 份数 × 该槽 payout ÷ 各槽 payout 之和"算;`[1,1]` 时两槽之和为 2,所以各换 50。)注意:0.5 是**有效结算**,会永久定案为 `[1,1]`,不是"再等等"。

另有一个特殊价格 **Ignore**("这题无法回答"),它**不结算**,而是让适配器重新发一个请求。

### 2.3 第一次争议:自动 reset,不拖慢

如果争议者不分青红皂白就争议,每次都进 DVM 会很慢。适配器的设计是:**第一次争议不升级,适配器自动重新发一个价格请求(reset)**,让大家重新提议。

走一遍:提议者押 10,000 提议 "Yes" → 争议者押 10,000 争议 → 适配器收到回调,把请求重置 → 新一轮从"等待提议"开始,要重新提议并再走满 2 小时。奖励 1 USDC 在争议时被 OO 退回适配器,适配器正好用它为新请求付钱。

### 2.4 第二次争议:升级 DVM

新一轮提议如果**再被争议**,说明双方有根本分歧。这次适配器只在内部记一个 `refund` 标志(奖励躺在适配器里,结算时还给创建者),请求继续由 OO 升级到 **DVM** 投票,README 说 48~72 小时出结果(这个时长只在 README 里,**未能在 OO 源码核实**)。

### 2.5 管理员的兜底路径

适配器有一条人工通道:管理员 `flag` 一个问题,**等满 1 小时**(`SAFETY_PERIOD`)后可以 `resolveManually`,直接报 `[0,1]` / `[1,0]` / `[1,1]` 之一。1 小时内可以 `unflag` 撤销。flag 之后 `resolve` 会因暂停而 revert。这是为"问题写错、OO 给出无效价格卡死"准备的出口,同时也是信任模型里中心化的一环(详见下方折叠块的风险清单)。

> 这 1 小时是给社区留的**观察窗口**,不是安全锁:窗口内只是多了"可以 unflag"的机会。

### 2.6 把整条链画成状态机

```mermaid
stateDiagram-v2
  [*] --> Requested: initialize
  Requested --> Proposed: OO 提议
  Proposed --> Settleable: 挑战期无争议
  Proposed --> Reset: 第一次争议
  Reset --> Proposed2: 新请求被提议
  Proposed2 --> Settleable: 挑战期无争议
  Proposed2 --> DVM: 第二次争议
  DVM --> Settleable: DVM 出价
  Settleable --> Resolved: resolve 报 payouts
  Settleable --> Reset: Ignore 价格
  Requested --> Flagged: admin flag
  Proposed --> Flagged: admin flag
  Flagged --> Resolved: 一小时后 resolveManually
  Flagged --> Requested: 一小时内 unflag
```

## 3. 动手:状态机步进器

下面的原型把上面所有路径做成了可点的状态机,状态转移完全按本章依据的源码建模(OO 内部的保证金分配未建模,文档里标了"未能核实")。灰掉的按钮,就是合约此刻会拒绝的动作。

```interactive type="uma-lifecycle-lab"
```

试一试:

- 点「initialize」→「proposePrice」→「挑战期走完」→「resolve」,价格选 `0.5`:看右上角 payouts 变成 `[1, 1]`,账本里只有创建者付了奖励、提议者押了一份保证金。这是"无人争议"的快路径。
- 重置后走到"挑战期",点「disputePrice」:状态回到"等待提议"且 reset 标志亮起(第一次争议);再提议、再争议:这次进"DVM 投票",refund 标志变成"待退还"(第二次争议)。DVM 出价后 resolve,账本会多一行"退还奖励"。
- 走到可结算,价格选「其它值(无效价格)」点 resolve:收到 `InvalidOOPrice` revert。再点「flag」「安全期走完」「resolveManually」,选 `[1,1]` 才能收场;如果在「安全期走完」之后想「unflag」,按钮是灰的。

## 4. 应用

### 4.1 做市与持仓:挑战期就是你的资金占用期

设你持有 100 份 Yes。结算有两种极端:

- **快路径**:提议后无人争议,约 2 小时后可 `resolve`,你就能赎回;
- **慢路径**:被争议两次进 DVM,README 说 48~72 小时。

如果你知道某个问题措辞含糊、容易被争议,就该把"这笔钱要多锁几天"算进持仓成本。对比:同样是 100 份 Yes,价格被判 0.5 时只能换 50(见 2.2 的表),所以**措辞含糊的市场,尾部风险是"被判平局"**,做市报价要给这一档留余量。

### 4.2 提议者的盈亏平衡(套利与做市的同一把尺)

提议者押 B = 10,000 USDC 换奖励 R = 1 USDC,资金年化成本 10%、锁 2 小时,资金成本 c ≈ 0.228 USDC。若出错就被罚光保证金,则盈亏平衡准确率 a ≥ (B + c) ÷ (R + B) ≈ 0.999923,**平均每约 12960 次提议最多错 1 次**。结论:保证金远大于奖励时,"随口乱报"的成本极高,这正是 bond 的作用;反过来,若你想对"明显错误的提议"赚争议者的钱,也要核算自己押得起 B。(参数是假设,推导见折叠块。)

### 4.3 软件工程:对接与测试

- **对接合约**:读 `ready(questionID)` 判断能否结算;结算触发是**无权限**的,你的脚本可以代任何人调 `resolve`;但要处理 `InvalidOOPrice` revert(价格不是 0/0.5/1 时永远 revert,只能靠管理员兜底)。
- **前端展示**:状态不要只显示"进行中",至少区分"挑战期 / 已 reset / DVM 投票 / 已 flag"。已 reset 或进 DVM 的问题,倒计时会重来或变成数天。
- **测试清单**:用上面的步进器当用例表:无争议、一次争议、二次争议、Ignore 价格、无效价格、flag 后 resolve、安全期内外 unflag。这些路径本站已经在 Foundry 里实测过:`prediction-market/test/UmaAdapter.t.sol` 共 17 个用例,用的是**真实的适配器源码 + 真实的 OptimisticOracleV2 字节码 + 真实的 CTF**,只有 DVM(UMA 持币人投票)用一个可手动设定结果的替身代替。NegRiskOperator 接 UMA 之后的校验另见 [第 6 章](06-neg-risk.md)。
- **一个会坑到对接方的细节**:`getExpectedPayouts` 读的是请求的 `resolvedPrice`,而它要到**结算那一刻**才写入。所以提议了 YES、挑战期也过了,只要还没人结算,它返回的仍是 `[0,1]`(NO)。想预览结果请读请求的 `proposedPrice`,不要拿 `getExpectedPayouts` 当预测用(实测:`test_optimistic_yes_resolvesAndRedeems`)。

## 5. 折叠区:源码、验算与风险

<details>
<summary>合约源码逐行走读(全生命周期)</summary>

#### 对照源码:全生命周期

> 下面的代码都是从 `prediction-market/vendor/uma-ctf-adapter/src/UmaCtfAdapter.sol`(提交 `8b76cc9`)**原样摘录**的:左边的数字就是文件里的真实行号,只去掉了每段共有的左缩进,一个字符没改,由 `scripts/excerpt.py` 生成。打开源码跳到同一行号就能对上。

> 先澄清:适配器本身**没有** `propose` / `dispute` 函数。提议与争议是 **OO** 的接口,由提议者/争议者**直接调 OO**(`proposePrice` / `disputePrice`,`requester` 参数填适配器地址;见测试辅助 `src/test/dev/AdapterHelper.sol:143-153`)。适配器通过**回调**得知争议,并在 `resolve` 里**拉取**结果。v4 源码里的紧急处置能力是 `flag` + `SAFETY_PERIOD` + `resolveManually`;旧版是否另有 `emergencyResolve` 之类的名字**未能核实**(所读克隆为浅克隆,无历史)。

#### 5.1 initialize(`:88-116`)

```solidity
 88 │ function initialize(
 89 │     bytes memory ancillaryData,
 90 │     address rewardToken,
 91 │     uint256 reward,
 92 │     uint256 proposalBond,
 93 │     uint256 liveness
 94 │ ) external returns (bytes32 questionID) {
 95 │     if (!collateralWhitelist.isOnWhitelist(rewardToken)) revert UnsupportedToken();
 96 │
 97 │     bytes memory data = AncillaryDataLib._appendAncillaryData(msg.sender, ancillaryData);
 98 │     if (ancillaryData.length == 0 || data.length > MAX_ANCILLARY_DATA) revert InvalidAncillaryData();
 99 │
100 │     questionID = keccak256(data);
101 │
102 │     if (_isInitialized(questions[questionID])) revert Initialized();
103 │
104 │     uint256 timestamp = block.timestamp;
105 │
106 │     // Persist the question parameters in storage
107 │     _saveQuestion(msg.sender, questionID, data, timestamp, rewardToken, reward, proposalBond, liveness);
108 │
109 │     // Prepare the question on the CTF
110 │     ctf.prepareCondition(address(this), questionID, 2);
111 │
112 │     // Request a price for the question from the OO
113 │     _requestPrice(msg.sender, timestamp, data, rewardToken, reward, proposalBond, liveness);
114 │
115 │     emit QuestionInitialized(questionID, timestamp, msg.sender, data, rewardToken, reward, proposalBond);
116 │ }
```

一笔交易里原子完成三件事:存问题(`:107`)、在 CTF 上 prepare(`:110`,**槽数固定为 2**)、向 OO 发价格请求(`:113`)。`questionID` 是拼了创建者地址的问题数据的哈希(`:97`、`:100`),所以不同人发同一个问题得到不同的 ID。参数含义(`:76-87` 注释):`reward` 给成功提议者;`proposalBond` 为 0 则用 OO 默认保证金;`liveness` 为 0 则用默认 2 小时。奖励币种必须在 UMA 的 `CollateralWhitelist` 里(构造函数从 Finder 取,`:64`,检查在 `:95`)。

`_requestPrice` 做五件事,下面按行号对照:

```solidity
341 │ function _requestPrice(
342 │     address requestor,
343 │     uint256 requestTimestamp,
344 │     bytes memory ancillaryData,
345 │     address rewardToken,
346 │     uint256 reward,
347 │     uint256 bond,
348 │     uint256 liveness
349 │ ) internal {
350 │     if (reward > 0) {
351 │         // If the requestor is not the Adapter, the requestor pays for the price request
352 │         // If not, the Adapter pays for the price request
353 │         if (requestor != address(this)) {
354 │             TransferHelper._transferFromERC20(rewardToken, requestor, address(this), reward);
355 │         }
356 │
357 │         // Approve the OO as spender on the reward token from the Adapter
358 │         if (IERC20(rewardToken).allowance(address(this), address(optimisticOracle)) < reward) {
359 │             IERC20(rewardToken).approve(address(optimisticOracle), type(uint256).max);
360 │         }
361 │     }
362 │
363 │     // Send a price request to the Optimistic oracle
364 │     optimisticOracle.requestPrice(
365 │         YES_OR_NO_IDENTIFIER, requestTimestamp, ancillaryData, IERC20(rewardToken), reward
366 │     );
367 │
368 │     // Ensure the price request is event based
369 │     optimisticOracle.setEventBased(YES_OR_NO_IDENTIFIER, requestTimestamp, ancillaryData);
370 │
371 │     // Ensure that the dispute callback flag is set
372 │     optimisticOracle.setCallbacks(
373 │         YES_OR_NO_IDENTIFIER,
374 │         requestTimestamp,
375 │         ancillaryData,
376 │         false, // DO NOT set callback on priceProposed
377 │         true, // DO set callback on priceDisputed
378 │         false // DO NOT set callback on priceSettled
379 │     );
380 │
381 │     // Update the proposal bond on the Optimistic oracle if necessary
382 │     if (bond > 0) optimisticOracle.setBond(YES_OR_NO_IDENTIFIER, requestTimestamp, ancillaryData, bond);
383 │     if (liveness > 0) {
384 │         optimisticOracle.setCustomLiveness(YES_OR_NO_IDENTIFIER, requestTimestamp, ancillaryData, liveness);
385 │     }
386 │ }
```

① 若 `reward>0` 且请求者不是适配器自己,从请求者拉奖励并授权 OO(`:350-361`);② `requestPrice`(`:364`);③ **`setEventBased`**(`:369`):按 OO 接口注释(`IOptimisticOracleV2.sol:88-98`),事件型请求以**提议时间**而非请求时间评估、**禁止提议 `TOO_EARLY_RESPONSE`**(提前提议者会输保证金)、并**自动开启"争议时退还奖励"**;④ **`setCallbacks`**(`:372-379`)只开 `priceDisputed` 回调;⑤ 需要则 `setBond`、`setCustomLiveness`(`:382-385`)。

#### 5.2 提议与争议(在 OO 上发生,适配器不参与)
- `proposePrice`:提议者押保证金;正确则结算时取回(`IOptimisticOracleV2.sol:56-57`)。
- `disputePrice`:争议者押同额保证金;争议成立(提议错)则取回(`:71-72`)。保证金币种与奖励同为 `currency`(`:20`);提议者与争议者押的是同一个 `bond`(`:12`)。
- `settle` 的返回值注释:赢家拿到"退回的保证金 + 额外奖励"(`:139-140`)。输家那份如何分配(罚没比例、是否销毁一部分)**未能核实**(OO 源码不在素材里)。

#### 5.3 ready / resolve(`:120-139`、`:416-439`)

`ready` = 已初始化 ∧ 未暂停 ∧ 未结算 ∧ OO `hasPrice`(`:299-304`)。`resolve` 对任何人开放,它只是做检查,然后交给 `_resolve`:

```solidity
129 │ function resolve(bytes32 questionID) external {
130 │     QuestionData storage questionData = questions[questionID];
131 │
132 │     if (!_isInitialized(questionData)) revert NotInitialized();
133 │     if (questionData.paused) revert Paused();
134 │     if (questionData.resolved) revert Resolved();
135 │     if (!_hasPrice(questionData)) revert NotReadyToResolve();
136 │
137 │     // Resolve the underlying market
138 │     return _resolve(questionID, questionData);
139 │ }
```

```solidity
416 │ function _resolve(bytes32 questionID, QuestionData storage questionData) internal {
417 │     // Get the price from the OO
418 │     int256 price = optimisticOracle.settleAndGetPrice(
419 │         YES_OR_NO_IDENTIFIER, questionData.requestTimestamp, questionData.ancillaryData
420 │     );
421 │
422 │     // If the OO returns the ignore price, reset the question
423 │     if (price == _ignorePrice()) return _reset(address(this), questionID, true, questionData);
424 │
425 │     // Set resolved flag
426 │     questionData.resolved = true;
427 │
428 │     // If refund flag is set, this indicates that the question's reward now sits on the Adapter.
429 │     // Refund the reward to the question creator on resolution
430 │     if (questionData.refund) _refund(questionData);
431 │
432 │     // Construct the payout array for the question
433 │     uint256[] memory payouts = _constructPayouts(price);
434 │
435 │     // Resolve the underlying CTF market
436 │     ctf.reportPayouts(questionID, payouts);
437 │
438 │     emit QuestionResolved(questionID, price, payouts);
439 │ }
```

`settleAndGetPrice`(`:418`)是**非 view**的:没结算会顺手结算(`IOptimisticOracleV2.sol:145-155`)。适配器此刻是 `msg.sender`,所以 CTF 里重算出的 `conditionId` 正好是 `:110` 注册的那个。`:423` 是 Ignore 分支:重置而不结算。

价格怎么变成 payouts:

```solidity
461 │ function _constructPayouts(int256 price) internal pure returns (uint256[] memory) {
462 │     // Payouts: [YES, NO]
463 │     uint256[] memory payouts = new uint256[](2);
464 │     // Valid prices are 0, 0.5 and 1
465 │     if (price != 0 && price != 0.5 ether && price != 1 ether) revert InvalidOOPrice();
466 │
467 │     if (price == 0) {
468 │         // NO: Report [Yes, No] as [0, 1]
469 │         payouts[0] = 0;
470 │         payouts[1] = 1;
471 │     } else if (price == 0.5 ether) {
472 │         // UNKNOWN: Report [Yes, No] as [1, 1], 50/50
473 │         // Note that a tie is not a valid outcome when used with the `NegRiskOperator`
474 │         payouts[0] = 1;
475 │         payouts[1] = 1;
476 │     } else {
477 │         // YES: Report [Yes, No] as [1, 0]
478 │         payouts[0] = 1;
479 │         payouts[1] = 0;
480 │     }
481 │     return payouts;
482 │ }
```

```solidity
490 │ function _ignorePrice() internal pure returns (int256) {
491 │     return type(int256).min;
492 │ }
```

`0` → `[0,1]`(No 赢);`0.5e18` → `[1,1]`(未知/平局,50/50);`1e18` → `[1,0]`(Yes 赢);**其他任何值直接 `revert InvalidOOPrice`**(`:465`)。`type(int256).min` 是 **Ignore 价格**(`:490-492`),表示"问题无法回答",触发 reset 而不是结算(`:423`)。

#### 5.4 priceDisputed 回调(`:163-183`)

```solidity
163 │ function priceDisputed(bytes32, uint256, bytes memory ancillaryData, uint256) external onlyOptimisticOracle {
164 │     bytes32 questionID = keccak256(ancillaryData);
165 │     QuestionData storage questionData = questions[questionID];
166 │
167 │     // If a Question is already resolved, e.g by resolveManually, the priceDisputed callback should not update
168 │     // any storage parameters.
169 │     // Refund the reward to the question creator
170 │     if (questionData.resolved) {
171 │         TransferHelper._transfer(questionData.rewardToken, questionData.creator, questionData.reward);
172 │         return;
173 │     }
174 │
175 │     if (questionData.reset) {
176 │         questionData.refund = true;
177 │         return;
178 │     }
179 │
180 │     // If the question has not been reset previously, reset the question
181 │     // Ensures that there are at most 2 OO Requests at a time for a question
182 │     _reset(address(this), questionID, false, questionData);
183 │ }
```

只允许 OO 调用(`:51-54`)。三个分支:
1. 问题已经被手动结算(`:170-173`):不改状态,把奖励退给创建者;
2. **已经 reset 过**(第二次争议,`:175-178`):只置 `refund = true`——此时 OO 已把奖励退回适配器(事件型请求的特性),标记"奖励躺在适配器里,结算时还给创建者";请求继续走 DVM;
3. **第一次争议**(`:182`):`_reset`——把 `requestTimestamp` 改成当前时间、`reset=true`、**重新发一个价格请求**,请求者是适配器自己,用刚退回的奖励付钱。注释说明目的:"确保任何时候最多只有 2 个 OO 请求"。

```solidity
390 │ function _reset(address requestor, bytes32 questionID, bool resetRefund, QuestionData storage questionData)
391 │     internal
392 │ {
393 │     uint256 requestTimestamp = block.timestamp;
394 │     // Update the question parameters in storage
395 │     questionData.requestTimestamp = requestTimestamp;
396 │     questionData.reset = true;
397 │     if (resetRefund) questionData.refund = false;
398 │
399 │     // Send out a new price request with the new timestamp
400 │     _requestPrice(
401 │         requestor,
402 │         requestTimestamp,
403 │         questionData.ancillaryData,
404 │         questionData.rewardToken,
405 │         questionData.reward,
406 │         questionData.proposalBond,
407 │         questionData.liveness
408 │     );
409 │
410 │     emit QuestionReset(questionID);
411 │ }
```

README 把这个设计解释为:**"第一次争议自动 reset,保证明显错误的争议不拖慢结算;再次争议说明提议者之间有根本分歧,OO 回落到 DVM,48~72 小时出结果"**(README 的 Architecture 一节;48~72 小时只在 README 里,**未能在 OO 源码核实**)。测试 `testPriceDisputed`、`testPriceDisputedDvmRespondsNo`(`src/test/UmaCtfAdapter.t.sol:859-965`)逐步演示了这条路径。第一个被争议的请求本身在 OO 里的后续(保证金归属)**未能核实**。

#### 5.5 管理员路径(`:207-293`)
权限来自 `Auth.sol`:部署者自动是 admin(`:17-19`),`onlyAdmin` 用 `admins[msg.sender] == 1`(`:12-15`)。下面四个函数的完整代码:

```solidity
209 │ function flag(bytes32 questionID) external onlyAdmin {
210 │     QuestionData storage questionData = questions[questionID];
211 │
212 │     if (!_isInitialized(questionData)) revert NotInitialized();
213 │     if (_isFlagged(questionData)) revert Flagged();
214 │     if (questionData.resolved) revert Resolved();
215 │
216 │     questionData.manualResolutionTimestamp = block.timestamp + SAFETY_PERIOD;
217 │     questionData.paused = true;
218 │
219 │     emit QuestionFlagged(questionID);
220 │ }
```
```solidity
224 │ function unflag(bytes32 questionID) external onlyAdmin {
225 │     QuestionData storage questionData = questions[questionID];
226 │
227 │     if (!_isInitialized(questionData)) revert NotInitialized();
228 │     if (!_isFlagged(questionData)) revert NotFlagged();
229 │     if (questionData.resolved) revert Resolved();
230 │     if (block.timestamp > questionData.manualResolutionTimestamp) revert SafetyPeriodPassed();
231 │
232 │     questionData.manualResolutionTimestamp = 0;
233 │     questionData.paused = false;
234 │
235 │     emit QuestionUnflagged(questionID);
236 │ }
```
```solidity
241 │ function reset(bytes32 questionID) external onlyAdmin {
242 │     QuestionData storage questionData = questions[questionID];
243 │     if (!_isInitialized(questionData)) revert NotInitialized();
244 │     if (questionData.resolved) revert Resolved();
245 │
246 │     // Refund the reward to the question creator if necessary
247 │     if (questionData.refund) _refund(questionData);
248 │
249 │     // Reset the question, paying for the price request from the caller
250 │     _reset(msg.sender, questionID, true, questionData);
251 │ }
```
```solidity
256 │ function resolveManually(bytes32 questionID, uint256[] calldata payouts) external onlyAdmin {
257 │     QuestionData storage questionData = questions[questionID];
258 │
259 │     if (!_isValidPayoutArray(payouts)) revert InvalidPayouts();
260 │     if (!_isInitialized(questionData)) revert NotInitialized();
261 │     if (!_isFlagged(questionData)) revert NotFlagged();
262 │     if (block.timestamp < questionData.manualResolutionTimestamp) revert SafetyPeriodNotPassed();
263 │
264 │     questionData.resolved = true;
265 │
266 │     // Refund the reward to the question creator if necessary
267 │     if (questionData.refund) _refund(questionData);
268 │
269 │     ctf.reportPayouts(questionID, payouts);
270 │     emit QuestionManuallyResolved(questionID, payouts);
271 │ }
```

逐项含义:

| 函数 | 作用 | 关键检查 |
|---|---|---|
| `flag`(`:209-220`) | 标记"需人工结算":`manualResolutionTimestamp = now + SAFETY_PERIOD`,并 `paused = true` | 已初始化、未 flag、**未结算**;**不检查 OO 是否已有价格** |
| `unflag`(`:224-236`) | 撤销 flag | 必须 `block.timestamp ≤ manualResolutionTimestamp`,过了安全期就撤不了(`:230`) |
| `resolveManually`(`:256-271`) | 管理员直接 `ctf.reportPayouts` | payouts 必须是 `[0,1]`/`[1,0]`/`[1,1]`(`PayoutHelperLib.sol:6-20`);必须已 flag 且 `now ≥ manualResolutionTimestamp`(`:262`);有 `refund` 就先退奖励 |
| `reset`(`:241-251`) | 手动重发价格请求 | 注释:`priceDisputed` 回调若 revert 的**兜底**;请求费由管理员付(`:250` 的 `msg.sender`) |
| `pause`/`unpause`(`:275-293`) | 暂停/恢复 `resolve` | `resolve` 在 paused 时 revert(`:133`) |

**`SAFETY_PERIOD = 1 hours`(`:38`)**:管理员 flag 之后必须等 1 小时才能手动结算——这是给社区留的**可观察窗口**,不是安全锁:窗口内只是多了"可以 unflag"的机会。

另有 `BulletinBoard`(`src/mixins/BulletinBoard.sol:16-20`):任何人可对任一 questionID 发"补充说明",注释写明**只应采信问题创建者发布的更新**——这是处理"问题描述有漏洞"的链上公告板,OO 自己并不读它。


</details>

<details>
<summary>从零推导:一个适配器要解决哪几件事(对照源码行号)</summary>


自己设计这个适配器,你必须回答:

| 问题 | 适配器的答案 | 源码 |
|---|---|---|
| CTF 的 oracle 地址填谁? | 填适配器自己,这样只有它能 `reportPayouts` | `:110` `ctf.prepareCondition(address(this), questionID, 2)` |
| questionID 怎么取,防止别人抢注? | `keccak256(ancillaryData ++ ",initializer:" ++ 创建者地址)` | `:97-100`;`AncillaryDataLib.sol:10-16` |
| 怎么向 OO 问"Yes 还是 No"? | 固定标识符 `YES_OR_NO_QUERY`,答案是 0 / 0.5 / 1 | `:42`、`:461-482` |
| 谁来触发最终结算? | 任何人(`resolve` 无权限) | `:129-139` |
| 被无脑争议拖慢怎么办? | **第一次争议自动 reset**,发新请求;第二次才升级 DVM | `:163-183` |
| 问题写错/OO 给出无效价格怎么办? | 管理员 `flag` → 等 1 小时 → `resolveManually` | `:209-271` |


</details>

<details>
<summary>带数字验算:ID、payouts、时间线、经济账(含脚本)</summary>

#### 验算一:ID 与 payouts(脚本在本折叠块末尾)
```
data       = q: title: Will BTC close above 100000 USD on 2026-12-31 (UTC)?,initializer:70997970c51812dc3a010c7d01b50e0d17dc79c8
len(data)  = 115 (上限 MAX_ANCILLARY_DATA = 8139)
questionID = 0x114edadd24f97aa762a4df8e2832130195b3f9c9b41841c07b5adf74c4afcebd
conditionId= 0xc4f1c6be91cafc1aa7290124b7d6b41ef89dc0157f2b503feb64126a31ac8a6e
同文本、换创建者的 questionID = 0x73cdd9b3be2c092d9e33c4462637f32ac38ef0f022443570e26ab7f1bd389b06 (不同 ⇒ 不能抢注别人的问题)
price=0                    NO             -> payouts[Yes,No] = [0, 1]
price=500000000000000000   UNKNOWN 50/50  -> payouts[Yes,No] = [1, 1]
price=1000000000000000000  YES            -> payouts[Yes,No] = [1, 0]
SAFETY_PERIOD = 3600 s = 1 h; 默认 liveness = 7200 s = 2 h
无争议:提议后 2 h 即可 resolve; 被争议一次(自动 reset)后:新请求要重新提议并再走满 2 h
资金成本 c = 0.2283 USDC; 盈亏平衡准确率 a >= 0.999923 (即平均每 12960 次提议最多错 1 次)
```
- `conditionId` 的 oracle 位是**适配器地址**,所以 CTF 侧只认适配器(接第 2 章 §2.1)。
- 同文本、不同创建者 ⇒ questionID 不同,**无法抢注别人的问题**。
- 价格 `0.5e18` ⇒ `[1,1]` ⇒ 回到第 2 章表格:持 100 Yes 赎回 50,持 100 No 赎回 50。

#### 验算二:时间线(默认 liveness 为 2 小时;实际部署值取自 OO 的 `defaultLiveness()`,`IOptimisticOracleV2.sol:180`,**未核实具体链上数字**)
| 路径 | 到可 resolve 的耗时 |
|---|---|
| 提议后无人争议 | 提议后 ≈ 2 小时 |
| 第一次争议(自动 reset)→ 新提议无争议 | 重新提议 + 再满 2 小时 |
| 再次争议 → DVM | README:48~72 小时 |
| 管理员 flag → resolveManually | flag 后 ≥ 1 小时(`SAFETY_PERIOD`) |

#### 验算三:示意经济账(参数是**假设**,不是 Polymarket 实际)
设保证金 B=10,000 USDC、奖励 R=1 USDC、保证金被锁 2 小时、资金年化成本 10%:成本 c = 10,000×10%×2/8760 ≈ 0.228 USDC。提议者若假设"错了必被争议并罚光保证金",盈亏平衡准确率 a 满足 `a·R − (1−a)·B − c ≥ 0`,即 a ≥ (B+c)/(R+B) ≈ 0.999923。含义:**保证金远大于奖励时,提议者必须几乎不出错**——这就是 bond 把"随口乱报"的成本抬高的方式。(测试里用的数字是 reward = 1,000,000、bond = 10,000,000,000,即 6 位小数代币的 1 与 10,000,见 `UmaCtfAdapter.t.sol:860-862`,但那只是测试参数。)

<details>
<summary>验算脚本(点开;pycryptodome)</summary>

```python
from Crypto.Hash import keccak            # pycryptodome
k256 = lambda b: keccak.new(digest_bits=256, data=b).digest()
u256 = lambda n: n.to_bytes(32, "big")
hx = lambda b: "0x" + b.hex()

# --- 1. initialize():questionID 与 conditionId 怎么来(UmaCtfAdapter.sol:97-110;AncillaryDataLib.sol:10-16) ---
def append_initializer(anc: bytes, creator: str) -> bytes:       # ancillaryData ++ ",initializer:" ++ 小写 hex(无 0x)
    return anc + b",initializer:" + creator[2:].lower().encode()

adapter = "0x1111111111111111111111111111111111111111"            # 示例 Adapter 地址(假地址)
creator = "0x70997970C51812dc3A010C7d01b50e0d17dc79C8"            # 示例创建者 = initialize 的 msg.sender
anc     = b"q: title: Will BTC close above 100000 USD on 2026-12-31 (UTC)?"
data    = append_initializer(anc, creator)
qid     = k256(data)                                              # questionID = keccak256(data)
cid     = k256(bytes.fromhex(adapter[2:]) + qid + u256(2))        # CTF conditionId, oracle=Adapter, 槽数=2
print("data       =", data.decode()); print("len(data)  =", len(data), "(上限 MAX_ANCILLARY_DATA = 8139)")
print("questionID =", hx(qid)); print("conditionId=", hx(cid))
other = k256(append_initializer(anc, "0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC"))
print("同文本、换创建者的 questionID =", hx(other), "(不同 ⇒ 不能抢注别人的问题)")

# --- 2. _constructPayouts(UmaCtfAdapter.sol:461-482):OO 价格 -> [Yes, No] ---
E = 10**18
for price, name in [(0, "NO"), (E // 2, "UNKNOWN 50/50"), (E, "YES")]:
    print("price=%-20d %-14s -> payouts[Yes,No] = %s" % (price, name, {0: [0, 1], E//2: [1, 1], E: [1, 0]}[price]))

# --- 3. 时间常量(秒) ---
SAFETY_PERIOD, DEFAULT_LIVENESS = 1 * 3600, 2 * 3600              # :38 / 注释 :85-86、README
print("SAFETY_PERIOD = %d s = %d h; 默认 liveness = %d s = %d h" % (SAFETY_PERIOD, SAFETY_PERIOD//3600, DEFAULT_LIVENESS, DEFAULT_LIVENESS//3600))
print("无争议:提议后 %d h 即可 resolve; 被争议一次(自动 reset)后:新请求要重新提议并再走满 %d h" % (DEFAULT_LIVENESS//3600, DEFAULT_LIVENESS//3600))

# --- 4. 示意经济账(参数纯属假设,非 Polymarket 实际):提议者的盈亏平衡准确率 ---
B, R, apr = 10_000.0, 1.0, 0.10        # 保证金 10000 USDC、奖励 1 USDC、资金年化成本 10%
c = B * apr * (DEFAULT_LIVENESS / 3600) / 8760                    # 保证金被锁 2 小时的资金成本
a = (B + c) / (R + B)                                             # a*R - (1-a)*B - c >= 0  =>  a >= (B+c)/(R+B)
print("资金成本 c = %.4f USDC; 盈亏平衡准确率 a >= %.6f (即平均每 %d 次提议最多错 1 次)" % (c, a, round(1 / (1 - a))))
```

</details>

</details>

<details>
<summary>状态机补充说明与经济学风险清单</summary>

状态机里 `Requested`/`Proposed`/`Settleable` 是 OO 请求的状态,适配器里只有 `resolved`、`paused`、`reset`、`refund`、`manualResolutionTimestamp` 几个标志(`IUmaCtfAdapter.sol:4-30`)。`Flagged` 对应 `manualResolutionTimestamp > 0`(`:451-453`)。


#### 经济学与风险

**为什么乐观预言机成立**:攻击者要让错误答案生效,必须(a)提议错误答案并押 B,(b)挑战期内没人争议,或争议后最终 DVM 也投错。诚实的盯盘者只要能赚到"错误提议者保证金的一部分",就有理由挑战。所以安全条件是 **"操纵的收益 < 被罚没的保证金 + 买通 DVM 的成本"**;而适配器**不能**替你保证市场里的资金规模没有超过这个上界——`proposalBond` 与 `liveness` 的注释里反复强调"锁大额资金的问题应设更大保证金、更长挑战期"(`:79-87`)。

**常见风险**(带源码依据与推断):
1. **错误/模糊的问题。** 适配器对问题文本零理解,也只能输出三种 payouts。模糊问题的出口只有:公告板补充说明(非强制)、OO 返回 Ignore → reset(`:423`)、返回 0.5 → 50/50(`:471-474`)、管理员兜底。注意:返回 `0.5` 是**有效结算**,会按 `[1,1]` 永久定案。
2. **争议攻击。** 适配器在第一次争议时直接 reset(`:182`),所以争议者(按推断)能用一份保证金把结算推迟约一轮 liveness;再次争议按 README 回落 DVM,走 48~72 小时。DVM 阶段的风险是投票者集中/被买通(**源码与文档中没有定量数据,未能核实**)。
3. **提前结算。** 事件型请求禁止提议 `TOO_EARLY_RESPONSE`(`IOptimisticOracleV2.sol:94-95`),但适配器**不检查事件是否真的发生了**——"事件已发生"的判断完全靠提议者/争议者;另外 `resolve` 对任何人开放,价格一旦可用就能被人触发。
4. **管理员权力。** `flag` 不看 OO 是否已有价格(`:209-220`),且 flag 会令 `resolve` 因 `paused` revert(`:133`)。**即使 OO 已经出了结果,只要还没人 `resolve`,管理员就能 flag 并在 1 小时后手动改成任一合法 payouts。** 这是信任模型里中心化的一环;`SAFETY_PERIOD` 只给了可观察性。
5. **无效价格卡死。** OO 返回 0/0.5/1 以外的值时 `resolve` 永远 `InvalidOOPrice` revert(`:465`),只能靠管理员 flag + 手动结算。
6. **`priceDisputed` 回调失败。** 注释说这是 `reset` 兜底的情形(`:238-240`)。
7. **NegRisk 不允许平局。** 注释明写 `:473`:"a tie is not a valid outcome when used with the `NegRiskOperator`"(构造参数 `_ctf` 在 NegRisk 部署时是 `NegRiskOperator`,`:57`)——见 [第 6 章](06-neg-risk.md)。Operator 侧拒绝 `[1,1]` 已实测:everything-solidity/prediction-market/test/NegRisk.t.sol::test_operator_reportPayouts_validation(`[1,1]`、`[0,0]`、长度不为 2 都 revert),forge 输出见 [合约实测报告](08-lab-report.md);"UMA 一侧 resolved 回滚、问题卡住"仍是读代码所得,未实测。
8. **Ignore 价格的重置没有次数上限。** `struct` 注释写"一个问题只能 reset 一次"(`IUmaCtfAdapter.sol:20`),但 `:423` 的 Ignore 路径不检查 `reset` 标志;已实测:DVM 连续两次返回 Ignore,适配器连续两次重发请求,没有被拒绝(`test_ignorePrice_resetHasNoCap`)。

</details>

## 一句话主旨

**UmaCtfAdapter 本身不判断对错:它让"挑战"替代"验证",第一次争议自动 reset、第二次才升级 DVM,最后把 0 / 0.5 / 1 翻译成 `[0,1]` / `[1,1]` / `[1,0]` 交给 CTF。**

## 你现在能做什么

- 看到一个预测市场,说得清它的结算时间可能是 2 小时还是数天,以及为什么;
- 判断一个问题措辞是否可能被判 0.5 平局,并在持仓和报价里留余量;
- 对接合约时知道该读什么、该处理哪些 revert,并能列出完整的测试路径。

## 通向哪篇

适配器里的价格语义在多结果市场里会撞上"不允许平局"的限制,下一步看 [第 6 章 NegRisk](06-neg-risk.md);想看这一章之外已经用 Foundry 实测过的部分,见 [合约实测报告](08-lab-report.md)。
