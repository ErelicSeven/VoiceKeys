#!/usr/bin/env python3
"""生成 1024x1024 的 App 图标（渐变蓝紫底 + 白色麦克风）。

用法：python3 design/make_icon.py [输出路径]
默认输出到 App/Assets.xcassets/AppIcon.appiconset/AppIcon.png
依赖：pillow
"""
import os
import sys
from PIL import Image, ImageDraw, ImageFilter

W = 1024


def build():
    # ---- 渐变背景（用小图放大，避免逐像素） ----
    small = 64
    g = Image.new("RGB", (small, small))
    px = g.load()
    c1 = (37, 99, 255)
    c2 = (124, 58, 237)
    for y in range(small):
        for x in range(small):
            t = (x + y) / (2 * (small - 1))
            px[x, y] = (
                int(c1[0] + (c2[0] - c1[0]) * t),
                int(c1[1] + (c2[1] - c1[1]) * t),
                int(c1[2] + (c2[2] - c1[2]) * t),
            )
    img = g.resize((W, W), Image.BICUBIC).convert("RGBA")

    # ---- 柔和光斑 ----
    glow = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse([-200, -260, 520, 460], fill=(255, 255, 255, 46))
    gd.ellipse([560, 620, 1300, 1360], fill=(255, 255, 255, 34))
    glow = glow.filter(ImageFilter.GaussianBlur(140))
    img = Image.alpha_composite(img, glow)

    # ---- 麦克风 ----
    def draw_mic(layer, fill):
        d = ImageDraw.Draw(layer)
        # 胶囊
        d.rounded_rectangle([407, 222, 617, 592], radius=105, fill=fill)
        # 外弧 + 两端圆帽
        d.arc([318, 318, 706, 706], start=0, end=180, fill=fill, width=48)
        d.ellipse([342 - 24, 512 - 24, 342 + 24, 512 + 24], fill=fill)
        d.ellipse([682 - 24, 512 - 24, 682 + 24, 512 + 24], fill=fill)
        # 立杆
        d.rectangle([488, 690, 536, 768], fill=fill)
        # 底座
        d.rounded_rectangle([386, 760, 638, 808], radius=24, fill=fill)

    shadow = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    draw_mic(shadow, (15, 20, 80, 150))
    shadow = shadow.filter(ImageFilter.GaussianBlur(26))
    img = Image.alpha_composite(
        img, shadow.transform((W, W), Image.AFFINE, (1, 0, -12, 0, 1, -18))
    )

    mic = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    draw_mic(mic, (255, 255, 255, 255))
    img = Image.alpha_composite(img, mic)

    # ---- 两侧声波 ----
    waves = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    wd = ImageDraw.Draw(waves)
    wd.arc([176, 306, 436, 566], start=142, end=218, fill=(255, 255, 255, 215), width=26)
    wd.arc([588, 306, 848, 566], start=-38, end=38, fill=(255, 255, 255, 215), width=26)
    waves = waves.filter(ImageFilter.GaussianBlur(1.0))
    img = Image.alpha_composite(img, waves)

    return img.convert("RGB").resize((1024, 1024), Image.LANCZOS)


def main():
    out = "App/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
    if len(sys.argv) > 1:
        out = sys.argv[1]
    os.makedirs(os.path.dirname(out), exist_ok=True)
    icon = build()
    icon.save(out, optimize=True)
    print("saved", out, icon.size, os.path.getsize(out), "bytes")


if __name__ == "__main__":
    main()
