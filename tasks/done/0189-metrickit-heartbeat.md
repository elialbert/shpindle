---
id: 0189
title: MetricKit crash/hang/launch reports + build-on-launch heartbeat via diagnostics upload
owner: claude (worker vreader-0189)
depends-on: [0188]
branch: task/0189-metrickit-heartbeat
---
## Why
Eli 2026-12-12 asked what we're missing along the lines of "no copy-paste". We
have no crash or hang reporting, and no way to confirm a deploy actually landed
and launched on the phone.

## Scope
- Subscribe to `MXMetricManager`. Send `MXDiagnosticPayload` (crash, hang,
  CPU/disk exceptions) and `MXMetricPayload` (launch time, hang rate, memory)
  through the 0188 uploader as new kinds `crash` / `metrics`, as JSON. The
  server accepts the new kinds; if it only allows perf|log, extend the allowed
  kinds in shpindex in a tiny companion PR.
- On each launch, send a `kind:"log"` line
  `launch build=<CFBundleVersion> version=<short> cold=<bool>`, so the
  coordinator can confirm a deploy landed.
- Respect the server flag. Do nothing on the main thread.
## Gates
Fast unit tests with a fake payload. Sim run against dev showing the rows (MetricKit can be faked with a JSON fixture in sim).
