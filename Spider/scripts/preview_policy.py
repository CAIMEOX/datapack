"""Visualize the solved display transforms from a --neural GameTest trace."""

import argparse
import json
import os
from pathlib import Path

import numpy as np
from PIL import Image

os.environ.setdefault(
    "MPLCONFIGDIR", str(Path(__file__).resolve().parents[1] / ".lake/matplotlib")
)
from matplotlib.backends.backend_agg import FigureCanvasAgg
from matplotlib.colors import LightSource
from matplotlib.figure import Figure
from matplotlib.patches import Rectangle
from mpl_toolkits.mplot3d.art3d import Poly3DCollection

root = Path(__file__).resolve().parents[1]
BG = "#101f29"
PALE = "#e5f1f4"
MINT = "#54e2b3"
GOLD = "#f7cb74"
RED = "#ff886c"
CUBE = np.array([[x, y, z, 1] for x in (0, 1) for y in (0, 1) for z in (0, 1)])
FACES = [
    [0, 1, 3, 2],
    [4, 6, 7, 5],
    [0, 4, 5, 1],
    [2, 3, 7, 6],
    [0, 2, 6, 4],
    [1, 5, 7, 3],
]


def panel(ax, frame):
    x, y, z = frame["center"]
    ax.set_axis_off()
    ax.set_proj_type("ortho")
    ax.set_box_aspect((6, 6, 3), zoom=1.22)
    ax.set(xlim=(z - 3, z + 3), ylim=(x - 3, x + 3), zlim=(-0.4, 2.6))
    ax.view_init(27, -66)
    grid = np.mgrid[-6:7, -6:7]
    ax.plot_wireframe(
        grid[0] + int(z), grid[1] + int(x), grid[0] * 0, color="#39515b", linewidth=0.5
    )
    # JOML emits column-major 4x4 matrices. A terrain block is one unit cube.
    matrices = np.asarray(frame["segments"]).reshape(-1, 4, 4)
    vertices = (CUBE @ matrices)[:, :, [2, 0, 1]]
    live = frame["stance"]
    colors = [
        (
            RED
            if j // 3 == frame["missing"]
            else MINT
            if j // 3 in live and j % 3 == 2
            else "#b5c5d5"
        )
        for j in range(len(vertices))
    ]
    polygons = vertices[:, FACES].reshape(-1, 4, 3)
    ax.add_collection3d(
        Poly3DCollection(
            polygons,
            facecolors=np.repeat(colors, 6),
            edgecolors="#192c3b",
            linewidths=0.28,
            shade=True,
            lightsource=LightSource(140, 52),
        )
    )


def animate(out, title, views, start, stride=2):
    frames = []
    width = 12 if len(views) == 3 else 9
    fig = Figure(figsize=(width, 4.55), dpi=100, facecolor=BG)
    canvas = FigureCanvasAgg(fig)
    n = len(views[0][1])
    for i in sorted(set(range(0, n, stride)) | {n - 1}):
        fig.clear()
        fig.text(0.021, 0.934, title, color=PALE, size=15, weight="bold")
        fig.text(
            0.978, 0.934, f"Tick {i + 1:03d} / {n}", color=PALE, size=12, ha="right"
        )
        for j, (label, track) in enumerate(views):
            cx = (j + 0.5) / len(views)
            frame = track[i]
            ax = fig.add_axes(
                [cx - 1.85 / width, 0.06, 3.7 / width, 0.81],
                projection="3d",
                facecolor=BG,
            )
            panel(ax, frame)
            fig.text(
                cx,
                0.83,
                label,
                ha="center",
                color=GOLD if j == 0 else MINT,
                size=13,
                weight="bold",
            )
            dz = frame["center"][2] - start
            fig.text(
                cx,
                0.093,
                f"{dz:+.2f} blocks    /    {len(frame['stance'])} planted",
                ha="center",
                color=PALE,
                size=11,
            )
        fig.add_artist(
            Rectangle((0, 0), 1, 0.145, transform=fig.transFigure, color=BG, zorder=1)
        )
        fig.text(
            0.5,
            0.022,
            "Minecraft Java 26.3    ·    Server poses    ·    Green tips carry load    ·    Coral marks the disabled leg",
            color="#a5c0cb",
            size=10,
            ha="center",
        )
        canvas.draw()
        frames.append(
            Image.fromarray(np.asarray(canvas.buffer_rgba()))
            .convert("RGB")
            .quantize(160, dither=Image.Dither.NONE)
        )
    frames[0].save(
        out,
        save_all=True,
        append_images=frames[1:],
        duration=[stride * 50] * (len(frames) - 1) + [1500],
        loop=0,
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", type=Path)
    args = parser.parse_args()
    traces = json.loads(args.trace.read_text())
    animate(
        root / "docs/learning.gif",
        "Spider   /   Flat ground",
        [
            ("Untrained", traces["random"]),
            ("Transferred", traces["first"] + traces["flat"]),
            ("Trained in Minecraft", traces["trained"]),
        ],
        traces["first"][0]["center"][2],
    )
    animate(
        root / "docs/adaptation.gif",
        "Spider   /   Left front leg disabled",
        [
            ("Frozen policy", traces["damaged"]),
            ("Adapted in Minecraft", traces["adapted"]),
        ],
        traces["before"][-1]["center"][2],
    )
