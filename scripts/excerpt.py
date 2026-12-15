#!/usr/bin/env python3
"""从锁定提交的真实源码里原样摘录一段,输出可直接贴进文章的围栏代码块。

围栏写成 ```solidity start=95:文档站在渲染时把行号画在代码左侧(不进复制内容),
所以 markdown 里放的是纯净的源码,行号就是源文件里的真实行号。

用法:  python3 excerpt.py <文件> <起始行>-<结束行> [<起始行>-<结束行> ...]
例:    python3 excerpt.py prediction-market/vendor/uma-ctf-adapter/src/UmaCtfAdapter.sol 95-113
       python3 excerpt.py <文件> 129-fn      # 从 129 行的函数头取到函数结束的 "}"
多个区间各输出一个围栏(各自从自己的真实行号开始)。
除去掉公共左缩进外,行内容一个字符都不改。语言按扩展名判断(.sol→solidity)。
"""
import sys
from pathlib import Path

LANG = {".sol": "solidity", ".py": "python", ".ts": "ts", ".js": "js"}


def main() -> None:
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    path, ranges = sys.argv[1], sys.argv[2:]
    lines = open(path, encoding="utf-8").read().split("\n")
    lang = LANG.get(Path(path).suffix, "")
    blocks = []
    for r in ranges:
        a, _, b = r.partition("-")
        if b == "fn":  # 从 a 行(函数头)起,取到缩进相同的那个 "}" 为止
            a = int(a)
            ind = len(lines[a - 1]) - len(lines[a - 1].lstrip(" "))
            b = next(n for n in range(a, len(lines) + 1) if lines[n - 1] == " " * ind + "}")
        a, b = int(a), int(b or a)
        if not (1 <= a <= b <= len(lines)):
            sys.exit(f"区间 {r} 超出文件范围(共 {len(lines)} 行)")
        seg = lines[a - 1:b]
        used = [l for l in seg if l.strip()]
        cut = min((len(l) - len(l.lstrip(" ")) for l in used), default=0)
        body = "\n".join(l[cut:].rstrip() if l.strip() else "" for l in seg)
        blocks.append(f"```{lang} start={a}\n{body}\n```")
    print("\n".join(blocks))


main()
