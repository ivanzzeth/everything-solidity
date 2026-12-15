---
authors: [ivanzzeth]
created: 2026-12-15
status: stable
description: "ConditionalTokens 框架:拆分与合并、分子除以分母的赎回算术、三层 ID,带可玩的账户模拟器"
---

# ConditionalTokens 框架:100 块钱怎么变成"一整套结果代币"

> 源码:`prediction-market/lib/conditional-tokens-contracts`(v1.0.3,`pragma solidity ^0.5.1`)。下文行号默认指 `contracts/ConditionalTokens.sol`,`CTHelpers.sol` 与 `ERC1155/ERC1155.sol` 会写全名。

## 钩子:你买的那个 token 到底是什么

你在预测市场花 60 USDC 买了 100 个 "Yes"。钱去哪儿了?那 100 个 Yes 是什么?如果最后"Yes"没赢,它们为什么刚好值 0?如果出现平局,它们又为什么值 0.5?

链上你只会看到一个 ERC-1155 的 `tokenId = 0xd776…dd9c`。它是两层 keccak 外加一次椭圆曲线运算的结果,只能正着算、不能反着查。它背后到底是哪个问题的 Yes?只能靠事件建索引。

这一篇就拆这个合约(ConditionalTokens,简称 CTF,Conditional Token Framework 的缩写)。读完你会明白:**钱是怎么被"拆"成结果代币的、怎么"合"回来、结算时按什么算术分钱**,以及它用哪三个 ID 给每个代币上户口。

## 一、先看钱:拆分 split 与合并 merge

### 带数字走一遍:100 USDC 的一次来回

市场问题:"BTC 年底会不会涨到 10 万?"有两个结果,Yes 和 No。你有 100 USDC。

1. **拆分(split)**:你把 100 USDC 交给合约。合约把它锁起来,同时给你 **100 个 Yes 和 100 个 No**。
2. 你的账:钱包 0 USDC,合约里锁着 100 USDC,你手里 100 Yes + 100 No。
3. **合并(merge)**:你把 100 Yes 和 100 No 一起还给合约,合约烧掉它们,退你 100 USDC。回到起点。

```mermaid
flowchart LR
  W["钱包<br/>100 USDC"] -->|"split 100"| V["合约金库<br/>锁定 100 USDC"]
  V -->|"铸造"| T["你手里<br/>100 Yes + 100 No"]
  T -->|"merge 100<br/>烧掉一整套"| V
  V -->|"退回"| W
```

为什么一套 Yes + No 刚好值 1 USDC?因为不管结局如何,两个里**恰有一个**兑付 1 USDC、另一个兑付 0(平局的情形在下一节)。所以"一整套"在任何结局下都值同样多的钱,合约才敢放心收 1 USDC、铸一套。

> 类比到此为止:"拆分"像把 100 元换成一张 Yes 券加一张 No 券。成立的地方是:一套券总值恒定,还能换回。会误导的地方:现实里的券不会在结算后按比例变成零碎的分数,而这里会(下一节的平局)。

两条要记住的规则:

- **split 要花钱,merge 会还钱,而且 merge 不依赖预言机**,结算前后随时能做。
- **持有完整的一套,就永远能拿回本金**,即使预言机迟迟不报结果。

## 二、结算:预言机怎么宣布、代币怎么兑现

预言机(oracle,负责宣布结果的那个地址)用一个**分子向量**宣布结果。例如二元市场:

- `[1,0]`:Yes 赢
- `[0,1]`:No 赢
- `[1,1]`:平局

每个代币的赎回公式只有一条:

**赎回额 = 你的余额 × 该结果的分子 ÷ 分母(分母 = 所有分子之和),向下取整**

### 带数字走一遍:持 100 个代币

| oracle 报告 | 分母 | 持 100 Yes | 持 100 No |
|---|---|---|---|
| `[1,0]` Yes 赢 | 1 | 100 × 1 / 1 = 100 | 100 × 0 / 1 = 0 |
| `[0,1]` No 赢 | 1 | 0 | 100 |
| `[1,1]` 平局 | 2 | 100 × 1 / 2 = 50 | 50 |
| `[3,1]` 部分赔付 | 4 | 100 × 3 / 4 = 75 | 100 × 1 / 4 = 25 |

每一行 Yes 和 No 合计仍是 100,这就是为什么抵押品刚好够分。

> 实测:everything-solidity/prediction-market/test/CTF.t.sol::test_redeem_equalSplit_1_1、test_redeem_partial_3_1、test_redeem_winnerTakesAll(`[1,1]`→50/50、`[3,1]`→75/25、`[1,0]`/`[0,1]`→100/0),forge 输出见 [合约实测报告](08-lab-report.md)。

### 三个结果与"灰尘"

三结果市场(A、B、C),预言机报 `[1,1,1]`,三方打平。分母 = 3。你持 100 个 A:100 × 1 / 3 = 33.33…,**向下取整得 33**。

假设你拆了 100 份,A、B、C 各 100,全部赎回:33 + 33 + 33 = 99。合约里剩 1 个单位,这个零头叫"灰尘(dust)",永远留在合约里,而不是多发给你。向下取整保证合约**永远不会多付**。

按真实精度看(USDC 的最小单位 1e-6):100 USDC = 1e8 个单位,每份得 33333333 单位 = 33.333333 USDC,三份合计留 1 个单位。

> 实测:everything-solidity/prediction-market/test/CTF.t.sol::test_redeem_threeOutcomes_1_1_1(原始单位 33;按 100 USDC = 1e8 单位算是 33.333333 USDC,三份合计留 1 个单位的灰尘在合约里),forge 输出见 [合约实测报告](08-lab-report.md)。

```mermaid
flowchart LR
  A["prepareCondition<br/>开一个条件,定下有几个结果"] --> B["split / merge<br/>钱与代币互换,随时可做"]
  B --> C["reportPayouts<br/>预言机一次性写分子"]
  C --> D["redeemPositions<br/>余额 x 分子 / 分母,向下取整"]
  B -->|"持有完整一套,随时 merge 取回抵押"| B
```

## 三、三层"身份证":代币怎么上户口

每个结果代币要有一个全局唯一的编号。CTF 用三层 ID 逐层叠出来:

| 层 | 回答的问题 | 例子 |
|---|---|---|
| `conditionId` 条件 | 谁来判?判哪个问题?有几个选项? | "oracle=0x7099…,问题=BTC>10万,2 个选项" |
| `collectionId` 结果集合 | 哪几个选项算"赢"? | "Yes" = 槽0;"A 或 B" = 槽0 和槽1 |
| `positionId` 头寸 | 用哪种抵押品兑现? | "以 USDC 为抵押的 Yes",这才是能转账的 ERC-1155 tokenId |

