#!/usr/bin/env python3
"""Write Info-Debug.plist = Info.plist + the shpindle-debug:// URL types.

Runs as XcodeGen's postGenCommand, so Debug builds need no script phase.
Release builds use Info.plist, which never declares the scheme.
"""
import pathlib
import plistlib
import sys

support = pathlib.Path(__file__).resolve().parent.parent / "Shpindle" / "SupportingFiles"
base = plistlib.loads((support / "Info.plist").read_bytes())
bridge = plistlib.loads((support / "DebugBridge.plist").read_bytes())

if set(bridge) != {"CFBundleURLTypes"}:
    sys.exit(f"error: DebugBridge.plist must hold only CFBundleURLTypes, got {sorted(bridge)}")

base["CFBundleURLTypes"] = base.get("CFBundleURLTypes", []) + bridge["CFBundleURLTypes"]
(support / "Info-Debug.plist").write_bytes(plistlib.dumps(base))
