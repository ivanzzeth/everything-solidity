# prediction-market:预测市场合约实测

用**真实的预测市场合约源码**(Gnosis ConditionalTokens、Polymarket CTFExchange / NegRiskAdapter / FeeModule)
跑 Foundry 测试,把`docs/13-prediction-market/` 里每个带数字的例子在链上实测一遍。
全部本地部署、确定性,不连任何 RPC。**不修改官方源码**,所有适配都写在自己的测试与辅助合约里。

```bash
export PATH=$HOME/.foundry/bin:$PATH                 # 视你的 Foundry 安装位置
git submodule update --init -- prediction-market/lib # 在 everything-solidity 根目录执行;不要加 --recursive
cd prediction-market
forge test -vv 2>/dev/null                           # 2>/dev/null 见「已知限制」第 1 条
```

首次运行 forge 会经 svm 自动下载 solc 0.8.15 / 0.8.19 / 0.8.30(Apple 芯片会拿到原生 arm64 版本),需要联网一次。

## 依赖与固定提交

均为 git submodule(`lib/`),提交固定,独立可复现:

| 子模块 | 固定提交 | 用途 | solc |
| --- | --- | --- | --- |
| `lib/conditional-tokens-contracts` | `eeefca6`(v1.0.3) | Gnosis CTF 源码,由 `scripts/build-ctf.mjs` 编成 artifact | 0.5.10 |
| `lib/ctf-exchange` | `ed5c770` | Polymarket CTFExchange | 0.8.15(固定) |
| `lib/neg-risk-ctf-adapter` | `f78b35b` | NegRiskAdapter / NegRiskOperator | 0.8.19(固定) |
| `lib/exchange-fee-module` | `1a3c31c` | FeeModule | 0.8.30(固定) |
| `lib/openzeppelin-contracts` | `8769b19` | ctf-exchange 依赖(与其子模块同一提交) | |
| `lib/solady` | `acd959a` | ctf-exchange 依赖(同上) | |
| `lib/solmate` | `bff24e8` | 三个 Polymarket 仓库依赖 | |
| `lib/forge-std` | `429be6e`(v1.18.0) | 测试框架 | |
| `vendor/uma-ctf-adapter` | `8b76cc9` | Polymarket UMA CTF Adapter 源码 + 自带的预编译 UMA OptimisticOracleV2 等 artifact | 0.8.15(固定) |

`uma-ctf-adapter` 放在 `vendor/` 而不是 `lib/`:它内部用 `src/interfaces/...` 这种以工程根为起点的导入,放进 `lib/` 会和 neg-risk 的同名文件互相抢路径。`remappings.txt` 里只为它唯一的一处根路径导入(`IBulletinBoard.sol`)加了一条精确映射。

官方源码的 pragma 都是**精确版本**(0.8.15 / 0.8.19 / 0.8.30),但三者彼此不兼容、不能进同一个编译单元,
所以 `foundry.toml` 不写 `solc`,让 forge 按文件 pragma 自动选编译器;`remappings.txt` 里用「上下文重映射」
(`lib/neg-risk-ctf-adapter/:src/=...`)区分两个 Polymarket 仓库都叫 `src/` 的内部引用。**没有任何源码被改动,也没有任何兼容性问题需要绕**。

## 为什么、以及怎么编 0.5.10 的 ConditionalTokens

Gnosis CTF 的 pragma 是 `^0.5.1`,而 Apple 芯片(无 Rosetta)跑不了 solc 0.5.10 的原生二进制("Bad CPU type")。
绕法:用 npm 包 `solc@0.5.10`(soljson,纯 JS/WASM,任何平台能跑)编译,写成 Foundry 风格 artifact(`abi` + `bytecode.object` + `deployedBytecode.object`),
测试里 `vm.deployCode("artifacts/ctf/ConditionalTokens.json")` 部署。

