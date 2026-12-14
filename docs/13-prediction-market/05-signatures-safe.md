---
authors: [ivanzzeth]
created: 2026-12-15
status: stable
description: "签名类型与 Safe / ERC-1271 校验"
---

# 签名与 Safe 校验:maker、signer 与四种 signatureType

> 引用约定:`文件:行号` 指 `prediction-market/lib/ctf-exchange/src/exchange/`(HEAD `ed5c770`)。Safe 合约引用的是 Safe 官方仓库 `safe-smart-account/contracts/`(版本常量 `VERSION = "1.3.0"`,`GnosisSafe.sol:33`),**只覆盖 1.3.0**。上一章见 [04 CTFExchange 原理与架构](04-ctf-exchange.md),脚本里的 `evmlite.py`、示例订单都来自该章。

## 0. 钩子

> "用户用邮箱登录,根本没装 MetaMask,资金放在一个合约钱包里。合约没有私钥,不会签名——这笔订单凭什么可验证?订单里 `maker` 和 `signer` 为什么是两个字段?"

一句话答案:`maker` 是**出钱的地址**(钱包),`signer` 是**真正按下签名的私钥**。合约要验两件事:签名确实来自 signer;signer 确实"属于"maker。第二件事有四种验法,就是四种 `signatureType`。

## 1. 直觉

```text
EOA        maker = signer              → 我自己的钱包,自己签
POLY_PROXY maker = 钱包(代理合约)      → 钱包地址是 owner 的 CREATE2 函数,重算一遍比对即可
POLY_SAFE  maker = Safe(代理合约)      → 同上,只是钱包是 Gnosis Safe 代理
POLY_1271  maker = 合约钱包 = signer   → 直接问合约:这个签名你认吗?(ERC-1271)
```

前三种的巧思:**钱包地址由工厂用 CREATE2 确定性部署,所以地址是 owner 的函数**。验证者不必调用钱包(甚至钱包还没部署也行),只要重算地址、比对 `maker`。代价见 §6:它绑定的是"部署时的 owner",不是"此刻的 owner"。

## 2. 从零推导

1. 合约账户没有私钥 → 不能直接 `ecrecover`。通用方案是 **ERC-1271**:合约自己实现 `isValidSignature(hash, sig)`,返回魔数 `0x1626ba7e` 表示认可。这就是第 3 种(最后加入的)。
2. 但 Polymarket 的用户钱包是**自家工厂批量部署**的(`docs/mixins/ProxyFactoryHelper.md` 开头:最初是自研钱包,后来换成 Gnosis Safe,为向后兼容两种都支持)。工厂的 CREATE2 公式:`address = keccak256(0xff ‖ factory ‖ salt ‖ keccak256(initCode))[12:]`,其中 `salt` 取自 owner。于是 `owner → 钱包地址` 是纯函数。
3. 这样每笔订单只需:① `ecrecover` 得到 signer;② 重算 `f(signer)` 等于 `maker`。**无需任何外部状态**,省 gas,且钱包未部署时也能验签(counterfactual)。
4. 缺点:`f` 只记得"部署时的 owner",所以 Safe 后来换了 owner,旧 owner 仍能凭 `f(旧owner)==Safe` 签单(§6)。要跟踪"当前 owner",必须走 ERC-1271 去问钱包本身。

## 3. 对照源码走读

### 3.1 signatureType 取值(以源码为准)

| 值 | 枚举 | maker | signer | 签的是什么 | 合约额外校验 |
|---|---|---|---|---|---|
| 0 | `EOA` | 同 signer | EOA | ECDSA(orderHash) | `signer == maker`(`Signatures.sol:72`) |
| 1 | `POLY_PROXY` | Polymarket Proxy 钱包 | 钱包 owner EOA | ECDSA(orderHash) | `getPolyProxyWalletAddress(signer) == maker`(`:101`) |
| 2 | `POLY_GNOSIS_SAFE` | Polymarket 工厂部署的 Safe | 部署时指定的 owner EOA | ECDSA(orderHash) | `getSafeAddress(signer) == maker`(`:117`) |
| 3 | `POLY_1271` | 合约钱包 | 必须等于 maker | 由合约自定义 | `signer == maker`、`maker.code.length > 0`、`isValidSignatureNow`(`:130-131`) |

