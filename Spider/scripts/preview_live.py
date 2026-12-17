"""Render the two numeric traces from a Spider --neural GameTest run."""

import argparse
import json
from pathlib import Path

import numpy as np
from PIL import Image

from preview_policy import BG, CUBE, FACES, GOLD, MINT, PALE, RED, root
from matplotlib.backends.backend_agg import FigureCanvasAgg
from matplotlib.collections import PolyCollection
from matplotlib.colors import to_rgb
from matplotlib.figure import Figure
from matplotlib.patches import Circle

BLUE = "#66d6ff"
PINK = "#ee96ee"
GRID = "#2b4350"
MUTED = "#98b4c0"
MATERIALS = {
    "polished_deepslate": "#465762", "deepslate_tiles": "#374550",
    "gray_concrete": "#27343f", "sea_lantern": "#dcfff6",
    "light_blue_concrete": BLUE, "magenta_concrete": PINK,
    "white_concrete": "#f5f9fa", "netherite_block": "#262531",
    "light_gray_concrete": "#cbd7e2", "lime_concrete": MINT,
    "yellow_concrete": GOLD, "red_concrete": RED,
}


def blocks(parts):
    return ([p["transform"] for p in parts],
            [MATERIALS[p["block"].removeprefix("minecraft:")] for p in parts])


def camera(vertices):
    # Look down along +Z from the north end. Keep a perspective cue even
    # for coplanar tiles so travel reads as distance along the ground.
    x, y, z = (vertices - [0.5, 0.25, 0.5]).transpose(2, 0, 1)
    pitch = np.radians(35)
    c, s = np.cos(pitch), np.sin(pitch)
    depth = c*z - s*y
    scale = 14 / (14 + depth)
    return np.stack([-x*scale, (c*y + s*z)*scale, depth], axis=-1)


def mesh(ax, matrices, colors, *, course=False, shadow=False):
    # Apply the server's column-major transforms before projecting the cube faces.
    vertices = (CUBE @ np.asarray(matrices).reshape(-1, 4, 4))[:, :, :3]
    if course:
        if shadow:
            floor = vertices - (vertices[:, :, 1:2] - .25) * [.27, 1, -.34]
            silhouettes = camera(floor)[:, FACES, :2].reshape(-1, 4, 2)
            ax.add_collection(PolyCollection(silhouettes, facecolors="#030c1728", edgecolors="none", zorder=4))
        vertices = camera(vertices)
    else:
        x, y, z = vertices.transpose(2, 0, 1)
        vertices = np.stack([-x, z + y * 0.48, z * 0.48 - y], axis=-1)
    faces = vertices[:, FACES].reshape(-1, 4, 3)
    normal = np.cross(faces[:, 1] - faces[:, 0], faces[:, 3] - faces[:, 0])
    normal /= np.linalg.norm(normal, axis=1, keepdims=True)
    light = 0.53 + 0.47 * np.abs(normal @ [-0.25, 0.49, -0.83])
    rgb = np.repeat([to_rgb(c) for c in colors], 6, axis=0) * light[:, None]
    order = np.argsort(-faces[:, :, 2].mean(axis=1))
    ax.add_collection(PolyCollection(faces[order, :, :2], facecolors=rgb[order],
                                    edgecolors=BG, linewidths=0.48, zorder=1 if course and not shadow else 6))


def slate(ax, tops, colors):
    # The trace contains block IDs, not client textures. Give each stone an
    # original, repeatable pixel pattern on its actual projected top face.
    rng = np.random.default_rng(73)
    u, v = np.mgrid[0:1:17j, 0:1:17j][..., None]
    for corners, color in zip(tops, colors):
        shade = rng.choice([.93, .98, 1.02, 1.07], (16, 16))
        if color == MATERIALS["deepslate_tiles"]:
            shade[::8] *= .78
            shade[:, ::8] *= .78
            shade[1::8] *= 1.09
        else:
            shade[0] *= 1.15
            shade[:, 0] *= 1.1
            shade[-1] *= .84
            shade[:, -1] *= .84
        grid = corners[0] + u*(corners[1]-corners[0]) + v*(corners[3]-corners[0])
        x, y, _ = camera(grid).transpose(2, 0, 1)
        ax.pcolormesh(x, y, shade[:, :, None]*to_rgb(color), shading="flat", snap=False, zorder=2)


def deck(ax, parts):
    # The dark foundation is a single volume. The exposed top faces above
    # it come directly from the individual tile, stripe and lamp displays.
    base = [p for p in parts if p["block"] == "minecraft:gray_concrete"]
    mesh(ax, *blocks(base), course=True)

    def tops(pieces):
        mats, colors = blocks(pieces)
        return (CUBE[FACES[3]] @ np.asarray(mats).reshape(-1, 4, 4))[:, :, :3], colors

    slate(ax, *tops([p for p in parts if "deepslate" in p["block"]]))
    trim, colors = tops([p for p in parts if "deepslate" not in p["block"]
                         and p["block"] != "minecraft:gray_concrete"])
    ax.add_collection(PolyCollection(camera(trim)[:, :, :2], facecolors=colors,
                                    edgecolors="face", linewidths=.5, zorder=3))


