#!/usr/bin/env python3
# Ether Wallpapers app icon, in the Etherlynx style (Lynx Reminders, Lynx Battery, DualPad):
# white glass shapes on Ink with one green accent. A screen frame with rolling hills inside
# (a wallpaper) and a green play button (it moves).
# Writes the Icon Composer document EtherWallpapers.icon. Run build-icon.sh, not this file directly.
import json
import pathlib
import shutil
from shapely.geometry import Point, Polygon, box
from shapely.ops import unary_union

HERE = pathlib.Path(__file__).resolve().parent
ICON = HERE / "EtherWallpapers.icon"
WHITE, GREEN = "#FFFFFF", "#30D158"
MITRE = dict(join_style="mitre", mitre_limit=10)


def rounded(g, r):
    return g.buffer(-r, **MITRE).buffer(r, resolution=16)


def parts(g):
    return [g] if g.geom_type == "Polygon" else list(g.geoms)


# Geometry on a 1000×1000 canvas.
C = 500
FW, FH, FR, STROKE = 720, 500, 104, 46          # screen frame: size, corner radius, stroke
GAP = 34                                          # frame to the picture inside

fx0, fy0, fx1, fy1 = C - FW / 2, C - FH / 2, C + FW / 2, C + FH / 2
outer = rounded(box(fx0, fy0, fx1, fy1), FR)
inner = rounded(box(fx0 + STROKE, fy0 + STROKE, fx1 - STROKE, fy1 - STROKE), FR - STROKE)
frame = outer.difference(inner)

# The picture: two overlapping hills, clipped to the inside of the frame with a gap.
picture = rounded(box(fx0 + STROKE + GAP, fy0 + STROKE + GAP, fx1 - STROKE - GAP, fy1 - STROKE - GAP),
                  FR - STROKE - GAP + 4)
hills = unary_union([
    Point(360, 790).buffer(250, resolution=128),
    Point(700, 850).buffer(270, resolution=128),
]).intersection(picture)

# Green play button in the sky, a rounded triangle pointing right.
PX, PY, PH = 606, 432, 170                        # centre of its box, height
tri = Polygon([(PX - PH * 0.40, PY - PH / 2), (PX + PH * 0.47, PY), (PX - PH * 0.40, PY + PH / 2)])
play = rounded(tri, 18)
# Keep a gap between the play button and the hills.
hills = hills.difference(play.buffer(GAP * 0.8, resolution=32))

LAYERS = [("play", [play], GREEN), ("hills", [hills], WHITE), ("frame", [frame], WHITE)]  # top to bottom


def path_d(shapes, dx=0.0, dy=0.0):
    def ring(r):
        return "M" + " ".join(f"{x + dx:.1f},{y + dy:.1f}" for x, y in list(r.coords)[:-1]) + "Z"
    out = ""
    for shape in shapes:
        for p in parts(shape.simplify(0.2)):
            out += ring(p.exterior) + "".join(ring(h) for h in p.interiors)
    return out


# Icon Composer document, one glass group per layer on an Ink fill, like the other Etherlynx apps.
shutil.rmtree(ICON, ignore_errors=True)
(ICON / "Assets").mkdir(parents=True)
groups = []
for name, shapes, fill in LAYERS:
    (ICON / "Assets" / f"{name}.svg").write_text(
        '<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">'
        f'<path fill="{fill}" fill-rule="evenodd" d="{path_d(shapes, 12, 12)}"/></svg>\n')
    groups.append({
        "layers": [{"image-name": f"{name}.svg", "name": name, "glass": True}],
        "shadow": {"kind": "neutral", "opacity": 0.5},
        "translucency": {"enabled": True, "value": 0.4},
    })
(ICON / "icon.json").write_text(json.dumps({
    "fill": {"solid": "srgb:0.05490,0.05490,0.06275,1.00000"},   # Ink #0E0E10
    "groups": groups,
    "supported-platforms": {"squares": ["macOS"]},
}, indent=2) + "\n")
print("wrote", ICON.name)
