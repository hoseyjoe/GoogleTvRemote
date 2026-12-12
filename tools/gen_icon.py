"""Writes the app's Android launcher icon: icon/android, a res/ overlay.

    python tools/gen_icon.py

build-hl-android.hxml hands that folder to heaps-android (`res=icon/android`),
which merges it over its shell's res/ and, because it carries a
mipmap-*/ic_launcher, gives the manifest its android:icon.

The picture is the TV key's (res/icons/tv.png: a screen that says TV, on a
stand), white on the header's blue. It is drawn here from shapes, not scaled
up from that 128 pixel image, so it is sharp at 432. Needs Pillow, and Arial
Bold for the two letters (Windows has it).
"""
import os
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "icon", "android")

BLUE = (0x2D, 0x7F, 0xF9, 0xFF)
WHITE = (0xFF, 0xFF, 0xFF, 0xFF)
FONT = "arialbd.ttf"
# Drawn this many times too big and scaled down, for smooth edges.
OVERSAMPLE = 4

# The launcher's densities: the legacy icon's size and the adaptive layer's.
DENSITIES = {"mdpi": (48, 108), "hdpi": (72, 162), "xhdpi": (96, 216), "xxhdpi": (144, 324), "xxxhdpi": (192, 432)}


def glyph(size):
    """The TV, white on clear, in a square `size` across. Its own units are
    tv.png's: a 128 box, which the picture fills from 6 to 122 across."""
    big = size * OVERSAMPLE
    unit = big / 128.0
    image = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    draw = ImageDraw.Draw(image)

    def box(x0, y0, x1, y1):
        return [x0 * unit, y0 * unit, x1 * unit, y1 * unit]

    # The screen: an outline 9 thick.
    draw.rounded_rectangle(box(6, 13, 122, 100), radius=15 * unit, outline=WHITE, width=round(9 * unit))
    # The stand: a stem and a foot with round ends.
    draw.rectangle(box(59.5, 98, 68.5, 106), fill=WHITE)
    draw.rounded_rectangle(box(35, 104, 93, 114), radius=5 * unit, fill=WHITE)
    # Arial Bold's capitals are 0.716 of its size; these are 39 units tall.
    font = ImageFont.truetype(FONT, round(39 / 0.716 * unit))
    draw.text((64 * unit, 56.5 * unit), "TV", font=font, fill=WHITE, anchor="mm")
    return image.resize((size, size), Image.LANCZOS)


def on(background, picture_size):
    """`background` with the TV, `picture_size` across, in its middle."""
    result = background.copy()
    picture = glyph(picture_size)
    offset = (result.width - picture_size) // 2
    result.alpha_composite(picture, (offset, offset))
    return result


def shape(size, radius):
    """A blue square `size` across with corners of `radius`, drawn smooth."""
    big = size * OVERSAMPLE
    image = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    ImageDraw.Draw(image).rounded_rectangle([0, 0, big - 1, big - 1], radius=radius * OVERSAMPLE, fill=BLUE)
    return image.resize((size, size), Image.LANCZOS)


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def main():
    for density, (legacy, layer) in DENSITIES.items():
        folder = os.path.join(OUT, "mipmap-" + density)
        os.makedirs(folder, exist_ok=True)
        # Before Android 8: the whole icon, a rounded square and a circle.
        on(shape(legacy, legacy * 0.2), round(legacy * 0.66)).save(os.path.join(folder, "ic_launcher.png"))
        on(shape(legacy, legacy / 2), round(legacy * 0.58)).save(os.path.join(folder, "ic_launcher_round.png"))
        # Android 8 on: a layer the launcher masks to its own shape. Only the
        # middle 66 of its 108 is sure to be seen, so the TV keeps inside it.
        clear = Image.new("RGBA", (layer, layer), (0, 0, 0, 0))
        on(clear, round(layer * 0.5)).save(os.path.join(folder, "ic_launcher_foreground.png"))

    adaptive = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@color/ic_launcher_background" />\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
        "</adaptive-icon>\n"
    )
    write(os.path.join(OUT, "mipmap-anydpi-v26", "ic_launcher.xml"), adaptive)
    write(os.path.join(OUT, "mipmap-anydpi-v26", "ic_launcher_round.xml"), adaptive)
    write(
        os.path.join(OUT, "values", "ic_launcher_background.xml"),
        '<?xml version="1.0" encoding="utf-8"?>\n'
        "<resources>\n"
        '    <color name="ic_launcher_background">#%02x%02x%02x</color>\n'
        "</resources>\n" % BLUE[:3],
    )
    print("wrote", OUT)


if __name__ == "__main__":
    main()