定义在 `OrderStructs.sol:39-48`。**上游文档 `docs/mixins/Signatures.md` 只写了前三种**,第 4 种 `POLY_1271` 只在源码里;而且仓库里 2022 年 Polygon 部署的字节码(`broadcast/ExchangeDeployment.s.sol/137/deployExchange-latest.json`)中找不到 1271 选择子 `0x1626ba7e`,据此**推断**线上那版没有 1271,是后加的(没有 git 历史可证)。**版本旁证(已 diff 证实)**:neg-risk 仓库钉的 `ctf-exchange@2745c30` 里 `SignatureType` 只有 EOA / POLY_PROXY / POLY_GNOSIS_SAFE 三种、`Signatures.sol` 没有 1271 校验(lab-report §7 第 1 条),所以 1271 确是后加的;NegRisk 版 Exchange 部署的是这个更老的版本时,本章 `POLY_1271` 一节对它不成立,见 [06 章开头的版本差异框](06-neg-risk.md)。

### 3.2 分发与各路径

`validateOrderSignature`(`Signatures.sol:21-25`)调 `isValidSignature(order.signer, order.maker, orderHash, order.signature, order.signatureType)`;分发见 `:37-57`:EOA → Safe → 1271 → **其余一律当 POLY_PROXY**(`:53-56`)。枚举值越界(>3)据 Solidity 0.8 的 ABI 解码校验会在入口就 revert(未实测)。

- `verifyECDSASignature`(`:80-86`):`ECDSA.recover(hash, sig) == signer`。用的是 OZ `ECDSA`(`:5`),**签名长度不对或恢复出零地址会 revert 而不是返回 false**(注释 `:76`;测试 `CTFExchange.t.sol:146-150` 期望 `"ECDSA: invalid signature length"`)。上游 docs 写的 `SilentECDSA` 与源码不符。
- 关键:`hash` 就是 04 章的 order hash(已含 Exchange 的 EIP-712 域),**不是** Safe 自己的 SafeTx / SafeMessage 哈希。所以类型 1、2 里,owner 用普通钱包的 `eth_signTypedData_v4` 对 Exchange 的域签即可;**Safe 合约在整个验签中一次都没被调用**。

### 3.3 地址推导:`PolyFactoryHelper` / `PolyProxyLib` / `PolySafeLib`

- `PolyFactoryHelper.sol:41-60`:`getPolyProxyFactoryImplementation()` 去**实时调用** `proxyFactory.getImplementation()`;`getSafeFactoryImplementation()` 实时调用 `safeFactory.masterCopy()`;再交给两个 lib。工厂地址在构造函数里设置(`:25-28`),admin 可改(`:62-70`,`CTFExchange.sol:97,103`)。
- Proxy(`PolyProxyLib.sol:8-35`):`salt = keccak256(abi.encodePacked(owner))`;initCode 是手工拼的 99 字节克隆代码(嵌入 factory 与 implementation 两个地址)加 `abi.encodeWithSignature("cloneConstructor(bytes)", new bytes(0))` 共 68 字节,合计 167 字节。第 26-30 行的几个 `mstore` 偏移会互相覆盖(例如第 28 行那个字的最后一个字节被第 29 行写入的 `target` 首字节覆盖),脚本用字节数组逐步模拟复现。
- Safe(`PolySafeLib.sol:7-34`):`salt = keccak256(abi.encode(owner))`(32 字节左补零,与 Proxy 的 20 字节紧凑编码**不同**);initCode = 内嵌的 `proxyCreationCode`(369 = 0x171 字节,与字节码头部 `PUSH2 0x0171` 吻合)‖ `abi.encode(masterCopy)`(32 字节)。
- 这里 Safe 工厂并非官方 `GnosisSafeProxyFactory`:官方工厂没有 `masterCopy()` 函数,salt 也是 `keccak256(keccak256(initializer), saltNonce)`(1.3.0 版 `GnosisSafeProxyFactory.sol:48`)。所以 Polymarket 用的是**自定义工厂**,其源码不在素材里,**未能核实**。
- `proxyCreationCode` 与 solc 0.8.4 编译的 `GnosisSafeProxy` 一脉相承(尾部元数据 `…6c63430008040033`,fallback 里 `0xa619486e` 即 `masterCopy()` 选择子,可对照 1.3.0 版 `GnosisSafeProxy.sol` 的 fallback);是否与某个官方发布版字节完全一致**未能核实**。

### 3.4 POLY_1271 与 Safe 的 EIP-712(1.3.0 源码)

`verifyPoly1271Signature`(`Signatures.sol:125-132`)用 Solady 的 `SignatureCheckerLib.isValidSignatureNow`。Solady 子模块**未检出**,所以其内部(对合约 signer 做 `staticcall isValidSignature(bytes32,bytes)` 并比对 `0x1626ba7e`;对 64/65 字节签名可能先尝试 ecrecover)据其公开实现,**未能本地核实**。上游 mock 钱包(`src/dev/mocks/ERC1271Mock.sol:15-17`)就是 `ECDSA.recover(hash, sig) == signer ? 0x1626ba7e : 0`。

当 maker 是 **Safe** 时,链路是双重封装(`CompatibilityFallbackHandler.sol`):

