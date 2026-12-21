# Dock 빼꼼 곰의 시선·눈 감기 그림: bear-peek.png(·awake-peek)의 눈과 코를 픽셀 단위로 옮겨 만든다(PixelLab 안 씀).
# 결과: <이름>-gaze.png = 가로 5칸(-2…2, 왼→오) × 세로 3칸(0·1·2, 위로), 칸 96px. 쓰기: python3 Assets/make-peek-gaze.py
from PIL import Image
D = "Sources/Tasky/Resources/"

def split(name):
    """눈·코를 떼어 낸 얼굴과, 떼어 낸 눈·코 픽셀"""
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
    return face, eyes, nose

def put(im, px, dx, dy):
    for x, y, c in px: im.putpixel((x + dx, y + dy), c)

for name in ("bear-peek", "bear-awake-peek"):
    face, eyes, nose = split(name)
    sheet = Image.new("RGBA", (96 * 5, 96 * 3))
    for row, up in enumerate((0, 1, 2)):
        for col, dx in enumerate((-2, -1, 0, 1, 2)):
            if dx == 0 and up == 0: f = Image.open(D + name + ".png").convert("RGBA")
            else:
                f = face.copy()
                put(f, nose, (dx > 0) - (dx < 0), -(up // 2))
                put(f, eyes, dx, -up)
            sheet.paste(f, (col * 96, row * 96))
    sheet.save(D + name + "-gaze.png")

face, _, nose = split("bear-peek")
put(face, nose, 0, 0)
dark = Image.open(D + "bear-peek.png").convert("RGBA").getpixel((36, 68))
for x0 in (34, 49):   # 감은 눈: 아래로 볼록한 줄
    for x, y in ((0, 71), (1, 72), (2, 72), (3, 72), (4, 72), (5, 71)): face.putpixel((x0 + x, y), dark)
face.save(D + "bear-peek-blink.png")
