# Renders the MiniPlayer app icon (1024x1024 PNG) with Pillow.
# Usage: python3 make_icon.py   -> writes icon.png
import math
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

SS = 2                      # supersampling for smooth edges
W = 1024 * SS
def s(v): return int(round(v * SS))
def layer(): return Image.new("RGBA", (W, W), (0, 0, 0, 0))

# ---------- background: rounded square, soft pink -> violet gradient ----------
inset, size, radius = 100, 824, 185      # Apple icon grid
lin = np.linspace(0, 1, W)
yy, xx = np.meshgrid(lin, lin, indexing="ij")
t = (xx * 0.3 + yy * 0.7)[..., None]
c1 = np.array([255, 168, 204])   # candy pink
cm = np.array([196, 150, 255])   # lavender
c2 = np.array([112, 136, 255])   # periwinkle blue
first = c1 * (1 - t * 2) + cm * (t * 2)
second = cm * (2 - t * 2) + c2 * (t * 2 - 1)
grad = np.where(t < 0.5, first, second).clip(0, 255).astype(np.uint8)
bg = Image.fromarray(grad, "RGB").convert("RGBA")

mask = Image.new("L", (W, W), 0)
ImageDraw.Draw(mask).rounded_rectangle(
    [s(inset), s(inset), s(inset + size), s(inset + size)], radius=s(radius), fill=255)

canvas = layer()
sh = Image.new("L", (W, W), 0)
ImageDraw.Draw(sh).rounded_rectangle(
    [s(inset), s(inset + 14), s(inset + size), s(inset + size + 14)], radius=s(radius), fill=110)
shadow = layer(); shadow.putalpha(sh.filter(ImageFilter.GaussianBlur(s(18))))
canvas = Image.alpha_composite(canvas, shadow)
body = layer(); body.paste(bg, (0, 0), mask)
canvas = Image.alpha_composite(canvas, body)

# ---------- the double music note (♫), all rounded shapes ----------
cream = (255, 250, 244, 255)
note = layer()
d = ImageDraw.Draw(note)

def tilted_ellipse(cx, cy, rx, ry, deg):
    a = math.radians(deg)
    pts = []
    for i in range(120):
        th = 2 * math.pi * i / 120
        x, y = rx * math.cos(th), ry * math.sin(th)
        pts.append((s(cx + x * math.cos(a) - y * math.sin(a)),
                    s(cy + x * math.sin(a) + y * math.cos(a))))
    return pts

# note heads
L_head, R_head = (392, 700), (664, 648)
for cx, cy in (L_head, R_head):
    d.polygon(tilted_ellipse(cx, cy, 104, 80, -22), fill=cream)

# stems (on the right edge of each head)
stem_w = 42
L_x, R_x = 468, 740
L_top, R_top = 372, 318
d.rounded_rectangle([s(L_x - stem_w / 2), s(L_top), s(L_x + stem_w / 2), s(L_head[1])], radius=s(21), fill=cream)
d.rounded_rectangle([s(R_x - stem_w / 2), s(R_top), s(R_x + stem_w / 2), s(R_head[1])], radius=s(21), fill=cream)

# beam connecting the two stems (slanted, with round ends)
beam_w = 76
d.line([(s(L_x), s(L_top + 8)), (s(R_x), s(R_top + 8))], fill=cream, width=s(beam_w))
for (bx, by) in ((L_x, L_top + 8), (R_x, R_top + 8)):
    d.ellipse([s(bx - beam_w / 2), s(by - beam_w / 2), s(bx + beam_w / 2), s(by + beam_w / 2)], fill=cream)

# soft shadow under the note
alpha = note.split()[3].point(lambda a: int(a * 0.30))
shade = Image.composite(Image.new("RGBA", (W, W), (70, 40, 130, 255)), layer(), alpha)
shade = shade.filter(ImageFilter.GaussianBlur(s(14)))
off = layer(); off.paste(shade, (0, s(16)))
canvas = Image.alpha_composite(canvas, off)
canvas = Image.alpha_composite(canvas, note)

# ---------- a few sparkles ----------
def sparkle(cx, cy, r, a=235):
    dd = ImageDraw.Draw(canvas)
    pts = []
    for i in range(8):
        ang = math.pi / 4 * i - math.pi / 2
        rad = r if i % 2 == 0 else r * 0.28
        pts.append((s(cx + rad * math.cos(ang)), s(cy + rad * math.sin(ang))))
    dd.polygon(pts, fill=(255, 255, 255, a))

sparkle(255, 305, 50)
sparkle(215, 470, 24, 205)
sparkle(790, 800, 34)

out = canvas.resize((1024, 1024), Image.LANCZOS)
out.save("icon.png")
print("wrote icon.png", out.size)
