"""Makes the W11PPI pictures that share the Northern Lights look (logo and text on the left, aurora behind).

    python Tools/New-Artwork.py <aurora picture> [<font .ttf>] [<boot menu font .ttf>]
    python Tools/New-Artwork.py --boot-fonts <boot menu font .ttf>

The aurora picture is the background of the author's own NorthernLights theme for SDI, drawn by a script of this project
(it is not in the repository: Deploy/SDI-themes is git-ignored); the font of the pictures
defaults to Calibri, the boot menu font to the picture font. Needs Pillow. --boot-fonts makes only the boot menu's fonts and
theme.txt.

The boot menu fonts in the repository are made from DejaVu Sans 2.37 (Bitstream Vera licence, DejaVu's changes public domain;
Tools/VentoyTheme/LICENSE-DejaVu.txt). A .pf2 is the font itself, so it has to come from a font that may be passed on. Fonts
made from Calibri or another font of yours are fine on your own sticks; .gitignore keeps calibri-*.pf2 out of the repository.

Writes:
  Tools/VentoyTheme/            the Ventoy boot-menu theme: background.png (logo, name and hint baked in), the selection box
                                pieces select_*.png, the GRUB bitmap fonts *.pf2 and theme.txt. Build-Usb.ps1 copies the folder
                                to ventoy/theme/w11ppi on a Ventoy stick. GRUB fonts are 1-bit bitmaps (no smoothing), one file
                                per size; the PF2 layout follows grub-core/font/font.c.
  Deploy/install-wallpaper.png  the deploy account's wallpaper while the install runs ("Setting up this PC"), so nobody takes
                                the half-made desktop for the finished one. The W11PPI windows open in the middle; the text
                                stays left of them.
"""
import struct
import sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

OUT = Path(__file__).resolve().parent / 'VentoyTheme'
WALLPAPER = Path(__file__).resolve().parent.parent / 'Deploy' / 'install-wallpaper.png'
W, H = 1920, 1080
TEXT = (230, 244, 241)
MINT = (125, 255, 184)
TEAL = (94, 234, 212)
CYAN = (34, 211, 238)
LINE = (47, 51, 77)
GREY = (143, 163, 184)
MENU_SIZE, SMALL_SIZE = 38, 26
# printable ASCII and Latin-1 (Norwegian letters, the middle dot in the menu names) plus dashes and quotes
CHARS = [c for c in range(0x20, 0x7F)] + [c for c in range(0xA0, 0x100)] + [0x2013, 0x2014, 0x2018, 0x2019, 0x201C, 0x201D, 0x2026]


def aurora_screen(aurora):
    im = Image.open(aurora).convert('RGB')
    h = im.width * 9 // 16                      # 16:10 picture -> 16:9 screen
    top = (im.height - h) // 2
    return im.crop((0, top, im.width, top + h)).resize((W, H), Image.LANCZOS)


