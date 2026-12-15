---
authors: [ivanzzeth]
created: 2026-12-15
status: stable
description: "合约实测报告(Foundry)"
---

# 合约实测报告

> 本报告配套 `everything-solidity/prediction-market/`(Foundry 工程)。本系列文档里每个带数字的例子,这里都用**真实合约源码**在本地链上跑了一遍,
> 并与文中的 Python 验算逐项对照。输出片段是 `forge test -vv` 的**原样输出**(只删了与本节无关的行)。
>
> **补充(UMA 适配器实测):** 本报告成稿时共 72 个测试。之后新增 `test/UmaAdapter.t.sol`(17 个,真实适配器源码 + 真实 OptimisticOracleV2 字节码,只把 DVM 换成替身),再新增 `test/SecurityHistory.t.sol`(7 个,复现已披露的鬼成交与审计问题,见 [09 合约安全](09-security-history.md)),全工程现为 **103 个测试全绿**;新增部分的内容见第 3 章与工程 README 的测试对照表。以下实测记录仍是那 72 个的原始输出。
>
> **结论先行:** 72 个测试全绿(0 失败);本系列 02、04、06、06b 里**所有数字与文中 Python 验算逐项一致,没有发现数值不一致**。
> 另有 5 处值得注明的源码实情,见第 6 节。

## 0. 环境与版本

| 项 | 值 |
| --- | --- |
| Foundry | forge 1.8.5 |
| ConditionalTokens | `conditional-tokens-contracts@eeefca6`(v1.0.3),solc **0.5.10**(npm soljson 编译,optimizer runs=200)→ `vm.deployCode` 部署;runtime 14771 字节 |
| CTFExchange | `ctf-exchange@ed5c770`,solc 0.8.15 |
| NegRiskAdapter / Operator | `neg-risk-ctf-adapter@f78b35b`,solc 0.8.19 |
| FeeModule | `exchange-fee-module@1a3c31c`,solc 0.8.30 |
| 抵押品 | 自写 `MockUSDC`(6 位小数) |

官方源码**一行没改**。pragma 是精确版本 0.8.15 / 0.8.19 / 0.8.30,forge 经 svm 自动下载了原生 arm64 版本,没有兼容性问题。
0.5.10 在 Apple 芯片(无 Rosetta)上无法运行 solc 原生二进制,因此改用 npm 的 soljson 编译,见 `scripts/build-ctf.mjs`。
同一份脚本重编两次,artifact 的 md5 相同(可复现)。

## 1. 实验 1:ConditionalTokens(`test/CTF.t.sol`,20 个测试)

### 1.1 三个 ID(本系列 02 §4.1)

输入全部写死:oracle = Hardhat 公开账户 #1 `0x7099…79C8`,`questionId = keccak256("Will BTC close above 100000 USD on 2026-12-31 (UTC)?")`,
outcomeSlotCount = 2,抵押品 Polygon USDC.e `0x2791…4174`(只当地址常量)。

```text
== 输入(写死) ==
oracle        : 0x70997970C51812dc3A010C7d01b50e0d17dc79C8
collateral    : 0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174
outcomeSlots  : 2
questionId    :
0x0a1601da7e23582220259f848224b0b08597d70746ba6956b8cbdf0b45c13a92
== 输出 ==
conditionId:
0x34c87ef0559ed3e2a54f2372201196f7f80b430f78bbf9eb6a247726c7ef229b
collection(Yes,1):
0x0f7088d51b05cafd371c99bf287e5955c5f1c4c359b20b9b2575a05fc3467cf4
collection(No ,2):
0x1e262d3e1f0a94055c3cd82d3d40253e8982158bc5841f68dc5823478d056637
positionId(Yes) =
0xd776dc53ce64ace9c117dda7b43c1aa218e87262cc8bd9b93f3fc17c30cbdd9c
positionId(No ) =
0x0bda319e877d7794c722b6bc9ff43302bc6b5cda1bb365486415566beef52588
```

官方 developer-guide 的已知向量与嵌套顺序无关:

```text
(A|B) collectionId:
0x229b067e142fce0aea84afb935095c6ecbea8647b8a013e795cc0ced3210a3d5
```

