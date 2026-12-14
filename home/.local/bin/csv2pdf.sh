#!/usr/bin/env bash
# Requires Python 3 with Cairo and Pango (Debian/Ubuntu: python3-gi-cairo gir1.2-pango-1.0).
# The first CSV record is the header. Use - for stdin or stdout.
set -eu
# Keep the CSV stream on fd 3 while Python reads the program from stdin.
exec python3 - "$@" 3<&0 <<'PY'
import argparse
import csv
import io
import os
import sys
import cairo
import gi
gi.require_version("Pango", "1.0")
gi.require_version("PangoCairo", "1.0")
from gi.repository import Pango, PangoCairo

import datetime
import json
import re
import subprocess
import tempfile

def color(text, code, stream=sys.stderr):
    if stream.isatty() and ("--color" in sys.argv or ("NO_COLOR" not in os.environ and os.getenv("TERM") != "dumb")):
        return f"\033[1;{code}m{text}\033[0m"
    return text

class Parser(argparse.ArgumentParser):
    def format_help(self):
        return re.sub(r"(?m)^[A-Za-z ]+:|--[a-z-]+",
                      lambda m: color(m[0], 36 if m[0].startswith("-") else 33, sys.stdout),
                      super().format_help())

    def error(self, message):
        self.exit(2, color("csv2pdf error", 31) + f" — {message}\n")

papers = {"A4": (595.276, 841.89), "A3": (841.89, 1190.55),
          "A5": (419.528, 595.276), "LETTER": (612, 792), "LEGAL": (612, 1008)}
# Header, text, background, stripe, border
themes = {
    "professional": ("#084A54", "#102633", "#FFFFFF", "#EDF7F7", "#6B878F"),
    "minimal": ("#E2E8F0", "#172033", "#FFFFFF", "#F6F8FA", "#CAD3DF"),
    "classic": ("#243B66", "#151E30", "#FFFFFF", "#EDF1FC", "#7588A8"),
    "dark": ("#125872", "#EFF6FF", "#182131", "#243245", "#60728C"),
}
parser = Parser(prog="csv2pdf.sh", allow_abbrev=False,
    description="Convert UTF-8 CSV files or streams to PDF. Dimensions are in points.",
    formatter_class=argparse.RawDescriptionHelpFormatter,
    epilog="""Examples
  ./csv2pdf.sh data.csv report.pdf
  cat data.csv | ./csv2pdf.sh --auto-font --fit-width report.pdf
  ./csv2pdf.sh --title "Sales" --page-numbers --theme classic data.csv > report.pdf
  ./csv2pdf.sh --dry-run --verbose data.csv

JSON config example
  {"page-size":"A3", "font-size":14, "page-numbers":true}
Keep --force and --open on the command line. CLI values override config. Set NO_COLOR to disable terminal colors.
Direct output files are protected. Shell redirection (>) overwrites files.""")
parser.add_argument("input", nargs="?", default="-", help="CSV file or - for stdin")
parser.add_argument("output", nargs="?", help="PDF file or - for stdout. Pipe to a lone .pdf path to save")
parser.add_argument("-d", "--delimiter", default=",", help="separator character or 'tab' (default comma)")
parser.add_argument("--no-header", action="store_true", help="treat first row as data")
page = parser.add_argument_group("Page layout")
page.add_argument("-o","--orientation", choices=["auto","portrait","landscape"], default="auto", help="auto switches wide tables to landscape")
page.add_argument("--page-size", type=str.upper, choices=papers, default="A4", help="paper size (default A4)")
page.add_argument("-m","--margin", type=int, default=18, help="page margins 0–100 (default 18)")
page.add_argument("-p","--padding", type=int, default=6, help="cell padding 0–24 (default 6)")
page.add_argument("--fit-width", action="store_true", help="keep all columns together by wrapping text")
page.add_argument("--auto-font", action="store_true", help="reduce text size for wide tables")
page.add_argument("--min-font-size", type=int, help="auto-font floor (default 8 or smaller selected size)")
page.add_argument("--rows-per-page", type=int, help="maximum data rows per page")
page.add_argument("--page-numbers", action="store_true", help="number pages at bottom right")
style = parser.add_argument_group("Table style")
style.add_argument("-f","--font-size", type=int, default=13, help="text size 6–36 (default 13)")
style.add_argument("--font", default="DejaVu Sans", help="installed font family")
style.add_argument("--bold", action="store_true", help="bold table text")
style.add_argument("--align", choices=["left","right","center","auto"], default="left", help="auto right-aligns numbers")
style.add_argument("--theme", choices=themes, default="professional", help="table palette (default professional)")
style.add_argument("--border-color", help="border color '#RRGGBB'")
style.add_argument("--header-color", help="header background '#RRGGBB'")
style.add_argument("--border-width", type=float, default=.7, help="line thickness 0–5 (default 0.7)")
style.add_argument("--no-borders", action="store_true", help="hide cell borders")
style.add_argument("--alternate-rows", action=argparse.BooleanOptionalAction, default=True, help="stripe rows (default on)")
style.add_argument("--grayscale", action="store_true", help="convert colors to shades of gray")
doc = parser.add_argument_group("Document")
for key in ["title","subtitle","footer","watermark"]:
    doc.add_argument("--"+key, help=f"{key} text on every page")