"哪几个选项算赢"用**位掩码**(indexSet)表示:槽 j 对应第 j 位。Yes=槽0=`0b01`=1,No=槽1=`0b10`=2;三结果时 A=1、B=2、C=4,"A 或 B"=`0b011`=3。

```mermaid
flowchart LR
  O["oracle 地址"] --> C["conditionId"]
  Q["questionId"] --> C
  N["outcomeSlotCount"] --> C
  C --> K["collectionId"]
  I["indexSet 位掩码"] --> K
  PA["parentCollectionId 可为 0"] -->|"椭圆曲线点加"| K
  K --> PO["positionId"]
  T["collateral 抵押 ERC-20"] --> PO
  PO --> E["ERC-1155 tokenId"]
```

同一个 collection 配不同抵押品是**不同**头寸,互不兼容。

> 类比到此为止:这不是"身份证→户口→银行卡"那种层级包含关系。`collectionId` 之间还能**跨条件相加**(椭圆曲线,折叠块里有推导),形成一张有向无环图(DAG),而不是一棵树。

## 四、动手玩:一个会守恒的账户

下面模拟一个账户:你有 100 USDC,可以选 2 个或 3 个结果。试着拆分、合并、让预言机宣布结果,再赎回。右上方的守恒校验会一直告诉你钱总量变没变。

```interactive type="ctf-split-merge-lab"
```

试一试:

1. 选 2 个结果,拆 40 份。应该看到 Yes、No 各 40,钱包剩 60,合约锁 40,"钱包 + 抵押"仍是 100 / 100。
2. 选 3 个结果,拆 100 份,预言机宣布"三方平局 [1,1,1]",再点赎回。你会拿回 99,合约里留 1,正是上面的灰尘。
3. 结算后再宣布一次结果,会被拒绝(只能报一次),但点 merge 依然成功:取回抵押不依赖预言机。

## 五、应用:能用在哪儿

### 金融与投资:一整套 = 1 USDC 带来的套利

因为一套 Yes + No 恒值 1 USDC,两个代币的市场价之和被"拉向 1"。偏离就有人套利(下面忽略手续费与滑点):

- **和小于 1**:Yes 卖 0.62、No 卖 0.35,合计 0.97。买 100 套花 97 USDC,merge 取回 100 USDC,赚 3 USDC。
- **和大于 1**:Yes 买 0.65、No 买 0.38,合计 1.03。split 100 USDC 得 100 套,两边卖出共得 103 USDC,赚 3 USDC。

做市商也用 split 备货:拆 1000 USDC 手里就同时有 1000 Yes 和 1000 No,两边都能挂单。比如把 1000 Yes 以 0.6 卖掉得 600 USDC,手里剩 1000 No,净成本 1000 - 600 = 400,相当于以 0.40 持有 No。

再看一次平局下的盈亏:你以 0.3 买了 100 个 No,花 30 USDC。若预言机报 `[1,1]`,赎回 50,净赚 20。

### 软件工程:对接与测试

- **没法反查 tokenId**:链上只有 `0xd776…dd9c`,你得监听 `ConditionPreparation` 等事件,自己建"tokenId → 市场/结果"的索引。
- **精度测试**:对接赎回时,别用浮点。用最小单位的整数算,并断言"三结果打平时合计比抵押少 1 个单位"这类灰尘行为。
- **状态机**:合约靠两个映射当状态:分子数组长度非 0 表示"已 prepare",分母非 0 表示"已结算"。写客户端时按这两个状态判断能做什么操作。

## 六、更深一层(折叠,想看再点)

<details>
<summary>推导:三层 ID 为什么这么设计(conditionId / indexSet / collectionId 椭圆曲线 / positionId)</summary>

### 2.1 conditionId:把"谁有权报结果"写进身份里

要求:(1) 同一个问题可由不同 oracle 各开一个条件,互不干扰;(2) oracle 报结果时不用我们再维护一张"谁可以报"的权限表。

做法:`conditionId = keccak256(abi.encodePacked(oracle, questionId, outcomeSlotCount))`(`CTHelpers.sol:10-12`)。`reportPayouts` 重算 ID 时用的是 **`msg.sender`**(`:82`,源码注释 "the oracle is enforced to be the sender because it's part of the hash")——不是 oracle 本人调用,算出来的 ID 就找不到已准备的条件(`:83` revert)。**权限控制被"编码进哈希"了。**`outcomeSlotCount` 也进哈希,所以 `[Yes,No]` 与 `[A,B,C]` 即使 questionId 相同也是两个条件。`questionId` 怎么来合约不管,通常是问题文本的哈希(UMA 适配器里是 `keccak256(ancillaryData+创建者)`,见第 3 章)。

### 2.2 indexSet:用位掩码表示"赢的集合"

槽 j 对应第 j 位(从最低位开始):Alice=0b001=1,Bob=0b010=2,Carol=0b100=4;"Alice 或 Bob"=0b011=3。为什么用位掩码?因为后面要做的全是**集合运算**,位运算一条指令:

- 整个条件的"全集":`fullIndexSet = (1 << n) - 1`(`:117`)
- 检查一组 indexSet 两两不相交:`(indexSet & freeIndexSet) == indexSet`(`:126`)——注意这是"**indexSet 是 free 的子集**",不是"有交集";然后 `freeIndexSet ^= indexSet`(`:127`)把用掉的位清零
- 赎回时算一个集合的分子:对每个 `j`,若 `indexSet & (1 << j) != 0` 就累加 `payoutNumerators[j]`(`:234-238`)
- 256 位整数 ⇒ **最多 256 个槽**(`:66-67`)

### 2.3 collectionId:为什么偏偏是椭圆曲线

目标:给"条件1 的 Yes **且** 条件2 的 Yes"一个 32 字节 ID。硬要求有三条:

1. **顺序无关**:先按条件1拆再按条件2拆,和反过来拆,必须得到**同一个** token,否则同一个头寸会碎成两种互不可换的 token,流动性被劈开。
2. **抗碰撞**:攻击者不能凑出一个"伪造的集合 ID",它拆开后恰好撞上别人的真头寸。
3. **定长**:塞得进一个 `bytes32`。

逐个淘汰候选方案:

| 方案 | 顺序无关? | 抗碰撞? | 结论 |
|---|---|---|---|
| 嵌套 keccak:`h(h(c1,A), c2)` | 否 | 是 | 违反 1 |
| 异或 / 模 2^256 加法:`h(c1,A) + h(c2,X)` | 是 | **否** | 违反 2:广义生日攻击能找到一组哈希和相同 |
| 椭圆曲线点加:把每个 `h(c,indexSet)` 映射成曲线上的点,点相加 | 是(群是交换的) | 是(离散对数难 ⇒ ECMH) | **采用** |

"否"这一格不是推测,是**真被审计打出来的**:`docs/audit/AuditReport-ConditionalTokens.md` 的问题 2(AdHash 易受广义生日攻击,critical)就是原因;问题 1 给出了具体伪造:取 `forged = h(c,1) − h(c,2)`,则 `forged + h(c,2) = h(c,1)`,即"一个不存在的父集合拆开后能撞出真正的赢家头寸"。官方 developer-guide 里也有一句警告:不用 XOR 和截断加法,因为 *vulnerable to collisions via a generalized birthday attack*。修复就是换成**椭圆曲线多重集哈希(ECMH)**,即现在的 `getCollectionId`。

`getCollectionId(parent, conditionId, indexSet)`(`CTHelpers.sol:392-424`)分三步:

1. **哈希到曲线(try-and-increment)**:`x = keccak256(conditionId, indexSet)`;循环 `x += 1`(模基域 P),算 `x³+3`,开平方;**平方回去不等于原值就说明这个 x 不在曲线上,继续 +1**(`:397-401`)。曲线是 alt_bn128 的 G1(`y² = x³ + 3`,`B=3`,`P=2188…8583`)。哈希最高位被借来当"选哪个 y"的标志(`:394`、`:402-403`)。
2. **有父集合就解压再点加**:父 ID 的低 254 位是 x,第 254 位是 y 的奇偶(`:407-408`),还原成点,用 **`address(6).staticcall`**(EIP-196 的 `ecadd` 预编译)相加(`:415`)。
3. **压缩回 32 字节**:x 只占 254 位,空出的高位里把第 254 位设成 y 的奇偶(`:420-421`)。

三个性质都落地了:点加满足交换律 ⇒ 顺序无关;ECMH ⇒ 抗碰撞;x 坐标 + 1 位奇偶 ⇒ 32 字节。

**一个容易搞错的点**:`indexSet` 之间**没有**加性。(A) 与 (B) 的点相加**不等于** (A|B) 的点——每个 `(conditionId, indexSet)` 都是独立哈希到曲线上的。加法只发生在**不同条件**的集合之间(父 + 子)。所以"把 A、B 合并成 A|B"靠的是 merge/split 的销毁与铸造,不是 ID 运算。

### 2.4 positionId:把抵押品并进来

`positionId = keccak256(abi.encodePacked(collateralToken, collectionId))`(`CTHelpers.sol:429-431`),直接当 ERC-1155 的 `tokenId`。**同一个 collection 配不同抵押品是不同头寸**,互不兼容、不能互换。


#### 整体:一张 DAG,价值是乘积

一个头寸可以同时依赖两个条件,例如"条件1 选 (A|B) 且条件2 选 (L|O)"。价值 = 两个集合各自"赢了没"的乘积,两个都赢才是 1。拆分往"更深"走(`parentCollectionId != 0`),合并往"更浅"走。

</details>

<details>
<summary>真实二元条件的三个 ID 与嵌套顺序无关(含已对拍的数值)</summary>

**4.1 真实的二元条件的三个 ID**(脚本在下面 `<details>`,已对拍官方文档的已知向量)