1. Exchange → Safe 代理 `isValidSignature(bytes32 orderHash, bytes sig)`,落到 fallback handler(`:66-70`),它回调 Safe 的 `isValidSignature(abi.encode(orderHash), sig)`。
2. handler 的 bytes 版(`:28-38`):`messageHash = keccak256(0x1901 ‖ safe.domainSeparator() ‖ keccak256(abi.encode(SAFE_MSG_TYPEHASH, keccak256(abi.encode(orderHash)))))`(`:51-54`),`SAFE_MSG_TYPEHASH = keccak256("SafeMessage(bytes message)")`(`:14`)。`domainSeparator` 只含 chainId 与 Safe 自身地址(`GnosisSafe.sol:349-351`)。
(Safe 的 fallback 用 `call` 把请求转给 handler,所以 handler 里的 `msg.sender` 就是这个 Safe:`base/FallbackManager.sol:31-50`。)
3. 再 `safe.checkSignatures(messageHash, data, sig)`(`GnosisSafe.sol:221-230`)→ `checkNSignatures`(`:240`):按 `v` 分支——0=合约签名,1=已批准哈希,`>30`=eth_sign,**否则 `ecrecover(dataHash, v, r, s)`**(`:299`);要求恢复出的 owner 在 `owners` 里、地址严格递增(`:301`),且份数 ≥ threshold。

所以:**对 Safe 做 1271,owner 要签的是 SafeMessage 封装后的摘要,不是 Exchange 的 orderHash**;直接签 orderHash 会失败(§4.3 实测)。

### 3.5 测试覆盖

`ERC1271Signature.t.sol:8-60` 覆盖 1271 的成功、错 signer、错类型、非合约、非 1271 合约、signer≠maker。**Proxy/Safe 路径在上游仓库测试里没有覆盖**:测试部署时两个工厂传的是 `address(0)`(`BaseExchangeTest.sol:74`)。本系列配套的 Foundry 工程用 Mock 工厂补测了"推导路径"(见 §4.1 末的实测行),但 ERC-1271(类型 3)与 Safe 双重封装仍未实测(该工程 README「已知限制」第 2 条)。

## 4. 带数字走一遍

脚本里工厂地址取自 broadcast 的**真实部署参数**:ProxyFactory `0xaB45c5A4B0c941a2F231C04C3f49182e1A254052`,SafeFactory `0xaacFeEa03eb1561C4e67d661e40682Bd20E3541b`(链 137)。`implementation` / `masterCopy` 在仓库里查不到(要链上调用工厂读取),脚本用占位 `0x1111…1111`。**所以下面的钱包地址是"算法演示值",不是真实钱包**。

### 4.1 CREATE2 推导(alice = 演示私钥对应的地址 `0x8a4d826711d578fbdfd9b00694a6195ac8f8a480`)

演示私钥由标签哈希派生(`evmlite.demo_key`),无任何资金。

| 项 | 值 |
|---|---|
| Proxy initCode | 167 字节 = 99 + 68;工厂地址在偏移 13..32,implementation 在 64..83(脚本断言) |
| Proxy initCodeHash | `0x9942e1549e9b05f072cea1f8b1ece115dc18b724b4e4ef7570e29ce4e17aaeb3` |
| alice 的 Proxy 钱包 | `0x7cfa579cdcda9c2ecc555ebe2506be921e59eb2c` |
| Safe salt(alice) | `0x8979c1f6f5fde688e5a8a5fbb51a4f4a1ed611167541af57e80f1de19e3de84e` |
| Safe initCodeHash | `0x47a60fa3b435916c04a1ba9fb7c369d00924061fbbf75b62f28a747ff3aa8e86` |
| alice 的 Safe | `0x004dc9546119e5fd98cb549a0fdd86ba172e8bb3` |
| 把 masterCopy 换成 `0x2222…2222` | alice 的 Safe 变成 `0xcd7987962e6e8bf8716fcfe5075b795be14a140f` |

公式自检:先用 EIP-1014 官方向量验证 `create2()` 实现(通过)。末行说明:**implementation/masterCopy 参与哈希,所以工厂升级它,所有旧钱包的"推导地址"都会变**(因为 `getImplementation()`/`masterCopy()` 是实时读取,`PolyFactoryHelper.sol:41-48`;工厂的行为本身**未能核实**)。

