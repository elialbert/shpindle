#!/usr/bin/env bash
# Task 0173 spike: build against a patched local copy of Readium 3.9.0 that
# resolves content anchors inside the navigator (docs/spikes/0173-content-anchor.md).
#
#   scripts/spike-0173-readium.sh use      # make the copy, point project.yml at it, xcodegen
#   scripts/spike-0173-readium.sh restore  # back to the SPM 3.9.0 package
#
# The copy lives in .derived/readium-local (ignored). Measurement only: never
# commit project.yml or the project while it points at the copy.
set -euo pipefail
cd "$(dirname "$0")/.."

copy=.derived/readium-local/swift-toolkit
checkout=.derived/SourcePackages/checkouts/swift-toolkit

case "${1:-}" in
use)
    if [[ ! -d "$copy" ]]; then
        [[ -d "$checkout" ]] || { echo "build once first so SPM checks out Readium" >&2; exit 1; }
        mkdir -p "$(dirname "$copy")"
        rsync -a --exclude .git "$checkout/" "$copy/"
        chmod -R u+w "$copy"
        git -C "$copy" init -q
        git -C "$copy" add -A
        git -C "$copy" -c user.name=spike -c user.email=spike@localhost commit -qm "Readium 3.9.0"
        git -C "$copy" apply "$PWD/docs/spikes/0173-readium-anchor.patch"
    fi
    cp Shpindle/Views/Reader/ContentAnchor/content-anchor.js \
        "$copy/Sources/Navigator/EPUB/Assets/Static/scripts/readium-anchor.js"
    python3 - <<'PY'
import re
p = "project.yml"
s = open(p).read()
s2 = re.sub(r"  Readium:\n    url: https://github.com/readium/swift-toolkit\n    exactVersion: \"3.9.0\"\n",
            "  Readium:\n    path: .derived/readium-local/swift-toolkit\n", s)
assert s2 != s, "project.yml Readium package entry not found"
open(p, "w").write(s2)
PY
    /opt/homebrew/bin/xcodegen generate
    ;;
restore)
    git checkout -- project.yml Shpindle.xcodeproj
    ;;
*)
    echo "usage: $0 use|restore" >&2; exit 64 ;;
esac
