# SiriVoice Studio

[日本語版 README →](README.md)

Reads arbitrary text aloud, or saves it as WAV, using the voices macOS Siri itself uses.
Phase 1 (technical proof) is complete; only a command-line probe exists so far.

## Requirements

- Apple silicon Mac (verified on macOS 27)
- Xcode with the macOS 27 SDK
- A Siri voice installed through System Settings

## Usage

```bash
./scripts/build.sh
./build/sirivoice-probe voices
./build/sirivoice-probe say -v sakura -o hello.wav -- "こんにちは。"
```

Without `-o` the audio is played. `--rate` changes the speed; the engine ignores pitch and volume.
This relies on a private macOS API and may break with any macOS update.

See the [Phase 1 report](docs/phase1-report.md) (Japanese).
