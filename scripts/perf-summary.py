#!/usr/bin/env python3
"""Summarize app-side JSONL, using median and nearest-rank p90."""
import collections
import json
import math
import pathlib
import statistics
import sys

DIFFERENCES = {
    "host position": ("hostTask", "position"),
    "parser": ("position", "parser"),
    "publication": ("parser", "publication"),
    "navigator setup": ("navigatorStart", "navigator"),
    "Readium positions": ("positionsStart", "positionsEnd"),
    "WebView allocation": ("webViewAllocationStart", "webViewAllocated"),
    "load call → provisional navigation": ("webLoadCalled", "provisionalNavigation"),
    "load call → document request": ("webLoadCalled", "documentRequest"),
    "main document serving": ("documentRequest", "documentServed"),
    "main document served → spread loaded": ("documentServed", "spreadLoadedMessage"),
    "Readium layout wait": ("layoutWaitStart", "layoutWaitEnd"),
    "Readium scroll wait": ("scrollWaitStart", "scrollWaitEnd"),
    "show spread → reveal": ("showSpread", "reveal"),
    "navigator → location": ("navigator", "location"),
    "location → reveal": ("location", "reveal"),
    "navigator → reveal": ("navigator", "reveal"),
    "Readium navigation": ("readiumStart", "readiumEnd"),
    "Readium → ink": ("readiumEnd", "inkReady"),
    "ink → reveal": ("inkReady", "reveal"),
    "seek lookup": ("lookupStart", "lookupEnd"),
    "line-fit probe": ("lineFitStart", "lineFitMeasured"),
}


def format_stats(values):
    ordered = sorted(values)
    return f"{statistics.median(ordered):.1f} / {ordered[math.ceil(.9 * len(ordered)) - 1]:.1f} (n={len(ordered)})"


def read_samples(files):
    for path in files:
        with path.open() as stream:
            for line in stream:
                sample = json.loads(line)
                yield path.stem, sample


def main():
    files = [path for arg in sys.argv[1:]
             for path in (sorted(pathlib.Path(arg).glob("*.jsonl")) if pathlib.Path(arg).is_dir()
                          else [pathlib.Path(arg)])]
    groups = collections.defaultdict(list)
    incomplete = collections.Counter()
    for name, sample in read_samples(files):
        key = name, sample.get("bookBytes") or 0, sample.get("chapters") or 0, sample["operation"]
        if sample["completed"]:
            groups[key].append(sample)
        else:
            incomplete[key] += 1

    print("| Scenario | Bytes / spine | Operation | Total ms median / p90 | Main CPU ms median / p90 | Phase ms median / p90 | Incomplete |")
    print("|---|---:|---|---:|---:|---|---:|")
    for key in sorted(groups.keys() | incomplete.keys()):
        name, size, chapters, operation = key
        rows = groups[key]
        if not rows:
            print(f"| {name} | {size} / {chapters} | {operation} | — | — | — | {incomplete[key]} |")
            continue
        phases = collections.defaultdict(list)
        for row in rows:
            marks = row["phasesMs"]
            for phase, value in marks.items():
                phases[phase].append(value)
            for phase, (start, end) in DIFFERENCES.items():
                if start in marks and end in marks:
                    phases[phase].append(marks[end] - marks[start])
            if "appInitToLibrary" in marks:
                phases["cold startup plus open"].append(marks["appInitToLibrary"] + row["totalMs"])
            if "appInitToRestore" in marks:
                # Task 0205: a relaunch reopening the book left open, launch to page.
                phases["launch to restored page"].append(marks["appInitToRestore"] + row["totalMs"])
            if "animationStart" in marks:
                phases["animation"].append(row["totalMs"] - marks["animationStart"])
            if "release" in marks:
                # Task 0206: a swipe from the finger lifting to the page settled.
                phases["release → settled"].append(row["totalMs"] - marks["release"])
            if "inputToHandler" in marks:
                # Task 0206: what the reader feels, from the touch to the page settled.
                phases["input → settled"].append(marks["inputToHandler"] + row["totalMs"])
        phase_stats = "<br>".join(f"{phase}: {format_stats(values)}" for phase, values in sorted(phases.items()))
        print(f"| {name} | {size} / {chapters} | {operation} | "
              f"{format_stats([r['totalMs'] for r in rows])} | "
              f"{format_stats([r['mainCPUMs'] for r in rows])} | {phase_stats} | {incomplete[key]} |")


if __name__ == "__main__":
    main()