```bash
cd scripts && npm install        # solc@0.5.10 + openzeppelin-solidity@2.3.0(Gnosis 原版依赖的 OZ 版本)
node build-ctf.mjs               # 生成 ../artifacts/ctf/ConditionalTokens.json
```

- 编译设置与 Gnosis 官方 `truffle-config.js` 一致:solc 0.5.10、optimizer 开、runs=200。
- **在 x86 或 Linux 上可以不用这个脚本**:装原生 solc 0.5.10,用同样的 standard-json 设置编译即可,结果应一致。
- **artifact 提交进仓库**(约 74 KB,只含 abi 与两段字节码、不含 metadata/AST):这样 clone 下来 `forge test` 就能跑,不依赖 node;
  脚本同时提交,想验证就自己重编对比。没选 `.gitignore`,因为那会让"跑测试"多出一个必须先装 node 的步骤。
- Opinion 版(BNB 主网)CTF 的源码在本仓之外,它的 artifact **只在本地生成、不提交**(`.gitignore` 已忽略):
  `OPINION_CTF_SRC=<ConditionalTokens_0xAD1a38 导出目录> node scripts/build-ctf.mjs`。
  没有这个 artifact 时,`test/CTFOpinionVariant.t.sol` 自动跳过(显示 1 skipped)。

## 目录

```
prediction-market/
├── foundry.toml / remappings.txt
├── src/                      自写的极少辅助(不属于官方源码)
│   ├── MockUSDC.sol            6 位小数的测试 ERC20
│   ├── MockNoReturnToken.sol   USDT 风格(transfer 不返回 bool)
│   ├── MockFactories.sol       Proxy / Safe 工厂替身(只提供 CREATE2 推导地址所需的 implementation)
│   └── IConditionalTokens.sol  0.8 版接口,用来调用 0.5.10 字节码
├── test/
│   ├── Base.sol                共用基类:部署真 CTF、常量
│   ├── ExchangeBase.sol        Exchange 共用环境:订单构造 / EIP-712 签名 / 撮合 / 余额打印
│   ├── CTF.t.sol               实验 1
│   ├── Exchange.t.sol          实验 2
│   ├── NegRisk.t.sol           实验 3(含 NegRiskOperator)
│   ├── FeeModule.t.sol         实验 4
│   ├── CTFOpinionVariant.t.sol 实验 5
│   └── UmaAdapter.t.sol        实验 6:UMA 适配器 + 真实 OO
├── scripts/build-ctf.mjs       把 0.5.10 CTF 编成 Foundry artifact
└── artifacts/ctf/ConditionalTokens.json
```

## 测试与文章的对应

对应的文章在 `docs/13-prediction-market/`。「期望值」一列的数字取自文章里的 Python 验算,测试里是**断言**(不一致就红),同时 `console2.log` 打印。

