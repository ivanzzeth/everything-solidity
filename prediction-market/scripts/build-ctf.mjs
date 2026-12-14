#!/usr/bin/env node
// 把 0.5.x 的 Gnosis ConditionalTokens 编译成 Foundry 风格的 artifact JSON。
//
// 为什么需要它:ConditionalTokens 的 pragma 是 ^0.5.1,而 Apple 芯片(无 Rosetta)跑不了 solc 0.5.10
// 的原生二进制("Bad CPU type")。这里改用 npm 包 solc 里的 soljson(纯 JS/WASM,任何平台都能跑)。
// 在 x86 或 Linux 上完全可以不用本脚本:直接装原生 solc 0.5.10,
// 用同样的 standard-json 设置(optimizer 开、runs=200、evmVersion 默认)编译即可,结果应当逐字节一致。
//
// 用法:
//   cd scripts && npm install        # 装 solc@0.5.10 与 openzeppelin-solidity@2.3.0
//   node build-ctf.mjs               # 编译 lib/conditional-tokens-contracts(Gnosis 原版 v1.0.3)
//   OPINION_CTF_SRC=/path/to/ConditionalTokens_0xAD1a38 node build-ctf.mjs   # 另外编译 BNB 主网Opinion 版(可选)
//
// 产物:artifacts/ctf/ConditionalTokens.json(提交进仓库)
//       artifacts/ctf/ConditionalTokensOpinion.json(仅设置了 OPINION_CTF_SRC 时生成,.gitignore 忽略)
import { createRequire } from "node:module";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const require = createRequire(import.meta.url);
const solc = require("solc");
const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, "..");
const OUT_DIR = path.join(root, "artifacts", "ctf");

// 与 Gnosis 官方 truffle-config.js 一致:solc 0.5.10 + optimizer.enabled=true(runs 默认 200)
const SETTINGS = {
  optimizer: { enabled: true, runs: 200 },
  outputSelection: { "*": { "*": ["abi", "evm.bytecode.object", "evm.deployedBytecode.object"] } },
};

/** 在若干个根目录里按顺序找 import 的文件 */
function makeImportResolver(searchRoots) {
  return (p) => {
    for (const r of searchRoots) {
      const f = path.join(r, p);
      if (fs.existsSync(f)) return { contents: fs.readFileSync(f, "utf8") };
    }
    return { error: `找不到 import: ${p}` };
  };
}

function compile({ entry, sourceRoot, extraRoots, name, outFile }) {
  const input = {
    language: "Solidity",
    sources: { [entry]: { content: fs.readFileSync(path.join(sourceRoot, entry), "utf8") } },
    settings: SETTINGS,
  };
  // 注意:solc 0.5 的 JS 包要求直接把 import 回调函数作为第二个参数(新版才是 { import: fn })。
  // 相对 import("./ERC1155/ERC1155.sol")由 solc 按源文件名解析
  const roots = [sourceRoot, ...extraRoots];
  const out = JSON.parse(solc.compile(JSON.stringify(input), makeImportResolver(roots)));
  const errs = (out.errors || []).filter((e) => e.severity === "error");
  for (const e of out.errors || []) console.error(e.formattedMessage);
  if (errs.length) throw new Error(`${name} 编译失败`);
  const c = out.contracts[entry][name];
  const art = {
    _comment: `由 scripts/build-ctf.mjs 生成:solc ${solc.version()},optimizer runs=200。勿手改。`,
    abi: c.abi,
    bytecode: { object: "0x" + c.evm.bytecode.object },
    deployedBytecode: { object: "0x" + c.evm.deployedBytecode.object },
  };
  fs.mkdirSync(OUT_DIR, { recursive: true });
  const dest = path.join(OUT_DIR, outFile);
  fs.writeFileSync(dest, JSON.stringify(art, null, 2) + "\n");
  console.log(`✔ ${outFile}  (${solc.version()})  initcode ${art.bytecode.object.length / 2 - 1} 字节, runtime ${art.deployedBytecode.object.length / 2 - 1} 字节`);
}

console.log("solc 版本:", solc.version());

// 1) Gnosis 原版:lib/conditional-tokens-contracts/contracts/ConditionalTokens.sol
//    它 import "openzeppelin-solidity/contracts/math/SafeMath.sol",从 scripts/node_modules 里找
compile({
  entry: "ConditionalTokens.sol",
  sourceRoot: path.join(root, "lib", "conditional-tokens-contracts", "contracts"),
  extraRoots: [path.join(here, "node_modules")],
  name: "ConditionalTokens",
  outFile: "ConditionalTokens.json",
});

// 2) 可选:BNB 主网Opinion 版(ConditionalTokens_0xAD1a38 的已验证源码导出目录)
const opinion = process.env.OPINION_CTF_SRC;
if (opinion) {
  // 导出目录里的层级不固定:递归找到含 ConditionalTokens.sol 的 contracts 目录
  const findContracts = (dir) => {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      const p = path.join(dir, e.name);
      if (e.isDirectory()) {
        if (e.name === "contracts" && fs.existsSync(path.join(p, "ConditionalTokens.sol"))) return p;
        const r = findContracts(p);
        if (r) return r;
      }
    }
    return null;
  };
  const sub = findContracts(opinion);
  if (!sub) throw new Error(`在 ${opinion} 下找不到含 ConditionalTokens.sol 的 contracts 目录`);
  compile({
    entry: "ConditionalTokens.sol",
    sourceRoot: sub,
    // 该导出目录自带一份 openzeppelin-solidity,放在目录根
    extraRoots: [opinion],
    name: "ConditionalTokens",
    outFile: "ConditionalTokensOpinion.json",
  });
}