```text
Yes1&Yes2 先1后2:
0x19317c9d40be51b8822edc5a1db7cdc888baf768bfe2a5ed8a4f39f2858fad8b
Yes1&Yes2 先2后1:
0x19317c9d40be51b8822edc5a1db7cdc888baf768bfe2a5ed8a4f39f2858fad8b
相等: true
positionId(Yes1&Yes2) =
0x825a919260c362d07a9444acb2dab8e23ee5552282a3a1cb88700ad88a63f33f
```

### 1.2 split / merge / 赎回算术(本系列 02 §4.3-4.4)

```text
(mockUSDC 抵押) positionId(Yes) =
0xc081174b4158dfa50d5fc508a0e2b9c1d1f6a58ab3d23683cc0693976bbfa9cd
(mockUSDC 抵押) positionId(No ) =
0xf0d20274add17b93411087e62798b3f65ac3ac5a5ae5b9e615aa917dd2b65ce9
split 1 USDC 后: Yes=1000000 No=1000000 USDC=0
CTF 合约持有 USDC: 1000000
merge 后: Yes=0 No=0 USDC=1000000
```

赎回表(`redeemPositions` 返回的是抵押品增量,单位 1e-6 USDC;100 USDC = 100000000):

```text
[1,1]  持100 Yes -> 50000000 ; 持100 No -> 50000000
[3,1]  持100 Yes -> 75000000 ; 持100 No -> 25000000
[1,0]  Yes -> 100000000 ; No -> 0
[0,1]  Yes -> 0 ; No -> 100000000
```

```text
[1,1,1] 持 100 个原始单位 -> 33 (33,向下取整)
[1,1,1] 持 100 USDC (1e8 单位) -> 33333333 (= 33.333333 USDC)
灰尘(留在 CTF 合约里): 1
```

多结果(三结果 A/B/C):

```text
第二步后: (A|B)=0 A=100 B=100
          C=100  CTF 里抵押仍是 100
[1,1,0] 持 100 A -> 50
[1,0,0] (A|B)->100, (C)->0
```

### 1.3 负面用例与边界项(02 §6)

`partition=[1]`、`[1,1]`、越界/0/全集 indexSet、无父头寸只切子集、非 oracle 报结果、重复报、全 0 报、未结算赎回、重复 prepare——全部 `vm.expectRevert` 断言了**原文 revert 字符串**
(`got empty or singleton partition`、`partition not disjoint`、`got invalid index set`、`condition not prepared or found`、`payout denominator already set`、`payout is all zeroes`、
`result for condition not received yet`、`condition already prepared`)。`partition` 只传 `[1]` 会直接 revert、而不是什么也不发生(02 §8),已由实测证实。

`(1<<256)-1` 回绕为全 1、可用(02 §6 第 6 点),实测如下:

```text
256 槽: prepare / 两段掩码 split / merge 均成功;257 槽 revert 'too many outcome slots'
```

### 1.4 对照表

| 项 | 文中 Python | forge 实测 | 结论 |
| --- | --- | --- | --- |
| questionId | `0x0a1601da…3a92` | 同 | 一致 |
| conditionId | `0x34c87ef0…229b` | 同 | 一致 |
| collection(Yes,1) | `0x0f7088d5…7cf4` | 同 | 一致 |
| collection(No,2) | `0x1e262d3e…6637` | 同 | 一致 |
| positionId(Yes) | `0xd776dc53…dd9c` | 同 | 一致 |
| positionId(No) | `0x0bda319e…2588` | 同 | 一致 |
| Yes1&Yes2 先1后2 / 先2后1 | `0x19317c9d…ad8b`(两者相等) | 同,相等 | 一致 |
| positionId(Yes1&Yes2) | `0x825a9192…f33f` | 同 | 一致 |
| (A\|B) 官方向量 | `0x229b067e…a3d5` | 同 | 一致 |
| [1,1] 持 100 | 50 / 50 | 50 / 50 | 一致 |
| [3,1] 持 100 | 75 / 25 | 75 / 25 | 一致 |
| [1,0] / [0,1] | 100 / 0 与 0 / 100 | 同 | 一致 |
| [1,1,1] 持 100 份(原始单位) | 33 | 33 | 一致(100 USDC 时为 33.333333,三份合计留 1 单位灰尘) |
| [1,0,0] 持 100 (A\|B) / (C) | 100 / 0 | 100 / 0 | 一致 |
| [1,1,0] 持 100 (A) | 50 | 50 | 一致 |
| 三结果先拆 [3,4] 再拆 [1,2] | 烧 (A\|B)、铸 A 与 B,抵押不动 | (A\|B)=0 A=100 B=100,抵押仍 100 | 一致 |

