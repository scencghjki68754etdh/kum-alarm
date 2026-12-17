"""Generate the Kum app icon.

Design: a dawn sun rising over a night horizon, with sound waves coming out of it
(the alarm that talks). Deep navy night, amber-orange dawn.

Usage: python tools/make_icon.py [preview_dir]
Writes Kum/Assets.xcassets/AppIcon.appiconset/icon-1024.png (1024x1024, RGB, no alpha)
and, when preview_dir is given, preview-sizes.png.
"""
import math
import os
import sys

from PIL import Image, ImageDraw, ImageFilter

SIZE = 1024
SS = 4
S = SIZE * SS

NIGHT_TOP = (8, 10, 24)
NIGHT_MID = (24, 22, 58)
HORIZON = (92, 44, 70)
AMBER = (255, 178, 74)
ORANGE = (255, 112, 46)
CREAM = (255, 240, 214)


def lerp(a, b, t):
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(3))


def vertical_gradient(w, h, stops):
    img = Image.new("RGB", (1, h))
    px = img.load()
    for y in range(h):
        t = y / (h - 1)
        for i in range(len(stops) - 1):
            t0, c0 = stops[i]
            t1, c1 = stops[i + 1]
            if t0 <= t <= t1:
                px[0, y] = lerp(c0, c1, (t - t0) / (t1 - t0) if t1 > t0 else 0)
                break
    return img.resize((w, h))


def main():
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out = os.path.join(root, "Kum", "Assets.xcassets", "AppIcon.appiconset", "icon-1024.png")

    img = vertical_gradient(S, S, [(0.0, NIGHT_TOP), (0.55, NIGHT_MID), (0.78, HORIZON), (1.0, (40, 20, 40))])

    horizon_y = int(S * 0.70)
    cx = S // 2
    sun_r = int(S * 0.20)

    # Dawn glow behind the sun
    glow = Image.new("RGB", (S, S), (0, 0, 0))
    gd = ImageDraw.Draw(glow)
    for i in range(60, 0, -1):
        r = sun_r + i * int(S * 0.009)
        t = i / 60
        col = lerp(ORANGE, (0, 0, 0), t ** 0.6)
        gd.ellipse([cx - r, horizon_y - r, cx + r, horizon_y + r], fill=col)
    glow = glow.filter(ImageFilter.GaussianBlur(S * 0.02))
    img = ImageChops_add(img, glow, 0.85)

    d = ImageDraw.Draw(img)

    # Sound waves (arcs) above the sun, getting fainter outward
    for k, (gap, alpha) in enumerate([(0.07, 1.0), (0.145, 0.62), (0.22, 0.32)]):
        r = sun_r + int(S * gap)
        width = int(S * 0.026)
        col = lerp(NIGHT_MID, AMBER, alpha)
        d.arc([cx - r, horizon_y - r, cx + r, horizon_y + r], start=200, end=340, fill=col, width=width)

    # The sun (upper half above the horizon)
    sun = Image.new("RGB", (S, S), (0, 0, 0))
    sd = ImageDraw.Draw(sun)
    for i in range(sun_r, 0, -4):
        t = i / sun_r
        col = lerp(CREAM, AMBER, min(1, t * 1.15)) if t < 0.85 else lerp(AMBER, ORANGE, (t - 0.85) / 0.15)
        sd.ellipse([cx - i, horizon_y - i - int(S * 0.02), cx + i, horizon_y + i - int(S * 0.02)], fill=col)
    mask = Image.new("L", (S, S), 0)
    md = ImageDraw.Draw(mask)
    md.ellipse([cx - sun_r, horizon_y - sun_r - int(S * 0.02), cx + sun_r, horizon_y + sun_r - int(S * 0.02)], fill=255)
    md.rectangle([0, horizon_y, S, S], fill=0)
    img.paste(sun, (0, 0), mask)

    # Horizon line and ground
    d.rectangle([0, horizon_y, S, S], fill=(18, 12, 30))
    d.rectangle([0, horizon_y - int(S * 0.004), S, horizon_y + int(S * 0.004)], fill=lerp(AMBER, ORANGE, 0.5))

    # Reflection lines on the ground
    for j, w in enumerate([0.36, 0.26, 0.17, 0.1]):
        y = horizon_y + int(S * (0.045 + j * 0.045))
        half = int(S * w / 2)
        col = lerp((18, 12, 30), ORANGE, 0.55 - j * 0.12)
        d.rounded_rectangle([cx - half, y, cx + half, y + int(S * 0.014)], radius=int(S * 0.007), fill=col)

    # A few stars
    import random
    rnd = random.Random(7)
    for _ in range(26):
        x = rnd.randint(int(S * 0.06), int(S * 0.94))
        y = rnd.randint(int(S * 0.05), int(S * 0.42))
        if math.hypot(x - cx, y - horizon_y) < sun_r + S * 0.26:
            continue
        r = rnd.randint(int(S * 0.0025), int(S * 0.006))
        b = rnd.randint(120, 230)
        d.ellipse([x - r, y - r, x + r, y + r], fill=(b, b, min(255, b + 20)))

    final = img.resize((SIZE, SIZE), Image.LANCZOS).convert("RGB")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    final.save(out, "PNG")
    print("wrote", out, final.size, final.mode)

    if len(sys.argv) > 1:
        prev_dir = sys.argv[1]
        os.makedirs(prev_dir, exist_ok=True)
        sizes = [180, 120, 87, 60, 40]
        sheet = Image.new("RGB", (sum(sizes) + 40 * (len(sizes) + 1), 260), (30, 30, 34))
        x = 40
        for s in sizes:
            icon = final.resize((s, s), Image.LANCZOS)
            m = Image.new("L", (s, s), 0)
            ImageDraw.Draw(m).rounded_rectangle([0, 0, s - 1, s - 1], radius=int(s * 0.225), fill=255)
            sheet.paste(icon, (x, (260 - s) // 2), m)
            x += s + 40
        p = os.path.join(prev_dir, "preview-sizes.png")
        sheet.save(p)
        final.save(os.path.join(prev_dir, "icon-1024.png"))
        print("wrote", p)


def ImageChops_add(base, glow, strength):
    from PIL import ImageChops
    g = Image.eval(glow, lambda v: int(v * strength))
    return ImageChops.add(base, g)


if __name__ == "__main__":
    main()
