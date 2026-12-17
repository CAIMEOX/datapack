"""Export a Phase 2 CPG policy and a numerical probe for the server suite.

This optional exporter uses the Python laboratory. The release build consumes
the two checked-in JSON files and only needs Lean and the sibling Oria checkout.
"""

import argparse
import json
from pathlib import Path
import sys

import numpy as np

project = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("lab", type=Path, help="directory with walk.py and results/models")
args = parser.parse_args()


def probe_actions(path, weights):
    sys.path.insert(0, str(path.resolve()))
    from robot import Robot
    from walk import Policy

    # The controller starts at a level, stationary stance with every foot down.
    robot = Robot()
    robot.data.qpos[7::3] = 0
    robot.data.qvel[:] = 0
    robot.data.xmat[1] = np.eye(3).reshape(-1)
    policy = Policy(robot, "cpg", weights, 0.0)
    action = policy.act(robot, np.ones(6), 0.05)
    return dict(
        commands=(0.7084 * action).tolist(),
        clocks=(policy.phase - policy.setpoint).tolist(),
    )


with np.load(args.lab / "results/models/flat_flat_cpg_73.npz") as model:
    initial = model["initial"]
    weights = model["theta"]

if initial.shape != (107,) or weights.shape != (107,):
    raise ValueError("Expected two vectors with 107 weights")
probe = probe_actions(args.lab, weights)
(project / "assets/policy.json").write_text(
    json.dumps(dict(initial=initial.tolist(), flat=weights.tolist()), indent=2) + "\n"
)

(project / "integration/policy.json").write_text(json.dumps(probe, indent=2) + "\n")
