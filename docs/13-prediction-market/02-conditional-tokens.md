---
authors: [ivanzzeth]
created: 2026-12-15
status: stable
description: "ConditionalTokens 框架"
---

# ConditionalTokens 框架:三个 ID、五个函数、一张守恒账

> 源码:`prediction-market/lib/conditional-tokens-contracts`(v1.0.3,`pragma solidity ^0.5.1`)。下文行号默认指 `contracts/ConditionalTokens.sol`,`CTHelpers.sol` 与 `ERC1155/ERC1155.sol` 会写全名。

## 0. 钩子

链上看到一个 ERC-1155 的 `tokenId = 0xd776…dd9c`,能说出它是哪个问题的 Yes 吗?**不能**——它是两层 keccak 加一次椭圆曲线运算的结果,只能正推、不能反推,必须靠 `ConditionPreparation` 等事件建索引。

真正的问题是:**这个合约怎么用三个 ID 表达"哪个问题 / 哪些结果算赢 / 用什么抵押",还能让"先拆 A 再拆 X"和"先拆 X 再拆 A"得到同一个 token?** 这一章从零把它推出来。

## 1. 直觉:三层"身份证"

| 层 | 回答的问题 | 例子 |
|---|---|---|
| `conditionId` 条件 | 谁来判?判哪个问题?有几个选项? | "oracle=0x7099…,问题=BTC>10万,2 个选项" |
| `collectionId` 结果集合 | 哪几个选项算"赢"? | "Yes" = {槽0};"A 或 B" = {槽0, 槽1} |
| `positionId` 头寸 | 用哪种抵押品兑现? | "以 USDC 为抵押的 Yes" ← 这才是能转账的 ERC-1155 tokenId |

> 类比到此为止:这不是"身份证→户口→银行卡"那种层级包含关系。`collectionId` 之间还能**跨条件相加**(下面的椭圆曲线),形成 DAG,而不是一棵树。

## 2. 从零推导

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

### 2.5 整体:一张 DAG,价值是乘积

头寸 `$:(A|B)&(LO)` 同时依赖两个条件,价值 = 两个集合各自"赢了没"的乘积(两个都赢才是 1)。拆分往"更深"走(`parentCollectionId != 0`),合并往"更浅"走。

## 3. 对照源码:五个函数

> 先读两个映射(`:57`、`:59`):`payoutNumerators[conditionId]` 是分子数组,**长度 = 槽数,长度非 0 就代表"已 prepare"**;`payoutDenominator[conditionId]` **非 0 就代表"已结算"**。整个合约靠这两个变量当状态机。

### 3.1 prepareCondition(`:65-73`)
```solidity
require(outcomeSlotCount <= 256, "too many outcome slots");        // :67
require(outcomeSlotCount > 1, "there should be more than one outcome slot"); // :68
require(payoutNumerators[conditionId].length == 0, "condition already prepared"); // :70
payoutNumerators[conditionId] = new uint[](outcomeSlotCount);       // :71
```
**没有任何权限控制**,任何人都能 prepare 任意 (oracle, questionId, n)。安全性来自"只有那个 oracle 能 report"(实测:test_revert_onlyOracleCanReport_andOnlyOnce,非 oracle 报、重复报、全 0 报都按原文字符串 revert;重复 prepare 报 `condition already prepared`,见 test_revert_redeemBeforeReport_andDoublePrepare)。

### 3.2 reportPayouts(`:78-97`)
oracle 的一次性写入:槽数取 `payouts.length`(`:79`);`:82` 用 `msg.sender` 重算 ID;`:84` `payoutDenominator == 0`(只能报一次);`:87-93` 逐槽累加 `den` 并写分子(`:91` 分子必须原为 0);`:94` `den > 0`("payout is all zeroes");`:95` 写入分母。**没有对"分子合法性"的任何检查**——[1,1]、[3,1]、[0,0,7] 都行,只要和 > 0。

### 3.3 splitPosition(`:105-163`)
先校验 partition(`:112-130`):至少 2 个元素、每个 indexSet 在 `(0, fullIndexSet)` 内、两两不相交,并同时算出每个目标头寸的 `positionId`。之后看 `freeIndexSet`(没被 partition 覆盖的位)分三个分支:

| 分支 | 条件 | 动作 |
|---|---|---|
| ① 切全集、顶层 | `freeIndexSet == 0 && parent == 0`(`:132-135`) | `transferFrom` 拉 `amount` 抵押进合约 |
| ② 切全集、嵌套 | `freeIndexSet == 0 && parent != 0`(`:136-142`) | 烧掉 `amount` 个**父头寸** |
| ③ 只切子集 | `freeIndexSet != 0`(`:143-153`) | 烧掉 `fullIndexSet ^ freeIndexSet`(被切的那个子集)对应的头寸,例:把 `(A|C)` 切成 `(A)` 和 `(C)` |

最后 `_batchMint` 给 partition 里每个目标头寸各铸 `amount`(`:155-161`)。**先 burn / 收抵押,后 mint**,顺序不能反(见 §6)。守恒:抵押 `amount` → 每个槽各 `amount`;一对在任何结局下合计值 `amount`。

> 一个坑:`partition` 只传 1 个元素会被 `:112` 直接 revert("got empty or singleton partition"),不是"什么都不发生"。实测:everything-solidity/prediction-market/test/CTF.t.sol::test_revert_singletonPartition,原文 revert 字符串即 `got empty or singleton partition`,forge 输出见 [合约实测报告](08-lab-report.md)。

### 3.4 mergePositions(`:165-216`)
完全对称:同样的 partition 校验(`:172-187`);**先 `_batchBurn`**(`:188-192`);再按分支还抵押(`:196`)/ 铸父头寸(`:198-204`)/ 铸被合并的子集头寸(`:206-212`)。**merge 不依赖 oracle,任何时候(结算前后)都能用**。

### 3.5 redeemPositions(`:218-255`)
`:219-220` 要求已结算(`den > 0`);对每个 indexSet:`:229` 禁止 0 与全集;`:234-238` 累加分子;`:240-244` **读出调用者在该头寸的全部余额**,`totalPayout += balance × 分子 / den`,然后**烧掉**;`:247-253` 顶层(parent==0)转抵押,嵌套则**铸父头寸**(`:251`)。取整是向下整除(`:242`),尾差("灰尘")留在合约里。

## 4. 带数字走一遍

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

**4.3 赎回算术**(`payout = balance × 分子和 // den`,每行已脚本验算):

| oracle 报告 | 持 100 Yes | 持 100 No | 说明 |
|---|---|---|---|
| `[1,0]` | 100 | 0 | 标准 Yes 赢 |
| `[0,1]` | 0 | 100 | 标准 No 赢 |
| `[1,1]`(平局) | 50 | 50 | den=2,合计仍是 100 |
| `[3,1]`(部分赔付) | 75 | 25 | den=4 |
| 标量 `[9,1]`,区间 0~1000 | — | — | 低端占 0.9、高端占 0.1 ⇒ 分数 = 0×0.9+1000×0.1 = 100 |

> 实测:everything-solidity/prediction-market/test/CTF.t.sol::test_redeem_equalSplit_1_1、test_redeem_partial_3_1、test_redeem_winnerTakesAll(`[1,1]`→50/50、`[3,1]`→75/25、`[1,0]`/`[0,1]`→100/0),forge 输出见 [合约实测报告](08-lab-report.md)。标量 `[9,1]` 一行未单独实测,是同一公式的算术。

**4.4 多结果**:三结果 A、B、C(indexSet 1、2、4)。先 `split(parent=0, partition=[3,4])` 得到 `(A|B)` 和 `(C)`;再 `split(parent=0, partition=[1,2])`——`freeIndexSet = 0b100 ≠ 0`,走分支 ③,烧 `fullIndexSet ^ freeIndexSet = 0b011` 即 `(A|B)`,铸 `(A)` 与 `(B)`。若 oracle 报 `[1,0,0]`:持 100 个 `(A|B)` 赎回 100,持 100 个 `(C)` 赎回 0;报 `[1,1,0]`(A、B 并列):持 100 `(A|B)` 得 100,持 100 `(A)` 得 50。`[1,1,1]` 时持 100 `(A)` 得 `100×1//3 = 33`(向下取整)。

