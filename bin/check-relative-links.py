#!/usr/bin/env python3
"""检查 Markdown 里的相对链接是否还能解析到真实文件。

用法：
    python3 bin/check-relative-links.py [目录 ...]

默认检查整个仓库。规则：
- 只看 Markdown 链接 / 图片的相对路径目标（http(s)/file/mailto/# 一律跳过）；
- 跳过围栏代码块里的内容（那多半是示例，不是真链接）；
- 目标存在即通过；不存在则打印 "文件:行号: 目标"；
- 退出码：有断链返回 1，否则 0。

移动 / 改名文档后跑一次，确认没有留下死链。
"""

import os
import re
import sys

LINK_RE = re.compile(r"!?\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
# 行内代码（`...`）里的内容通常是示例，不是真链接，先剥掉
INLINE_CODE_RE = re.compile(r"`[^`]*`")
FENCE_RE = re.compile(r"^\s*(?:\x60\x60\x60|~~~)")
SKIP_PREFIXES = ("http://", "https://", "file://", "mailto:", "rex-md://", "#", "/", "~")


def iter_md_files(roots):
    for root in roots:
        if os.path.isfile(root):
            if root.endswith(".md"):
                yield root
            continue
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames[:] = [
                d
                for d in dirnames
                if d not in (".git", "node_modules", ".obsidian", ".worktrees", "__pycache__")
            ]
            for fn in sorted(filenames):
                if fn.endswith(".md"):
                    yield os.path.join(dirpath, fn)


def check(path):
    problems = []
    in_fence = False
    with open(path, encoding="utf-8") as fh:
        for lineno, line in enumerate(fh, 1):
            if FENCE_RE.match(line):
                in_fence = not in_fence
                continue
            if in_fence:
                continue
            for target in LINK_RE.findall(INLINE_CODE_RE.sub("", line)):
                target = target.strip("<>")
                if not target or target.startswith(SKIP_PREFIXES):
                    continue
                target = target.split("#", 1)[0]
                if not target:
                    continue
                resolved = os.path.normpath(os.path.join(os.path.dirname(path), target))
                if not os.path.exists(resolved):
                    problems.append((lineno, target))
    return problems


def main(argv):
    roots = argv[1:] or ["."]
    total = 0
    for path in iter_md_files(roots):
        for lineno, target in check(path):
            print("%s:%d: %s" % (path, lineno, target))
            total += 1
    print("断链总数：%d" % total)
    return 1 if total else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