> 实测:everything-solidity/prediction-market/test/Exchange.t.sol::test_signature_polyProxy_derivedWallet 与 test_signature_polySafe_derivedWallet(用 `MockFactories.sol` 的工厂替身,交易所按 CREATE2 公式推导出钱包地址,订单照样成交、头寸落在推导出的地址上;推导地址无代码也能验签),forge 输出见 [合约实测报告](08-lab-report.md)。注意:这两个测试用的是 Mock 工厂地址与 implementation,打印出的钱包地址(如 `0x00Fe…4984`、`0xf7bF…5Ff2`)与本节脚本的演示值(`0x7cfa…eb2c`、`0x004d…8bb3`)**不可直接比对**,验证的是"推导机制与验签路径",不是同一组地址。

### 4.2 四条路径、延展性、重放(脚本输出)

- EOA:signer=maker 通过;signer≠maker 失败。
- Safe(类型 2):alice 签、maker=alice 的 Safe → 通过;maker=bob 的 Safe → 推导对不上,失败;bob 签却谎称 signer=alice → `ecrecover` 得到 bob ≠ alice,失败。
- 1271:maker 没有代码 → 直接 false。
- 延展性:`(r, n−s, v^1)` 裸 `ecrecover` 恢复**同一地址**,但按 OZ 4.x 的 `recover`(子模块未检出,据公开行为与上面 `ECDSA: invalid signature length` 测试的措辞)会因高 s 值 revert(`ECDSA: invalid signature 's' value`);且订单状态以 order hash 为键、签名不入哈希,所以即便过关也只是同一张订单。
- 重放:同一份签名,换成"另一合约地址"或"另一条链(chainId=56)"后,订单摘要变了,`ecrecover` 恢复出**无关地址**,验签失败。这就是域里放 `chainId` 与 `verifyingContract` 的意义。

> 实测:everything-solidity/prediction-market/test/Exchange.t.sol::test_revert_invalidSignature_wrongKey、test_revert_invalidSignature_tamperedAmount、test_revert_invalidSignature_signerNotMaker_EOA、test_revert_invalidSignature_proxyMismatch(别人私钥签 / 签后改金额 / EOA 的 signer≠maker / 代理地址不匹配,全部 `InvalidSignature`),以及 test_eip712_matchesManualPython(chainId 137 与 56 的 orderHash 不同,即跨链摘要不同),forge 输出见 [合约实测报告](08-lab-report.md)。延展性 `(r, n−s, v^1)` 与 OZ 高 s 拒绝未单独实测。

### 4.3 Safe 作为 1271 maker 的"双重封装"实测

| 签法 | Safe 1.3.0 `isValidSignature` 结果 |
|---|---|
| owner 直接对 Exchange 的 orderHash 签(类型 2 的签法) | 失败 |
| owner 对 SafeMessage 封装后的 digest 签 | 通过 |
| owner 集合换成 bob 后,alice 的旧签名 | 失败(1271 路径看**当前** owner) |

脚本还断言了计算得到的 `SAFE_MSG_TYPEHASH = 0x60b3cbf8…6150fbca` 与 `DOMAIN_SEPARATOR_TYPEHASH = 0x47e79534…79469218`,和 Safe 源码常量一致(`CompatibilityFallbackHandler.sol:14`、`GnosisSafe.sol:38`)。

> 实测状态:本节 Safe 作为 1271 maker 的"双重封装"表**没有**在 Foundry 里实测(ERC-1271 / `POLY_1271` 未覆盖,见该工程 README「已知限制」第 2 条),结论来自上面 Python 对 Safe 1.3.0 源码的复刻,并非链上运行结果。

<details>
<summary>create2_derive.py 与输出(用法:python create2_derive.py &lt;ctf-exchange/src/exchange 目录&gt;)</summary>