def movie(name, frames, size, render, durations):
    fig = Figure(figsize=size, dpi=100, facecolor=BG)
    canvas = FigureCanvasAgg(fig)
    images = []
    for i, frame in enumerate(frames):
        fig.clear()
        render(fig, frame, i)
        canvas.draw()
        images.append(Image.fromarray(np.asarray(canvas.buffer_rgba())).convert("RGB")
                      .quantize(160, dither=Image.Dither.NONE))
    images[0].save(root / "docs" / name, save_all=True, append_images=images[1:],
                   duration=durations, loop=0)


def track(fig, frame, i, floor):
    ax = fig.add_axes([0, 0.14, 1, 0.64], aspect="equal", xlim=(-4.22, 4.22), ylim=(-2.6, 1.78))
    ax.set_axis_off()
    deck(ax, floor)
    fig.text(0.04, 0.93, "Spider   /   Live training", color=PALE, size=16, weight="bold")
    fig.text(0.96, 0.93, frame["round"], color=MINT, size=12, ha="right")
    for name, center, color in (("best", 0.30, BLUE), ("trial", 0.70, PINK)):
        lane = frame[name]
        fig.text(center, 0.79, lane["stats"], color=color, ha="center", size=13, linespacing=1.5)
        mesh(ax, *blocks(lane["parts"]), course=True, shadow=True)
    fig.text(0.5, 0.108, frame["curve"], color=MINT, size=12, ha="center")
    for x, label, hue in ((0.04, "Support", MINT), (0.16, "Swing", GOLD), (0.26, "Disabled", RED)):
        fig.text(x, 0.04, label, color=hue, size=11)
    fig.text(0.96, 0.04, f"Server replay    /    Selected trials    /    Step {2*(i%20+1):02d} of 40",
             color=MUTED, ha="right", size=10)


def follow(fig, frame, i, route):
    pose = frame["spider"]
    player = np.asarray(frame["player"]) * [-1, 1]
    gap = np.linalg.norm(player - route[i])
    ax = fig.add_axes([0, 0.09, 1, 0.81], aspect="equal", xlim=(-8, 12), ylim=(-4, 14))
    ax.set_axis_off()
    for x in range(-8, 13, 2):
        ax.axvline(x, color=GRID, lw=0.7)
    for y in range(-4, 15, 2):
        ax.axhline(y, color=GRID, lw=0.7)
    ax.plot(*route[:i+1].T, color=BLUE, lw=2.2, alpha=0.78)
    ax.add_patch(Circle(player, 2.3, lw=1.15, fill=False, ec=GOLD, ls="--", alpha=0.7))
    ax.add_patch(Circle(player, 0.26, fc=GOLD, ec=BG, lw=1.3, zorder=7))
    colors = [MINT if j % 3 == 2 and j // 3 in pose["stance"] else PALE
              for j in range(len(pose["segments"]))]
    mesh(ax, pose["segments"], colors)
    # The first and last hip pivots lie on the bare walker's longitudinal axis.
    hips = np.array([0.5, 0.5, 0, 1]) @ np.asarray(pose["segments"])[::3].reshape(-1, 4, 4)
    heading = (hips[0] - hips[-1])[[0, 2]] * [-1, 1]
    heading /= np.linalg.norm(heading)
    origin = route[i] + [0, 0.48 * pose["center"][1]]
    ax.arrow(*origin, *heading, color=BLUE, ec=BG, width=0.11, head_width=0.45,
             length_includes_head=True, zorder=8)
    fig.text(0.04, 0.93, "Spider   /   Player follow", color=PALE, size=16, weight="bold")
    fig.text(0.96, 0.93, f"Gap   {gap:.2f} blocks", color=MINT, size=13, ha="right")
    fig.text(0.04, 0.036, "Player", color=GOLD, size=11)
    fig.text(0.16, 0.036, "Path and heading", color=BLUE, size=11)
    fig.text(0.96, 0.036, f"In-game model    /    Server replay    /    Tick {2*i+1:03d}",
             color=MUTED, ha="right", size=10)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run", type=Path, help="GameTest output directory")
    run = parser.parse_args().run
    course = json.loads((run / "preview.json").read_text())
    trials = course["frames"]
    movie("live.gif", trials, (9.4, 7.3), lambda fig, frame, i: track(fig, frame, i, course["track"]),
          [800 if i%20 == 19 else 65 for i in range(len(trials))])
    walk = json.loads((run / "pursuit.json").read_text())
    route = np.array([frame["spider"]["center"][::2] for frame in walk]) * [-1, 1]
    movie("follow.gif", walk, (6.8, 6.4), lambda fig, frame, i: follow(fig, frame, i, route),
          [50] * (len(walk) - 1) + [900])