| 测试 | 对应文章章节 | 验证的数字 |
| --- | --- | --- |
| `CTF.t.sol::test_ids_matchManualPython` | 02 §4.1 | oracle=0x7099…79C8、questionId=keccak256(问题串)、抵押品 USDC.e:conditionId `0x34c87ef0…229b`、Yes collection `0x0f7088d5…7cf4`、positionId(Yes) `0xd776dc53…dd9c`、positionId(No) `0x0bda319e…2588` |
| `test_collectionId_officialDocVector` | 02 §4(脚本自检) | 官方 developer-guide 的 (A\|B) 集合 ID `0x229b067e…a3d5` |
| `test_nested_collectionId_orderIndependent` / `test_nested_split_bothPathsSameToken` | 02 §4.2 | Yes1&Yes2 两种顺序同为 `0x19317c9d…ad8b`,positionId `0x825a9192…f33f`;两条路径铸出的是同一 tokenId |
| `test_split_merge_1usdc`、`test_merge_worksAfterResolution` | 02 §3.3-3.4 | split 1 USDC → 1 Yes + 1 No;merge 还原;结算后 merge 仍可用 |
| `test_redeem_*`、`test_multiOutcome_*` | 02 §4.3-4.4 | `[1,1]`→50/50、`[3,1]`→75/25、`[1,0]`/`[0,1]`→100、`[1,1,1]` 持 100→33;三结果 `[3,4]` 再 `[1,2]`;`[1,0,0]`、`[1,1,0]` |
| `test_revert_*`(CTF) | 02 §3.3、§8 | partition=[1]、重叠、越界、无父头寸 revert;只能 oracle 报一次 |
| `test_256Slots_fullIndexSetWrapsToAllOnes` | 02 §6 第 6 点(原文"未实测") | 256 槽可用,257 槽被拒 |
| `Exchange.t.sol::test_eip712_*` | 04 §4.6 | domainSeparator `0x1a573e36…51be`(chainId 137)、ORDER_TYPEHASH、structHash、orderHash `0x1b7bba06…27e5`、chainId 56 的 hash `0xd15398cc…4d32`;并打印本地真合约的 domainSeparator / hashOrder |
| `test_normal_buyVsSell` | 04 §4.2 | NORMAL:买 0.40 vs 卖 0.30,价格改善 10 USDC |
| `test_mint`、`test_mint_priceImprovementRefund` | 04 §4.3 | MINT:0.60+0.40;价格改善版 0.65+0.40 退 5 |
| `test_merge` | 04 §4.4 | MERGE:0.40+0.50 → 100 USDC;alice 40 / bob 60 |
| `test_fee_normal_200bps`、`test_fee_symmetryTable` | 04 §4.5、06b §3 | 买 100@0.40 签 200bps 收 2 份;对称费用表 2 / 1 / 2 / 0.2 / 0.222222 / 0.2 |
| `test_partialFills_remaining`、`test_revert_takerOverfill` | 04 §4.5 | remaining 25 → 10,吃 20 > 10 抛 `MakingGtRemaining` |
| `test_cancelOrder`、`test_nonce_*`、`test_expiration` | 04 §3 | 取消 / nonce 作废 / 过期 |
| `test_signature_poly*` | 04(签名类型) | EOA、POLY_PROXY、POLY_GNOSIS_SAFE,打印 CREATE2 推出的地址 |
| `test_revert_*`(Exchange) | 04 §8 | 签名无效(错私钥 / 篡改金额 / signer≠maker / 代理不匹配)、`NotCrossing`(三种)、`MismatchedTokenIds`、`InvalidComplement`、`TooLittleTokensReceived`、`NotOperator`、`NotTaker`、`FeeTooHigh` |
| `NegRisk.t.sol::test_convert_table_100usdc` | 06 §4.1 | NO(A)→YES(B)+YES(C) 与 0 USDC;NO(A)+NO(B)→100 USDC+YES(C);三 NO→200 USDC |
| `test_convert_fee_100bips` | 06 §4.3 | 用户 99/99,Vault 1/1 |
| `test_convert_fourOutcomes_payoffComparison` | 06 §4.2 | 四种结局的兑付与 WCOL 剩余(无人赢:100 / 0,WCOL 剩 100) |
| `UmaAdapter.t.sol::test_optimistic_*`、`test_unknown_price_pays5050`、`test_invalidPrice_revertsOnResolve` | 03 | 无争议路径:YES→[1,0]、NO→[0,1]、0.5→[1,1](den=2)、非法价格 revert;提议者拿回保证金+奖励;CTF 赎回还原抵押品 |
| `test_firstDispute_*`、`test_secondDispute_*`、`test_dvmIgnorePrice_*`、`test_ignorePrice_resetHasNoCap` | 03 | 首次争议自动 reset(新 requestTimestamp);二次争议只打 refund 标记并进 DVM,奖励停在 adapter、resolve 时还给创建者;DVM 返回 Ignore 价格则再 reset、不结算,且这种重置没有次数上限 |
| `test_flag_*`、`test_unflag_*`、`test_pause_*`、`test_adminOnly`、`test_adminReset_*` | 03 | flag 后 1 小时安全期内不能手动裁决、非法 payout 被拒;安全期后才不能 unflag;pause 阻断 resolve;管理员专属函数的权限 |
| `test_initialize_*`、`test_priceDisputed_onlyOptimisticOracle` | 03 | 初始化会 prepareCondition 并向 OO 发请求;不支持的代币、重复初始化 revert;只有 OO 能回调 priceDisputed |
| `test_convert_N10_*` | 06 §0、§4 | N=10:资金占用、1 个 NO→9 个 YES |
| `test_ids_marketAndQuestionEncoding`、`test_questionLimit_255` | 06 §3.1 | marketId `0x48a8e31b…e200`、questionId 末字节、burn 地址 `0xa5ef39c3…2966`、上限 255 |
| `NegRiskOperatorTest` | 06 §3.6 | flag / emergencyResolve 的权限与 `DELAY_PERIOD = 0` |
| `FeeModule.t.sol` | 06b §3 | 买 100@0.40、200bps、意图费 1.5 → 收 2.0 退 0.5;意图 0 / 2.5;卖 100@0.70 收 0.6 退 0.2 |
| `CTFOpinionVariant.t.sol` | 02 | Opinion 版与 Gnosis 原版的相同点与差异 |
| `SecurityHistory.t.sol` | 09 | 鬼成交四个向量(nonce / 授权 / 余额 / 收货拒收,均带"恢复条件即成交"的对照);ChainSecurity 已修复项(费率入哈希、零地址签名者)与 Risk Accepted 项(误转代币被下一个 taker 吞掉) |