```python
# create2_derive.py — 复现 PolyProxyLib / PolySafeLib 的 CREATE2 地址推导(逐字节对照源码)
import re, sys
from evmlite import *
SRC = sys.argv[1]   # ctf-exchange/src/exchange 目录
def create2(deployer, salt, init_hash): return "0x" + k256(b"\xff" + bytes.fromhex(deployer[2:]) + salt + init_hash)[12:].hex()
# 0) 先用 EIP-1014 官方向量自检 CREATE2 公式
assert create2("0x" + "00" * 20, bytes(32), k256(bytes.fromhex("00"))).lower() == "0x4d1a2e2bb4f88f0250f26ffff098b0b30b26bf38"
print("EIP-1014 向量自检通过")

def mstore(mem, off, word32): mem[off:off + 32] = word32     # 模拟 EVM mstore(会覆盖相邻字节)
def poly_proxy_init_code(factory, impl):                      # PolyProxyLib._computeCreationCode(PolyProxyLib.sol:22-35)
    mem = bytearray(160)                                      # buffer 数据区从 0 起;源码里偏移 = add(buffer,X) 即 X-0x20
    mstore(mem, 0x20 - 0x20, bytes.fromhex("3d3d606380380380913d393d73bebebebebebebebebebebebebebebebebebebe"))
    mstore(mem, 0x2d - 0x20, bytes.fromhex(factory[2:]) + bytes(12))        # mul(deployer, 2^96):地址在高 20 字节
    mstore(mem, 0x41 - 0x20, bytes.fromhex("5af4602a57600080fd5b602d8060366000396000f3363d3d373d3d3d363d73be"))
    mstore(mem, 0x60 - 0x20, bytes.fromhex(impl[2:]) + bytes(12))
    mstore(mem, 116 - 0x20, bytes.fromhex("5af43d82803e903d91602b57fd5bf30000000000000000000000000000000000"))
    cons = k256(b"cloneConstructor(bytes)")[:4] + w(0x20) + w(0)         # abi.encodeWithSignature("cloneConstructor(bytes)", new bytes(0))
    return bytes(mem[:99]) + cons                                       # new bytes(99) 只取前 99 字节
def proxy_wallet(owner, factory, impl):
    return create2(factory, k256(bytes.fromhex(owner[2:])), k256(poly_proxy_init_code(factory, impl)))   # salt = keccak(abi.encodePacked(owner))
def safe_creation_code(): return bytes.fromhex(re.search(r'hex"([0-9a-f]+)"', open(SRC + "/libraries/PolySafeLib.sol").read()).group(1))
def safe_wallet(owner, factory, master):                                # PolySafeLib.getSafeAddress(PolySafeLib.sol:13-21)
    init = safe_creation_code() + w(int(master, 16))                    # abi.encodePacked(creationCode, abi.encode(masterCopy))
    return create2(factory, k256(w(int(owner, 16))), k256(init))        # salt = keccak(abi.encode(owner))

PROXY_FACTORY, SAFE_FACTORY = "0xaB45c5A4B0c941a2F231C04C3f49182e1A254052", "0xaacFeEa03eb1561C4e67d661e40682Bd20E3541b"  # 取自 broadcast/137 部署参数
IMPL = MASTER = "0x" + "11" * 20            # 演示占位:真实值要链上调 factory.getImplementation()/masterCopy() 读取(仓库里没有)
alice, bob = addr_of(demo_key("demo-alice")), addr_of(demo_key("demo-bob"))
code = poly_proxy_init_code(PROXY_FACTORY, IMPL)
print("\n[Proxy] initcode 长度 =", len(code), "(99+68);工厂地址位置", code[13:33].hex() == PROXY_FACTORY[2:].lower(), ";impl 位置", code[64:84].hex() == IMPL[2:])
print("[Proxy] initcode 前 13 字节 =", code[:13].hex(), "| 中段 =", code[33:64].hex(), "| 尾 =", code[84:99].hex())
print("[Proxy] initCodeHash =", hx(k256(code)))
print("[Proxy] alice 的钱包 =", proxy_wallet(alice, PROXY_FACTORY, IMPL)); print("[Proxy] bob   的钱包 =", proxy_wallet(bob, PROXY_FACTORY, IMPL))
sc = safe_creation_code()
print("\n[Safe] proxyCreationCode 长度 =", len(sc), "= 0x%x(与字节码头部 PUSH2 0x0171 一致);+32 字节构造参数 masterCopy" % len(sc))
print("[Safe] salt(alice) =", hx(k256(w(int(alice, 16))))); print("[Safe] initCodeHash =", hx(k256(sc + w(int(MASTER, 16)))))
print("[Safe] alice 的 Safe =", safe_wallet(alice, SAFE_FACTORY, MASTER)); print("[Safe] bob   的 Safe =", safe_wallet(bob, SAFE_FACTORY, MASTER))
print("[Safe] 换一个 masterCopy -> 地址整个变:", safe_wallet(alice, SAFE_FACTORY, "0x" + "22" * 20))
```

输出:

```text
EIP-1014 向量自检通过

[Proxy] initcode 长度 = 167 (99+68);工厂地址位置 True ;impl 位置 True
[Proxy] initcode 前 13 字节 = 3d3d606380380380913d393d73 | 中段 = 5af4602a57600080fd5b602d8060366000396000f3363d3d373d3d3d363d73 | 尾 = 5af43d82803e903d91602b57fd5bf3
[Proxy] initCodeHash = 0x9942e1549e9b05f072cea1f8b1ece115dc18b724b4e4ef7570e29ce4e17aaeb3
[Proxy] alice 的钱包 = 0x7cfa579cdcda9c2ecc555ebe2506be921e59eb2c
[Proxy] bob   的钱包 = 0xf9243feccbd80a249c2c93d0ede9e69e8948c0d5

[Safe] proxyCreationCode 长度 = 369 = 0x171(与字节码头部 PUSH2 0x0171 一致);+32 字节构造参数 masterCopy
[Safe] salt(alice) = 0x8979c1f6f5fde688e5a8a5fbb51a4f4a1ed611167541af57e80f1de19e3de84e
[Safe] initCodeHash = 0x47a60fa3b435916c04a1ba9fb7c369d00924061fbbf75b62f28a747ff3aa8e86
[Safe] alice 的 Safe = 0x004dc9546119e5fd98cb549a0fdd86ba172e8bb3
[Safe] bob   的 Safe = 0xe67054f7cc586e1696f1f18298878dd4048cf872
[Safe] 换一个 masterCopy -> 地址整个变: 0xcd7987962e6e8bf8716fcfe5075b795be14a140f
```

