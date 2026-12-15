#!/usr/bin/env python3
"""从锁定提交的真实源码里原样摘录一段,每行前带真实行号,输出可直接贴进文章的代码块。

用法:  python3 excerpt.py <文件> <起始行>-<结束行> [<起始行>-<结束行> ...]
例:    python3 excerpt.py prediction-market/vendor/uma-ctf-adapter/src/UmaCtfAdapter.sol 95-113
       python3 excerpt.py <文件> 129-fn      # 从 129 行的函数头取到函数结束的 "}"
多个区间之间用 "···" 行隔开(表示中间有省略)。除去掉公共左缩进外,行内容一个字符都不改,行号就是文件里的行号。
"""
import sys

def main() -> None:
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    path, ranges = sys.argv[1], sys.argv[2:]
    lines = open(path, encoding="utf-8").read().split("\n")
    parsed = []
    for r in ranges:
        a, _, b = r.partition("-")
        if b == "fn":  # 从 a 行(函数头)起,取到缩进相同的那个 "}" 为止
            a = int(a)
            ind = len(lines[a - 1]) - len(lines[a - 1].lstrip(" "))
            b = next(n for n in range(a, len(lines) + 1)
                     if lines[n - 1] == " " * ind + "}")
        a, b = int(a), int(b or a)
        if not (1 <= a <= b <= len(lines)):
            sys.exit(f"区间 {r} 超出文件范围(共 {len(lines)} 行)")
        parsed.append((a, b))
    width = len(str(max(b for _, b in parsed)))
    # 去掉所有摘录行共有的左缩进(只去缩进,不改任何字符),版面更窄
    used = [l for a, b in parsed for l in lines[a - 1:b] if l.strip()]
    cut = min((len(l) - len(l.lstrip(" ")) for l in used), default=0)
    lines = [l[cut:] if l.strip() else "" for l in lines]
    out = []
    for i, (a, b) in enumerate(parsed):
        if i:
            out.append(" " * width + "  ···")
        for n in range(a, b + 1):
            out.append(f"{n:>{width}} │ {lines[n - 1]}".rstrip())
    print("\n".join(out))

main()
