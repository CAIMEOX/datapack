"""Compile hyph-utf8's numeric patterns and exceptions into indexed NBT trie rows."""
import json
import sys
from pathlib import Path

ALPHABET = ".abcdefghijklmnopqrstuvwxyzæœ"


def compile_tables(directory):
    children = [{}, {}, {}]  # zero denotes a missing edge
    outputs = [[], [], []]

    def insert(root, word, weights):
        node = root
        for letter in word:
            code = ALPHABET.index(letter)
            if code not in children[node]:
                children[node][code] = len(children)
                children.append({})
                outputs.append([])
            node = children[node][code]
        # Store only nonzero weights, with their boundary index.
        current = dict(divmod(entry, 16) for entry in outputs[node])
        for at, weight in enumerate(weights):
            if weight:
                current[at] = max(weight, current.get(at, 0))
        outputs[node] = [16 * at + weight for at, weight in sorted(current.items())]

    for root, language in enumerate(("en-us", "la"), 1):
        for pattern in (directory / f"hyph-{language}.pat.txt").read_text().split():
            letters, weights = [], [0]
            for c in pattern:
                if c.isdigit():
                    weights[-1] = int(c)
                else:
                    letters.append(c)
                    weights.append(0)
            insert(root, letters, weights)
        exceptions = directory / f"hyph-{language}.hyp.txt"
        if exceptions.is_file():
            for exception in exceptions.read_text().split():
                word = exception.replace("-", "")
                weights = [8] * (len(word) + 3)
                at = 1
                for c in exception:
                    if c == "-":
                        weights[at] = 9
                    else:
                        at += 1
                insert(root, "." + word + ".", weights)
    table = []
    for edges, weights in zip(children, outputs):
        base = min(edges, default=0)
        row = [edges.get(i, 0) for i in range(base, max(edges, default=-1) + 1)]
        table.append({"base": base, "next": row, "weights": weights})
    return table


if __name__ == "__main__":
    source, output = map(Path, sys.argv[1:])
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(compile_tables(source), separators=(",", ":")), encoding="utf-8")
