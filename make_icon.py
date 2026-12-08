"""App icon: blue-violet rounded tile, white USB hub with 3 plugged cables, yellow power bolt badge."""
from PIL import Image, ImageDraw, ImageFilter
S = 2048; k = S / 1024
def R(v): return int(v * k)
tile = Image.new('RGBA', (S, S), (0, 0, 0, 0))
grad = Image.new('RGB', (1, S)); gp = grad.load()
for y in range(S):
    t = y / S; a, b = (36, 99, 235), (124, 58, 237)
    gp[0, y] = tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))
grad = grad.resize((S, S))
mask = Image.new('L', (S, S), 0); ImageDraw.Draw(mask).rounded_rectangle([R(100), R(100), R(924), R(924)], R(185), fill=255)
sh = Image.new('RGBA', (S, S), (0, 0, 0, 0)); sh.paste((0, 0, 0, 110), (0, R(14)), mask); sh = sh.filter(ImageFilter.GaussianBlur(R(18)))
tile = Image.alpha_composite(tile, sh); tile.paste(grad, (0, 0), mask)
# soft highlight at the top
hl = Image.new('L', (S, S), 0); ImageDraw.Draw(hl).ellipse([R(-100), R(-420), R(1124), R(520)], fill=46)
hl = Image.composite(hl, Image.new('L', (S, S), 0), mask); tile.paste((255, 255, 255), (0, 0), hl)
d = ImageDraw.Draw(tile)
W = (255, 255, 255)
# upstream cable to the Mac (top) with a USB-C plug
d.rounded_rectangle([R(492), R(250), R(532), R(440)], R(20), fill=W)
d.rounded_rectangle([R(452), R(180), R(572), R(270)], R(26), fill=W)
d.rounded_rectangle([R(482), R(202), R(542), R(222)], R(10), fill=(70, 80, 200))
# hub body
bs = Image.new('RGBA', (S, S), (0, 0, 0, 0)); ImageDraw.Draw(bs).rounded_rectangle([R(232), R(432), R(792), R(612)], R(62), fill=(0, 0, 0, 90))
tile.alpha_composite(bs.filter(ImageFilter.GaussianBlur(R(16))), (0, R(12))); d = ImageDraw.Draw(tile)
d.rounded_rectangle([R(232), R(420), R(792), R(600)], R(62), fill=W)
# three ports with coloured cables going down (camera red, capture green, headphone orange)
for cx, col in ((352, (239, 68, 68)), (512, (34, 197, 94)), (672, (245, 158, 11))):
    d.rounded_rectangle([R(cx - 52), R(478), R(cx + 52), R(542)], R(16), fill=(49, 46, 129))
    d.rounded_rectangle([R(cx - 34), R(560), R(cx + 34), R(690)], R(18), fill=col)
    d.rounded_rectangle([R(cx - 13), R(680), R(cx + 13), R(800)], R(13), fill=col)
    d.ellipse([R(cx - 30), R(780), R(cx + 30), R(840)], fill=col)
# power bolt badge
d.ellipse([R(668), R(196), R(868), R(396)], fill=(250, 204, 21), outline=W, width=R(14))
d.polygon([(R(786), R(226)), (R(722), R(312)), (R(764), R(312)), (R(744), R(368)), (R(816), R(276)), (R(772), R(276))], fill=(49, 46, 129))
tile.resize((1024, 1024), Image.LANCZOS).save('icon-1024.png')
