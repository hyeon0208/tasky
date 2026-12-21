# Dock 빼꼼 곰의 시선·눈 감기 그림: bear-peek.png(·awake-peek)의 눈과 코를 픽셀 단위로 옮겨 만든다(PixelLab 안 씀).
# 귀 쫑긋(-ears)·왼 앞발 들기(-pawl)·오른 앞발 들기(-pawr)는 시선 15칸을 그대로 둔 채 귀·앞발만 옮긴 판이다.
# 눈썹도 시선을 따라간다: 좌우 1픽셀, 위로는 눈만큼. 크게 옆을 보면 그쪽 눈썹을 1픽셀 더 든다(사용자 요청 2026-12-22).
# 결과: <이름>-gaze.png = 가로 5칸(-2…2, 왼→오) × 세로 3칸(0·1·2, 위로), 칸 96px. 쓰기: python3 Assets/make-peek-gaze.py
from PIL import Image
D = "Sources/Tasky/Resources/"
BROW = (150, 122, 112, 255)

def split(name):
    """눈·코·눈썹을 떼어 낸 얼굴과, 떼어 낸 눈·코·눈썹(왼, 오) 픽셀"""
    im = Image.open(D + name + ".png").convert("RGBA")
    skin = im.getpixel((45, 70))
    face, eyes, nose = im.copy(), [], []
    def blush(c): return c[0] - c[2] > 45 and c[0] > 150
    for x0, x1 in ((34, 39), (49, 54)):
        for y in range(68, 75):
            for x in range(x0, x1 + 1):
                c = im.getpixel((x, y)); l = sum(c[:3]) // 3
                if blush(c): continue
                if l < 200 or l > 243: eyes.append((x, y, c))
                if l < 236 or l > 243: face.putpixel((x, y), skin)
    for y in range(74, 78):
        for x in range(41, 48):
            c = im.getpixel((x, y)); l = sum(c[:3]) // 3
            if l < 200: nose.append((x, y, c))
            if l < 236 or l > 243: face.putpixel((x, y), skin)
    brows = []
    for x0, x1 in ((36, 39), (48, 51)):
        px = []
        for y in range(64, 68):
            for x in range(x0, x1 + 1):
                c = im.getpixel((x, y)); l = sum(c[:3]) // 3
                if l < 200: px.append((x, y, c))
                if l < 238: face.putpixel((x, y), skin)
        brows.append(px)
    if not brows[0]:   # 보통 얼굴은 눈썹이 거의 안 보여(살색과 비슷) 움직임이 안 보인다. 옅은 갈색 3픽셀로 그린다
        brows = [[(x, 65, BROW) for x in xs] for xs in ((36, 37, 38), (50, 51, 52))]
    return face, eyes, nose, brows

def put(im, px, dx, dy):
    for x, y, c in px: im.putpixel((x + dx, y + dy), c)

def ears(im):
    """귀를 2픽셀 늘여 세운다: 귀 위쪽을 올리고 가운데 줄을 되풀이해 틈을 메운다"""
    out = im.copy()
    for x in list(range(24, 38)) + list(range(51, 64)):
        for y in range(50, 57): out.putpixel((x, y), im.getpixel((x, y + 2)))
        for y in (57, 58): out.putpixel((x, y), im.getpixel((x, 58)))
    return out

def paw(im, xs):
    """앞발 하나를 3픽셀 든다. 아래쪽은 옛 밑동이 남지 않게 빈 칸까지 옮긴다"""
    out = im.copy()
    for x in xs:
        for y in range(74, 82):
            c = im.getpixel((x, y))
            if c[3] or y >= 80: out.putpixel((x, y - 3), c)
        for y in range(79, 82): out.putpixel((x, y), (0, 0, 0, 0))
    return out

VARIANTS = {"": lambda f: f, "-ears": ears, "-pawl": lambda f: paw(f, range(24, 34)), "-pawr": lambda f: paw(f, range(54, 64))}

for name in ("bear-peek", "bear-awake-peek"):
    face, eyes, nose, brows = split(name)
    sheets = {v: Image.new("RGBA", (96 * 5, 96 * 3)) for v in VARIANTS}
    for row, up in enumerate((0, 1, 2)):
        for col, dx in enumerate((-2, -1, 0, 1, 2)):
            side = (dx > 0) - (dx < 0)
            f = face.copy()
            put(f, nose, side, -(up // 2))
            put(f, eyes, dx, -up)
            for b, s in zip(brows, (-1, 1)): put(f, b, side, -up - (dx == 2 * s))
            for v, make in VARIANTS.items(): sheets[v].paste(make(f), (col * 96, row * 96))
    for v, sheet in sheets.items(): sheet.save(D + name + "-gaze" + v + ".png")

face, _, nose, brows = split("bear-peek")
for px in (nose, *brows): put(face, px, 0, 0)
dark = Image.open(D + "bear-peek.png").convert("RGBA").getpixel((36, 68))
for x0 in (34, 49):   # 감은 눈: 아래로 볼록한 줄
    for x, y in ((0, 71), (1, 72), (2, 72), (3, 72), (4, 72), (5, 71)): face.putpixel((x0 + x, y), dark)
face.save(D + "bear-peek-blink.png")
