#!/usr/bin/env python3
"""Generate the three QTS app icons for the QPKG (qdk-notes §5.1):

    package/icons/<NAME>.gif        64x64  enabled
    package/icons/<NAME>_gray.gif   64x64  disabled
    package/icons/<NAME>_80.gif     80x80  info dialog

A USB dongle with an RJ45-style plug and status LEDs - drawn, not photographed,
so the file is deterministic and license-clean (GPL-2.0, this script).
Requires Pillow (pip install pillow / bundled python runtime has it).

    python scripts/make-icons.py [NAME]
"""
import sys


def draw(size, blue, led_a, led_b, gray_mode):
    from PIL import Image, ImageDraw

    s = size * 4  # supersample for clean edges
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    u = s / 64.0

    # rounded-square background
    d.rounded_rectangle([0, 0, s - 1, s - 1], radius=int(14 * u), fill=blue)
    d.rounded_rectangle([int(1.5 * u), int(1.5 * u), s - int(2.5 * u), s - int(2.5 * u)],
                        radius=int(12.5 * u), outline=(0, 0, 0, 46), width=int(1.2 * u))

    white = (255, 255, 255, 255)
    contact = (120, 120, 120, 255) if gray_mode else (242, 182, 50, 255)

    # USB connector (left)
    d.rounded_rectangle([int(7 * u), int(25 * u), int(22 * u), int(39 * u)],
                        radius=int(2 * u), fill=white)
    d.rectangle([int(9.5 * u), int(28.5 * u), int(13 * u), int(31 * u)], fill=blue)
    d.rectangle([int(9.5 * u), int(33 * u), int(13 * u), int(35.5 * u)], fill=blue)

    # dongle body
    d.rounded_rectangle([int(20 * u), int(20 * u), int(46 * u), int(44 * u)],
                        radius=int(4 * u), fill=white)
    # RJ45 plug (right) with the latch bump
    d.rounded_rectangle([int(45 * u), int(24 * u), int(57 * u), int(40 * u)],
                        radius=int(1.5 * u), fill=white)
    d.rectangle([int(48 * u), int(20.5 * u), int(52 * u), int(24.5 * u)], fill=white)
    for i in range(4):  # contacts
        x = int(47.5 * u + i * 2.4 * u)
        d.rectangle([x, int(28 * u), x + int(1.2 * u), int(37 * u)], fill=contact)

    # status LEDs on the body
    d.ellipse([int(24.5 * u), int(29 * u), int(28.5 * u), int(33 * u)], fill=led_a)
    d.ellipse([int(31 * u), int(29 * u), int(35 * u), int(33 * u)], fill=led_b)

    return img.resize((size, size), Image.LANCZOS).convert("P", palette=Image.ADAPTIVE, colors=64)


def main():
    name = sys.argv[1] if len(sys.argv) > 1 else "RealtekUSBNIC"
    try:
        import PIL  # noqa: F401
    except ImportError:
        sys.exit("Pillow is required (pip install pillow)")
    import os
    os.makedirs("package/icons", exist_ok=True)
    jobs = [
        ("%s.gif" % name, 64, (22, 104, 199, 255), (46, 204, 113, 255), (243, 156, 18, 255), False),
        ("%s_gray.gif" % name, 64, (141, 146, 151, 255), (217, 217, 217, 255), (178, 178, 178, 255), True),
        ("%s_80.gif" % name, 80, (22, 104, 199, 255), (46, 204, 113, 255), (243, 156, 18, 255), False),
    ]
    for fname, size, bg, la, lb, gm in jobs:
        path = os.path.join("package/icons", fname)
        draw(size, bg, la, lb, gm).save(path, save_all=True, loop=0)
        print("wrote %s" % path)


if __name__ == "__main__":
    main()
