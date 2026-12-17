#!/usr/bin/env python3
"""从应用图标抠出开屏标志（LaunchLogo.imageset），换了图标重跑一次：python3 scripts/launch-logo.py

浅色、深色图标各自按背景色反推出透明底（color-to-alpha），气泡本体再用浅深两版
相减算出的不透明度补实，放到纯白 / 纯黑的开屏底色上和图标里看着一样。
"""
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
ICONS = ROOT / "App/Resources/Assets.xcassets/AppIcon.appiconset"
OUT = ROOT / "App/Resources/Assets.xcassets/LaunchLogo.imageset"

CROP = 400          # 以图标中心为圆心，左右上下各取 400px（气泡加光带都在里面）
POINTS = 132        # 开屏上的标志边长（pt），气泡本体约 100pt 宽
FEATHER = 60        # 边缘渐隐的宽度（px），免得光晕在图片边上被切出一条线
FLOOR = 0.03        # 拟合的底色和图标差的这一点点不算光晕，不然纯白底上会透出一个淡淡的方块


def load(name):
    return np.asarray(Image.open(ICONS / name).convert("RGB")).astype(float) / 255


def background(img):
    """图标的底是平滑渐变：只用四周一圈的像素拟合一个二次曲面。"""
    h, w, _ = img.shape
    yy, xx = np.mgrid[0:h, 0:w] / (h - 1)
    band = np.zeros((h, w), bool)
    band[:60, :] = band[-60:, :] = band[:, :60] = band[:, -60:] = True
    basis = np.stack([np.ones_like(xx), xx, yy, xx * xx, yy * yy, xx * yy], -1)
    out = np.empty_like(img)
    for c in range(3):
        coef, *_ = np.linalg.lstsq(basis[band], img[..., c][band], rcond=None)
        out[..., c] = basis @ coef
    return np.clip(out, 0, 1)


def color_to_alpha(img, bg):
    """最小的不透明度 a，使 img = a·F + (1−a)·bg 且 F 在 [0, 1] 里。"""
    up = np.where(img > bg, (img - bg) / np.maximum(1 - bg, 1e-6), 0)
    down = np.where(img < bg, (bg - img) / np.maximum(bg, 1e-6), 0)
    return np.clip(np.maximum(up, down).max(-1), 0, 1)


light, dark = load("icon-1024.png"), load("icon-1024-dark.png")
bg_light, bg_dark = background(light), background(dark)

# 气泡本体在两版里一模一样：两版相减，背景差多少、像素就差多少的地方是透明的，完全不差的是实心。
diff = bg_light - bg_dark
solid = np.clip(1 - ((light - dark) * diff).sum(-1) / (diff * diff).sum(-1), 0, 1)
solid = np.clip((solid - 0.9) / 0.08, 0, 1)  # 只认几乎不透明的部分，光晕交给各自的 color-to-alpha

h, w = solid.shape
yy, xx = np.mgrid[0:h, 0:w]
edge = np.minimum.reduce([xx - (w // 2 - CROP), (w // 2 + CROP) - xx, yy - (h // 2 - CROP), (h // 2 + CROP) - yy])
fade = np.clip(edge / FEATHER, 0, 1)
fade = fade * fade * (3 - 2 * fade)


def matte(img, bg):
    glow = np.clip((color_to_alpha(img, bg) - FLOOR) / (1 - FLOOR), 0, 1)
    a = np.maximum(glow, solid) * fade
    fg = np.clip(bg + (img - bg) / np.maximum(a, 1e-6)[..., None], 0, 1)
    rgba = np.dstack([fg, a])[h // 2 - CROP:h // 2 + CROP, w // 2 - CROP:w // 2 + CROP]
    return Image.fromarray((rgba * 255 + 0.5).astype(np.uint8), "RGBA")


for name, img, bg in [("light", light, bg_light), ("dark", dark, bg_dark)]:
    logo = matte(img, bg)
    for scale in (2, 3):
        px = POINTS * scale
        logo.resize((px, px), Image.LANCZOS).save(OUT / f"launch-logo-{name}@{scale}x.png", optimize=True)
print("写好了", OUT)
