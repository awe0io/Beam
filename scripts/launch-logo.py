#!/usr/bin/env python3
"""从应用图标抠出开屏标志（LaunchLogo.imageset）以及登录品牌动效的气泡层（BrandBody.imageset）
和折射光束层（BrandBeam.imageset），还有欢迎页用的大一号标志（WelcomeMark.imageset，和开屏标志同一裁切）。换了图标重跑一次：python3 scripts/launch-logo.py

浅色、深色图标各自按背景色反推出透明底（color-to-alpha），气泡本体再用浅深两版
相减算出的不透明度补实，放到纯白 / 纯黑底色上和图标里看着一样；两层叠合即可还原完整标志。
"""
import json
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "App/Resources/Assets.xcassets"
ICONS = ASSETS / "AppIcon.appiconset"
OUT_LAUNCH = ASSETS / "LaunchLogo.imageset"
OUT_BODY = ASSETS / "BrandBody.imageset"
OUT_BEAM = ASSETS / "BrandBeam.imageset"
OUT_WELCOME = ASSETS / "WelcomeMark.imageset"

CROP = 400          # 以图标中心为圆心，左右上下各取 400px（气泡加光带都在里面）
POINTS = 132        # 开屏标志的边长（pt），气泡本体约 100pt 宽
BRAND_POINTS = 160  # 登录首屏上的标志边长（pt），见 SignInView.heroMarkSize
WELCOME_POINTS = 200  # 欢迎页上标志最大的边长（pt），见 WelcomeMark.side；轮廓也要跟着图标改（WelcomeMark.outline）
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


def blur(v, r=5.0):
    rad = int(3 * r)
    g = np.exp(-(np.arange(-rad, rad + 1) / r) ** 2 / 2)
    g /= g.sum()
    for ax in (0, 1):
        v = np.apply_along_axis(lambda m: np.convolve(np.pad(m, rad, "edge"), g, "valid"), ax, v)
    return v


def inpaint_diffuse(a, known, iterations=1500):
    """在 1/4 分辨率上做拉普拉斯扩散，把光束穿过的区域平滑补回气泡原本的底色。"""
    k = 4
    K = known.reshape(200, k, 200, k).all((1, 3))
    A = np.where(known[..., None], a, 0).reshape(200, k, 200, k, -1).sum((1, 3)) / np.maximum(
        known.reshape(200, k, 200, k).sum((1, 3)), 1
    )[..., None]
    V = A.copy()
    V[~K] = A[K].mean(0)
    for _ in range(iterations):
        p = np.pad(V, ((1, 1), (1, 1), (0, 0)), "edge")
        m = (p[:-2, 1:-1] + p[2:, 1:-1] + p[1:-1, :-2] + p[1:-1, 2:]) / 4
        V = np.where(K[..., None], A, m)
    chans = [
        np.asarray(Image.fromarray(V[..., i].astype(np.float32)).resize((800, 800), Image.BICUBIC))
        for i in range(V.shape[-1])
    ]
    return np.stack(chans, -1)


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