## 2. 实验 2:CTFExchange(`test/Exchange.t.sol`,27 个测试)

价格约定:价格 = 付出 ÷ 得到(买单)或 得到 ÷ 付出(卖单);USDC 与头寸都是 6 位小数。`matchOrders` 的**第一个参数是 taker**(04 §8),实测同样如此。

### 2.1 EIP-712:domain separator 与 order hash(04 §4.6)

用文中的输入(chainId 137、Polygon 主网 Exchange 地址 `0x4bFb…982E`)在 Solidity 里纯计算,与 Python 逐项对拍:

```text
== 文中输入: chainId=137, verifyingContract=0x4bFb...982E ==
domainSeparator:
0x1a573e3617c78403b5b4b892827992f027b03d4eaf570048b8ee8cdd84d151be
ORDER_TYPEHASH:
0xa852566c4e14d00869b6db0220888a9090a13eccdaea03713ff0a3d27bf9767c
structHash:
0xffca6035f86aac6a6cd1baafcea3171071970bc0acf146030bd8e6d8466ec92a
orderHash:
0x1b7bba065290368b9c111ec3ba3b7848182cca722ed3f17a14309032f77127e5
vm.sign 签名 r:
0x07c1c61aed22a7469096eef393918b5c95dc13e7c6f72ac0986f8208d8113491
s:
0x59091618b8e1cea01a2a3196e6fabd2ef21d6df72da1be6c7030add1608fcb03
v: 28
文中 Python 签名 r:
0xab9e519683554e6d3cdc8e7ef260d565657268593700fd64ce3c17f64e301a0f
chainId=56 的 orderHash:
0xd15398cc3aba0fa5ff4c409b51a3d5493ebcf7b98cd7e13b5b0d621274ec4d32
```

真合约(本地 chainId 31337、新部署的 exchange 地址)的 domain separator 与文中订单的 hash,并断言它等于 EIP-712 公式:

```text
本地测试链 chainId: 31337
exchange 地址: 0x3Ede3eCa2a72B3aeCC820E955B36f38437D01395
exchange.domainSeparator():
0xc5e301b8aeade6d9d1328b511a9e2fa8eea623209a6c4c7e6ec9e625469d7157
exchange.hashOrder(文中订单):
0xc2ce1baa92daa13fb89846d9704c2f167e9c932eadec17b3f1e48c99fb0cc055
```

**签名字节**:同一个 orderHash,`vm.sign(0xB0B, hash)` 给出的 (r,s,v) 与文中 Python 的不同(两边选的随机数 k 不同)。
这**不是不一致**:测试里把文中 Python 的那组签名直接丢进 EVM `ecrecover`,同样还原出 maker `0x0376…473c`;`vm.sign` 的签名也能。

### 2.2 NORMAL(买 vs 卖)

alice 挂买单 0.40 买 100 份 A(付 40 USDC);bob 主动卖 100 份,最低 0.30。按挂单价 0.40 成交,bob 多得的 10 USDC 是价格改善。

```text
[NORMAL 前]
  alice   : USDC=40.000000  A=0.000000  A'=0.000000
  bob     : USDC=0.000000  A=100.000000  A'=0.000000
  operator: USDC=0.000000  A=0.000000  A'=0.000000
  exchange: USDC=0.000000  A=0.000000  A'=0.000000
  CTF 合约持有 USDC=100.000000
alice 买价(1e18 缩放): 400000000000000000
bob   卖价(1e18 缩放): 300000000000000000
[NORMAL 后]
  alice   : USDC=0.000000  A=100.000000  A'=0.000000
  bob     : USDC=40.000000  A=0.000000  A'=0.000000
  operator: USDC=0.000000  A=0.000000  A'=0.000000
  exchange: USDC=0.000000  A=0.000000  A'=0.000000
  CTF 合约持有 USDC=100.000000
```