真实的运行输出与逐项对照见 `docs/13-prediction-market/08-lab-report.md`。

## 已知限制

1. **`forge test` 的 stderr 有噪声**:forge 1.8 内置的 solar 前端不认 solc 的「上下文重映射」,会打印一批
   `error: file src/... not found`(出自 `lib/neg-risk-ctf-adapter` 内部的 `src/...` 引用)。编译与测试本身**不受影响**(退出码 0、全部通过),
   所以建议 `forge test 2>/dev/null`。`foundry.toml` 已关掉 `lint_on_build`。
2. **没覆盖的**:真实 DVM 的投票过程(测试里用可手动设定结果的替身);`NegRiskCtfExchange` / `NegRiskFeeModule` 与 Exchange 的联动(neg-risk 仓库 submodule 钉的是更老的
   `ctf-exchange@2745c30` 与 `exchange-fee-module@9abb8cd`,与本工程固定的版本不同,见 lab-report);ERC-1271 的真实钱包验签(`SecurityHistory.t.sol` 只用一个无条件认可的替身钱包,复现"收货拒收");`fillOrder`/`fillOrders`。
3. **Proxy / Safe 工厂是替身**(`MockFactories.sol`):交易所只用「implementation + 工厂地址」按 CREATE2 公式**推导**钱包地址,从不要求该地址有代码,
   所以测试里推导出的地址无代码,用 `vm.prank` 代它授权。没有使用 Polygon 真实的工厂地址。
4. **ECDSA 签名字节与文章里的 Python 不同**:同一个 orderHash,Foundry 的 `vm.sign` 与文章里 Python 选的随机数 k 不同,(r,s) 不同;
   测试里验证了**文章里那组签名在 EVM 里 `ecrecover` 同样还原出 maker**,所以不是不一致。
5. Opinion 版 artifact 未与 BscScan 上的链上字节码比对(无网络访问主网);编译设置按 Gnosis 官方 truffle 配置(optimizer runs=200)推定,
   元数据哈希与实际部署必然不同,只能保证 ABI 与行为对照有效。
6. 测试里的私钥都是 `vm.addr(固定数字)` 的派生(0xA11CE、0xB0B),仅限测试;仓库里没有任何真实私钥。

## 校验

```bash
forge test 2>/dev/null          # 103 个测试(artifact 齐全时)
node scripts/build-ctf.mjs      # 重编 CTF,git diff 应为空(同一 solc 版本下)
```
