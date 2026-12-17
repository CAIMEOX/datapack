"""Render a GameTest native.json trace with NumPy, SciPy, Matplotlib and Pillow."""
import argparse
import json
import os
from pathlib import Path

import numpy as np
from PIL import Image
from scipy.ndimage import binary_propagation

root = Path(__file__).resolve().parents[1]
os.environ.setdefault("MPLCONFIGDIR", str(root / ".lake/matplotlib"))
from matplotlib.backends.backend_agg import FigureCanvasAgg
from matplotlib.colors import LightSource, to_rgb
from matplotlib.figure import Figure

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("trace", type=Path)
args = parser.parse_args()
trace = json.loads(args.trace.read_text())
bg, text = "#0f1e26", "#e5f3f3"
live, loose, source, light, rock = "#52dfb2", "#8f93a3", "#ff8369", "#ffda71", "#607e94"


def sample(kind, t):
    shape = (8, 9, 8) if kind == "cube" else (11, 14)
    frame = trace[kind][t]
    def mask(field):
        out = np.zeros(shape, dtype=bool)
        out.flat[frame[field]] = True
        return out[(slice(None, -1),) * len(shape)]
    roots, lamps, wood, barrier = map(mask, ["roots", "lights", "wood", "rocks"])
    reachable = binary_propagation(roots, mask=wood)
    rgb = np.full(wood.shape, "", dtype="<U7")
    for cells, color in [(wood, loose), (reachable, live), (barrier, rock), (roots, source), (lamps, light)]:
        rgb[cells] = color
    return rgb, int((reachable & lamps).sum())


fig = Figure(figsize=(10.8, 5.1), dpi=100, facecolor=bg)
canvas = FigureCanvasAgg(fig)
frames, delays = [], []
for t in [0, 7, *range(10, 39), 50, 51, *range(52, 77), 81, 86, 91, 95, 98]:
    fig.clear()
    plane, n = sample("plane", t)
    cube, m = sample("cube", t)
    ax = fig.add_axes([0.03, 0.13, 0.46, 0.75])
    ax.set_axis_off()
    rgb = np.full((*plane.shape, 3), to_rgb("#1c343f"))
    for color in [source, light, live, loose, rock]:
        rgb[plane == color] = to_rgb(color)
    pixels = np.repeat(np.repeat(rgb[::-1], 38, axis=0), 38, axis=1)
    pixels[::38] *= 0.55
    pixels[:, ::38] *= 0.55
    ax.imshow(pixels, interpolation="nearest")
    ax = fig.add_axes([0.51, 0.07, 0.48, 0.87], projection="3d", facecolor=bg)
    ax.set_axis_off()
    ax.set_proj_type("ortho")
    ax.set(xlim=(0,7), ylim=(0,7), zlim=(0,8))
    ax.set_box_aspect((7,7,8), zoom=1.02)
    ax.view_init(23, -55)
    z, y, x = np.nonzero(cube != "")
    colors = cube[z,y,x]
    extent = np.where(np.isin(colors, [light,source]), 0.98, 0.89)
    inset = (1-extent)/2
    ax.bar3d(x+inset, z+inset, y+inset, extent, extent, extent, color=colors,
             edgecolor=bg, linewidth=0.45, lightsource=LightSource(azdeg=141,altdeg=47))
    fig.text(.032,.925, f"Plane   {n} / 6 connected", color=text, size=15)
    fig.text(.55,.925, f"Volume   {m} / 6 connected", color=text, size=15)
    fig.text(.97,.925, f"Step {t:02d}", color=light if t==51 else text, size=13, ha="right")
    fig.text(.032,.045,"Oria NCA    /    Java 26.3    /    64 in-game Adam updates", color="#b3c9d2", size=11)
    fig.text(.97,.045, "Growth" if t<=50 else "Barrier inserted" if t==51 else "Recovery",
             color=live if t!=51 else source, ha="right", size=12)
    canvas.draw()
    frames.append(Image.fromarray(np.array(canvas.buffer_rgba())).convert("RGB").quantize(192, dither=Image.Dither.NONE))
    delays.append({0:450, 50:1300, 51:1200, 98:1900}.get(t,110))

(root / "docs").mkdir(exist_ok=True)
frames[0].save(root / "docs/growth.gif", save_all=True, append_images=frames[1:],
               loop=0, duration=delays, optimize=True)
