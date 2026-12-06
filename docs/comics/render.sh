#!/bin/sh
# 네컷만화 PNG를 다시 만든다. Google Chrome이 필요하다.
set -eu
cd "$(dirname "$0")"
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
for strip in why how; do
  for lang in ko en; do
    "$chrome" --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=2 \
      --window-size=880,1000 --screenshot="$PWD/$strip-$lang.png" "file://$PWD/comic.html?lang=$lang&strip=$strip" 2>/dev/null
  done
done
# 아래쪽 빈 여백을 잘라 낸다.
python3 - "$PWD"/*.png <<'PY'
import sys
from PIL import Image
for path in sys.argv[1:]:
    image = Image.open(path).convert("RGB")
    w, h = image.size
    page = image.getpixel((2, h - 2))
    bottom = h
    while bottom > 1 and all(image.getpixel((x, bottom - 1)) == page for x in range(0, w, 7)):
        bottom -= 1
    image.crop((0, 0, w, min(h, bottom + 48))).save(path, optimize=True)
PY