### 2.3 MINT(两个买单 → split)

alice 买 100 A @0.60,bob 买 100 A' @0.40,合计 1.00:交易所拿 100 USDC 去 CTF split。价格改善版 bob 愿付 0.65,退回 5。

```text
[MINT 前]
  alice   : USDC=60.000000  A=0.000000  A'=0.000000
  bob     : USDC=40.000000  A=0.000000  A'=0.000000
  operator: USDC=0.000000  A=0.000000  A'=0.000000
  exchange: USDC=0.000000  A=0.000000  A'=0.000000
  CTF 合约持有 USDC=0.000000
[MINT 后]
  alice   : USDC=0.000000  A=100.000000  A'=0.000000
  bob     : USDC=0.000000  A=0.000000  A'=100.000000
  operator: USDC=0.000000  A=0.000000  A'=0.000000
  exchange: USDC=0.000000  A=0.000000  A'=0.000000
  CTF 合约持有 USDC=100.000000
```

```text
[MINT 价格改善 后]
  alice   : USDC=0.000000  A=100.000000  A'=0.000000
  bob     : USDC=5.000000  A=0.000000  A'=100.000000
  operator: USDC=0.000000  A=0.000000  A'=0.000000
  exchange: USDC=0.000000  A=0.000000  A'=0.000000
  CTF 合约持有 USDC=100.000000
```

### 2.4 MERGE(两个卖单 → merge)

alice 卖 100 A @0.40,bob 卖 100 A' 最低 @0.50:交易所 merge 出 100 USDC,alice 得 40,bob 得 60(要价 50,多得 10)。

```text
[MERGE 前]
  alice   : USDC=0.000000  A=100.000000  A'=0.000000
  bob     : USDC=0.000000  A=0.000000  A'=100.000000
  operator: USDC=0.000000  A=0.000000  A'=0.000000
  exchange: USDC=0.000000  A=0.000000  A'=0.000000
  CTF 合约持有 USDC=200.000000
[MERGE 后]
  alice   : USDC=40.000000  A=0.000000  A'=0.000000
  bob     : USDC=60.000000  A=0.000000  A'=0.000000
  operator: USDC=0.000000  A=0.000000  A'=0.000000
  exchange: USDC=0.000000  A=0.000000  A'=0.000000
  CTF 合约持有 USDC=100.000000
```

每个撮合测试都断言:双方余额与份额变化、**抵押品守恒**(参与者 + 交易所 + CTF 合约持有的 USDC 之和不变)、**交易所事后不持有任何 USDC 或头寸**。

### 2.5 手续费(04 §4.5、06b)

买单收**份额**、卖单收 **USDC**;同一费率下,"买 A @p"与"卖 A' @(1-p)"折合价值相同。

```text
== 手续费 baseRate=200bps,100 份 ==
买 100 A  @0.50  fee=2.000000 个代币
卖 100 A' @0.50  fee=1.000000 USDC
买 100 A  @0.10  fee=2.000000 个代币
卖 100 A  @0.90  fee=0.200000 USDC
买 100 A  @0.90  fee=0.222222 个代币
卖 100 A' @0.10  fee=0.200000 USDC
买 100 A  @0.40  fee=2.000000 个代币
```

带费率的完整成交(两侧都签 200bps,成交价 0.40):

```text
[NORMAL + 200bps 费 后]
  alice   : USDC=0.000000  A=98.000000  A'=0.000000
  bob     : USDC=39.200000  A=0.000000  A'=0.000000
  operator: USDC=0.800000  A=2.000000  A'=0.000000
  exchange: USDC=0.000000  A=0.000000  A'=0.000000
  CTF 合约持有 USDC=100.000000
买方费 2.000000 份 A,按成交价 0.40 折合 0.800000 USDC;卖方费 0.800000 USDC => 两侧同价值(对称)
```

### 2.6 部分成交、取消、nonce、过期

