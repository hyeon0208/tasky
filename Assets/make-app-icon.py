# 임시 앱 아이콘(F34 13단계): 픽셀 곰을 둥근 사각 위에 정수 배율(12배)로 얹는다. 정식 시안이 나오면 바꾼다.
# 쓰기: python3 Assets/make-app-icon.py  (Pillow 필요)
from PIL import Image, ImageDraw
S, SCALE = 1024, 12
bear = Image.open("Sources/Tasky/Resources/bear-idle.png").convert("RGBA")
bear = bear.crop(bear.getbbox())
bear = bear.resize((bear.width * SCALE, bear.height * SCALE), Image.NEAREST)
top, bottom = (126, 178, 232), (74, 122, 196)
grad = Image.new("RGBA", (S, S))
d = ImageDraw.Draw(grad)
for y in range(S):
    t = y / S
    d.line([(0, y), (S, y)], fill=tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)) + (255,))
mask = Image.new("L", (S * 4, S * 4), 0)   # 4배로 그려 줄여 가장자리를 부드럽게
ImageDraw.Draw(mask).rounded_rectangle([400, 400, 3696, 3696], radius=740, fill=255)
icon = Image.new("RGBA", (S, S), (0, 0, 0, 0))
icon.paste(grad, (0, 0), mask.resize((S, S), Image.LANCZOS))
icon.alpha_composite(bear, ((S - bear.width) // 2, (S - bear.height) // 2))
icon.save("Assets/AppIcon.png")
