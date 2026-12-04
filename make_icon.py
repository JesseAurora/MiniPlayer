# Builds icon.png (1024x1024 macOS app icon) from icon_source.png: your pink
# gradient music note on a dark rounded square. The note is re-traced from the
# small source image and smoothed, so edges stay crisp at 1024px.
# Usage: python3 make_icon.py        (needs Pillow + numpy)
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

SS = 2                       # supersampling for smooth edges
W = 1024 * SS
def s(v): return int(round(v * SS))
def layer(): return Image.new("RGBA", (W, W), (0, 0, 0, 0))

# ---------- 1. trace the note out of the source picture ----------
src = Image.open("icon_source.png").convert("RGB")
a = np.array(src).astype(float)
bgc = a[2, 2]
dist = np.abs(a - bgc).max(axis=2)
ys, xs = np.where(dist > 40)
x0, x1, y0, y1 = xs.min() - 3, xs.max() + 4, ys.min() - 3, ys.max() + 4
a, dist = a[y0:y1, x0:x1], dist[y0:y1, x0:x1]

# per-column foreground colour (the left->right gradient of the note)
solid = dist > 150
cols = np.arange(a.shape[1])
col_rgb = np.zeros((a.shape[1], 3))
have = solid.any(axis=0)
for c in range(3):
    vals = np.array([a[solid[:, x], x, c].mean() if have[x] else np.nan for x in cols])
    col_rgb[:, c] = np.interp(cols, cols[have], vals[have])
# smooth the gradient with a low-order fit so there are no visible column seams
fit = np.zeros_like(col_rgb)
for c in range(3):
    coef = np.polyfit(cols[have], col_rgb[have, c], 2)
    fit[:, c] = np.polyval(coef, cols)
col_rgb = fit.clip(0, 255)
fg_dist = np.abs(col_rgb - bgc).max(axis=1)
alpha = np.clip(dist / fg_dist[None, :], 0, 1)

# ---------- 2. upscale with smooth, crisp edges ----------
target_w = s(520)                                     # note width on the 1024 icon
scale = target_w / alpha.shape[1]
tw, th = target_w, int(round(alpha.shape[0] * scale))
al = Image.fromarray((alpha * 255).astype("uint8")).resize((tw, th), Image.BICUBIC)
al = al.filter(ImageFilter.GaussianBlur(s(2.2)))
arr = np.array(al).astype(float) / 255
arr = np.clip((arr - 0.5) * 5.0 + 0.5, 0, 1)          # re-sharpen the blurred edge
note_alpha = Image.fromarray((arr * 255).astype("uint8")).filter(ImageFilter.GaussianBlur(s(0.6)))

xs_up = np.linspace(0, a.shape[1] - 1, tw)
rgb = np.stack([np.interp(xs_up, cols, col_rgb[:, c]) for c in range(3)], axis=1)
note_rgb = np.repeat(rgb[None, :, :], th, axis=0).astype("uint8")
note = Image.fromarray(note_rgb, "RGB").convert("RGBA")
note.putalpha(note_alpha)

# ---------- 3. dark rounded-square icon body ----------
inset, size, radius = 100, 824, 185                    # Apple icon grid
mask = Image.new("L", (W, W), 0)
ImageDraw.Draw(mask).rounded_rectangle(
    [s(inset), s(inset), s(inset + size), s(inset + size)], radius=s(radius), fill=255)

ramp = np.linspace(0, 1, W)[:, None, None]
top, bottom = np.array([44, 46, 50]), np.array([20, 21, 23])
grad = (top * (1 - ramp) + bottom * ramp) * np.ones((1, W, 1))
body = Image.fromarray(grad.astype("uint8"), "RGB").convert("RGBA")

canvas = layer()
sh = Image.new("L", (W, W), 0)
ImageDraw.Draw(sh).rounded_rectangle(
    [s(inset), s(inset + 14), s(inset + size), s(inset + size + 14)], radius=s(radius), fill=120)
shadow = layer(); shadow.putalpha(sh.filter(ImageFilter.GaussianBlur(s(18))))
canvas = Image.alpha_composite(canvas, shadow)
b = layer(); b.paste(body, (0, 0), mask)
canvas = Image.alpha_composite(canvas, b)

# thin light rim so the dark icon still reads on a dark Dock
rim = layer()
ImageDraw.Draw(rim).rounded_rectangle(
    [s(inset), s(inset), s(inset + size), s(inset + size)], radius=s(radius), outline=(255, 255, 255, 34), width=s(3))
canvas = Image.alpha_composite(canvas, rim)

# ---------- 4. place the note (soft glow + the note) ----------
px, py = (W - tw) // 2, (W - th) // 2 + s(6)
glow = layer()
glow.paste(note, (px, py), note)
g = glow.filter(ImageFilter.GaussianBlur(s(34)))
g.putalpha(g.split()[3].point(lambda v: int(v * 0.35)))
canvas = Image.alpha_composite(canvas, g)
n = layer(); n.paste(note, (px, py), note)
canvas = Image.alpha_composite(canvas, n)

out = canvas.resize((1024, 1024), Image.LANCZOS)
out.save("icon.png")
print("wrote icon.png", out.size)