def matte_array(img, bg):
    glow = np.clip((color_to_alpha(img, bg) - FLOOR) / (1 - FLOOR), 0, 1)
    a = np.maximum(glow, solid) * fade
    fg = np.clip(bg + (img - bg) / np.maximum(a, 1e-6)[..., None], 0, 1)
    return np.dstack([fg, a])[h // 2 - CROP:h // 2 + CROP, w // 2 - CROP:w // 2 + CROP]


# 预计算气泡轮廓与光轴带（用于拆出无光气泡层 + 折射光束层）
cyy, cxx = np.mgrid[0:2 * CROP, 0:2 * CROP].astype(float)
X, Y = cxx + (w // 2 - CROP), cyy + (h // 2 - CROP)
ell = ((X - 515) / 301.5) ** 2 + ((Y - 482) / 256) ** 2
sol_crop = solid[h // 2 - CROP:h // 2 + CROP, w // 2 - CROP:w // 2 + CROP]
body_a = np.maximum(np.clip((1 - ell) * 150 + 0.5, 0, 1), sol_crop)

axis_pts = np.array([(135, 668), (258, 597), (480, 497), (700, 385), (905, 262)], float)
dist_axis = np.full(X.shape, 1e9)
along_axis = np.zeros(X.shape)
axis_len = 0.0
for (x0, y0), (x1, y1) in zip(axis_pts[:-1], axis_pts[1:]):
    dx, dy = x1 - x0, y1 - y0
    seg_len = np.hypot(dx, dy)
    t = np.clip(((X - x0) * dx + (Y - y0) * dy) / (seg_len * seg_len), 0, 1)
    d = np.hypot(X - x0 - t * dx, Y - y0 - t * dy)
    closer = d < dist_axis
    dist_axis = np.where(closer, d, dist_axis)
    along_axis = np.where(closer, axis_len + t * seg_len, along_axis)
    axis_len += seg_len

# 光射入处补齐平滑左边缘
sample_rows = list(range(440, 468)) + list(range(530, 541))
sample_x = [np.argmax(sol_crop[r] > 0.5) for r in sample_rows]
edge_poly = np.polyfit(sample_rows, sample_x, 3)
zone = (cyy > 464) & (cyy < 534) & (cxx < 200)
body_a = np.where(zone, np.clip(cxx - np.polyval(edge_poly, cyy) + 0.5, 0, 1), body_a)

beam_width = np.interp(along_axis, [0, 120, 150, 350, 620, 760, axis_len], [16, 26, 62, 80, 86, 75, 70])
beam_band = dist_axis < beam_width
rim_weight = blur(np.clip((body_a - 0.15) / 0.7, 0, 1), 2.0)
core_smooth = blur((body_a > 0.98).astype(float), 3.0)[..., None] ** 4


def split_layers(m, base):
    rgb, a = m[..., :3], m[..., 3]
    core = body_a > 0.98
    filled_rgb = inpaint_diffuse(rgb, core & ~beam_band & ((ell < 0.985) | (ell > 1.02)))
    soft = np.clip((beam_width - dist_axis) / 14, 0, 1)[..., None]
    col = rgb * (1 - soft) + filled_rgb * soft

    halo_a = inpaint_diffuse(a[..., None], (body_a < 0.02) & ~beam_band)[..., 0]
    halo_c = inpaint_diffuse(rgb * a[..., None], (body_a < 0.02) & ~beam_band) / np.maximum(halo_a, 1e-3)[..., None]
    out_a = np.where(beam_band, halo_a, a) * (1 - body_a)
    body_alpha = out_a + body_a
    body_rgb = (
        np.clip(np.where(beam_band[..., None], halo_c, rgb), 0, 1) * out_a[..., None]
        + np.clip(col, 0, 1) * body_a[..., None]
    ) / np.maximum(body_alpha, 1e-4)[..., None]
    body = np.dstack([np.clip(body_rgb, 0, 1), np.clip(body_alpha, 0, 1)])

    comp = rgb * a[..., None] + base * (1 - a[..., None])
    under = body[..., :3] * body[..., 3:] + base * (1 - body[..., 3:])
    raw_ga = color_to_alpha(comp, under) * np.clip((beam_width * 1.15 - dist_axis) / 20, 0, 1)
    outer_ga = raw_ga * np.clip((a - halo_a - 0.025) / 0.085, 0, 1)
    ga = raw_ga * rim_weight + outer_ga * (1 - rim_weight)
    fg = np.clip(under + (comp - under) / np.maximum(ga, 1e-4)[..., None], 0, 1)

    ga_blur = blur(ga, 5.0)
    fg_blur = np.stack([blur(fg[..., i] * ga, 5.0) for i in range(3)], -1) / np.maximum(ga_blur, 1e-4)[..., None]
    ga = ga * (1 - core_smooth[..., 0]) + ga_blur * core_smooth[..., 0]
    fg = np.clip(fg * (1 - core_smooth) + fg_blur * core_smooth, 0, 1)
    beam = np.dstack([fg, np.clip(ga, 0, 1)])

    to_img = lambda arr: Image.fromarray((arr * 255 + 0.5).astype(np.uint8), "RGBA")
    return to_img(body), to_img(beam)


GLOW = np.array([0.10, 0.45, 1.0])  # 浅色版光晕统一成这个蓝


def clean_glow(m):
    """欢迎页的标志要先后放在白底和黑底上。浅色版的光晕是按白底反推的，里面混着灰色底噪，
    放到黑底上会露出一块方的脏边：气泡外面只留蓝色那部分，白底上看着不变。"""
    rgb, a = m[..., :3], m[..., 3:]
    comp = rgb * a + (1 - a)
    away = 1 - GLOW
    glow = ((1 - comp) @ away) / (away @ away)
    gray = (1 - comp).min(-1)  # 三个通道一起变暗的部分是底噪，不是蓝光
    glow = np.clip((glow - 1.5 * gray - 0.01) / 0.99, 0, 1)
    inside = np.clip(body_a, 0, 1)
    alpha = inside + glow * (1 - inside)
    out = (rgb * inside[..., None] + GLOW * (glow * (1 - inside))[..., None]) / np.maximum(alpha, 1e-4)[..., None]
    return np.dstack([np.clip(out, 0, 1), alpha])


def write_imageset(folder, prefix, scales):
    folder.mkdir(parents=True, exist_ok=True)
    images = []
    for scale in (1, 2, 3):
        light_entry = {"idiom": "universal", "scale": f"{scale}x"}
        dark_entry = {
            "appearances": [{"appearance": "luminosity", "value": "dark"}],
            "idiom": "universal",
            "scale": f"{scale}x",
        }
        if scale in scales:
            suffix = "" if scale == 1 else f"@{scale}x"
            light_entry["filename"] = f"{prefix}-light{suffix}.png"
            dark_entry["filename"] = f"{prefix}-dark{suffix}.png"
        images.extend([light_entry, dark_entry])
    (folder / "Contents.json").write_text(
        json.dumps({"images": images, "info": {"author": "xcode", "version": 1}}, indent=2) + "\n",
        encoding="utf-8",
    )


write_imageset(OUT_LAUNCH, "launch-logo", scales=(2, 3))
write_imageset(OUT_WELCOME, "welcome-mark", scales=(1, 2, 3))
write_imageset(OUT_BODY, "brand-body", scales=(1, 2, 3))
write_imageset(OUT_BEAM, "brand-beam", scales=(1, 2, 3))

for name, img, bg, base in [("light", light, bg_light, 1.0), ("dark", dark, bg_dark, 0.0)]:
    m = matte_array(img, bg)
    logo = Image.fromarray((m * 255 + 0.5).astype(np.uint8), "RGBA")
    for scale in (2, 3):
        px = POINTS * scale
        logo.resize((px, px), Image.LANCZOS).save(OUT_LAUNCH / f"launch-logo-{name}@{scale}x.png", optimize=True)
    logo = Image.fromarray(((clean_glow(m) if name == "light" else m) * 255 + 0.5).astype(np.uint8), "RGBA")
    for scale in (1, 2, 3):
        px = WELCOME_POINTS * scale
        suffix = "" if scale == 1 else f"@{scale}x"
        logo.resize((px, px), Image.LANCZOS).save(OUT_WELCOME / f"welcome-mark-{name}{suffix}.png", optimize=True)

    body_im, beam_im = split_layers(m, base)
    for scale in (1, 2, 3):
        px = BRAND_POINTS * scale
        suffix = "" if scale == 1 else f"@{scale}x"
        body_im.resize((px, px), Image.LANCZOS).save(OUT_BODY / f"brand-body-{name}{suffix}.png", optimize=True)
        beam_im.resize((px, px), Image.LANCZOS).save(OUT_BEAM / f"brand-beam-{name}{suffix}.png", optimize=True)

print("写好了", OUT_LAUNCH, OUT_WELCOME, OUT_BODY, OUT_BEAM)