doc.add_argument("--logo", help="PNG logo at top left")
doc.add_argument("--date", action="store_true", help="print today's date")
cli = parser.add_argument_group("Utilities")
cli.add_argument("--config", help="JSON file of option defaults")
cli.add_argument("--force", action="store_true", help="replace an existing PDF after successful rendering")
cli.add_argument("--open", action="store_true", help="open saved PDF with xdg-open")
cli.add_argument("--color", action="store_true", help="enable terminal colors even when NO_COLOR is set")
cli.add_argument("--verbose", action="store_true", help="show layout and column widths on stderr")
cli.add_argument("--quiet", action="store_true", help="suppress status messages")
cli.add_argument("--dry-run", action="store_true", help="calculate layout without writing a PDF")
cli.add_argument("--version", action="version", version="csv2pdf 1.1.0")

args = parser.parse_intermixed_args()
if args.config:
    try:
        with open(args.config, encoding="utf-8") as f:
            config = json.load(f)
    except (ValueError, OSError) as e:
        parser.error(str(e))
    if not isinstance(config, dict):
        parser.error("expected a JSON object")
    defaults = []
    for key, value in config.items():
        key = key.replace("_", "-")
        flag = "--" + key
        if flag not in parser._option_string_actions or key in ("help","version","config","force","open","color","no-alternate-rows"):
            parser.error(f"unsupported config option {key}")
        action = parser._option_string_actions[flag]
        if action.nargs == 0:
            if not isinstance(value, bool):
                parser.error(f"{key} requires true or false")
            if value:
                defaults.append(flag)
            elif key == "alternate-rows":
                defaults.append("--no-alternate-rows")
        elif type(value) in (str, int, float):
            defaults.append(f"{flag}={value}")
        else:
            parser.error(f"invalid value for {key}")
    args = parser.parse_intermixed_args(defaults + sys.argv[1:])

def info(tag, text, code=36):
    if not args.quiet:
        print(color(tag, code), text, file=sys.stderr)

source, target = args.input, args.output
if target is None and not os.isatty(3) and source.lower().endswith(".pdf"):
    source, target = "-", source
if target is None:
    target = "-"
if not args.dry_run:
    if target == "-" and (sys.stdout.isatty() or args.open):
        parser.error("specify an output PDF file")
    if target != "-" and os.path.lexists(target):
        if not args.force:
            parser.error(f"refusing to overwrite {target} without --force")
        if not os.path.isfile(target) or os.path.islink(target) or any(
                os.path.exists(p) and os.path.samefile(p, target) for p in (source, args.config, args.logo) if p):
            parser.error("cannot overwrite an input file, link or non-regular file")
        with open(target, "rb") as old:
            if old.read(5) not in (b"%PDF-", b""):
                parser.error("--force only replaces PDFs or empty files")
if not 0 <= args.border_width <= 5 or (args.rows_per_page is not None and args.rows_per_page < 1):
    parser.error("border width must be 0–5 and rows per page must be positive")
floor = args.min_font_size if args.min_font_size is not None else min(8,args.font_size)
if not 6 <= floor <= args.font_size:
    parser.error("minimum font size must be between 6 and the selected font size")
if not 6 <= args.font_size <= 36 or not 0 <= args.margin <= 100 or not 0 <= args.padding <= 24:
    parser.error("expected font size 6–36, margin 0–100 and padding 0–24")
delimiter = "\t" if args.delimiter == "tab" else args.delimiter
if len(delimiter) != 1 or delimiter in "\r\n":
    parser.error("delimiter must be one character or 'tab'")
csv.field_size_limit(sys.maxsize)
try:
    with open(3 if source == "-" else source, encoding="utf-8-sig", newline="") as f:
        rows = [row for row in csv.reader(f, delimiter=delimiter, strict=True) if row]
except (OSError, UnicodeError, csv.Error) as error:
    parser.error(f"cannot read CSV — {error}")
if not rows:
    parser.error("empty CSV")

columns = max(map(len, rows))

def rgb(value):
    if not re.fullmatch(r"#[0-9a-fA-F]{6}", value):
        parser.error("colors must use #RRGGBB")
    r,g,b = [int(value[i:i+2], 16)/255 for i in (1,3,5)]
    return (.299*r+.587*g+.114*b,)*3 if args.grayscale else (r,g,b)

