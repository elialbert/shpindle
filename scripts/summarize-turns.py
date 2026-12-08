#!/usr/bin/env python3
"""Task 0057: median and p90 of the page-turn lines written by PageTurnTrace.

usage: scripts/summarize-turns.py turns.jsonl [more.jsonl ...]
The first line of each file (the opening turn) is dropped as warm-up.
"""
import json
import math
import sys

KEYS = ["touch", "snapshot", "navigated", "probed", "revealed", "settled", "mainCPU"]


def percentile(values, p):
    ordered = sorted(values)
    return ordered[max(0, math.ceil(p * len(ordered)) - 1)]


def main(paths):
    turns = []
    for path in paths:
        with open(path) as handle:
            turns += [json.loads(line) for line in handle if line.strip()][1:]
    print(f"{len(turns)} turns (ms)")
    print(f"{'':10}{'median':>8}{'p90':>8}{'n':>6}")
    for key in KEYS:
        values = [turn[key] for turn in turns if key in turn]
        if values:
            print(f"{key:10}{percentile(values, 0.5):8.1f}{percentile(values, 0.9):8.1f}{len(values):6}")


if __name__ == "__main__":
    main(sys.argv[1:])
