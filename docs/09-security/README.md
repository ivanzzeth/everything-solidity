---
authors: [ivanzzeth]
created: 2022-03-13
status: stable
description: "合约安全章节索引"
---

# 怎样让智能合约更安全

注意：除了下面的列表之外，您还可以 [SWC](https://swcregistry.io/)， [在 Guy Lando 的知识列表](https://github.com/guylando/KnowledgeLists/blob/master/EthereumSmartContracts.md) 和 [Consensys GitHub 存储库](https://consensys.github.io/smart-contract-best-practices/) 中找到更多安全建议和最佳实践。

并深入理解 [evm](https://ethereum.org/en/developers/docs/evm/) 的架构。


## 本章内容

| 篇 | 讲什么 |
| --- | --- |
| [漏洞清单](./vulnerabilities.md) | 重入、DoS、算术、访问控制、异常处理、时间戳、随机数、重放…… |
| [漏洞检测技术](./detection.md) | 静态/动态分析、符号执行、形式化验证、模糊测试 |
| 本页下文 | 生命周期视角的安全建议、设计模式、重大事件 |

## 建议

### 智能合约生命周期视角下的安全主题概览

![image-20230430183959870](../assets/image-20230430183959870.png)

Smart contract security is systematic engineering that should be explored from a global perspective. Accordingly, we classify current smart contract security solutions in terms of the evolution of the contract lifecycle**.** Similar to the traditional software lifecycle, we divide the contract lifecycle into four phases: *security design*, security *implementation*, *testing* *before deployment*, and *monitoring and analysis*. In any of these phases, contract security is paramount. Figure 10 illustrates the state of the art of smart contract security based on these phases.


The horizontal axis in Figure shows the evolution of the smart contract lifecycle. We clustered related research works into different themes spanning one or more phases. Each theme is represented by a rounded rectangle with a red title. For each theme, different types of related works, which are separated by commas, are shown in the body of the corresponding rectangle. We illustrate these themes in terms of different lifecycle phases in the following sections[3].

### 设计原则（DESIGN PRINCIPLE）

![image-20230430195954339](../assets/image-20230430195954339.png)

如上表所示，设计原则的关键词。

For example, the principle of *Prepare for failure* indicates that the contract code must be able to respond to bugs gracefully due to the lack of patching schemes. For instance, if an attack such as DAO occurs, the contract must be able to pause to avoid further fifinancial losses.

### 设计模式

#### 认真对待警告

如果编译器警告你某事，你应该改变它。即使您不认为此特定警告具有安全隐患，也可能隐藏在其下的另一个问题。我们发出的任何编译器警告都可以通过对代码的轻微更改来消除。

始终使用最新版本的编译器来通知所有最近引入的警告。

编译器发出的消息类型`info`并不危险，只是表示编译器认为可能对用户有用的额外建议和可选信息。

#### 限制以太币数量

限制可以存储在智能合约中的以太币（或其他代币）的数量。如果您的源代码、编译器或平台出现错误，这些资金可能会丢失。如果你想限制你的损失，限制以太币的数量。

#### 保持小型和模块化

使您的合同小而易懂。在其他合约或库中挑选出不相关的功能。关于源代码质量的一般建议当然适用：限制局部变量的数量、函数的长度等。给函数加以说明，以便其他人可以看到您的意图以及它是否与代码的作用不同。

#### 使用检查-效果-交互模式

大多数函数将首先执行一些检查（谁调用了函数，参数是否在范围内，它们是否发送了足够的以太币，这个人是否有令牌等）。这些检查应首先进行。

作为第二步，如果所有检查都通过，则应该对当前合约的状态变量产生影响。与其他合约的交互应该是任何功能的最后一步。

早期的合约延迟了一些效果，并等待外部函数调用以非错误状态返回。由于上面解释的重入问题，这通常是一个严重的错误。

另外请注意，对已知合约的调用可能反过来会导致对未知合约的调用，因此最好始终应用此模式。

#### 包括故障安全模式

虽然使您的系统完全去中心化将消除任何中介，但包含某种故障安全机制可能是一个好主意，尤其是对于新代码：

你可以在你的智能合约中添加一个函数来执行一些自我检查，比如“是否有任何以太币泄露？”、“代币的总和是否等于合约的余额？” 或类似的东西。请记住，您不能为此使用过多的气体，因此可能需要通过链下计算提供帮助。

如果自检失败，合约会自动切换到某种“故障安全”模式，例如禁用大部分功能，将控制权交给固定且受信任的第三方，或者只是将合约转换为简单的“把我的钱还给我”合同。

#### Mutex Pattern

利用全局锁来避免重入。

#### Emergency Stop Pattern

The *emergency stop* pattern can stop the execution of a contract if malicious behaviors are detected.

### 安全建模（SECURITY MODELING）

Due to semantic inconsistency between the code implementation and the contract requirements, the process of coding a contract using a Turing-complete language such as Solidity can be error-prone. Moreover, the order of instruction also affects the correctness of the contract execution.

A high-level specifification derived from business logic is characterized by rigorous and precise semantics, which facilitates formal verifification while mitigating the vulnerabilities in the implementation.

![image-20230430202105047](../assets/image-20230430202105047.png)

FSolidM allows developers to defifine smart contracts as fifinite state machines (FSMs) to help developers create more secure contracts by design. For instance, Figure shows an example of FSMs for blind auctions, where *ABB* is the initial state of the FSM. Each transition(e.g., *bid* and *close*) is associated with an action that a user can perform and may have a corresponding guard for the action. FSolidM provides an easy-to-use editor and a code generator for creating FSMs and automatically generating Ethereum contract code. Additionally, FSolidM offers a plugin mechanism to enable developers to easily eliminate security vulnerabilities in contracts.

### 安全开发（SECURITY DEVELOPMENT）

1. OpenZeppelin 等安全库的使用
2. 阅读并理解 EIPs 中安全相关的提案（例如 EIP155）
3. 可升级合约
4. 对常见漏洞的修复措施

### 安全模板（SECURITY TEMPLATE）

使用标准的经过安全审计的代码模板，通过提供白话文、修改参数等形式派生属于自己的智能合约。

Although they did not explicitly mention smart contract security in their works, we argue that standard code templates with security enhancements, such as security patterns and security libraries, can be extracted from business logic to signifificantly reduce errors in manual coding. If such security templates are built, they could be tested and certifified only once and then used by others while avoiding security issues.

### 严格的形式验证（RIGOROUS FORMAL VERIFICATION）

Rigorous formal verifification is a mathematical approach to verifying the correctness and security of a program. Smart contracts are very suitable for rigorous formal verifification because the contract program is small and time-bounded. Rigorous formal verifification is usually applied after the completion of the contract code, although more precisely, it can also be used to verify the correctness of the middle representation of smart contracts in the design or implementation phase (e.g., a high-level specifification derived from business logic in *security modeling*). There are several approaches to rigorously formalize and verify smart contracts. Among them, some are based on contract code, whereas some are based on Ethereum virtual machine (EVM) semantics. The latter can be viewed as tailored implementations of EVM that take into account the proof of security properties.

现有的工具：

- F*, a functional language equipped with an interactive proof assistant for program verifification. However, the translation only supports a fragment of EVM bytecode and leaves out many essential constructs.

- Lem, from which the interactive theorem prover Isabelle/HOL can be extracted to prove security properties of smart contracts. This work is the first formal EVM defifinition for smart contract verifification.

### 代码分析工具（CODE ANALYSIS TOOLS）

Thus far, only a few static code analysis tools, whether they rely on a rigorous formalization or not, have been implemented to improve code quality and security. The tools conduct static code analysis on the source code or bytecode of smart contracts without executing the programs. The analysis may include some or all of the following steps.

(I) Build an intermediate representation (IR), e.g., an abstract syntax tree (AST), for subsequent in-depth analysis.

(II) Enrich the IR with some additional information, likely coming from static control or data flow analysis and formal verifification techniques, such as *symbolic execution*, *abstract interpretation*, and *symbolic model checking*.

(III) Perform vulnerability detection according to a security pattern(anti-pattern or secure property) that defines the vulnerability criteria in IR terms.

- Oyente, one of the most popular automatic security analysis tools for EVM smart contracts, leverages *symbolic execution* with the constraint solver Z3 to fifind four common bugs (namely, transaction ordering dependence, timestamp dependence, mishandled exceptions, and reentrancy). *Symbolic execution* used by Oyente is a powerful technique for identifying vulnerabilities. However, it does not guarantee the exploration of all execution paths, which may result in false negatives.
- Securify is an abstract interpreter that explores all possible paths. Additionally, Securify, though non-open-source, is a tool available for smart contract code analysis using a web page. Then, it checks compliance and violation patterns to verify whether a security property holds. Compared with Oyente, Securify’s analysis is fully automated. Because patterns are expressed in a designated domain-specifific language (DSL) in Securify, anyone can easily extend new patterns to address new vulnerabilities.
- Zeus is scalable and is now available for the Fabric and Ethereum platforms. Unfortunately, Zeus is not open-source and is only used to analyze contracts whose source code is available. The evaluation shows that Zeus is sound with zero false negatives and a low false-positive rate, and it offers a signifificant improvement in analysis time over previous works, such as Oyente. Because most high-level languages already have mature LLVM bitcode translators.
- Octopus is a security analysis tool for smart contracts with EVM and WASM (WebAssembly) support. To improve analysis effificiency, Octopus can translate bytecode into an assembly representation (another IR format) using a disassembler and then simplify the assembly into static single assignment (SSA) representation for further optimization. Moreover, Octopus utilizes control flflow graphs and call flflow graphs to analyze security vulnerabilities and exploits *symbolic execution* to fifind new paths into a program. Compared to other tools, Octopus can perform security analysis of smart contracts on multiple blockchain platforms, including BTC, ETH, NEO, and EOS.

Another thing worth noting is that, unlike the approaches in security themes mentioned before, most code analysis tools, including Oyente, Securify, Zeus, Chaincode Scanner, Octopus, and TEETHER, analyze the control flflow graph or contract dependency graph. Accordingly, with these tools, it is possible to address some security issues in the situation where multiple smart contracts interact. That is, although a smart contract is not vulnerable, it still may be dangerous because it calls a vulnerable one.

### 安全审计

检查一段代码的人越多，发现的问题就越多。要求人们审查您的代码也有助于交叉检查以了解您的代码是否易于理解——这是良好智能合约的一个非常重要的标准。

An ideal audit will be a combination of automatic and manual code analysis. Generally, the automatic code analysis uses static code analysis tools, such as Oyente and Securify, to fifind vulnerabilities. These tools can save a signifificant amount of time for security auditors, but they may miss some critical security vulnerabilities. As a supplement, auditors can review every line of code and test them for different vulnerabilities by manual analysis Many smart contracts in public blockchains, such as Ethereum, do not have readily available source code, which makes audits challenging. To address this problem, Zhou *et al.* proposed a reverse- engineering tool entitled Erays to reconstruct high-level pseudocode based on EVM bytecode. With Erays, security auditors can not only explore code complexity and code reuse of Ethereum smart contracts but also uncover contract intention and behavior.

### 安全监控（SECURITY MONITORING）

Compared with static code analysis, which can reveal security vulnerabilities based on contract code before deployment, monitoring and analyzing transaction data on the blockchain can uncover many vulnerability exploits in real-time.

- By analyzing multiple invocations of an Ethereum contract during its run-time, Nikolić *et al*. systematically

  characterized a class of vulnerabilities that they call trace vulnerabilities. They focused their attention on three categories of contracts with trace vulnerabilities: greedy contracts (contracts that remain alive and lock Ether indefifinitely), prodigal contracts (contracts that leak funds carelessly to arbitrary users), and suicidal contracts (contracts that can be killed by any arbitrary user). They implemented MAIAN to specify and reason about trace properties. By employing symbolic analysis and a concrete validator, MAIAN fifinds exploits for the infamous Parity bug, which previous analyses failed to capture.

- Similar to ECF online detection, DappGuard [89] is an active monitoring and defense tool for Ethereum smart contracts that searches for attack fifingerprints from transaction logs or receipts to identify attacks. For example, vulnerability exploits for smart contracts can be discovered through high gas usage, strange message values, and suspicious fallback invocations in transaction logs or receipts. Combined with code analysis tools such as Oyente, DappGuard can be extended to monitor the anomalous behavior of smart contracts in real-time.


### 事后分析（POST HOC ANALYSIS）

With the increasing volume of blockchain transaction data, some data analysis or machine learning approaches can be applied to discover attacks or abnormal activities on the blockchain.


The Ponzi scheme, a classic fraud, can acquire a large amount of money and have a very negative impact on Ethereum. Chen *et al*. proposed an effective classifier to detect Ponzi schemes on Ethereum. Their approach utilizes data mining and machine learning to detect Ponzi contracts even if the source code for smart contracts is not available. By verifying smart contracts manually, account features and code features of Ponzi contracts were first extracted from the transactions and operation codes, respectively. Then, the authors proposed a classififier model based on XGBoost, which is proven to be effective in detecting Ponzi schemes. Figure illustrates the framework of their approach.

![image-20230430222720022](../assets/image-20230430222720022.png)

### 相关工具链接

![image-20230430222502411](../assets/image-20230430222502411.png)

## 区块链安全的重大事件

![image-20230430230418763](../assets/image-20230430230418763.png)

## 参考

[1] [Solidity: Security Considerations](https://docs.soliditylang.org/en/v0.8.11/security-considerations.html)

[2] [Solidity Best Practices for Smart Contract Security](https://consensys.net/blog/developers/solidity-best-practices-for-smart-contract-security/)

[3] Huang Y, Bian Y, Li R, et al. Smart contract security: A software lifecycle perspective[J]. IEEE Access, 2019, 7: 150184-150202.

[4] 李雷孝, 郑岳, 高昊昱, 等. 智能合约漏洞检测研究综述[J]. 计算机科学与探索, 2022, 16(11): 2456.

[5] 单国栋, 戴英侠, 王航. 计算机漏洞分类研究[J]. 计算机工程, 2002, 28(10): 3-6.

[6] 李舟军, 张俊贤, 廖湘科, 等. 软件安全漏洞检测技术[J]. 计算机学报, 2015, 38(4): 717-732.

[7] 宋超臣, 黄俊强, 王大萌, 等. 计算机安全漏洞检测技术综述[J]. 信息网络安全, 2012 (1): 77-79.

[8] Cadar C, Sen K. Symbolic execution for software testing: three decades later[J]. Communications of the ACM, 2013, 56(2): 82-90.