> 实测:everything-solidity/prediction-market/test/CTF.t.sol::test_multiOutcome_partitionThenSplitSubset(先 [3,4] 再 [1,2],(A|B) 烧为 0、A 与 B 各 100,抵押品仍 100)、test_multiOutcome_redeemCompositeSlot(`[1,0,0]` 与 `[1,1,0]`)、test_redeem_threeOutcomes_1_1_1(原始单位 33;按 100 USDC = 1e8 单位算是 33.333333 USDC,三份合计留 1 个单位的灰尘在合约里),forge 输出见 [合约实测报告](08-lab-report.md)。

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

## 5. 结构图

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

```mermaid
flowchart LR
  A["prepareCondition<br/>分子数组长度 = 槽数"] --> B["split / merge<br/>抵押与头寸互换,随时可做"]
  B --> C["reportPayouts<br/>oracle 一次性写分子与分母"]
  C --> D["redeemPositions<br/>余额 x 分子 / 分母"]
  B -->|"持有完整集 = 随时 merge 取回抵押"| B
```

## 6. 为什么是 ERC-1155,以及安全点(以源码为准)

**ERC-1155 的理由**:(1) 一个合约里装得下所有市场的所有头寸,`positionId` 是纯计算出来的 `uint256`,不用为每个结果部署一个 ERC-20;(2) `_batchMint`/`_batchBurn` 让一次 split 的 N 个槽一笔完成(`ERC1155.sol:194-226`;这也是审计问题 3 的优化建议);(3) 交易所只需一次 `setApprovalForAll` 就能操作所有头寸;(4) 抵押品统一由这一个合约持有。代价:ERC-1155 的接收回调(`onERC1155Received`)是**重入面**,而且钱包/DEX 对 1155 的支持不如 ERC-20。

**安全点清单**:

1. **0.5.x 没有内建溢出检查。** `ERC1155.sol:18` `using SafeMath for uint256`,`ConditionalTokens` 里的 `.add/.mul/.div`(`:89`、`:236`、`:242`)依赖它(Solidity 0.7 之前 `using for` 会被继承)。注意 `:117` 的 `(1 << outcomeSlotCount) - 1` 没走 SafeMath,但被 `outcomeSlotCount ≤ 256` 约束住。
2. **重入已被审计修过一次。** 审计问题 1:旧版先 mint 后 burn,而 mint 会回调接收者(`ERC1155.sol:178-186` + `:234-250`),攻击者在回调里 `redeemPositions` 套走抵押。**修复 = 先 burn 后 mint**,现版 split/merge/redeem 都是这个顺序(`:137/147` 在 `:155` 之前;`:188` 在 `:196/206` 之前;`:243` 在 `:249/251` 之前)。合约**没有** `ReentrancyGuard`(在 `contracts/` 与 `docs/` 中 grep 未发现)。
3. **抵押品由调用者选。** `collateralToken` 是任意 ERC-20(`:135` 只检查 `transferFrom` 返回 true);因为 `positionId` 含抵押品,恶意代币造出的头寸与真头寸隔离。但 fee-on-transfer/rebasing 代币会导致账实不符(源码没有余额差额校验,这是读代码的观察)。
4. **oracle 是唯一信任根。** 报错无法纠正(`:84` 只能报一次),合约里没有争议、超时或 owner(`ConditionalTokens` 无 Ownable/pause)。oracle 永不报 → 未合并的头寸永远锁住,但**持有完整集的人仍可 merge 取回抵押**。
5. **没有父集合合法性校验的语义检查。** 解压父 ID 时只验证 x 在曲线上(`CTHelpers.sol:413`);源码没有检查父集合与子条件是否属于同一个条件(读代码所得,未实测)。凭空构造的父头寸因 burn 时余额不足而 revert("只切子集却没持有被切头寸 → revert"这一点已实测:test_revert_splitSubsetWithoutParentPosition;"父集合与子条件是否同一条件"的语义检查缺失仍是读代码所得,未实测)。
6. **槽数上限 256**:位掩码是 `uint256`(`:66`)。`(1<<256)-1` 回绕为全 1,256 槽可用——**已实测证实**:everything-solidity/prediction-market/test/CTF.t.sol::test_256Slots_fullIndexSetWrapsToAllOnes,256 槽的 prepare、两段掩码 split、merge 均成功,257 槽 revert `too many outcome slots`,forge 输出见 [合约实测报告](08-lab-report.md)。
