# SiriVoice Studio

[日本語版 README →](README.md)

Reads arbitrary text aloud, or saves it as audio, using the voices macOS Siri itself uses.
The default voice is `sakura` (Japanese Siri "Voice 2"). The engine (CLI and local HTTP API) is ready; the GUI app has not been started.

## Requirements

- Apple silicon Mac (verified on macOS 27)
- Xcode with the macOS 27 SDK
- A Siri voice installed through System Settings

## Usage

The executable is `Engine/.build/release/sirivoice`, written as `sirivoice` below.

```bash
swift build -c release --package-path Engine
sirivoice synth -o hello.wav "こんにちは。"
sirivoice serve
curl -s http://127.0.0.1:47820/v1/synthesize -H 'Content-Type: application/json' -d '{"text":"こんにちは。"}' -o hello.wav
```

The engine is not a resident service: it exits after 300 idle seconds or on `POST /v1/shutdown`.
It relies on a private macOS API and may break with any macOS update.

See the [engine specification](docs/engine.md) (Japanese).