</details>

<details>
<summary>sig_check.py 与输出(需与 04 章的 evmlite.py、eip712_order.py 放同一目录)</summary>

```python
# sig_check.py — 用 Python 复现 Signatures.sol 四条验签路径 + 延展性 + 跨域重放 + Safe 1.3.0 的 1271 双重封装
from evmlite import *
import io, contextlib
with contextlib.redirect_stdout(io.StringIO()):      # 复用 04 章脚本里的示例订单与域(其输出已在 04 章展示,这里静音)
    from eip712_order import domain_sep, digest, DS, sh as STRUCT_HASH, oh as ORDER_HASH, EXCHANGE, PK
BOB_PK = demo_key("demo-bob"); alice, bob = addr_of(PK), addr_of(BOB_PK)
def ecdsa_ok(signer, h, sig):                        # OZ ECDSA.recover(h, sig) == signer(65 字节 r‖s‖v;高 s 在 OZ 4.x 里直接 revert)
    r, s, v = sig
    if s > N // 2: raise ValueError("ECDSA: invalid signature 's' value")
    return recover(h, r, s, v) == signer
derive_wallet = {"proxy": {alice: "0xPROXY_OF_ALICE"}, "safe": {alice: "0xSAFE_OF_ALICE"}}   # 地址推导见 create2_derive.py,这里用名字代替
def verify(stype, signer, maker, h, sig, code_at=()):    # Signatures.sol:37-57
    if stype == 0: return signer == maker and ecdsa_ok(signer, h, sig)                                        # EOA
    if stype == 2: return ecdsa_ok(signer, h, sig) and derive_wallet["safe"].get(signer) == maker              # POLY_GNOSIS_SAFE
    if stype == 3: return signer == maker and maker in code_at and ecdsa_ok(signer, h, sig)                   # POLY_1271(此处用 ecdsa 充当合约内部校验)
    return ecdsa_ok(signer, h, sig) and derive_wallet["proxy"].get(signer) == maker                           # POLY_PROXY
sig = sign(PK, ORDER_HASH)
print("\n== 四条路径 ==")
print("EOA   signer=maker=alice,alice 签        ->", verify(0, alice, alice, ORDER_HASH, sig))
print("EOA   signer=alice,maker=别人             ->", verify(0, alice, bob, ORDER_HASH, sig), "(EOA 要求 signer==maker)")
print("SAFE  alice 签,maker=alice 的 Safe        ->", verify(2, alice, "0xSAFE_OF_ALICE", ORDER_HASH, sig))
print("SAFE  alice 签,maker=bob 的 Safe(越权)   ->", verify(2, alice, "0xSAFE_OF_BOB", ORDER_HASH, sig), "(推导地址对不上)")
print("SAFE  bob 签但谎称 signer=alice            ->", verify(2, alice, "0xSAFE_OF_ALICE", ORDER_HASH, sign(BOB_PK, ORDER_HASH)), "(ecrecover 恢复出 bob≠alice)")
print("PROXY alice 签,maker=alice 的 Proxy      ->", verify(1, alice, "0xPROXY_OF_ALICE", ORDER_HASH, sig))
print("1271  maker 无代码(普通 EOA)              ->", verify(3, alice, alice, ORDER_HASH, sig, code_at=()), "(maker.code.length==0 直接 false)")

print("\n== 签名延展性 (r, n-s, v^1) ==")
r, s, v = sig; r2, s2, v2 = r, N - s, 55 - v
print("原签名恢复:", recover(ORDER_HASH, r, s, v)); print("延展签名恢复:", recover(ORDER_HASH, r2, s2, v2), "(裸 ecrecover 同一地址)")
try: ecdsa_ok(alice, ORDER_HASH, (r2, s2, v2))
except ValueError as e: print("经 OZ 式 recover ->", e)
print("订单状态 key = orderHash(不含 signature),所以即使延展签名过关,也只是同一订单,不会多成交一次")

print("\n== 跨链 / 跨合约重放 ==")
other = domain_sep("Polymarket CTF Exchange", "1", 137, "0x" + "ab" * 20)           # 同链、另一个 Exchange 合约
bsc = domain_sep("Polymarket CTF Exchange", "1", 56, EXCHANGE)                          # 同地址、另一条链
for nm, d in [("原域", DS), ("另一合约", other), ("另一条链", bsc)]:
    h = digest(d, STRUCT_HASH); print(f"{nm:<6} digest={h.hex()[:12]}…  用 alice 的原签名恢复 -> {recover(h, *sig)}  == alice? {recover(h, *sig) == alice}")

print("\n== Safe 1.3.0 作为 POLY_1271 的 maker:isValidSignature(bytes32,bytes) 的双重封装 ==")
SAFE_MSG_TYPEHASH = k256(b"SafeMessage(bytes message)"); DOM_T = k256(b"EIP712Domain(uint256 chainId,address verifyingContract)")
assert hx(SAFE_MSG_TYPEHASH).startswith("0x60b3cbf8") and hx(SAFE_MSG_TYPEHASH).endswith("6150fbca")   # 与 Safe 源码常量一致
assert hx(DOM_T).startswith("0x47e79534") and hx(DOM_T).endswith("79469218")
print("SAFE_MSG_TYPEHASH =", hx(SAFE_MSG_TYPEHASH), "| DOMAIN_SEPARATOR_TYPEHASH =", hx(DOM_T), "(均与 Safe 1.3.0 源码常量一致)")
SAFE = "0x" + "5a" * 20; safe_dom = k256(DOM_T + w(137) + a(SAFE))                    # GnosisSafe.domainSeparator():chainId + 自身地址
message = w(int.from_bytes(ORDER_HASH, "big"))                                          # CompatibilityFallbackHandler:abi.encode(_dataHash)
safe_digest = digest(safe_dom, k256(SAFE_MSG_TYPEHASH + k256(message)))                 # getMessageHashForSafe
owners = {alice}
def safe_is_valid_signature(order_hash, s):                                             # Safe.checkNSignatures 的 ecrecover 分支(threshold=1, v∈{27,28})
    d = digest(safe_dom, k256(SAFE_MSG_TYPEHASH + k256(w(int.from_bytes(order_hash, "big")))))
    return recover(d, *s) in owners
print("owner 直接对 orderHash 签(POLY_GNOSIS_SAFE 的签法)喂给 Safe.isValidSignature ->", safe_is_valid_signature(ORDER_HASH, sign(PK, ORDER_HASH)))
print("owner 对 SafeMessage 封装后的 digest 签                              ->", safe_is_valid_signature(ORDER_HASH, sign(PK, safe_digest)))
owners = {bob}; print("owner 换成 bob 之后,alice 旧签名                                      ->", safe_is_valid_signature(ORDER_HASH, sign(PK, safe_digest)), "(1271 路径看的是当前 owner;类型 2 看的是 CREATE2 推导)")
```