```text
第1笔后 alice 买单: filledOrCancelled=false remaining=25000000
第2笔后 alice 买单: filledOrCancelled=false remaining=10000000
第3笔想吃 20 USDC > 剩余 10 USDC => revert MakingGtRemaining
吃完后: filledOrCancelled=true remaining=0
```

取消、`incrementNonce`、过期都按预期 revert(`OrderFilledOrCancelled` / `InvalidNonce` / `OrderExpired`);非 maker 取消 `NotOwner`;`feeRateBps > 1000` 报 `FeeTooHigh`。

### 2.7 签名类型

EOA 在全部撮合测试里使用。POLY_PROXY / POLY_GNOSIS_SAFE 用 `MockFactories.sol` 的工厂替身,交易所按 CREATE2 公式推导钱包地址(推导出的地址无代码,订单照样成交,头寸落在推导出的地址上):

```text
== POLY_PROXY ==
signer(EOA)           : 0xe05fcC23807536bEe418f142D19fa0d21BB0cfF7
proxyFactory          : 0xF62849F9A0B5Bf2913b396098F7c7019b51A820a
implementation        : 0x099491b6Eb6260dE651D57ffdb7A75412C5DB3Bd
CREATE2 推出的钱包地址: 0x00Fe9D5b8ED2D3b7aD75d59A88E3D0Ff2ED74984
POLY_PROXY 订单成交,头寸落在推导出的 proxy 钱包地址
```

```text
== POLY_GNOSIS_SAFE ==
signer(EOA)           : 0xe05fcC23807536bEe418f142D19fa0d21BB0cfF7
safeFactory           : 0x5991A2dF15A8F6A256D3Ec51E99254Cd3fb576A9
masterCopy            : 0x44a80E200423152191f63ac4c709ec8418c79932
CREATE2 推出的 Safe 地址: 0xf7bFd4Ca3bC4Cc9581266F98b7641b9B5E665Ff2
POLY_GNOSIS_SAFE 订单成交,头寸落在推导出的 Safe 地址
```

### 2.8 出错用例

全部用 `vm.expectRevert(<自定义错误选择器>)` 断言了**具体错误**:

| 场景 | 错误 |
| --- | --- |
| 用别人私钥签 / 签后篡改金额 / EOA 的 signer≠maker / 代理地址不匹配 | `InvalidSignature` |
| BUY 0.60 vs SELL 0.65;MINT 0.60+0.35;MERGE 0.45+0.60 | `NotCrossing` |
| 买 A vs 卖 A'(一买一卖却 tokenId 不同) | `MismatchedTokenIds` |
| 买 A vs 买 A(MINT 要互补,实际同 token) | `InvalidComplement` |
| taker 要 100 A、maker 只给 25 A | `TooLittleTokensReceived` |
| takerFill 超过自己签的 makerAmount;maker 吃超 remaining | `MakingGtRemaining` |
| 非 operator 调 matchOrders | `NotOperator` |
| 订单指定了 taker 却由别人成交 | `NotTaker` |
| 未登记的 tokenId(`validateOrder` 直接校验) | `InvalidTokenId` |

### 2.9 对照表

| 项 | 文中 Python | forge 实测 | 结论 |
| --- | --- | --- | --- |
| domainSeparator(chainId 137) | `0x1a573e36…51be` | 同 | 一致 |
| ORDER_TYPEHASH | `0xa852566c…767c` | 同 | 一致 |
| structHash | `0xffca6035…c92a` | 同 | 一致 |
| orderHash | `0x1b7bba06…27e5` | 同 | 一致 |
| chainId 56 的 orderHash | `0xd15398cc…4d32` | 同 | 一致 |
| 0xB0B 派生地址 | `0x0376…473c` | 同 | 一致 |
| 签名 (r,s,v) | `0xab9e5196…` | `0x07c1c61a…`(不同) | **字节不同但都合法**:Python 那组在 EVM 里 `ecrecover` 也还原出 maker(随机数 k 不同) |
| MINT 0.60/0.40 | (文中用 0.5/0.5 的 50 份例子) | alice +100 A、bob +100 A',100 USDC 锁进 CTF | 一致(同一机制,换了数) |
| MINT 价格改善 0.65+0.40 | 退 5 | bob 退回 5.000000 | 一致 |
| MERGE | alice/bob 各得 25(0.5/0.5 例) | 本报告用 0.40/0.50:alice 40、bob 60 | 机制一致 |
| 费率表 200bps | 2 / 1 / 2 / 0.2 / 0.222222 / 0.2 | 同 | 一致 |
| 部分成交 remaining | 25 → 10 → 第 3 笔 `MakingGtRemaining` | 25000000 → 10000000 → revert | 一致 |
| 买 100 份 @0.40、200bps | 2 份 | 2.000000 份 | 一致 |

