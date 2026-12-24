#!/usr/bin/env python3
"""生成电台 App 浅色 / 深色两套 1024 图标（Icon Composer 文档素材）。"""
from PIL import Image, ImageDraw
import os

SIZE = 1024
CENTER = SIZE // 2
OUT = os.path.join(os.path.dirname(__file__), "AppIcon.icon", "Assets")
os.makedirs(OUT, exist_ok=True)


def make(tile: tuple, glyph: tuple, path: str):
    img = Image.new("RGBA", (SIZE, SIZE), tile)
    d = ImageDraw.Draw(img)

    # 中心圆点（电台天线底部）
    dot_y = 560
    r = 48
    d.ellipse([CENTER - r, dot_y - r, CENTER + r, dot_y + r], fill=glyph)

    # 三层信号弧
    for radius, width in [(115, 34), (185, 34), (255, 34)]:
        box = [CENTER - radius, dot_y - radius, CENTER + radius, dot_y + radius]
        d.arc(box, start=210, end=330, fill=glyph, width=width)

    img.save(path)
    print("saved", path)


# 浅色：蓝底白 glyph
make((10, 122, 255, 255), (255, 255, 255, 255), os.path.join(OUT, "icon-light.png"))
# 深色：深灰底亮蓝 glyph
make((38, 38, 42, 255), (10, 132, 255, 255), os.path.join(OUT, "icon-dark.png"))
