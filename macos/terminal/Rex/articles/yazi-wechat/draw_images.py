#!/usr/bin/env python3
"""Yazi 公众号封面 + 正文示意图（代码绘制，可改文案后重跑）。

输出（与本脚本同目录）：
  cover.png                  1800x766  公众号封面 2.35:1
  cover-square.png           1080x1080 方形分享图
  diagram-three-columns.png  1600x980  正文图 1：三栏界面
  diagram-search-keys.png    1600x840  正文图 2：搜索键位
风格与前几篇一致：深蓝封面、白+黄标题、底部胶囊标签；正文图米白底。
"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

OUT = Path(__file__).resolve().parent
CJK_B = "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"
CJK_R = "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
MONO = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
MONO_B = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf"

NAVY = (13, 47, 82)
NAVY_DARK = (9, 34, 60)
WHITE = (255, 255, 255)
YELLOW = (245, 179, 1)
LIGHT = (203, 220, 240)
CREAM = (250, 247, 240)
INK = (31, 41, 55)
MUTED = (100, 116, 139)
GREEN = (74, 222, 128)
CYAN = (125, 211, 252)
PINK = (249, 168, 212)


def font(path, size):
    return ImageFont.truetype(path, size)


def pill(d, x, y, text, fg=WHITE, outline=(140, 175, 215), size=34, pad_x=30, h=64):
    f = font(CJK_B, size)
    w = d.textlength(text, font=f) + pad_x * 2
    d.rounded_rectangle([x, y, x + w, y + h], radius=h // 2, outline=outline, width=2)
    d.text((x + pad_x, y + (h - size) / 2 - 4), text, font=f, fill=fg)
    return x + w


def terminal_card(d, box, scale=1.0):
    """画一个 Yazi 三栏终端窗口示意。box=(x0,y0,x1,y1)"""
    x0, y0, x1, y1 = box
    s = scale
    d.rounded_rectangle(box, radius=int(22 * s), fill=(10, 25, 47), outline=(70, 110, 155), width=max(2, int(2 * s)))
    # 标题栏
    bar_h = int(58 * s)
    d.rounded_rectangle([x0, y0, x1, y0 + bar_h], radius=int(22 * s), fill=(17, 42, 72))
    d.rectangle([x0, y0 + bar_h - int(22 * s), x1, y0 + bar_h], fill=(17, 42, 72))
    for i, c in enumerate([(248, 113, 113), YELLOW, GREEN]):
        cx = x0 + int((36 + i * 38) * s)
        cy = y0 + bar_h // 2
        r = int(10 * s)
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=c)
    d.text((x0 + int(160 * s), y0 + int(14 * s)), "yazi  ~/git/knowledge",
           font=font(MONO, int(27 * s)), fill=LIGHT)
    # 三栏分隔
    top = y0 + bar_h + int(18 * s)
    w = x1 - x0
    col1 = x0 + int(w * 0.26)
    col2 = x0 + int(w * 0.58)
    for cx in (col1, col2):
        d.line([cx, top, cx, y1 - int(20 * s)], fill=(45, 75, 110), width=max(1, int(2 * s)))
    lh = int(46 * s)
    fm = font(MONO, int(27 * s))
    fb = font(MONO_B, int(27 * s))
    parent = ["git/", "Downloads", "Docs/", "Desktop/"]
    for i, t in enumerate(parent):
        d.text((x0 + int(26 * s), top + i * lh), t, font=fm,
               fill=CYAN if i == 0 else (148, 180, 214))
    current = [("knowledge/", CYAN), ("macos/", CYAN), ("cloud/", CYAN),
               ("Yazi.md", WHITE), ("README.md", (148, 180, 214))]
    for i, (t, c) in enumerate(current):
        yy = top + i * lh
        if i == 3:  # 高亮行
            d.rounded_rectangle([col1 + int(14 * s), yy - int(6 * s),
                                 col2 - int(14 * s), yy + int(38 * s)],
                                radius=int(8 * s), fill=(30, 64, 110))
            d.text((col1 + int(28 * s), yy), "> " + t, font=fb, fill=YELLOW)
        else:
            d.text((col1 + int(28 * s), yy), "  " + t, font=fm, fill=c)
    preview = [("# Yazi", YELLOW, fb), ("", WHITE, fm),
               ("terminal file", LIGHT, fm), ("manager in Rust", LIGHT, fm),
               ("h j k l  move", GREEN, fm),
               ("s / S    search", GREEN, fm), ("q        quit", GREEN, fm)]
    for i, (t, c, f) in enumerate(preview):
        if t:
            d.text((col2 + int(28 * s), top + i * lh), t, font=f, fill=c)


def cover():
    img = Image.new("RGB", (1800, 766), NAVY)
    d = ImageDraw.Draw(img)
    for i, c in enumerate([(96, 165, 250), (248, 113, 113), YELLOW, GREEN]):
        cx, cy, r = 110 + i * 62, 92, 17
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=c)
    d.text((92, 150), "我把 Finder", font=font(CJK_B, 108), fill=WHITE)
    d.text((92, 282), "搬进了终端", font=font(CJK_B, 108), fill=YELLOW)
    d.text((96, 438), "Yazi 初体验：不是目录树，", font=font(CJK_R, 44), fill=LIGHT)
    d.text((96, 498), "是终端里的文件管理器", font=font(CJK_R, 44), fill=LIGHT)
    x = 92
    for t in ["三栏预览", "Vim 键位", "全异步"]:
        x = pill(d, x, 620, t) + 26
    terminal_card(d, (1010, 118, 1712, 648), scale=1.0)
    img.save(OUT / "cover.png")


def cover_square():
    img = Image.new("RGB", (1080, 1080), NAVY)
    d = ImageDraw.Draw(img)
    for i, c in enumerate([(96, 165, 250), (248, 113, 113), YELLOW, GREEN]):
        cx, cy, r = 96 + i * 56, 84, 15
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=c)
    d.text((80, 140), "我把 Finder", font=font(CJK_B, 96), fill=WHITE)
    d.text((80, 262), "搬进了终端", font=font(CJK_B, 96), fill=YELLOW)
    d.text((84, 398), "Yazi 初体验：不是目录树，是终端里的文件管理器",
           font=font(CJK_R, 36), fill=LIGHT)
    terminal_card(d, (80, 490, 1000, 940), scale=1.05)
    x = 80
    for t in ["三栏预览", "Vim 键位", "全异步"]:
        x = pill(d, x, 972, t, size=30, h=58) + 22
    img.save(OUT / "cover-square.png")


def diagram_columns():
    img = Image.new("RGB", (1600, 980), CREAM)
    d = ImageDraw.Draw(img)
    d.text((70, 56), "Yazi 三栏：父目录 / 当前目录 / 预览", font=font(CJK_B, 54), fill=INK)
    d.text((72, 132), "光标走过，右边就看完了——不用再 cat、不用切去 Finder",
           font=font(CJK_R, 34), fill=MUTED)
    terminal_card(d, (70, 210, 1530, 760), scale=1.35)
    labels = [(70, 450, "左栏：父目录", "知道自己在哪一层"),
              (450, 917, "中栏：当前目录", "h / j / k / l 在这里走动"),
              (917, 1530, "右栏：预览", "目录看内容，文件看全文")]
    for x0, x1, title, sub in labels:
        cx = (x0 + x1) // 2
        d.text((cx, 800), title, font=font(CJK_B, 38), fill=INK, anchor="ma")
        d.text((cx, 856), sub, font=font(CJK_R, 30), fill=MUTED, anchor="ma")
    img.save(OUT / "diagram-three-columns.png")


def diagram_keys():
    img = Image.new("RGB", (1600, 840), CREAM)
    d = ImageDraw.Draw(img)
    d.text((70, 56), "搜索不用记命令：一个键就够了", font=font(CJK_B, 54), fill=INK)
    d.text((72, 132), "Yazi 把 fd / ripgrep / fzf 收进同一个界面",
           font=font(CJK_R, 34), fill=MUTED)
    rows = [
        ("s", "按文件名递归搜索", "fd"),
        ("S", "按文件内容搜索", "ripgrep"),
        ("z", "模糊跳转到文件或目录", "fzf"),
        ("f", "过滤当前目录列表", "内置"),
        ("c c", "复制文件完整路径", "贴给脚本 / AI"),
    ]
    y = 230
    for key, desc, tool in rows:
        d.rounded_rectangle([70, y, 1530, y + 96], radius=18,
                            fill=WHITE, outline=(226, 220, 205), width=2)
        kw = 150 if len(key) == 1 else 190
        d.rounded_rectangle([96, y + 18, 96 + kw, y + 78], radius=12, fill=NAVY)
        d.text((96 + kw // 2, y + 48), key, font=font(MONO_B, 38),
               fill=YELLOW, anchor="mm")
        d.text((340, y + 48), desc, font=font(CJK_B, 38), fill=INK, anchor="lm")
        d.text((1490, y + 48), tool, font=font(CJK_R, 32), fill=MUTED, anchor="rm")
        y += 118
    img.save(OUT / "diagram-search-keys.png")


if __name__ == "__main__":
    cover()
    cover_square()
    diagram_columns()
    diagram_keys()
    title = "我把 Finder 搬进了终端：Yazi 初体验"
    summary = ("终端里找文件还在 cd+ls？Yazi 把浏览、预览、搜索、复制搬进一个三栏界面，"
               "Vim 键位、全异步，退出时 shell 还能跟着换目录。刚装上，聊聊第一印象和最值得先记的键位。")
    print(f"title chars: {len(title)}")
    print(f"summary chars: {len(summary)}")
    for name in ["cover.png", "cover-square.png",
                 "diagram-three-columns.png", "diagram-search-keys.png"]:
        with Image.open(OUT / name) as im:
            print(name, im.size)
