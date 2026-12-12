#!/usr/bin/env python3
"""Task 0173 spike: summarize ContentAnchorSpikeTests output.

usage: scripts/spike-0173-summary.py stock.jsonl [patched.jsonl ...]
Each line is `SPIKE0173 {json}` (or bare json). Prints Markdown tables.
"""
import json
import statistics
import sys
from collections import defaultdict


def load(paths):
    rows = []
    for path in paths:
        for line in open(path):
            line = line.strip()
            if not line:
                continue
            if line.startswith("SPIKE0173 "):
                line = line[len("SPIKE0173 "):]
            row = json.loads(line)
            # The file names the build: chapter-load rows run before any reopen sets the flag.
            row["build"] = "patched" if ("patched" in path or row.get("readiumPatched")) else "stock"
            rows.append(row)
    return rows


def med(values):
    values = [v for v in values if isinstance(v, (int, float))]
    return f"{statistics.median(values):.1f}" if values else "-"


def p95(values):
    values = sorted(v for v in values if isinstance(v, (int, float)))
    if not values:
        return "-"
    return f"{values[min(len(values) - 1, int(round(0.95 * (len(values) - 1))))]:.1f}"


def rate(values):
    values = [v for v in values if v is not None]
    if not values:
        return "-"
    return f"{sum(1 for v in values if v)}/{len(values)}"


def main():
    rows = load(sys.argv[1:])
    reopen = defaultdict(list)
    for r in rows:
        if r["kind"] == "reopen":
            reopen[(r["book"], r["scenario"], r["build"], r["arm"])].append(r)
    print("### Reopen\n")
    print("| book | scenario | build | arm | anchor on page | after relayout | first shown ms | first correct ms | wrong frames shown | top drift (chars) |")
    print("|---|---|---|---|---|---|---|---|---|---|")
    for key in sorted(reopen):
        rs = reopen[key]
        print("| " + " | ".join([
            *key,
            rate([r.get("anchorVisible") for r in rs]),
            rate([r.get("afterRelayoutAnchorVisible") for r in rs]) if any("afterRelayoutAnchorVisible" in r for r in rs) else "",
            med([r.get("firstShownMs") for r in rs]),
            med([r.get("firstCorrectMs") for r in rs]) + (" (never: %d)" % sum(1 for r in rs if r.get("firstCorrectMs") is None) if any(r.get("firstCorrectMs") is None for r in rs) else ""),
            med([r.get("wrongFramesShown") for r in rs]),
            ",".join(str(r.get("topDrift", "-")) for r in rs),
        ]) + " |")

    print("\n### Chapter load (open at chapter start, ms to first shown frame)\n")
    load_rows = defaultdict(list)
    for r in rows:
        if r["kind"] == "chapterLoad":
            load_rows[(r["book"], r["build"], "with anchor script" if r["anchorScript"] else "no anchor script")].append(r["shownMs"])
    print("| book | build | variant | n | median | min | max |")
    print("|---|---|---|---|---|---|---|")
    for key in sorted(load_rows):
        v = load_rows[key]
        print(f"| {' | '.join(key)} | {len(v)} | {med(v)} | {min(v):.0f} | {max(v):.0f} |")

    print("\n### Page turn and save cost (ms)\n")
    print("| book | build | turn median | turn p95 | capture round trip median | p95 | capture JS median | p95 | index builds | index build ms total | caret hits | binary searches |")
    print("|---|---|---|---|---|---|---|---|---|---|---|---|")
    for r in rows:
        if r["kind"] != "pageTurn":
            continue
        s = r.get("stats", {})
        print(f"| {r['book']} | {r['build']} | {med(r['turnMs'])} | {p95(r['turnMs'])} | "
              f"{statistics.median(r['captureRoundTripMs']):.1f} | {p95(r['captureRoundTripMs'])} | "
              f"{statistics.median(r['captureJSMs']):.2f} | {p95(r['captureJSMs'])} | "
              f"{s.get('builds', '-')} | {s.get('buildMs', 0):.1f} | {s.get('caretHits', '-')} | {s.get('searches', '-')} |")

    print("\n### Fixed layout\n")
    for r in rows:
        if r["kind"] == "fxl":
            print(f"- {r['build']} {r['arm']}: shown {r['shownMs']:.0f} ms at {r['href']}")


if __name__ == "__main__":
    main()
