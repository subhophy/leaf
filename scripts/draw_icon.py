"""Draw Leaf's app icon (1024x1024 PNG, macOS squircle grid). Run: python3 scripts/draw_icon.py"""
import math
from PIL import Image, ImageDraw, ImageFilter

S = 4                      # supersampling
N = 1024 * S
img = Image.new("RGBA", (N, N), (0, 0, 0, 0))

# --- squircle background: 824/1024 of the canvas, Apple's icon grid ---
side, r = 824 * S, 185 * S
x0 = (N - side) // 2
mask = Image.new("L", (N, N), 0)
ImageDraw.Draw(mask).rounded_rectangle([x0, x0, x0 + side, x0 + side], r, fill=255)

grad = Image.new("RGBA", (N, N))
top, bot = (126, 196, 140), (38, 120, 86)          # soft sage -> deep green
gd = ImageDraw.Draw(grad)
for y in range(N):
    t = y / (N - 1)
    gd.line([(0, y), (N, y)], fill=tuple(int(a + (b - a) * t) for a, b in zip(top, bot)) + (255,))

# soft drop shadow under the tile
shadow = Image.new("RGBA", (N, N), (0, 0, 0, 0))
ImageDraw.Draw(shadow).rounded_rectangle([x0, x0 + 12 * S, x0 + side, x0 + side + 12 * S], r, fill=(0, 0, 0, 70))
shadow = shadow.filter(ImageFilter.GaussianBlur(14 * S))
img.alpha_composite(shadow)
img.paste(grad, (0, 0), mask)

# --- leaf: lens shape y = ±w (1 - x^2)^0.9, slightly asymmetric, rotated 45° ---
cx, cy, L, W = N / 2, N / 2 + 10 * S, 300 * S, 150 * S
ang = math.radians(-45)
def rot(x, y):
    return (cx + x * math.cos(ang) - y * math.sin(ang), cy + x * math.sin(ang) + y * math.cos(ang))

pts = []
K = 400
for i in range(K + 1):
    x = -1 + 2 * i / K
    pts.append(rot(x * L, -W * (1 - x * x) ** 0.9 * (1 - 0.12 * x)))
for i in range(K, -1, -1):
    x = -1 + 2 * i / K
    pts.append(rot(x * L, W * (1 - x * x) ** 0.9 * (1 - 0.12 * x)))

d = ImageDraw.Draw(img)
d.polygon(pts, fill=(255, 255, 255, 245))

# stem + central vein + two pairs of gently curved side veins, round caps
vein = (72, 158, 110, 255)
def stroke(points, width, fill):
    d.line(points, fill=fill, width=width, joint="curve")
    for p in (points[0], points[-1]):
        d.ellipse([p[0] - width / 2, p[1] - width / 2, p[0] + width / 2, p[1] + width / 2], fill=fill)

stroke([rot(-L * 1.20, 0), rot(-L * 0.95, 0)], 20 * S, (255, 255, 255, 245))                  # stem
stroke([rot(-L * 0.86, 0), rot(L * 0.72, 0)], 9 * S, vein)                                      # midrib
for x0 in (-0.42, 0.02):
    for sgn in (1, -1):
        curve = []
        for k in range(30):
            t = k / 29
            x = x0 + 0.34 * t
            curve.append(rot(x * L, sgn * W * 0.52 * math.sin(t * math.pi / 2) * (1 - x0 * x0) ** 0.9))
        stroke(curve, 6 * S, vein)

img = img.resize((1024, 1024), Image.LANCZOS)
img.save("Resources/AppIcon.png")
img.save("Resources/AppIcon.icns", sizes=[(16, 16), (32, 32), (64, 64), (128, 128), (256, 256), (512, 512), (1024, 1024)])
print("wrote Resources/AppIcon.png and .icns")
