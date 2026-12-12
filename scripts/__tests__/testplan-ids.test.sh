#!/usr/bin/env bash
# Task 0117 — every target a test plan names (containerPath + identifier + name)
# must be a native target of Shpindle.xcodeproj with that exact id. xcodegen
# assigns new ids when a target is renamed; stale ids in a plan go unnoticed
# because xcodebuild falls back to the name.
#
# Run: bash scripts/__tests__/testplan-ids.test.sh

set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
python3 -I - "$ROOT" <<'EOF'
import glob, json, os, re, sys
root = sys.argv[1]
pbx = open(os.path.join(root, "Shpindle.xcodeproj/project.pbxproj")).read()
targets = dict((name, ident) for ident, name in re.findall(
    r"\n\t\t([0-9A-F]{24}) /\* ([^*]+) \*/ = \{\n\t\t\tisa = PBXNativeTarget;", pbx))
fails = 0
def walk(node, plan):
    global fails
    if isinstance(node, dict):
        if {"containerPath", "identifier", "name"} <= node.keys():
            want = targets.get(node["name"])
            good = (node["containerPath"] == "container:Shpindle.xcodeproj"
                    and want == node["identifier"])
            print(("ok  " if good else "FAIL") + f" — {os.path.basename(plan)}: {node['name']} {node['identifier']}"
                  + ("" if good else f" (project: {want}, {node['containerPath']})"))
            fails += not good
        for v in node.values(): walk(v, plan)
    elif isinstance(node, list):
        for v in node: walk(v, plan)
plans = sorted(glob.glob(os.path.join(root, "TestPlans/*.xctestplan")))
if not plans or not targets:
    sys.exit("FATAL: no plans or no native targets found")
for p in plans:
    walk(json.load(open(p)), p)
print("PASS" if fails == 0 else f"{fails} FAILED")
sys.exit(1 if fails else 0)
EOF
