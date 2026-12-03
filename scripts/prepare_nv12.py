"""Convert the pinned MobileNetV4 reference image to a packed NV12 frame."""

import sys

from PIL import Image

edge = 224
with Image.open(sys.argv[1]) as source:
    image = source.convert("RGB")
width, height = image.size
scale = 256 / min(width, height)
image = image.resize((round(width * scale), round(height * scale)), Image.Resampling.BILINEAR)
left = (image.width - edge) // 2
top = (image.height - edge) // 2
rgb = image.crop((left, top, left + edge, top + edge)).load()

y_plane = bytearray()
uv_plane = bytearray()
# BT.601 limited-range YUV with 2x2 chroma subsampling.
for y in range(0, edge, 2):
    y_rows = (bytearray(), bytearray())
    for x in range(0, edge, 2):
        red = green = blue = 0
        for dy, row in enumerate(y_rows):
            for dx in range(2):
                r, g, b = rgb[x + dx, y + dy]
                row.append(((66 * r + 129 * g + 25 * b + 128) >> 8) + 16)
                red += r
                green += g
                blue += b
        uv_plane.append(((-38 * red - 74 * green + 112 * blue + 512) >> 10) + 128)
        uv_plane.append(((112 * red - 94 * green - 18 * blue + 512) >> 10) + 128)
    y_plane.extend(y_rows[0] + y_rows[1])

with open(sys.argv[2], "wb") as output:
    output.write(y_plane + uv_plane)