## 3. 实验 3:NegRiskAdapter(`test/NegRisk.t.sol`,20 个测试)

### 3.1 ID 编码(06 §3.1)

```text
oracle = 0x1111..1111, feeBips = 0, metadata = 'US-president'
marketId:
0x48a8e31b491494f78cdd1d84f03de82be4f0b7ffc6c495689cf045c7bf9ae200
question A questionId:
0x48a8e31b491494f78cdd1d84f03de82be4f0b7ffc6c495689cf045c7bf9ae200
  末字节(questionIndex) = 0
question B questionId:
0x48a8e31b491494f78cdd1d84f03de82be4f0b7ffc6c495689cf045c7bf9ae201
  末字节(questionIndex) = 1
question C questionId:
0x48a8e31b491494f78cdd1d84f03de82be4f0b7ffc6c495689cf045c7bf9ae202
  末字节(questionIndex) = 2
NO_TOKEN_BURN_ADDRESS: 0xa5Ef39C3D3e10d0B270233af41CaC69796B12966
```

第 255 个问题可以建,第 256 个 `prepareQuestion` 算术溢出 revert——06 §3.1 由推导得出该上限,此处链上实测证实:

```text
第 255 个问题成功,第 256 个 prepareQuestion => revert(算术溢出),与推导一致
```

### 3.2 convertPositions 转换表(06 §4.1,amount=100 USDC)

```text
== 三个候选人 A/B/C,amount = 100 USDC,feeBips = 0 ==
[转换前] U 持有 NO(A) x100
  USDC = 0.000000
  NO(A)  = 100.000000
[转换后 indexSet=0b001] NO(A) -> 
  USDC = 0.000000
  YES(B) = 100.000000
  YES(C) = 100.000000
[转换后 indexSet=0b011] NO(A)+NO(B) -> 
  USDC = 100.000000
  YES(C) = 100.000000
[转换后 indexSet=0b111] NO(A)+NO(B)+NO(C) -> 
  USDC = 200.000000
```

转换后 Adapter 自己不留任何条件代币、也不留 WCOL(`_assertAdapterEmpty`);用户交出的 NO 进入 `NO_TOKEN_BURN_ADDRESS`。

### 3.3 手续费(06 §4.3)

```text
[feeBips=100] 用户 U
  USDC = 99.000000
  YES(C) = 99.000000
[feeBips=100] Vault
  USDC = 1.000000
  YES(C) = 1.000000
```

另测了向下取整:`amount=99 原始单位、feeBips=100` 时 `fee = floor(99*100/10000) = 0`,用户全拿。

### 3.4 四种结局:转换前后的兑付对比(06 §4.2)

每个结局各开一个快照:U 持 NO(A)×100(M 持 YES(A)×100),报告结果后**所有人赎回**,再读 U 的 USDC 与 WCOL 合约里剩余的真 USDC。

```text
== U 持 NO(A)x100:原样持有 vs 转成 YES(B)+YES(C) ==
A wins: 原样持 NO(A) -> 0.000000 | 转换后 -> 0.000000 | WCOL 剩余真 USDC(转换后) = 0.000000
B wins: 原样持 NO(A) -> 100.000000 | 转换后 -> 100.000000 | WCOL 剩余真 USDC(转换后) = 0.000000
C wins: 原样持 NO(A) -> 100.000000 | 转换后 -> 100.000000 | WCOL 剩余真 USDC(转换后) = 0.000000
nobody wins: 原样持 NO(A) -> 100.000000 | 转换后 -> 0.000000 | WCOL 剩余真 USDC(转换后) = 100.000000
```

