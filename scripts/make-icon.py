#!/usr/bin/env python3
"""Draws the Redline app icon: a white navigation arrow on a red road that winds away over graphite.

Writes the three 1024 x 1024 images the AppIcon set names:

  RedlineIcon.png         default: opaque RGB, square, no alpha (the App Store refuses alpha here)
  RedlineIcon-Dark.png    dark: the arrow and the road on a clear background, the system supplies the ground
  RedlineIcon-Tinted.png  tinted: opaque grayscale, the system supplies the colour

Usage:
  python scripts/make-icon.py                 writes into Redline/Assets.xcassets/AppIcon.appiconset
  python scripts/make-icon.py OUT_DIR         writes the three images into OUT_DIR
  python scripts/make-icon.py OUT_DIR SHEET   also writes a review sheet (1024, 180, 120 and 60 px) to SHEET

Needs Pillow. The drawing has no random input: the same script gives the same pixels.
"""
import math
import os
import sys

from PIL import Image, ImageChops, ImageDraw, ImageFilter

SIZE = 1024
# Everything is drawn four times larger and scaled down, so every edge is smooth.
SCALE = 4

# The road's centre line in 1024 units. It runs straight up from under the arrow to ROAD_BEND, then
# follows one cubic curve: right, and back up over the top edge. The curve's two middle points pull it
# and are not on it.
ROAD_START = (512, 676)
ROAD_BEND = [(512, 548), (512, 286), (846, 404), (736, -80)]
ROAD_NEAR, ROAD_FAR = 84.0, 30.0  # half width of the road at the arrow and at the far end
ROAD_WALL = 14  # the height of the road's side, drawn below it
ARROW = dict(cx=512, cy=680, half=226, up=262, down=204, notch=100)
ARROW_WALL = 22

# Colours per appearance. The reds are the app's own: the dark signal red near, the accent red far.
LOOKS = {
    'default': dict(
        ground=((40, 42, 49), (10, 10, 13)),
        road=((255, 84, 74), (201, 30, 27)), road_wall=(116, 14, 16),
        arrow=((247, 247, 245), (226, 227, 232)), arrow_shade=((222, 223, 229), (188, 190, 199)),
        arrow_wall=(150, 152, 160)),
    'dark': dict(
        ground=None,
        road=((255, 84, 74), (214, 36, 32)), road_wall=(120, 16, 18),
        arrow=((247, 247, 245), (226, 227, 232)), arrow_shade=((222, 223, 229), (188, 190, 199)),
        arrow_wall=(150, 152, 160)),
    'tinted': dict(
        ground=((38, 38, 38), (12, 12, 12)),
        road=((176, 176, 176), (112, 112, 112)), road_wall=(64, 64, 64),
        arrow=((255, 255, 255), (238, 238, 238)), arrow_shade=((226, 226, 226), (196, 196, 196)),
        arrow_wall=(132, 132, 132)),
}


def flat(colour, n):
    return Image.new('RGB', (n, n), colour)


def vertical(top, bottom, n):
    """A square that runs from one colour at the top to another at the bottom."""
    ramp = Image.linear_gradient('L').resize((n, n), Image.BICUBIC)
    return Image.composite(flat(bottom, n), flat(top, n), ramp)


def curve(points, steps=1400):
    """The cubic curve of four points, as a dense list of points."""
    a, b, c, d = points
    out = []
    for k in range(steps + 1):
        t = k / steps
        u = 1 - t
        out.append(tuple(u * u * u * a[j] + 3 * u * u * t * b[j] + 3 * u * t * t * c[j] + t * t * t * d[j]
                         for j in (0, 1)))
    return out


def road(n, s):
    """The road as a mask, and how far along it each pixel is (0 at the arrow, 255 at the far end)."""
    lead = [(ROAD_START[0], ROAD_START[1] + (ROAD_BEND[0][1] - ROAD_START[1]) * k / 200) for k in range(200)]
    path = lead + curve(ROAD_BEND)
    run = [0.0]
    for i in range(1, len(path)):
        run.append(run[-1] + math.dist(path[i - 1], path[i]))
    mask = Image.new('L', (n, n), 0)
    along = Image.new('L', (n, n), 0)
    draw_mask, draw_along = ImageDraw.Draw(mask), ImageDraw.Draw(along)
    for (x, y), length in zip(path, run):
        f = length / run[-1]
        r = (ROAD_NEAR - (ROAD_NEAR - ROAD_FAR) * f ** 0.75) * s
        box = [x * s - r, y * s - r, x * s + r, y * s + r]
        draw_mask.ellipse(box, fill=255)
        draw_along.ellipse(box, fill=round(f * 255))
    return rounded(mask, 6, s), along


def arrow_points():
    a = ARROW
    return [(a['cx'], a['cy'] - a['up']), (a['cx'] + a['half'], a['cy'] + a['down']),
            (a['cx'], a['cy'] + a['notch']), (a['cx'] - a['half'], a['cy'] + a['down'])]


