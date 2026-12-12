#!/bin/bash
# Rebuild the Readium Navigator JS bundles from Readium/Sources/Navigator/EPUB/Scripts/src
# into Readium/Sources/Navigator/EPUB/Assets/Static/scripts (committed; a normal app build
# needs no node). Needs node + corepack (pnpm 8.15.1 is pinned by package.json and fetched by
# corepack, so network access to the npm registry is needed the first time).
#   scripts/readium-js-build.sh          # install (frozen lockfile), lint, bundle
set -euo pipefail
cd "$(dirname "$0")/../Readium/Sources/Navigator/EPUB/Scripts"
command -v corepack >/dev/null || { echo "corepack required (brew install node)"; exit 1; }
export COREPACK_ENABLE_DOWNLOAD_PROMPT=0
corepack pnpm install --frozen-lockfile
corepack pnpm run lint
corepack pnpm run bundle
echo "Bundles written to Readium/Sources/Navigator/EPUB/Assets/Static/scripts"
git status --short -- ../Assets/Static/scripts || true