无人赢时:转换前持 NO(A)=100,转换后=0,100 USDC 永久滞留在 WCOL 里——与 06 及 `docs/NegRiskAdapter.md:78` 一致。

### 3.5 N=10 的资金占用

```text
[N=10, 十个 NO 全换] 用户
  USDC = 900.000000
不转换: 占用 895 USDC 直到全部结算后回收 900(profit 5)
转换后: 立刻回收 900 USDC => 净占用 = 895 - 900 = -5(即刻锁定利润,0 占用)
```

```text
N=10:NO(A) x100 -> 持有的 YES 种类 = 9
```

价格(0.895 / 1.05)不属于合约,是 06 §0 的算例;合约侧实测的是"十个 NO 全换,立刻拿回 (N-1)×100 = 900 USDC"。

### 3.6 NegRiskOperator:flag / emergencyResolve 的权限与延时(06 §3.6)

`NegRiskOperatorTest`(8 个测试),全以真实源码为准:

| 行为 | 实测 |
| --- | --- |
| `DELAY_PERIOD` | **0**(代码常量;仓库 `docs/NegRiskOperator.md` 仍写"1 小时",以代码为准) |
| UMA 上报后 `resolveQuestion` | 无权限限制,**同一区块**任何人可调成功 |
| `reportPayouts` | 仅 oracle;`[1,1]`、`[0,0]`、长度≠2、未知 requestId、重复上报都 revert |
| `flagQuestion` / `unflagQuestion` | `onlyAdmin`;被 flag 的问题 `resolveQuestion` 报 `OnlyNotFlagged` |
| `emergencyResolveQuestion` | `onlyAdmin`;必须已 flag;**flag 后同一区块即可**;完全不看 UMA 是否上报过 |
| 两个问题都判 YES | 第二个 `resolveQuestion` 报 `MarketAlreadyDetermined` |
| `setOracle` | 只能一次、只能 admin |

### 3.7 对照表

| 项 | 文中 Python | forge 实测 | 结论 |
| --- | --- | --- | --- |
| marketId(oracle=0x11…11, fee=0, "US-president") | `0x48a8e31b…e200` | 同 | 一致 |
| questionId 末字节 A/B/C | 0 / 1 / 2 | 0 / 1 / 2 | 一致 |
| NO_TOKEN_BURN_ADDRESS | `0xa5ef39c3…2966` | `0xa5Ef39C3…2966` | 一致 |
| NO(A) 转换 | USDC 0;YES(B)=YES(C)=100 | 同 | 一致 |
| NO(A)+NO(B) | 100 USDC + YES(C)=100 | 同 | 一致 |
| 三个 NO | 200 USDC | 同 | 一致 |
| feeBips=100 | 用户 99/99,Vault 1/1 | 同 | 一致 |
| 四种结局(原样 / 转换后 / WCOL 剩余) | A:0/0/0;B:100/100/0;C:100/100/0;无人:100/0/100 | 同 | 一致 |
| N=10,1 个 NO → YES 种类 | (Python 数到 10,含自己持有的 YES(A)) | 9 | 一致(口径:本测试把 YES(A) 先转走,Python 没转;转换产出 9 个) |
| 问题数上限 | 255(推导) | 255,第 256 个溢出 | 实测证实 |

## 4. 实验 4:FeeModule(`test/FeeModule.t.sol`,5 个测试)

FeeModule 作为 Exchange 的 operator,手续费先打到它;它按"运营方意图费"把多收的退回下单人。CTFExchange(0.8.15)与 FeeModule(0.8.30)不能同编译单元,测试用 `deployCode("CTFExchange.sol:CTFExchange")` 部署真交易所。

```text
买 100 份 @0.40,签名费率 200bps,意图费 1.5:
  Exchange 先收 2.000000 份;退给 alice 0.500000 份;FeeModule 净收 1500000
  alice 最终持有 A = 98500000
```

```text
意图费 2.5 > 签名上限 2.0 => 退款 0,实收仍封顶 2.0:FeeModule 净收 2000000
```

