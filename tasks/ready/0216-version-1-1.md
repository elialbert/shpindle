---
id: "0216"
title: vreader 1.1 version bump + run-tests.sh mini sharing
owner: claude (coordinator subagent)
depends-on: ""
branch: task/0216-version-1-1
difficulty: trivial
---
# 0216: version 1.1

## Do
1. MARKETING_VERSION 1.0.0 -> 1.1.0 everywhere (project.yml, pbxproj); bump CURRENT_PROJECT_VERSION by one.
2. scripts/run-tests.sh: WORKERS default 3 -> 2; pass `-jobs "${BUILDQ_GRANTED_CORES:-4}"` to xcodebuild.

## Done when
- [ ] Unit tests green via guirun buildq; version reads 1.1.0 in the built app.
