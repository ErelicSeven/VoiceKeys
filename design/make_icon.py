#!/usr/bin/env python3
"""生成 1024x1024 的 App 图标（渐变蓝紫底 + 白色麦克风）。

纯标准库实现（只用 math / zlib / struct），不依赖 Pillow 等第三方包。
用法：python3 design/make_icon.py [输出路径]
默认输出到 App/Assets.xcassets/AppIcon.appiconset/AppIcon.png
"""
import math
import os
import struct
import sys
import zlib

W = 1024


def clamp(v, a=0.0, b=1.0):
    return a if v < a else (b if v > b else v)


def sd_rounded_box(px, py, cx, cy, hw, hh, r):
    """圆角矩形的有符号距离（<0 在内部）"""
    dx = abs(px - cx) - (hw - r)
    dy = abs(py - cy) - (hh - r)
    ax = dx if dx > 0.0 else 0.0
    ay = dy if dy > 0.0 else 0.0
    return math.hypot(ax, ay) + min(max(dx, dy), 0.0) - r


def sd_box(px, py, cx, cy, hw, hh):
    return max(abs(px - cx) - hw, abs(py - cy) - hh)


def sd_mic(x, y):
    """白色麦克风整体的有符号距离"""
    # 胶囊（话筒头）
    d = sd_rounded_box(x, y, 512.0, 407.0, 105.0, 185.0, 105.0)
    # 外弧：圆心 (512,512)，中线半径 170，半宽 24，只保留下半圆
    dx = x - 512.0
    dy = y - 512.0
    ring = abs(math.hypot(dx, dy) - 170.0) - 24.0
    arc = max(ring, 512.0 - y)
    if arc < d:
        d = arc
    # 弧两端圆帽
    c1 = math.hypot(x - 342.0, y - 512.0) - 24.0
    c2 = math.hypot(x - 682.0, y - 512.0) - 24.0
    if c1 < d:
        d = c1
    if c2 < d:
        d = c2
    # 立杆
    stem = sd_box(x, y, 512.0, 729.0, 24.0, 39.0)
    if stem < d:
        d = stem
    # 底座
    base = sd_rounded_box(x, y, 512.0, 784.0, 126.0, 24.0, 24.0)
    if base < d:
        d = base
    return d


def wave_alpha(x, y):
    """两侧声波小弧线，返回 0~1 的白覆盖度"""
    a = 0.0
    # 左弧：圆心 (306,436)，半径 130，线宽 26，角度 142~218 度
    dx = x - 306.0
    dy = y - 436.0
    if -160.0 < dx < 160.0 and -160.0 < dy < 160.0:
        r = math.hypot(dx, dy)
        d = abs(r - 130.0) - 13.0
        ang = math.degrees(math.atan2(dy, dx))
        if 142.0 <= ang <= 218.0:
            a = clamp(0.5 - d, 0.0, 1.0) * 0.84
    # 右弧：圆心 (718,436)，角度 -38~38 度
    dx = x - 718.0
    dy = y - 436.0
    if -160.0 < dx < 160.0 and -160.0 < dy < 160.0:
        r = math.hypot(dx, dy)
        d = abs(r - 130.0) - 13.0
        ang = math.degrees(math.atan2(dy, dx))
        if -38.0 <= ang <= 38.0:
            v = clamp(0.5 - d, 0.0, 1.0) * 0.84
            if v > a:
                a = v
    return a


def build_rows():
    c1 = (37.0, 99.0, 255.0)
    c2 = (124.0, 58.0, 237.0)
    rows = []
    Wm1 = W - 1
    for y in range(W):
        row = bytearray(W * 3)
        for x in range(W):
            # 1) 斜向渐变背景
            t = (x + y) / (2.0 * Wm1)
            r = c1[0] + (c2[0] - c1[0]) * t
            g = c1[1] + (c2[1] - c1[1]) * t
            b = c1[2] + (c2[2] - c1[2]) * t

            # 2) 两团柔和白色光斑
            d1 = math.hypot(x - 160.0, y - 100.0)
            if d1 < 650.0:
                k = 1.0 - d1 / 650.0
                a = 0.20 * k * k
                r += (255.0 - r) * a
                g += (255.0 - g) * a
                b += (255.0 - b) * a
            d2 = math.hypot(x - 930.0, y - 990.0)
            if d2 < 650.0:
                k = 1.0 - d2 / 650.0
                a = 0.15 * k * k
                r += (255.0 - r) * a
                g += (255.0 - g) * a
                b += (255.0 - b) * a

            # 3) 麦克风的柔和投影（整体下移 14px）
            if 250 <= x <= 780 and 140 <= y <= 900:
                ds = sd_mic(float(x), float(y - 14))
                if ds < 48.0:
                    k = 1.0 - ds / 48.0 if ds > 0 else 1.0
                    sa = 0.30 * k * k
                    r += (15.0 - r) * sa
                    g += (20.0 - g) * sa
                    b += (80.0 - b) * sa

                # 4) 白色麦克风本体（SDF 抗锯齿）
                dm = sd_mic(float(x), float(y))
                if dm < 0.5:
                    cover = clamp(0.5 - dm, 0.0, 1.0)
                    r += (255.0 - r) * cover
                    g += (255.0 - g) * cover
                    b += (255.0 - b) * cover

            # 5) 两侧声波
            wa = wave_alpha(float(x), float(y))
            if wa > 0.0:
                r += (255.0 - r) * wa
                g += (255.0 - g) * wa
                b += (255.0 - b) * wa

            i = x * 3
            row[i] = int(clamp(r, 0.0, 255.0) + 0.5)
            row[i + 1] = int(clamp(g, 0.0, 255.0) + 0.5)
            row[i + 2] = int(clamp(b, 0.0, 255.0) + 0.5)
        rows.append(bytes(row))
    return rows


def write_png(path, rows):
    w = W
    h = len(rows)
    raw = b"".join(b"\x00" + row for row in rows)

    def chunk(tag, data):
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)  # 8bit RGB
    png = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(raw, 9))
        + chunk(b"IEND", b"")
    )
    with open(path, "wb") as f:
        f.write(png)


def main():
    out = "App/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
    if len(sys.argv) > 1:
        out = sys.argv[1]
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    rows = build_rows()
    write_png(out, rows)
    print("saved", out, os.path.getsize(out), "bytes")


if __name__ == "__main__":
    main()
