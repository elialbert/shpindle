# `contracts/conformance/` — Swift identity conformance lane

Asserts that the iOS (Swift) implementations of the canonical identity
contracts (`contracts/identity/*`) match the golden vectors in
`contracts/vectors/`.

## Run

```bash
contracts/conformance/run.sh          # run Swift conformance suites
contracts/conformance/run.sh swift    # same (explicit)
```

Runs `ShpindleTests/IdentityConformanceTests` via `scripts/run-tests.sh` on an iOS
Simulator.

## Suites

- **Identity** (`ShpindleTests/Contracts/IdentityConformanceTests.swift`) —
  verifies `DocumentFingerprint.canonicalKey` / `validated(...)` and
  `Locator.canonicalJSON()` against `contracts/vectors/{fingerprint,locator}.json`.
The suite reads `contracts/vectors/` directly via `#filePath` (single source
of truth, no bundled copy).