```text
卖 100 份 @0.70,200bps:Exchange 收 0.6 USDC,意图费 0.4 => 退 0.2
  bob 实得 USDC = 69600000 (70 - 0.6 + 0.2 = 69.6);FeeModule 净收 400000
```

| 项 | 文中 06b | forge 实测 | 结论 |
| --- | --- | --- | --- |
| 买 100 份 @0.40,200bps,意图费 1.5 | 收 2.0 / 退 0.5 / 净收 1.5 | FeeModule 净收 1.500000,alice 98.5 份 | 一致 |
| 意图费 0 | 退 2.0 / 净收 0 | 净收 0,alice 100 份 | 一致 |
| 意图费 2.5(高于签名) | 退 0 / 净收 2.0(封顶) | 净收 2.000000 | 一致 |
| 卖 100 份 @0.70,200bps,意图 0.4 | 收 0.6 / 退 0.2 / 净收 0.4 | bob 实得 69.6,FeeModule 净收 0.4 | 一致 |

## 5. 数值对照结论

**全部数值与验算一致。** ECDSA 签名字节(见 2.1、2.9)是同一个 hash 的另一组合法签名,两组都能还原出 maker。

## 6. 源码实情

1. **neg-risk 仓库钉住的 submodule 比各独立仓库的当前版本老**,已取到并 diff。
   `ctf-exchange@2745c30`(neg-risk 用)→ `ed5c770`(本工程用):`SignatureType` 少了 `POLY_1271`(只有 EOA / POLY_PROXY / POLY_GNOSIS_SAFE 三种),`Signatures.sol` 少 1271 校验。
   `exchange-fee-module@9abb8cd`(neg-risk 用)→ `1a3c31c`:旧版 `matchOrders(takerOrder, makerOrders, takerFillAmount, makerFillAmounts, makerFeeRate)` 只有一个 `makerFeeRate`,
   没有 `takerReceiveAmount` / `takerFeeAmount` / `makerFeeAmounts`,也没有 `Collector`。因此"NegRisk 版 Exchange / FeeModule"实际部署的是更老的接口,06b 描述的新版 `matchOrders` 七参数签名不能直接套到 NegRisk 部署上。
2. **taker 卖单的手续费按"实际成交价"算,不是按签名价**:`test_fee_normal_200bps` 里 bob 签的最低价是 0.30,实际成交 0.40,费 = 200bps × min(0.4,0.6) × 100 = **0.8 USDC**(若按签名价 0.30 会是 0.6)。
   原因:`_matchOrders` 先 `_updateTakingWithSurplus` 把 `taking` 更新为交易所实际收到的数,再 `calculateFee`。04 §4.5 的费率表按挂单价计算;存在价格改善时,按实际成交价计算的数字会不同。
3. **`matchOrders` 的校验顺序**:taker 的代币先被转进交易所,**之后**才校验 maker。所以"taker 余额不够"(ERC1155 `SafeMath: subtraction overflow`)会先于 maker 的 `MakingGtRemaining` 触发;
   买 12345(未登记)vs 卖 A 时先撞 `MismatchedTokenIds` 而不是 `InvalidTokenId`。错误清单的顺序以此为准。
4. **02 §6 的两个结论已由实测证实**:256 槽(`1<<256` 回绕为全 1)可用;NegRisk 问题数上限 255(第 256 个溢出)。
5. **`DELAY_PERIOD = 0` 的实际含义**:`flagQuestion` 后同一区块 admin 即可 `emergencyResolveQuestion`,不经 UMA。这是 NegRisk 版最大的信任点(06 §3.6 有讨论,此处给出可运行的证据)。

## 7. 完整输出

`cd prediction-market && forge test -vv 2>/dev/null`:

```text
Ran 8 tests for test/NegRisk.t.sol:NegRiskOperatorTest      8 passed
Ran 20 tests for test/CTF.t.sol:CTFTest                      20 passed
Ran 5 tests for test/FeeModule.t.sol:FeeModuleTest          5 passed
Ran 27 tests for test/Exchange.t.sol:ExchangeTest           27 passed
Ran 12 tests for test/NegRisk.t.sol:NegRiskTest             12 passed
Ran 5 test suites: 72 tests passed, 0 failed, 0 skipped (72 total tests)
```
