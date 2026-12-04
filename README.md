<p align="center">
  <img src="Studio/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="120" height="120" alt="Deepgram Studio waveform logo">
</p>

<h1 align="center">Deepgram Studio</h1>

<p align="center">A native macOS app for voice agents, speech synthesis, and transcription.</p>

<p align="center">
  <img src=".github/assets/project-badges.svg" width="380" height="28" alt="macOS 14 or later · Native SwiftUI app · Uses the Deepgram API">
</p>

<p align="center">
  <a href="#features">Features</a> · <a href="#getting-started">Getting started</a> · <a href="#api-key-storage">API key storage</a> · <a href="#credits">Credits</a>
</p>

## Features

| Tool | What you can do |
| --- | --- |
| **Voice Agent** | Talk or type to a real-time agent. Choose its AI model, listening model, and speaking voice. |
| **Text to Speech** | Generate and export audio from a script with Aura or Flux voices. Long scripts are split automatically and combined into one WAV file. |
| **Speech to Text** | Transcribe a local file, an audio URL, or live microphone input. Use speaker labels and supported Audio Intelligence features when needed. |

Search model and voice menus by name or ID. Voice search also matches languages, accents, and tags. Use **Speaking speed** to slow down or speed up supported voices in Voice Agent and Text to Speech.

## Getting started

Download a PKG or DMG for macOS 14 or later from [GitHub Releases](../../releases). The builds support Apple silicon and Intel Macs. Add a Deepgram project API key when you first open the app. [Deepgram Console](https://console.deepgram.com/)

### Build from source

1. Open `DeepgramStudio.xcodeproj` in Xcode.
2. Select the **DeepgramStudio** scheme and **My Mac**, then choose **Run**.
3. In the app, select **Add API key**, enter your key, and open the tool you want to use.

### Publish a version

Update `MARKETING_VERSION` in `Version.xcconfig` and commit the change. Create a matching tag such as `v.0.1.0` or `v0.1.0` and push it to GitHub. The release workflow builds both installers and publishes them with the release notes. To supply custom notes, add `.github/release-notes/<tag>.md` before tagging.

## API key storage

On Macs with an available Secure Enclave, the app encrypts your API key and saves it locally. When the Secure Enclave is unavailable, the key is held for the current session. If an earlier version saved your key to Keychain, select **Import from Keychain…** to bring it over.

## Credits

- **Deepgram** for the Voice Agent, Text-to-Speech, and Speech-to-Text APIs and model catalogs. [Deepgram developer docs](https://developers.deepgram.com/)
- **Apple** for the app interface, audio frameworks, and local credential protection. [SwiftUI](https://developer.apple.com/documentation/swiftui/) · [AVFoundation](https://developer.apple.com/documentation/avfoundation/) · [CryptoKit](https://developer.apple.com/documentation/cryptokit/)
- The waveform logo is the app’s original macOS icon. [App icon assets](Studio/Assets.xcassets/AppIcon.appiconset/)