head, ink, base, stripe, border = themes[args.theme]
head = rgb(args.header_color or head)
border = rgb(args.border_color or border)
ink, base, stripe = map(rgb, (ink,base,stripe))
contrast = (0,0,0) if sum(head) > 1.6 else (1,1,1)
logo = None
if args.logo:
    try:
        logo = cairo.ImageSurface.create_from_png(args.logo)
    except (OSError, cairo.Error) as error:
        parser.error(str(error))

width, height = papers[args.page_size]
margin, padding, point_size = args.margin, args.padding, args.font_size
usable = width - 2 * margin
buffer = io.BytesIO()
pdf = cairo.RecordingSurface(cairo.CONTENT_COLOR_ALPHA, None) if args.dry_run else cairo.PDFSurface(buffer, width, height)
ctx = cairo.Context(pdf)
ctx.set_line_width(args.border_width)
layout = PangoCairo.create_layout(ctx)
layout.set_wrap(Pango.WrapMode.WORD_CHAR)

def font(bold, size):
    desc = Pango.FontDescription()
    desc.set_family(args.font)
    if bold:
        desc.set_weight(Pango.Weight.BOLD)
    desc.set_absolute_size(size * Pango.SCALE)
    layout.set_font_description(desc)

def measure():
    preferred = [point_size + 3 + 2 * padding] * columns
    for i, row in enumerate(rows):
        if i < 2:
            font(args.bold or (i == 0 and not args.no_header), point_size)
        for j, value in enumerate(row):
            if preferred[j] < usable:
                layout.set_text(value, -1)
                size = layout.get_pixel_size()[0] + 2 * padding
                preferred[j] = min(usable, max(preferred[j], size))
    return preferred

preferred = measure()
if args.orientation == "landscape" or (args.orientation == "auto" and sum(preferred) > usable):
    width, height = height, width
    if not args.dry_run:
        pdf.set_size(width, height)
    usable = width - 2 * margin
    preferred = measure()
while args.auto_font and sum(preferred) > usable and point_size > floor:
    point_size -= 1
    preferred = measure()
leading = round(point_size * 1.75)
top = margin + max(46 if logo else 0, 28*bool(args.title) + 21*bool(args.subtitle))
bottom = height - margin - (24 if args.footer or args.date or args.page_numbers else 0)
if bottom - top < leading + 2 * padding:
    parser.error("insufficient page height, reduce margins or text size")
if args.fit_width and columns * (point_size + 3 + 2*padding) > usable:
    parser.error("columns cannot fit safely, reduce padding or font size, use larger paper or omit --fit-width")
if args.verbose or args.dry_run:
    info("Layout", f"{args.page_size} {'landscape' if width > height else 'portrait'}, {columns} columns, {point_size} pt")
    info("Table", f"{len(rows)-int(not args.no_header)} data rows, {args.theme} theme", 35)

def label(text, x, y, size, space, bold=False, center=False):
    if not text:
        return
    font(bold, size)
    layout.set_width(-1)
    layout.set_text(text.replace("\n", " "), -1)
    w,h = layout.get_pixel_size()
    ctx.save()
    ctx.translate(x,y)
    scale = min(1, space/max(1,w))
    ctx.scale(scale,scale)
    ctx.move_to(-w/2 if center else 0, -h/2 if center else 0)
    PangoCairo.show_layout(ctx,layout)
    ctx.restore()

pages = 0
def finish_page():
    global pages
    pages += 1
    if args.dry_run:
        return
    ctx.set_source_rgb(*rgb("#1F2933"))
    x = margin
    if logo:
        ctx.save()
        ctx.translate(x,margin)
        scale = min(64/logo.get_width(),38/logo.get_height())
        ctx.scale(scale,scale)
        ctx.set_source_surface(logo)
        ctx.paint()
        if args.grayscale:
            ctx.set_operator(cairo.OPERATOR_HSL_SATURATION)
            ctx.set_source_rgb(1,1,1)
            ctx.rectangle(0,0,logo.get_width(),logo.get_height())
            ctx.fill()
        ctx.restore()
        x += 72
    label(args.title,x,margin,18,width-margin-x,True)
    label(args.subtitle,x,margin+28*bool(args.title),12,width-margin-x)
    right = "    ".join(filter(None,[datetime.date.today().isoformat() if args.date else "",
                                     f"Page {pages}" if args.page_numbers else ""]))
    reserved = min(usable*.65, len(right)*7)
    label(args.footer,margin,bottom+6,10,usable-reserved-6)
    label(right,width-margin-reserved,bottom+6,10,reserved)
    if args.watermark:
        ctx.save()
        ctx.translate(width/2,height/2)
        ctx.rotate(-.55)
        ctx.set_source_rgba(.36,.36,.36,.22)
        label(args.watermark,0,0,54,usable*.8,True,center=True)
        ctx.restore()
    ctx.show_page()

