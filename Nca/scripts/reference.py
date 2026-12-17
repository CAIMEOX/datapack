"""Regenerate the seed and golden fixtures using the original Python experiment.

Only needed when changing the training problem, layouts or bundled checkpoint.
The ZIP and its GameTests use the committed data directly.
"""
import argparse
from itertools import permutations
import json
from pathlib import Path
import sys
from dataclasses import replace

import numpy as np
import torch

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("experiment", type=Path, help="Directory with experiment.py and results/rule.json")
args = parser.parse_args()
sys.path.insert(0, str(args.experiment.resolve()))
from experiment import Growth, planted

torch.set_num_threads(1)
torch.manual_seed(24)
model = Growth()
pretrained = json.loads((args.experiment / "results/rule.json").read_text())["weights"]


def flat(params):
    values = [params["mix"]]
    for row, bias, out in zip(params["mlp.0.weight"], params["mlp.0.bias"], params["mlp.2.weight"][0]):
        values.extend([*row, bias, out])
    return values


def weights():
    return flat({k: p.tolist() for k, p in model.state_dict().items()})


def first_step():
    # The first four draws from /random reset nca:lesson 24 false false.
    w = planted((5, 5), [(4, 2)], [(0, 0), (0, 4), (1, 1)])
    opt = torch.optim.Adam(model.parameters(), lr=0.06)
    state, cost = w.start(), 0
    for _ in range(14):
        state = model(state, w)
        f = state.flow
        cost += ((0.055*f + 0.025*(1-torch.exp(-4*f))) * (1-w.roots) - f*w.roots).sum()
    loss = cost / 42
    loss.backward()
    gradient = flat({k: (42 * p.grad).tolist() for k, p in model.named_parameters()})
    torch.nn.utils.clip_grad_norm_(model.parameters(), 1.)
    opt.step()
    return dict(loss=loss.item(), raw=gradient, weights=weights())


@torch.no_grad()
def frames(cube, axes):
    # Spatial order is Z, Y, X with the bottom layer at Y=0.
    if cube:
        w = planted((7, 8, 7), [(3, 0, 3)],
                    [(1, 6, 0), (5, 7, 1), (0, 5, 3), (3, 7, 4), (5, 6, 6), (6, 4, 5)])
        barrier = np.s_[:, :, 1:6, 1, 1:6]
    else:
        w = planted((10, 13), [(0, 6)], [(7, 0), (5, 3), (9, 4), (7, 7), (9, 10), (6, 12)])
        barrier = np.s_[:, :, 2, 1:12]
    # The rule is equivariant under permutations of spatial axes. Reorder
    # whole volumes so reduction-order sensitivity is visible in the fixture.
    order = (0, 1, *axes)
    inverse = np.argsort(order).tolist()
    keep = w.free.clone()
    keep[barrier] = 0
    keep = keep.permute(order).contiguous()
    w = type(w)(*(a.permute(order).contiguous() for a in (w.roots, w.lights, w.free)))
    state = w.start()
    result = []
    for step in range(1, 99):
        if step == 51:
            w = replace(w, free=keep)
            state = state.clear(keep)
        state = model(state, w)
        if step in [1, 12, 20, 30, 50, 51, 63, 75, 98]:
            wood = state.wood.permute(inverse)[0, 0].numpy()
            padded = np.pad(wood, [(0, 1)] * wood.ndim)
            result.append(dict(step=step, flux=(w.roots*state.flow).sum().item(),
                               wood=np.flatnonzero(padded).tolist()))
    return result


assets = dict(initial=weights(), pretrained=flat(pretrained))
(root / "assets/weights.json").write_text(json.dumps(assets, indent=2) + "\n")
first = first_step()
model.load_state_dict({k: torch.tensor(v) for k, v in pretrained.items()})
oracle = dict(first=first, plane=frames(False, (2, 3)),
              cube=[frames(True, axes) for axes in permutations((2, 3, 4))])
(root / "integration/reference.json").write_text(json.dumps(oracle) + "\n")
