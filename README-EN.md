# SiriVoice Studio

[日本語版 README →](README.md)

A Mac app that reads your text aloud, and saves it as WAV files, using the voices macOS Siri itself uses.
The default voice is `sakura` (Japanese Siri "Voice 2"). The user interface is in Japanese.

![The editor: one sentence per line, with sliders and per-word readings on the right](docs/images/main.jpg)

- Set speed, pitch, volume and silence per sentence, or for selected characters only
- Fix pronunciation with a dictionary, or at a single spot
- Set the gap between lines, or insert lines that just wait for a number of seconds
- Create a script from a plain text file with one sentence per line
- Use it from the command line or from other programs

## Requirements

- Apple silicon Mac (macOS 26 or 27)
- A Siri voice installed through System Settings

## Download

Get `SiriVoice-Studio-x.y.z.zip` from [Releases](https://github.com/mar1mo-41414/SiriVoiceStudio/releases/latest), unzip it, and move `SiriVoice Studio.app` to your Applications folder.

> [!WARNING]
> **This app is unsigned.** It is not signed with an Apple Developer certificate and not notarized, so macOS blocks it the first time you open it. Do one of the following:
>
> - Try to open it once, dismiss the warning, then press "Open Anyway" near the bottom of System Settings > Privacy & Security
> - Run `xattr -dr com.apple.quarantine "/Applications/SiriVoice Studio.app"` in Terminal
>
> Apple has not verified where this app comes from. If that worries you, [build it from source](#build-from-source).

## Usage

1. Open the app and type your text. Return starts the next line.
2. Adjust the voice with the sliders on the right, and preview a line with its play button.
3. Export to WAV with the share button (⌘E).

The command-line tool `sirivoice` is inside the app, at `SiriVoice Studio.app/Contents/Helpers/sirivoice`.

```bash
sirivoice synth -o hello.wav "こんにちは。"
```

`sirivoice serve` starts a local HTTP API that only accepts connections from the same Mac.

```bash
curl -s http://127.0.0.1:47820/v1/synthesize -H 'Content-Type: application/json' -d '{"text":"こんにちは。"}' -o hello.wav
```

See the [user manual](docs/manual.md) and the [engine API guide](docs/api.md) (both in Japanese).

## Build from source

Requires Xcode with the macOS 27 SDK.

```bash
Studio/scripts/build_app.sh
```

This creates `Studio/build/SiriVoice Studio.app`.

## Notes

- This is an unofficial personal project, not affiliated with Apple. Siri and macOS are trademarks of Apple Inc.
- It relies on a private macOS API and may break with any macOS update.
- **Your use of the generated audio is subject to the macOS software license agreement.** It limits the voices included in macOS to personal, non-commercial use, and does not allow publishing or redistributing the recordings.
- It only works while a user is logged in to the Mac's desktop.
- No voice data is included. The app uses the Siri voices already installed on your Mac.
- [Third-party notices](docs/THIRD-PARTY-NOTICES.md)