输出:

```text

== 四条路径 ==
EOA   signer=maker=alice,alice 签        -> True
EOA   signer=alice,maker=别人             -> False (EOA 要求 signer==maker)
SAFE  alice 签,maker=alice 的 Safe        -> True
SAFE  alice 签,maker=bob 的 Safe(越权)   -> False (推导地址对不上)
SAFE  bob 签但谎称 signer=alice            -> False (ecrecover 恢复出 bob≠alice)
PROXY alice 签,maker=alice 的 Proxy      -> True
1271  maker 无代码(普通 EOA)              -> False (maker.code.length==0 直接 false)

== 签名延展性 (r, n-s, v^1) ==
原签名恢复: 0x8a4d826711d578fbdfd9b00694a6195ac8f8a480
延展签名恢复: 0x8a4d826711d578fbdfd9b00694a6195ac8f8a480 (裸 ecrecover 同一地址)
经 OZ 式 recover -> ECDSA: invalid signature 's' value
订单状态 key = orderHash(不含 signature),所以即使延展签名过关,也只是同一订单,不会多成交一次

== 跨链 / 跨合约重放 ==
原域     digest=0761aab88399…  用 alice 的原签名恢复 -> 0x8a4d826711d578fbdfd9b00694a6195ac8f8a480  == alice? True
另一合约   digest=9e2e1644d5c9…  用 alice 的原签名恢复 -> 0x6c34c8ed2dfc3cbef91de517b45248191ccaeda1  == alice? False
另一条链   digest=83120ede830c…  用 alice 的原签名恢复 -> 0xc1c84ec94c6b6faf06ca0911b0fcb4c7694238f6  == alice? False

== Safe 1.3.0 作为 POLY_1271 的 maker:isValidSignature(bytes32,bytes) 的双重封装 ==
SAFE_MSG_TYPEHASH = 0x60b3cbf8b4a223d68d641b3b6ddf9a298e7f33710cf3d3a9d1146b5a6150fbca | DOMAIN_SEPARATOR_TYPEHASH = 0x47e79534a245952e8b16893a336b85a3d9ea9fa8c573f3d803afb92a79469218 (均与 Safe 1.3.0 源码常量一致)
owner 直接对 orderHash 签(POLY_GNOSIS_SAFE 的签法)喂给 Safe.isValidSignature -> False
owner 对 SafeMessage 封装后的 digest 签                              -> True
owner 换成 bob 之后,alice 旧签名                                      -> False (1271 路径看的是当前 owner;类型 2 看的是 CREATE2 推导)
```

