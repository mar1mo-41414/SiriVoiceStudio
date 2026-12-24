# SiriVoice Studio

[日本語版 README →](README.md)

Reads arbitrary text aloud, or saves it as audio, using the voices macOS Siri itself uses.
The default voice is `sakura` (Japanese Siri "Voice 2"). It consists of an engine (CLI and local HTTP API) and a separate GUI app that drives the engine through that API.

## Requirements

- Apple silicon Mac (verified on macOS 27)
- Xcode with the macOS 27 SDK
- A Siri voice installed through System Settings

## App

```bash
Studio/scripts/build_app.sh
```

This creates `Studio/build/SiriVoice Studio.app` with the engine bundled. Edit a script sentence by sentence, change speed, pitch, volume, silence and pronunciation per sentence or per selected characters, set the gap between lines, insert lines that just wait for a given number of seconds, preview, and export WAV files. You can also create a script from a plain text file with one sentence per line (File menu, ⇧⌘O).

## Engine

The executable is `Engine/.build/release/sirivoice`, written as `sirivoice` below.

```bash
swift build -c release --package-path Engine
sirivoice synth -o hello.wav "こんにちは。"
sirivoice serve
curl -s http://127.0.0.1:47820/v1/synthesize -H 'Content-Type: application/json' -d '{"text":"こんにちは。"}' -o hello.wav
```

The engine is not a resident service: it exits after 300 idle seconds or on `POST /v1/shutdown`.
It relies on a private macOS API and may break with any macOS update.

See the [user manual](docs/manual.md) and the [engine API guide](docs/api.md) (both in Japanese).