def wrap(row, header=False):
    font(header or args.bold, point_size)
    cells = []
    for j, size in enumerate(widths, start):
        layout.set_width(int((size - 2 * padding) * Pango.SCALE))
        layout.set_text(row[j] if j < len(row) else "", -1)
        cells.append(layout.copy())
    return cells

def draw(cells, y, offset, count, index):
    x = margin
    h = count * leading + 2 * padding
    header = index == 0 and not args.no_header
    if args.dry_run:
        return y + h
    for j, (size, cell) in enumerate(zip(widths, cells), start):
        ctx.rectangle(x, y, size, h)
        color = head if header else stripe if args.alternate_rows and index % 2 else base
        ctx.set_source_rgb(*color)
        ctx.fill_preserve()
        ctx.set_source_rgb(*border)
        if args.no_borders or not args.border_width:
            ctx.new_path()
        else:
            ctx.stroke()
        ctx.set_source_rgb(*(contrast if header else ink))
        align = args.align
        if align == "auto" and j < len(rows[index]) and re.fullmatch(r"[+-]?[0-9,.]+", rows[index][j].strip()):
            align = "right"
        for k, line in enumerate(cell.get_lines_readonly()[offset:offset + count]):
            spare = size - 2*padding - line.get_pixel_extents()[1].width
            dx = spare if align == "right" else spare/2 if align == "center" else 0
            ctx.move_to(x + padding + dx, y + padding + round(point_size * 1.23) + k * leading)
            PangoCairo.show_layout_line(ctx, line)
        x += size
    return y + h

# Allow long fields to wrap before moving columns to the next sheet.
start = 0
while start < columns:
    widths = []
    remaining = usable
    for j in range(start, columns):
        minimum = point_size + 3 + 2*padding if args.fit_width else min(usable, 6*point_size+padding, preferred[j])
        if minimum > remaining:
            break
        widths.append(minimum)
        remaining -= minimum

    # Give spare space to columns that would otherwise wrap.
    needs = [preferred[start + k] - size for k, size in enumerate(widths)]
    total = sum(needs)
    for k, need in enumerate(needs):
        if remaining >= total:
            widths[k] += need + (remaining - total) / len(widths)
        else:
            widths[k] += remaining * need / total

    if args.verbose:
        info("Columns", f"{start+1}–{start+len(widths)} widths in pt: " + ", ".join(f"{w:.1f}" for w in widths))
    y = top
    body_top = top
    data_rows = 0
    for index, row in enumerate(rows):
        is_header = index == 0 and not args.no_header
        cells = wrap(row, is_header)
        n = max(cell.get_line_count() for cell in cells)
        if not index:
            header, header_lines = cells, n
            repeat = is_header and (n + 1)*leading + 4*padding <= bottom-top
        offset = 0
        while offset < n:
            capacity = int((bottom - y - 2 * padding) // leading)
            full = args.rows_per_page and data_rows >= args.rows_per_page
            if full or capacity < 1 or (offset == 0 and n > capacity and y > body_top and
                                       n * leading + 2 * padding <= bottom - body_top):
                finish_page()
                y = top
                data_rows = 0
                if index and repeat:
                    y = draw(header, y, 0, header_lines, 0)
                capacity = int((bottom - y - 2 * padding) // leading)
            count = min(capacity, n - offset)
            y = draw(cells, y, offset, count, index)
            offset += count
        if not is_header:
            data_rows += 1
        if not index:
            body_top = y if repeat else top
    finish_page()
    start += len(widths)
pdf.finish()
if args.dry_run:
    info("Preview", f"{pages} pages, no PDF written", 33)
elif target == "-":
    sys.stdout.buffer.write(buffer.getbuffer())
else:
    tmp = None
    try:
        with tempfile.NamedTemporaryFile(dir=os.path.dirname(os.path.abspath(target)),delete=False) as out:
            tmp = out.name
            out.write(buffer.getbuffer())
        if args.force:
            os.replace(tmp,target)
            tmp = None
        else:
            os.link(tmp,target)
    except OSError as error:
        parser.error(str(error))
    finally:
        if tmp:
            os.unlink(tmp)
    info("Saved", f"{target} ({pages} pages)", 32)
    if args.open:
        try:
            subprocess.run(["xdg-open",os.path.abspath(target)],check=True)
        except (OSError,subprocess.CalledProcessError) as error:
            parser.error(f"PDF saved but could not open viewer — {error}")
PY