</details>

## 5. 结构图

```mermaid
flowchart TD
  O["订单 maker signer signatureType signature"] --> D{"signatureType"}
  D -->|"0 EOA"| E["signer 等于 maker<br/>且 ecrecover 等于 signer"]
  D -->|"1 POLY_PROXY"| P["ecrecover 等于 signer<br/>且 CREATE2 推导 Proxy 地址 等于 maker"]
  D -->|"2 POLY_GNOSIS_SAFE"| S["ecrecover 等于 signer<br/>且 CREATE2 推导 Safe 地址 等于 maker"]
  D -->|"3 POLY_1271"| K["signer 等于 maker 且有代码<br/>且合约 isValidSignature 返回魔数"]
  P --> F["工厂 getImplementation"]
  S --> G["工厂 masterCopy"]
  K --> W["合约钱包自定义规则<br/>Safe 则是 SafeMessage 封装加 owner 签名"]
```

```mermaid
sequenceDiagram
  participant X as CTFExchange
  participant L as SignatureCheckerLib
  participant S as Safe 代理
  participant H as FallbackHandler
  X->>L: isValidSignatureNow(maker, orderHash, sig)
  L->>S: isValidSignature(bytes32 orderHash, sig)
  S->>H: fallback 转发
  H->>S: isValidSignature(abi.encode(orderHash), sig)
  S->>H: 回调 bytes 版
  H->>S: checkSignatures(SafeMessage 摘要, data, sig)
  S-->>X: 魔数 0x1626ba7e 或 revert
```

## 6. 风险点

| 风险 | 说明 | 源码或脚本依据 |
|---|---|---|
| owner 转移后旧 owner 仍能签单(类型 1、2) | 地址由"部署时 owner"推导,不查钱包当前状态;新 owner 想签这个钱包反而推不出同一地址 | `PolyFactoryHelper.sol:52-60`、`PolySafeLib.sol:13-21` |
| implementation 或 masterCopy 变化 | 推导依赖工厂实时返回值,变化会使旧钱包全部验签失败 | `PolyFactoryHelper.sol:41-48`(工厂行为未能核实) |
| 签名延展性 | 裸 ecrecover 下 (r,n−s,v^1) 同样有效;OZ 4.x 拒高 s,且签名不入订单哈希,影响有限 | 脚本;`Hashing.sol:19-39` |
| 同合约重放 | 靠 `orderStatus` 与 `nonce`,与签名无关 | 04 章 §3.5 |
| 跨链/跨合约重放 | 靠 EIP-712 域(chainId + verifyingContract) | 脚本;OZ 4.x 链分叉时重算域为公开行为,未能本地核实 |
| 1271 的有效性随钱包状态变化 | 同一签名今天过、明天可能不过(换 owner、模块变动);也是它能跟踪 owner 的原因 | `Signatures.sol:125-132` |
| 1271 不支持未部署钱包 | `maker.code.length > 0` 要求先部署;类型 1、2 反而支持未部署 | `:130` |
| Safe 版本差异 | 仅覆盖 1.3.0:`checkNSignatures` 的合约签名(v=0)回调传 `data`(`GnosisSafe.sol:285`)。1.4.x 的变化**未能核实**,需查官方源码 | Safe 1.3.0 源码 |
| 改工厂的治理风险 | 改错/被劫持会令现有钱包用户验签失败;但冒充现成钱包需要 160 位地址原像,不可行(推断) | `CTFExchange.sol:97,103` |
| 签名异常是 revert 不是 false | 一张坏单会让整笔 `matchOrders` 回滚,需要运营商预校验 | `Signatures.sol:76`;测试 `:146-150` |

## 7. 一句话主旨

`signatureType` 回答的是"这个 signer 凭什么能代表 maker":EOA 用相等、Proxy/Safe 用 CREATE2 反推(便宜但只认部署时的 owner)、1271 直接问合约(灵活但要已部署)。上一章讲订单整体怎么撮合:[04 CTFExchange 原理与架构](04-ctf-exchange.md);下一章进入多结果市场:[06 NegRisk 多结果市场](06-neg-risk.md)。
