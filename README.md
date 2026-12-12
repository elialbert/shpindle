<p align="center">
  <img src="docs/icon.png" width="96" alt="Shpindle app icon">
</p>

# Shpindle

Personal iOS book reader ([elialbert/shpindle](https://github.com/elialbert/shpindle)), forked from [lllyys/vreader](https://github.com/lllyys/vreader). Offline-first, no AI, no telemetry.

## Scope

- **Formats:** EPUB (Readium Swift Toolkit 3.9, paged mode), PDF. Kindle files (`.mobi`/`.azw`/`.azw3`) are uploaded to Shpindex, which converts them to EPUB; they need a signed-in Shpindex account.
- **Reading:** Highlights & notes, ink drawing, TOC, full-text search, on-device TTS.
- **Sync:** Pairs with [Shpindex](https://github.com/elialbert/shpindex) (self-hosted) for sign-in, position/highlight/ink sync, and book download.

## Build & Test

Requires macOS, iOS 17+, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen generate                    # regenerate Shpindle.xcodeproj after editing project.yml
scripts/run-tests.sh --build-only    # build for iOS Simulator
scripts/run-tests.sh --plan Fast     # fast unit suite
scripts/run-tests.sh --plan All      # full unit + UI suite
```

## Credits & License

Original app by [lllyys/vreader](https://github.com/lllyys/vreader). Licensed under [MIT](LICENSE); see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for bundled third-party notices and [AGENTS.md](AGENTS.md) for coding-agent instructions.