def logo(d, x, y, s, gap):
    for i, (dx, dy) in enumerate([(0, 0), (1, 0), (0, 1), (1, 1)]):
        d.rounded_rectangle((x + dx * (s + gap), y + dy * (s + gap), x + dx * (s + gap) + s, y + dy * (s + gap) + s),
                            radius=s // 4, fill=CYAN if i == 3 else TEAL)


def install_wallpaper(aurora, ttf):
    im = aurora_screen(aurora)
    d = ImageDraw.Draw(im)
    f = lambda s: ImageFont.truetype(ttf, s)
    logo(d, 120, 330, 56, 10)
    d.text((120, 470), 'Setting up', font=f(60), fill=TEXT)
    d.text((120, 535), 'this PC', font=f(60), fill=TEXT)
    for i, t in enumerate(['Not the finished', 'Windows yet.', 'Programs and settings', 'are being installed.',
                           'It may restart by itself.', 'Leave it until it says done.']):
        d.text((120, 630 + i * 40), t, font=f(30), fill=MINT if i < 2 else GREY)
    im.save(WALLPAPER, optimize=True)


def background(aurora, ttf):
    im = aurora_screen(aurora)
    d = ImageDraw.Draw(im)
    f = lambda s: ImageFont.truetype(ttf, s)
    d.line((780, 140, 780, 940), fill=LINE, width=2)
    logo(d, 300, 330, 70, 12)
    for text, size, colour, ty in (('W11PPI', 76, TEXT, 510), ('PRE / POST INSTALLER', 30, TEAL, 600),
                                   ('Keep the stick plugged in', 26, GREY, 690), ('until the first sign-in', 26, GREY, 724)):
        tw = d.textlength(text, font=f(size))
        d.text((376 - tw / 2, ty), text, font=f(size), fill=colour)
    im.save(OUT / 'background.png', optimize=True)


def selection_box():
    # nine pieces around the selected item: a 3 px mint outline with 12 px round corners, see-through inside
    c = 16
    big = Image.new('RGBA', (3 * c, 3 * c), (0, 0, 0, 0))
    ImageDraw.Draw(big).rounded_rectangle((0, 0, 3 * c - 1, 3 * c - 1), radius=12, outline=MINT + (255,), width=3)
    for name, box in (('nw', (0, 0)), ('n', (1, 0)), ('ne', (2, 0)), ('w', (0, 1)), ('c', (1, 1)), ('e', (2, 1)),
                      ('sw', (0, 2)), ('s', (1, 2)), ('se', (2, 2))):
        big.crop((box[0] * c, box[1] * c, box[0] * c + c, box[1] * c + c)).save(OUT / f'select_{name}.png')


def pf2(ttf, size):
    """GRUB PFF2 font: big-endian sections, a sorted character index, then 1-bit glyph bitmaps packed row after row."""
    font = ImageFont.truetype(ttf, size)
    family = font.getname()[0]
    ascent, descent = font.getmetrics()
    glyphs = []
    for cp in CHARS:
        ch = chr(cp)
        x0, y0, x1, y1 = font.getbbox(ch, anchor='ls')
        w, h = max(x1 - x0, 0), max(y1 - y0, 0)
        bits = b''
        if w and h:
            img = Image.new('L', (w, h), 0)
            ImageDraw.Draw(img).text((-x0, -y0), ch, font=font, fill=255, anchor='ls')
            px = img.load()
            flat = [1 if px[i, j] >= 110 else 0 for j in range(h) for i in range(w)]
            flat += [0] * (-len(flat) % 8)
            bits = bytes(int(''.join(map(str, flat[k:k + 8])), 2) for k in range(0, len(flat), 8))
        adv = int(round(font.getlength(ch)))
        glyphs.append((cp, struct.pack('>HHhhh', w, h, x0, -y1, adv) + bits, w, h))
    name = f'{family} Regular {size}'

    def sec(tag, data):
        return tag + struct.pack('>I', len(data)) + data
    head = (b'FILE' + struct.pack('>I', 4) + b'PFF2'
            + sec(b'NAME', name.encode() + b'\0') + sec(b'FAMI', family.encode() + b'\0')
            + sec(b'WEIG', b'normal\0') + sec(b'SLAN', b'normal\0')
            + sec(b'PTSZ', struct.pack('>H', size))
            + sec(b'MAXW', struct.pack('>H', max(g[2] for g in glyphs)))
            + sec(b'MAXH', struct.pack('>H', max(g[3] for g in glyphs)))
            + sec(b'ASCE', struct.pack('>H', ascent)) + sec(b'DESC', struct.pack('>H', descent)))
    index_len = 9 * len(glyphs)
    offset = len(head) + 8 + index_len + 8          # CHIX header + index + DATA header
    index, data = b'', b''
    for cp, blob, _, _ in glyphs:
        index += struct.pack('>IBI', cp, 0, offset + len(data))
        data += blob
    out = head + b'CHIX' + struct.pack('>I', index_len) + index + b'DATA' + struct.pack('>I', 0xFFFFFFFF) + data
    path = OUT / f"{family.lower().replace(' ', '-')}-{size}.pf2"
    path.write_bytes(out)
    return name


THEME = """# W11PPI Ventoy theme (made by Tools/New-Artwork.py; edit there, not here)
desktop-image: "background.png"
desktop-color: "#0D1230"
title-text: ""

+ boot_menu {
    left = 880
    top = 34%
    width = 860
    height = 46%
    item_font = "@MENU@"
    selected_item_font = "@MENU@"
    item_color = "#E6F4F1"
    selected_item_color = "#7DFFB8"
    item_height = 62
    item_padding = 14
    item_spacing = 16
    icon_width = 0
    icon_height = 0
    item_icon_space = 16
    selected_item_pixmap_style = "select_*.png"
    scrollbar = false
}

+ label {
    left = 0
    top = 100%-60
    width = 100%
    height = 30
    align = "center"
    font = "@SMALL@"
    color = "#8FA3B8"
    text = "@VTOY_HOTKEY_TIP@"
}

+ label {
    left = 90%
    top = 5
    width = 10%
    height = 30
    align = "left"
    font = "@SMALL@"
    color = "#FF7A9A"
    text = "@VTOY_MEM_DISK@"
}
"""


def boot_fonts(ttf):
    """The boot menu's two GRUB fonts, and the theme.txt that names them."""
    OUT.mkdir(exist_ok=True)
    menu = pf2(ttf, MENU_SIZE)
    small = pf2(ttf, SMALL_SIZE)
    (OUT / 'theme.txt').write_text(THEME.replace('@MENU@', menu).replace('@SMALL@', small), encoding='ascii', newline='\n')


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    if sys.argv[1] == '--boot-fonts':
        if len(sys.argv) < 3:
            sys.exit(__doc__)
        boot_fonts(sys.argv[2])
        print('written to', OUT)
        return
    aurora = sys.argv[1]
    ttf = sys.argv[2] if len(sys.argv) > 2 else 'C:/Windows/Fonts/calibri.ttf'
    OUT.mkdir(exist_ok=True)
    background(aurora, ttf)
    selection_box()
    boot_fonts(sys.argv[3] if len(sys.argv) > 3 else ttf)
    install_wallpaper(aurora, ttf)
    print('written to', OUT, 'and', WALLPAPER)


if __name__ == '__main__':
    main()