def polygon(n, points, s):
    mask = Image.new('L', (n, n), 0)
    ImageDraw.Draw(mask).polygon([(x * s, y * s) for x, y in points], fill=255)
    return mask


def rounded(mask, radius, s):
    """Rounds every corner of a mask and keeps its edge crisp."""
    blurred = mask.filter(ImageFilter.GaussianBlur(radius * s))
    gain = max(6.0, radius * s * 1.2)
    return blurred.point(lambda v: max(0, min(255, round((v - 128) * gain + 128))))


def wall(mask, depth, s):
    """The mask swept straight down by depth: the side of a raised shape."""
    out = mask.copy()
    count = max(1, depth * s // 3)
    for k in range(1, count + 1):
        moved = Image.new('L', mask.size, 0)
        moved.paste(mask, (0, round(depth * s * k / count)))
        out = ImageChops.lighter(out, moved)
    return out


def layers(look, s):
    """The drawing from the back to the front, as (mask, colours) pairs."""
    n = SIZE * s
    colours = LOOKS[look]
    road_mask, along = road(n, s)
    near, far = colours['road']
    road_fill = Image.composite(flat(far, n), flat(near, n), along)
    points = arrow_points()
    arrow = rounded(polygon(n, points, s), 20, s)
    # The arrow's right half is its shaded face: the tip, past the right wing, and below the notch.
    tip, wing, notch = points[0], points[1], points[2]
    right = ImageChops.multiply(arrow, polygon(n, [tip, (wing[0] + 60, wing[1] + 60), (notch[0], notch[1] + 60)], s))
    return [
        (wall(road_mask, ROAD_WALL, s), flat(colours['road_wall'], n)),
        (road_mask, road_fill),
        (wall(arrow, ARROW_WALL, s), flat(colours['arrow_wall'], n)),
        (arrow, vertical(*colours['arrow'], n)),
        (right, vertical(*colours['arrow_shade'], n)),
    ]


def render(look):
    """One appearance of the icon at 1024 x 1024."""
    s = SCALE
    n = SIZE * s
    ground = LOOKS[look]['ground']
    if ground is None:
        # A clear ground: the colours are laid over black and the shapes become the alpha. Pillow scales
        # RGBA with the colour weighted by the alpha, so the scaled edges carry no dark rim.
        colour = flat((0, 0, 0), n)
        alpha = Image.new('L', (n, n), 0)
        for mask, fill in layers(look, s):
            colour = Image.composite(fill, colour, mask)
            alpha = ImageChops.lighter(alpha, mask)
        out = colour.convert('RGBA')
        out.putalpha(alpha)
        return out.resize((SIZE, SIZE), Image.LANCZOS)
    out = vertical(*ground, n)
    for mask, fill in layers(look, s):
        out = Image.composite(fill, out, mask)
    out = out.resize((SIZE, SIZE), Image.LANCZOS)
    return out.convert('L').convert('RGB') if look == 'tinted' else out


def tile(icon, size, ground):
    """The icon at one size as the Home Screen shows it: on a ground, corners rounded. Review only."""
    if icon.mode == 'RGBA':
        under = vertical((49, 49, 49), (20, 20, 20), SIZE).convert('RGBA')
        icon = Image.alpha_composite(under, icon).convert('RGB')
    small = icon.resize((size, size), Image.LANCZOS)
    big = size * 4
    mask = Image.new('L', (big, big), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, big - 1, big - 1], radius=big * 0.2237, fill=255)
    out = Image.new('RGB', (size, size), ground)
    out.paste(small, (0, 0), mask.resize((size, size), Image.LANCZOS))
    return out


def sheet(icons, path):
    """Every appearance at 1024 (shown at half size), 180, 120 and 60 px, on a wallpaper blue."""
    sizes = [512, 180, 120, 60]
    pad = 24
    ground = (58, 92, 140)
    width = pad + sum(size + pad for size in sizes)
    out = Image.new('RGB', (width, (sizes[0] + pad) * len(icons) + pad), ground)
    for row, icon in enumerate(icons):
        x = pad
        for size in sizes:
            out.paste(tile(icon, size, ground), (x, pad + row * (sizes[0] + pad)))
            x += size + pad
    out.save(path)


def main(arguments):
    here = os.path.dirname(os.path.abspath(__file__))
    target = arguments[0] if arguments else os.path.join(here, '..', 'Redline', 'Assets.xcassets', 'AppIcon.appiconset')
    names = {'default': 'RedlineIcon.png', 'dark': 'RedlineIcon-Dark.png', 'tinted': 'RedlineIcon-Tinted.png'}
    icons = []
    for look, name in names.items():
        icon = render(look)
        expected = 'RGBA' if look == 'dark' else 'RGB'
        assert icon.size == (SIZE, SIZE) and icon.mode == expected, (name, icon.size, icon.mode)
        icon.save(os.path.join(target, name), optimize=True)
        icons.append(icon)
        print(name, icon.mode, icon.size)
    if len(arguments) > 1:
        sheet(icons, arguments[1])
        print('sheet', arguments[1])


if __name__ == '__main__':
    main(sys.argv[1:])
