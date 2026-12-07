# `contracts/conformance/` — Swift identity & backup conformance lane

Asserts that the iOS (Swift) implementations of the canonical identity and
backup contracts (`contracts/identity/*`) match the golden vectors in
`contracts/vectors/`.

## Run

```bash
contracts/conformance/run.sh          # run Swift conformance suites
contracts/conformance/run.sh swift    # same (explicit)
```

Runs `vreaderTests/IdentityConformanceTests` and
`vreaderTests/BackupConformanceTests` via `scripts/run-tests.sh` on an iOS
Simulator.

## Suites

- **Identity** (`vreaderTests/Contracts/IdentityConformanceTests.swift`) —
  verifies `DocumentFingerprint.canonicalKey` / `validated(...)` and
  `Locator.canonicalJSON()` against `contracts/vectors/{fingerprint,locator}.json`.
- **Backup** (`vreaderTests/Contracts/BackupConformanceTests.swift`) —
  verifies backup DTO round-trips against `contracts/vectors/backup-sections.json`.

Both suites read `contracts/vectors/` directly via `#filePath` (single source
of truth, no bundled copy).