输入:oracle=`0x70997970C51812dc3A010C7d01b50e0d17dc79C8`(Hardhat 公开测试账户 #1,仅作示例),`questionId = keccak256("Will BTC close above 100000 USD on 2026-12-31 (UTC)?")`,`outcomeSlotCount=2`,抵押品 USDC.e(`0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174`,取自 `ctf-exchange` Polygon 部署脚本里的 collateral 参数)。

```
questionId   0x0a1601da7e23582220259f848224b0b08597d70746ba6956b8cbdf0b45c13a92
conditionId  0x34c87ef0559ed3e2a54f2372201196f7f80b430f78bbf9eb6a247726c7ef229b
collection(Yes,1) 0x0f7088d51b05cafd371c99bf287e5955c5f1c4c359b20b9b2575a05fc3467cf4
collection(No ,2) 0x1e262d3e1f0a94055c3cd82d3d40253e8982158bc5841f68dc5823478d056637
positionId(Yes) = 0xd776dc53ce64ace9c117dda7b43c1aa218e87262cc8bd9b93f3fc17c30cbdd9c
positionId(No ) = 0x0bda319e877d7794c722b6bc9ff43302bc6b5cda1bb365486415566beef52588
Yes1&Yes2 先1后2 0x19317c9d40be51b8822edc5a1db7cdc888baf768bfe2a5ed8a4f39f2858fad8b
Yes1&Yes2 先2后1 0x19317c9d40be51b8822edc5a1db7cdc888baf768bfe2a5ed8a4f39f2858fad8b
相等: True
positionId(Yes1&Yes2) = 0x825a919260c362d07a9444acb2dab8e23ee5552282a3a1cb88700ad88a63f33f
```

> 实测:everything-solidity/prediction-market/test/CTF.t.sol::test_ids_matchManualPython(conditionId、两个 collectionId、两个 positionId 与上面 Python 逐项一致),forge 输出见 [合约实测报告](08-lab-report.md)。
> 实测:everything-solidity/prediction-market/test/CTF.t.sol::test_collectionId_officialDocVector(官方 developer-guide 的 (A|B) 向量 `0x229b067e…a3d5`),forge 输出见 [合约实测报告](08-lab-report.md)。

读法:Yes=槽0=indexSet 1,No=槽1=indexSet 2(UMA 适配器的 payouts 顺序也是 `[YES, NO]`,见第 3 章)。**两个 positionId 就是这个市场的 Yes、No 在 ERC-1155 里的 tokenId。**

**4.2 嵌套与顺序无关**:再开一个"ETH>5000"条件。"BTC Yes 且 ETH Yes"的 collectionId 走两条路径(先拆 BTC 后拆 ETH / 先拆 ETH 后拆 BTC)得到**同一个值**(上面输出末三行),对应同一个 positionId——这就是椭圆曲线换来的。

> 实测:everything-solidity/prediction-market/test/CTF.t.sol::test_nested_collectionId_orderIndependent 与 test_nested_split_bothPathsSameToken(两种顺序同为 `0x19317c9d…ad8b`,positionId `0x825a9192…f33f`,两条路径铸出同一个 tokenId),forge 输出见 [合约实测报告](08-lab-report.md)。

</details>

<details>
<summary>验算脚本(点开;pycryptodome + 纯 Python 的 alt_bn128 点加)</summary>

```python
from Crypto.Hash import keccak            # pycryptodome
k256 = lambda b: keccak.new(digest_bits=256, data=b).digest()
P = 21888242871839275222246405745257275088696311157297823662689037894645226208583  # alt_bn128 基域; 曲线 y^2 = x^3 + 3
u256 = lambda n: n.to_bytes(32, "big")
addr = lambda a: bytes.fromhex(a[2:])
hx = lambda b: "0x" + b.hex()
sqrt = lambda a: pow(a, (P + 1) // 4, P)                      # P ≡ 3 (mod 4)

def condition_id(oracle, qid, n):     return k256(addr(oracle) + qid + u256(n))   # CTHelpers.sol:10-12
def position_id(coll, cid):           return int.from_bytes(k256(addr(coll) + cid), "big")  # :429-431

def lift(x, odd):                                              # x -> 曲线上的点(按奇偶选 y)
    y = sqrt((pow(x, 3, P) + 3) % P)
    return x, (P - y if (odd and y % 2 == 0) or (not odd and y % 2 == 1) else y)

def ec_add(p, q):                                              # EIP-196 ecadd (address(6))
    (x1, y1), (x2, y2) = p, q
    lam = (3*x1*x1 * pow(2*y1, -1, P) if p == q else (y2 - y1) * pow(x2 - x1, -1, P)) % P
    x3 = (lam*lam - x1 - x2) % P
    return x3, (lam*(x1 - x3) - y1) % P

def collection_id(parent, cond, index_set):                    # CTHelpers.sol:392-424
    x = int.from_bytes(k256(cond + u256(index_set)), "big"); odd = x >> 255 != 0
    while True:                                                # try-and-increment: 找到一个在曲线上的 x
        x = (x + 1) % P
        if pow(sqrt((pow(x, 3, P) + 3) % P), 2, P) == (pow(x, 3, P) + 3) % P: break
    pt = lift(x, odd)
    pi = int.from_bytes(parent, "big")
    if pi:                                                     # 有父集合: 解压(低 254 位是 x, 第 254 位是 y 奇偶)再点加
        pt = ec_add(pt, lift(pi & ((1 << 254) - 1), pi >> 254 != 0))
    return u256(pt[0] ^ ((pt[1] % 2) << 254))                  # 压缩

Z = b"\0" * 32
# 对拍官方 developer-guide.rst 的已知答案: (A|B) 的集合 ID
c0 = bytes.fromhex("67eb23e8932765c1d7a094838c928476df8c50d1d3898f278ef1fb2a62afab63")
assert hx(collection_id(Z, c0, 3)) == "0x229b067e142fce0aea84afb935095c6ecbea8647b8a013e795cc0ced3210a3d5"

oracle = "0x70997970C51812dc3A010C7d01b50e0d17dc79C8"          # 示例 oracle(Hardhat 公开测试账户 #1)
usdc   = "0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174"          # Polygon USDC.e
qid    = k256(b"Will BTC close above 100000 USD on 2026-12-31 (UTC)?")
cid    = condition_id(oracle, qid, 2)
YES, NO = collection_id(Z, cid, 0b01), collection_id(Z, cid, 0b10)
print("questionId  ", hx(qid)); print("conditionId ", hx(cid))
print("collection(Yes,1)", hx(YES)); print("collection(No ,2)", hx(NO))
print("positionId(Yes) = 0x%064x" % position_id(usdc, YES)); print("positionId(No ) = 0x%064x" % position_id(usdc, NO))

# 嵌套 + 顺序无关: 条件1(BTC) 与 条件2(ETH) 的 Yes&Yes
cid2 = condition_id(oracle, k256(b"Will ETH close above 5000 USD on 2026-12-31 (UTC)?"), 2)
ab = collection_id(YES, cid2, 1); ba = collection_id(collection_id(Z, cid2, 1), cid, 1)
print("Yes1&Yes2 先1后2", hx(ab)); print("Yes1&Yes2 先2后1", hx(ba)); print("相等:", ab == ba)
print("positionId(Yes1&Yes2) = 0x%064x" % position_id(usdc, ab))
```

赎回表的验算脚本很短:`redeem(b, index_set, nums) = b * sum(n for j, n in enumerate(nums) if index_set >> j & 1) // sum(nums)`,输出与上表一致(`[3,1]`→75/25,`[1,1]`→50/50,`[1,1,1]` 持 A→33)。

</details>

<details>
<summary>源码走读:五个函数逐行对照</summary>

> 下面的代码是从 `prediction-market/lib/conditional-tokens-contracts/contracts/ConditionalTokens.sol`(提交 `eeefca6`,v1.0.3)**原样摘录**的:左边的数字就是文件里的真实行号,只去掉了每段共有的左缩进,由 `scripts/excerpt.py` 生成。

> 先读两个映射(`:57`、`:59`):`payoutNumerators[conditionId]` 是分子数组,**长度 = 槽数,长度非 0 就代表"已 prepare"**;`payoutDenominator[conditionId]` **非 0 就代表"已结算"**。整个合约靠这两个变量当状态机。

### 3.1 prepareCondition(`:65-73`)
```solidity start=65
function prepareCondition(address oracle, bytes32 questionId, uint outcomeSlotCount) external {
    // Limit of 256 because we use a partition array that is a number of 256 bits.
    require(outcomeSlotCount <= 256, "too many outcome slots");
    require(outcomeSlotCount > 1, "there should be more than one outcome slot");
    bytes32 conditionId = CTHelpers.getConditionId(oracle, questionId, outcomeSlotCount);
    require(payoutNumerators[conditionId].length == 0, "condition already prepared");
    payoutNumerators[conditionId] = new uint[](outcomeSlotCount);
    emit ConditionPreparation(conditionId, oracle, questionId, outcomeSlotCount);
}
```
**没有任何权限控制**,任何人都能 prepare 任意 (oracle, questionId, n)。安全性来自"只有那个 oracle 能 report"(实测:test_revert_onlyOracleCanReport_andOnlyOnce,非 oracle 报、重复报、全 0 报都按原文字符串 revert;重复 prepare 报 `condition already prepared`,见 test_revert_redeemBeforeReport_andDoublePrepare)。

### 3.2 reportPayouts(`:78-97`)
```solidity start=78
function reportPayouts(bytes32 questionId, uint[] calldata payouts) external {
    uint outcomeSlotCount = payouts.length;
    require(outcomeSlotCount > 1, "there should be more than one outcome slot");
    // IMPORTANT, the oracle is enforced to be the sender because it's part of the hash.
    bytes32 conditionId = CTHelpers.getConditionId(msg.sender, questionId, outcomeSlotCount);
    require(payoutNumerators[conditionId].length == outcomeSlotCount, "condition not prepared or found");
    require(payoutDenominator[conditionId] == 0, "payout denominator already set");

    uint den = 0;
    for (uint i = 0; i < outcomeSlotCount; i++) {
        uint num = payouts[i];
        den = den.add(num);

        require(payoutNumerators[conditionId][i] == 0, "payout numerator already set");
        payoutNumerators[conditionId][i] = num;
    }
    require(den > 0, "payout is all zeroes");
    payoutDenominator[conditionId] = den;
    emit ConditionResolution(conditionId, msg.sender, questionId, outcomeSlotCount, payoutNumerators[conditionId]);
}
```
oracle 的一次性写入:槽数取 `payouts.length`(`:79`);`:82` 用 `msg.sender` 重算 ID;`:84` `payoutDenominator == 0`(只能报一次);`:87-93` 逐槽累加 `den` 并写分子(`:91` 分子必须原为 0);`:94` `den > 0`("payout is all zeroes");`:95` 写入分母。**没有对"分子合法性"的任何检查**——[1,1]、[3,1]、[0,0,7] 都行,只要和 > 0。

### 3.3 splitPosition(`:105-163`)
```solidity start=105
function splitPosition(
    IERC20 collateralToken,
    bytes32 parentCollectionId,
    bytes32 conditionId,
    uint[] calldata partition,
    uint amount
) external {
    require(partition.length > 1, "got empty or singleton partition");
    uint outcomeSlotCount = payoutNumerators[conditionId].length;
    require(outcomeSlotCount > 0, "condition not prepared yet");

    // For a condition with 4 outcomes fullIndexSet's 0b1111; for 5 it's 0b11111...
    uint fullIndexSet = (1 << outcomeSlotCount) - 1;
    // freeIndexSet starts as the full collection
    uint freeIndexSet = fullIndexSet;
    // This loop checks that all condition sets are disjoint (the same outcome is not part of more than 1 set)
    uint[] memory positionIds = new uint[](partition.length);
    uint[] memory amounts = new uint[](partition.length);
    for (uint i = 0; i < partition.length; i++) {
        uint indexSet = partition[i];
        require(indexSet > 0 && indexSet < fullIndexSet, "got invalid index set");
        require((indexSet & freeIndexSet) == indexSet, "partition not disjoint");
        freeIndexSet ^= indexSet;
        positionIds[i] = CTHelpers.getPositionId(collateralToken, CTHelpers.getCollectionId(parentCollectionId, conditionId, indexSet));
        amounts[i] = amount;
    }

    if (freeIndexSet == 0) {
        // Partitioning the full set of outcomes for the condition in this branch
        if (parentCollectionId == bytes32(0)) {
            require(collateralToken.transferFrom(msg.sender, address(this), amount), "could not receive collateral tokens");
        } else {
            _burn(
                msg.sender,
                CTHelpers.getPositionId(collateralToken, parentCollectionId),
                amount
            );
        }
    } else {
        // Partitioning a subset of outcomes for the condition in this branch.
        // For example, for a condition with three outcomes A, B, and C, this branch
        // allows the splitting of a position $:(A|C) to positions $:(A) and $:(C).
        _burn(
            msg.sender,
            CTHelpers.getPositionId(collateralToken,
                CTHelpers.getCollectionId(parentCollectionId, conditionId, fullIndexSet ^ freeIndexSet)),
            amount
        );
    }

    _batchMint(
        msg.sender,
        // position ID is the ERC 1155 token ID
        positionIds,
        amounts,
        ""
    );
    emit PositionSplit(msg.sender, collateralToken, parentCollectionId, conditionId, partition, amount);
}
```
先校验 partition(`:112-130`):至少 2 个元素、每个 indexSet 在 `(0, fullIndexSet)` 内、两两不相交,并同时算出每个目标头寸的 `positionId`。之后看 `freeIndexSet`(没被 partition 覆盖的位)分三个分支:

| 分支 | 条件 | 动作 |
|---|---|---|
| ① 切全集、顶层 | `freeIndexSet == 0 && parent == 0`(`:132-135`) | `transferFrom` 拉 `amount` 抵押进合约 |
| ② 切全集、嵌套 | `freeIndexSet == 0 && parent != 0`(`:136-142`) | 烧掉 `amount` 个**父头寸** |
| ③ 只切子集 | `freeIndexSet != 0`(`:143-153`) | 烧掉 `fullIndexSet ^ freeIndexSet`(被切的那个子集)对应的头寸,例:把 `(A|C)` 切成 `(A)` 和 `(C)` |

最后 `_batchMint` 给 partition 里每个目标头寸各铸 `amount`(`:155-161`)。**先 burn / 收抵押,后 mint**,顺序不能反(见下方「ERC-1155 的理由与安全点」折叠块)。守恒:抵押 `amount` → 每个槽各 `amount`;一对在任何结局下合计值 `amount`。

> 一个坑:`partition` 只传 1 个元素会被 `:112` 直接 revert("got empty or singleton partition"),不是"什么都不发生"。实测:everything-solidity/prediction-market/test/CTF.t.sol::test_revert_singletonPartition,原文 revert 字符串即 `got empty or singleton partition`,forge 输出见 [合约实测报告](08-lab-report.md)。

### 3.4 mergePositions(`:165-216`)
```solidity start=165
function mergePositions(
    IERC20 collateralToken,
    bytes32 parentCollectionId,
    bytes32 conditionId,
    uint[] calldata partition,
    uint amount
) external {
    require(partition.length > 1, "got empty or singleton partition");
    uint outcomeSlotCount = payoutNumerators[conditionId].length;
    require(outcomeSlotCount > 0, "condition not prepared yet");

    uint fullIndexSet = (1 << outcomeSlotCount) - 1;
    uint freeIndexSet = fullIndexSet;
    uint[] memory positionIds = new uint[](partition.length);
    uint[] memory amounts = new uint[](partition.length);
    for (uint i = 0; i < partition.length; i++) {
        uint indexSet = partition[i];
        require(indexSet > 0 && indexSet < fullIndexSet, "got invalid index set");
        require((indexSet & freeIndexSet) == indexSet, "partition not disjoint");
        freeIndexSet ^= indexSet;
        positionIds[i] = CTHelpers.getPositionId(collateralToken, CTHelpers.getCollectionId(parentCollectionId, conditionId, indexSet));
        amounts[i] = amount;
    }
    _batchBurn(
        msg.sender,
        positionIds,
        amounts
    );

    if (freeIndexSet == 0) {
        if (parentCollectionId == bytes32(0)) {
            require(collateralToken.transfer(msg.sender, amount), "could not send collateral tokens");
        } else {
            _mint(
                msg.sender,
                CTHelpers.getPositionId(collateralToken, parentCollectionId),
                amount,
                ""
            );
        }
    } else {
        _mint(
            msg.sender,
            CTHelpers.getPositionId(collateralToken,
                CTHelpers.getCollectionId(parentCollectionId, conditionId, fullIndexSet ^ freeIndexSet)),
            amount,
            ""
        );
    }

    emit PositionsMerge(msg.sender, collateralToken, parentCollectionId, conditionId, partition, amount);
}
```
完全对称:同样的 partition 校验(`:172-187`);**先 `_batchBurn`**(`:188-192`);再按分支还抵押(`:196`)/ 铸父头寸(`:198-204`)/ 铸被合并的子集头寸(`:206-212`)。**merge 不依赖 oracle,任何时候(结算前后)都能用**。

### 3.5 redeemPositions(`:218-255`)
```solidity start=218
function redeemPositions(IERC20 collateralToken, bytes32 parentCollectionId, bytes32 conditionId, uint[] calldata indexSets) external {
    uint den = payoutDenominator[conditionId];
    require(den > 0, "result for condition not received yet");
    uint outcomeSlotCount = payoutNumerators[conditionId].length;
    require(outcomeSlotCount > 0, "condition not prepared yet");

    uint totalPayout = 0;

    uint fullIndexSet = (1 << outcomeSlotCount) - 1;
    for (uint i = 0; i < indexSets.length; i++) {
        uint indexSet = indexSets[i];
        require(indexSet > 0 && indexSet < fullIndexSet, "got invalid index set");
        uint positionId = CTHelpers.getPositionId(collateralToken,
            CTHelpers.getCollectionId(parentCollectionId, conditionId, indexSet));

        uint payoutNumerator = 0;
        for (uint j = 0; j < outcomeSlotCount; j++) {
            if (indexSet & (1 << j) != 0) {
                payoutNumerator = payoutNumerator.add(payoutNumerators[conditionId][j]);
            }
        }

        uint payoutStake = balanceOf(msg.sender, positionId);
        if (payoutStake > 0) {
            totalPayout = totalPayout.add(payoutStake.mul(payoutNumerator).div(den));
            _burn(msg.sender, positionId, payoutStake);
        }
    }

    if (totalPayout > 0) {
        if (parentCollectionId == bytes32(0)) {
            require(collateralToken.transfer(msg.sender, totalPayout), "could not transfer payout to message sender");
        } else {
            _mint(msg.sender, CTHelpers.getPositionId(collateralToken, parentCollectionId), totalPayout, "");
        }
    }
    emit PayoutRedemption(msg.sender, collateralToken, parentCollectionId, conditionId, indexSets, totalPayout);
}
```
`:219-220` 要求已结算(`den > 0`);对每个 indexSet:`:229` 禁止 0 与全集;`:234-238` 累加分子;`:240-244` **读出调用者在该头寸的全部余额**,`totalPayout += balance × 分子 / den`,然后**烧掉**;`:247-253` 顶层(parent==0)转抵押,嵌套则**铸父头寸**(`:251`)。取整是向下整除(`:242`),尾差("灰尘")留在合约里。

**4.4 多结果**:三结果 A、B、C(indexSet 1、2、4)。先 `split(parent=0, partition=[3,4])` 得到 `(A|B)` 和 `(C)`;再 `split(parent=0, partition=[1,2])`——`freeIndexSet = 0b100 ≠ 0`,走分支 ③,烧 `fullIndexSet ^ freeIndexSet = 0b011` 即 `(A|B)`,铸 `(A)` 与 `(B)`。若 oracle 报 `[1,0,0]`:持 100 个 `(A|B)` 赎回 100,持 100 个 `(C)` 赎回 0;报 `[1,1,0]`(A、B 并列):持 100 `(A|B)` 得 100,持 100 `(A)` 得 50。`[1,1,1]` 时持 100 `(A)` 得 `100×1//3 = 33`(向下取整)。

> 实测:everything-solidity/prediction-market/test/CTF.t.sol::test_multiOutcome_partitionThenSplitSubset(先 [3,4] 再 [1,2],(A|B) 烧为 0、A 与 B 各 100,抵押品仍 100)、test_multiOutcome_redeemCompositeSlot(`[1,0,0]` 与 `[1,1,0]`)、test_redeem_threeOutcomes_1_1_1(原始单位 33;按 100 USDC = 1e8 单位算是 33.333333 USDC,三份合计留 1 个单位的灰尘在合约里),forge 输出见 [合约实测报告](08-lab-report.md)。

</details>

<details>
<summary>Opinion 链上版本:和 Gnosis 原版差在哪(实测)</summary>

Opinion(BNB Chain 上的预测市场)部署的 ConditionalTokens 是 Gnosis 原版的变体,合约在 BNB 主网已验证(地址以 `0xAD1a38…` 开头),源码是公开的。我们把它的已验证源码用和原版**同一套 solc 0.5.10 流程**编译,放进同一个 Foundry 测试里逐项对照(`prediction-market/test/CTFOpinionVariant.t.sol`,7 个测试全部通过)。

**相同的部分**:`conditionId` / `collectionId` / `positionId` 的计算(同一组输入得到同一个 positionId,嵌套也一样)、`split` / `merge` / `report` / `redeem` 的行为(用标准的、返回 `bool` 的 USDC)、各处 revert 的文案。也就是说,本章前面讲的 ID 公式和资金流向,对 Opinion 版同样成立。

**先认识这些名字**(下面的代码里都会出现):

| 名字 | 是什么 | 例子 |
|---|---|---|
| 抵押品(`collateralToken`) | 拿来"拆"成结果代币的那种钱,是一个 ERC20 代币合约的地址。 | USDC |
| 条件(condition)与 `conditionId` | 一个"问题"在合约里的编号,由三个值算出来:`oracle`(谁来报结果)、`questionId`(问题编号)、`outcomeSlotCount`(有几个结果,是非题是 2)。前面第 2 节讲过。 | "BTC 年底破 10 万吗" |
| 头寸(position)与 `positionId` | 一种结果代币,比如"这个问题的 Yes"。它的编号由**抵押品地址 + 条件 + 哪个结果**一起算出来,所以换一种抵押品,同一个条件的 Yes 就是另一个编号。 | |
| `split` / `merge` / `redeem` | 拆分:1 份抵押品 → 一套 Yes + No;合并:一套 Yes + No → 1 份抵押品;赎回:结算后拿赢的头寸换抵押品。 | |
| `mapping(A => B)` | Solidity 里的"表":用 A 当键,查出对应的 B。 | 编号 → 地址 |
| `require(条件, "提示")` | 检查:条件不成立就让整笔交易**回滚**(revert,所有改动作废),并给出提示。 | |
| 回滚(revert) | 交易整体作废,链上状态恢复成没发生过(只花掉 gas)。 | |

**改了什么**:把 Opinion 版的已验证源码和 Gnosis 原版逐行对比,**改动很小,可以归成四类**(下面的行号是 Opinion 版源码里的真实行号):

① 新增一个"表",记录**每个条件绑定的抵押品**:

```solidity start=65
mapping(bytes32 => address) public conditionCollateral;
```

逐个看:`mapping(bytes32 => address)` 是"键是 32 字节的编号(`conditionId`),值是一个地址(抵押品的合约地址)"的表;`public` 让外部可以直接查询;`conditionCollateral` 是它的名字。换成人话,就是一本登记簿,每行写着"条件 0xabc… 只许用 USDC"。

② `prepareCondition`(登记一个新问题)多了第四个参数,并在登记时写进上面那张表:

```solidity start=71
function prepareCondition(address oracle, bytes32 questionId, uint outcomeSlotCount, IERC20 collateralToken) external {
```
```solidity start=78
conditionCollateral[conditionId] = address(collateralToken);
```

前三个参数(`oracle`、`questionId`、`outcomeSlotCount`)和原版一样,用来算出 `conditionId`;**第四个 `collateralToken` 是新增的**,就是"这个问题只许用哪种钱"。第二段代码把它写进登记簿:`conditionCollateral[conditionId]` 取出这个条件的那一格,赋值为抵押品地址。

③ `splitPosition`、`mergePositions`、`redeemPositions` 三个函数开头各加一行检查(三处代码一模一样,行号分别是 `:122`、`:183`、`:232`):

```solidity start=122
require(conditionCollateral[conditionId] == address(collateralToken), "collateral token mismatch");
```

意思是:**调用者这次传进来的抵押品,必须等于登记簿里记的那个**;不一样就回滚,提示 `collateral token mismatch`(抵押品不匹配)。

④ `splitPosition` 收取抵押品的那一步换了写法。原版是 `require(collateralToken.transferFrom(...))`,Opinion 版换成:

```solidity start=143
SafeTransferLib.safeTransferFrom(ERC20(address(collateralToken)), msg.sender, address(this), amount);
```

这里:`transferFrom` 是"把代币从调用者账户转进合约"(调用者要先授权);`msg.sender` 是调用者,`address(this)` 是本合约,`amount` 是数量。**为什么换写法**:ERC20 标准要求 `transfer` / `transferFrom` 返回一个 `true / false`,原版 `require(...)` 就是拿这个返回值做检查。但有些代币(USDT 就是)根本不返回值,原版读不到返回值就当失败。`SafeTransferLib` 是一个"兼容两种写法"的转账工具库:不返回值也算成功,只有真失败才回滚。

此外只有文件头的 pragma(`^0.5.1` 放宽为 `>=0.5.1`,即允许更多版本的编译器)、许可证声明和两行 `import`;其余(ID 计算、burn / mint 顺序、`reportPayouts`、赎回算术)与原版逐行相同。

**先看图:有绑定和没绑定的区别**

```mermaid
flowchart LR
  subgraph orig["原版 Gnosis:不绑定抵押品"]
    O1["条件 C"] --> O2["USDC 拆出一套 Yes/No"]
    O1 --> O3["JUNK 拆出另一套 Yes/No"]
  end
  subgraph op["Opinion 版:登记簿绑定"]
    P0["登记簿:C 只许 USDC"] --> P1["条件 C"]
    P1 --> P2["USDC 拆出 Yes/No 通过"]
    P1 --> P3["JUNK 拆分直接回滚"]
  end
```

**带数字走一遍,看"绑定抵押品"防的是什么**:某个市场的条件是 C,正牌抵押品是 USDC。

| 步骤 | 原版 Gnosis | Opinion 版 |
|---|---|---|
| 小明用 100 USDC `split` | 得到 100 份"(USDC, C)的 Yes"和 100 份 No | 同左 |
| 坏人用 100 个一文不值的 JUNK 代币 `split` 同一个条件 C | **成功**:得到 100 份"(JUNK, C)的 Yes"和 No。编号不同,但对只认条件 C 的界面来说看起来一样 | **回滚**,`collateral token mismatch`:登记簿里 C 只许 USDC |

**为什么这么改**:源码里**没有任何注释**,我也没有找到 Opinion 的公开说明,所以下面是依据代码行为做的**推断**,不是官方解释。

- **绑定抵押品(① ② ③)**:原版里,同一个条件可以用任意 ERC20 去 `split`,每种抵押品铸出的是**一套不同的头寸**(`positionId` 里含抵押品地址)。对一个只认 `conditionId` 的交易所或前端来说,"这个条件的 Yes 头寸"就变得含糊:有人用一文不值的代币也能铸出一套看起来一样的 Yes/No。绑定之后,**一个条件只对应一种抵押品、一套头寸**,`conditionId` 就足以确定"这个市场用什么钱结算"。这是我认为最可能的动机。代价是第 4 点:prepare 仍然无权限,所以谁先 prepare 谁说了算。
- **换成 `SafeTransferLib`(④)**:目的看上去是让不返回 `bool` 的代币(USDT 风格)也能存进来。但**只改了存入这一处**:`mergePositions` 和 `redeemPositions` 取出抵押品时用的还是原版的 `require(token.transfer(...))`,所以对这类代币存得进、取不出(见下面第 3 点的实测)。这更像一次**没改完整**的修改,而不是有意为之的限制;这一点同样是推断。

**四处行为差异的实测对照**(`prediction-market/test/CTFOpinionVariant.t.sol`):

| # | 差异 | 原版 Gnosis | Opinion 版 |
|---|---|---|---|
| 1 | `prepareCondition` 的签名 | `(oracle, questionId, outcomeSlotCount)` | 多一个参数 `collateralToken`,函数选择器不同,用对方的签名调用会直接 revert |
| 2 | 条件是否绑定抵押品 | 不绑定:任何 ERC20 都能 `split` 同一个条件,铸出**另一套**头寸 | 绑定;用别的代币 `split` 会 revert `collateral token mismatch`(源码里 `merge`、`redeem` 同样检查,实测覆盖了 `split`) |
| 3 | USDT 风格代币(`transfer` 不返回 `bool`) | `split` 直接 revert | `split` 成功;但 `merge` 和 `redeem` 仍然 revert,头寸换不回抵押品 |
| 4 | `prepareCondition` 的权限 | 无权限,但没有抵押品可被"绑定" | 无权限 + 抵押品绑定:见下 |

**第 4 点的后果**:任何人都能抢先用同一组 `(oracle, questionId, 2)` 去 prepare,并绑定自己的代币;合法方随后再 prepare 同一个条件会 revert `condition already prepared`,而这个条件已经被永久绑定到抢跑者的代币上,真 USDC 再也无法用于它(实测 `test_diff_frontrunPrepareBindsCollateral`)。缓解办法是让 `questionId` 不可预测(例如拼进创建者地址和随机数);第 03 章里 UMA 适配器把创建者地址拼进问题数据,效果与此类似(不同的人发同一个问题,得到不同的 questionId)。

**第 3 点的对接结论**:**如果抵押品是 USDT 这类不返回 `bool` 的代币,在 Opinion 版上存得进去、取不出来**,务必先小额走通 `split → merge → redeem` 全流程。实测只能确认"会 revert"这个现象,原因(`merge` / `redeem` 没改)来自上面的读源码。

> 实测范围与局限:artifact 是我们用推定的编译设置(solc 0.5.10、optimizer 开、runs=200,与 Gnosis 官方 truffle 配置一致)编出来的,**没有**和 BscScan 上的链上字节码逐字节比对,元数据哈希也必然不同,所以只能保证 ABI 与行为的对照有效。已验证源码需自行从区块浏览器导出,用 `OPINION_CTF_SRC=<导出目录> node scripts/build-ctf.mjs` 生成 artifact;没有 artifact 时这 7 个测试自动跳过。

</details>

<details>
<summary>ERC-1155 的理由与安全点(以源码为准,含未能核实项)</summary>

**ERC-1155 的理由**:(1) 一个合约里装得下所有市场的所有头寸,`positionId` 是纯计算出来的 `uint256`,不用为每个结果部署一个 ERC-20;(2) `_batchMint`/`_batchBurn` 让一次 split 的 N 个槽一笔完成(`ERC1155.sol:194-226`;这也是审计问题 3 的优化建议);(3) 交易所只需一次 `setApprovalForAll` 就能操作所有头寸;(4) 抵押品统一由这一个合约持有。代价:ERC-1155 的接收回调(`onERC1155Received`)是**重入面**,而且钱包/DEX 对 1155 的支持不如 ERC-20。

**安全点清单**:

1. **0.5.x 没有内建溢出检查。** `ERC1155.sol:18` `using SafeMath for uint256`,`ConditionalTokens` 里的 `.add/.mul/.div`(`:89`、`:236`、`:242`)依赖它(Solidity 0.7 之前 `using for` 会被继承)。注意 `:117` 的 `(1 << outcomeSlotCount) - 1` 没走 SafeMath,但被 `outcomeSlotCount ≤ 256` 约束住。
2. **重入已被审计修过一次。** 审计问题 1:旧版先 mint 后 burn,而 mint 会回调接收者(`ERC1155.sol:178-186` + `:234-250`),攻击者在回调里 `redeemPositions` 套走抵押。**修复 = 先 burn 后 mint**,现版 split/merge/redeem 都是这个顺序(`:137/147` 在 `:155` 之前;`:188` 在 `:196/206` 之前;`:243` 在 `:249/251` 之前)。合约**没有** `ReentrancyGuard`(在 `contracts/` 与 `docs/` 中 grep 未发现)。
3. **抵押品由调用者选。** `collateralToken` 是任意 ERC-20(`:135` 只检查 `transferFrom` 返回 true);因为 `positionId` 含抵押品,恶意代币造出的头寸与真头寸隔离。但 fee-on-transfer/rebasing 代币会导致账实不符(源码没有余额差额校验,这是读代码的观察)。
4. **oracle 是唯一信任根。** 报错无法纠正(`:84` 只能报一次),合约里没有争议、超时或 owner(`ConditionalTokens` 无 Ownable/pause)。oracle 永不报 → 未合并的头寸永远锁住,但**持有完整集的人仍可 merge 取回抵押**。
5. **没有父集合合法性校验的语义检查。** 解压父 ID 时只验证 x 在曲线上(`CTHelpers.sol:413`);源码没有检查父集合与子条件是否属于同一个条件(读代码所得,未实测)。凭空构造的父头寸因 burn 时余额不足而 revert("只切子集却没持有被切头寸 → revert"这一点已实测:test_revert_splitSubsetWithoutParentPosition;"父集合与子条件是否同一条件"的语义检查缺失仍是读代码所得,未实测)。
6. **槽数上限 256**:位掩码是 `uint256`(`:66`)。`(1<<256)-1` 回绕为全 1,256 槽可用——**已实测证实**:everything-solidity/prediction-market/test/CTF.t.sol::test_256Slots_fullIndexSetWrapsToAllOnes,256 槽的 prepare、两段掩码 split、merge 均成功,257 槽 revert `too many outcome slots`,forge 输出见 [合约实测报告](08-lab-report.md)。

</details>

## 收尾

**一句话主旨**:CTF 用"拆分与合并"把 1 USDC 换成一整套结果代币,用"分子 ÷ 分母向下取整"在结算时分钱,所以抵押品总量永远守恒,合约永远不会多付。

**你现在能做什么**:

- 算出任意预言机向量下,持任意份数代币能赎回多少(含向下取整的灰尘);
- 看出一套结果代币恒值 1 USDC,并据此判断市场定价有没有套利空间;
- 知道对接时 tokenId 不能反查、要靠事件建索引,并会用整数最小单位写赎回测试。

**通向哪篇**:结果由谁来报、报错了怎么办,见 [预言机与 UMA](03-oracle-uma.md);拆出来的代币怎么挂单成交,见 [CTF 交易所](04-ctf-exchange.md);想先回看整体直觉,见 [预测市场直觉](01-intuition.md)。
