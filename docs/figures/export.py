#!/usr/bin/env python3
"""Export block-diagram.drawio as an editable .drawio.svg (adapted from bluerf docs/asic/figures/export.py).

draw.io 29 (CLI) writes a PNG fallback image for every HTML label and a transparent background. This keeps
the draw.io export and replaces each fallback image by a plain <text> fallback (as the repository's other
.drawio.svg files have), gives the image a white background and compresses the embedded diagram, which draw.io
reads back unchanged (open the .drawio.svg in draw.io to edit).

    DRAWIO=/path/to/drawio python3 export.py

The draw.io desktop CLI: nixpkgs `drawio-headless` (unfree, so built locally):
    NIXPKGS_ALLOW_UNFREE=1 nix build --impure --inputs-from ./nix nixpkgs#drawio-headless
"""
import base64, html, os, re, subprocess, sys, urllib.parse, zlib

HERE = os.path.dirname(os.path.abspath(__file__))
SOURCE = "block-diagram.drawio"
PAGES = {1: "block-diagram.drawio.svg"}

IMAGE = re.compile(r'(<foreignObject\b.*?</foreignObject>)<image x="([\d.-]+)" y="([\d.-]+)" width="([\d.]+)" '
                   r'height="([\d.]+)" xlink:href="data:image/png;base64,[^"]*"/>', re.S)


def text_fallback(m):
    fo, x, y, w, h = m.group(1), *map(float, m.groups()[1:])
    sizes = re.findall(r"font-size: (\d+(?:\.\d+)?)px", fo)
    size = float(sizes[-1]) if sizes else 11.0
    words = re.sub(r"<br\s*/?>", " ", fo)
    words = html.unescape(re.sub(r"<[^>]+>", "", words))
    words = " ".join(words.split())
    t = (f'<text x="{x + w / 2:g}" y="{y + h / 2 + size / 3:g}" fill="#000000" font-family="Helvetica" '
         f'font-size="{size:g}px" text-anchor="middle">{html.escape(words, quote=False)}</text>')
    return fo + t


def compress(diagram_inner):
    raw = urllib.parse.quote(diagram_inner, safe="~()*!.'-_")
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    return base64.b64encode(c.compress(raw.encode()) + c.flush()).decode()


def postprocess(svg):
    svg = re.sub(r'<svg ([^>]*?)style="[^"]*"', r'<svg \1style="background: #FFFFFF; background-color: #FFFFFF; '
                 r'color-scheme: light;"', svg, count=1)
    svg = IMAGE.sub(text_fallback, svg)
    m = re.search(r'content="([^"]*)"', svg)
    mxfile = html.unescape(m.group(1))
    mxfile = re.sub(r"(<diagram\b[^>]*>)\s*(<mxGraphModel\b.*?</mxGraphModel>)\s*(</diagram>)",
                    lambda d: d.group(1) + compress(d.group(2)) + d.group(3), mxfile, flags=re.S)
    return svg[:m.start(1)] + html.escape(mxfile, quote=True) + svg[m.end(1):]


def main():
    drawio = os.environ.get("DRAWIO", "drawio")
    for page, out in PAGES.items():
        path = os.path.join(HERE, out)
        subprocess.run([drawio, "-x", "-f", "svg", "--embed-diagram", "--svg-theme", "light", "-p", str(page),
                        "-o", path, os.path.join(HERE, SOURCE)], check=True)
        with open(path) as f:
            svg = postprocess(f.read())
        assert "data:image/png" not in svg and "&lt;mxGraphModel" not in svg, out
        with open(path, "w") as f:
            f.write(svg)
        print(out, len(svg), "bytes")


if __name__ == "__main__":
    sys.exit(main())
