<p align="center">
  <img src="docs/images/icon.png" width="128" alt="LiveSubs icon">
</p>

<h1 align="center">LiveSubs</h1>

<p align="center">
  Live captions and English translation for anything your Mac plays.<br>
  A video in your browser, a film in QuickTime, a call, or the timeline in your DAW.
</p>

<p align="center">
  <img src="docs/images/hero.webp" alt="LiveSubs captioning Hindi speech with a romanized line and an English translation">
</p>

LiveSubs is a small macOS menu bar app. It listens to your Mac's sound output (and, if you like, a microphone), sends the speech to a streaming speech-to-text service, and shows a floating caption strip with three lines:

1. **What was said**, in its own script
2. **How it sounds**, romanized, so you can read along in a language whose script you don't read
3. **What it means**, in English

It works on system audio, so there's nothing to install in your browser or your DAW. Whatever is playing, LiveSubs can caption it.

You bring your own API keys. LiveSubs has no server and no account, and it collects nothing.

## Features

- **Any audio on your Mac**: captures the system output with a Core Audio process tap. You can pick one output device, for example the interface your DAW plays through.
- **Microphone too**: caption a mic on its own, or mix it with system audio (their voices from the call, yours from the mic).
- **Indian languages first**: [Sarvam](https://www.sarvam.ai) streaming speech-to-text for Hindi, Bengali, Tamil, Telugu, Kannada, Malayalam, Marathi, Gujarati, Punjabi, Odia and more, with the language detected automatically.
- **90+ other languages**: [ElevenLabs Scribe v2 Realtime](https://elevenlabs.io/speech-to-text) for everything else.
- **English while they're still talking**: live draft translations about a second behind the speech, replaced by the final translation when the line ends.
- **Romanized line**: instant offline romanization for nine Indian scripts, with optional Sarvam romanization for names and loanwords.
- **Saves credits**: a noise gate keeps silence off the connection, and the connection only opens when there's speech.
- **Subtitle-style strip**: floats over full-screen video, resizes, remembers where you put it, clears itself after a few seconds of silence, and can be made click-through.
- **Transcript**: copy it, or save it as an `.srt` with the original and the English.
- **Keyboard first**: <kbd>⌥</kbd><kbd>⇧</kbd><kbd>L</kbd> starts and stops listening, <kbd>⌥</kbd><kbd>⇧</kbd><kbd>C</kbd> shows and hides the captions, from any app.
- **Scriptable**: drive it from Shortcuts or a script with distributed notifications.

<p align="center">
  <img src="docs/images/languages.webp" alt="LiveSubs captioning Bengali, Tamil, Telugu and Kannada">
</p>

## How it works

<p align="center">
  <img src="docs/images/how-it-works.webp" alt="Signal chain in six steps: tap, mono 16 kHz, gate, streaming speech to text, romanize and translate, caption strip">
</p>

Think of it as a signal chain.

1. **Tap.** macOS 14.2 added process taps: a post-fader send off the system output that any app can record, with your permission, without a virtual audio driver. LiveSubs taps either the default output (it follows you when you switch to headphones) or one device you choose. The microphone, if you turn it on, comes in on its own channel.
2. **Mono, 16 kHz.** Each source is mixed to mono and resampled to 16 kHz, the rate both speech services want. Two sources run on different clocks, so each gets its own buffer and they're lined up before being summed.
3. **Gate.** Audio below the threshold (−50 dBFS by default) isn't sent at all. A 400 ms look-back means the first syllable isn't clipped when the gate opens, and a 1.5 s release lets the speech service hear the pause at the end of a sentence. A slow leveller brings quiet sources up to a steady level.
4. **Streaming speech-to-text.** The connection opens on the first chunk of speech and closes after 20 seconds of silence, so you aren't billed for a connection sitting idle. Partial text arrives while the sentence is being spoken; a final line arrives at the pause.
5. **Romanize and translate.** Each line is romanized on your Mac straight away. English comes from the first translator that has a key: Sarvam for Indian languages, then Google Translate, then Claude. With live drafts on, the line is also translated while it's still being spoken.
6. **Caption strip.** A floating window that never takes focus from your player or DAW.

### Romanization, offline

The nine Indian scripts that Unicode encodes in parallel blocks (Devanagari, Bengali and Assamese, Gurmukhi, Gujarati, Odia, Tamil, Telugu, Kannada, Malayalam) put each letter at the same position in its block. That lets one table romanize all of them. LiveSubs splits each word into syllables, applies Hindi-style schwa deletion to the North Indian scripts (समझना reads *samajhna*, not *samajhana*), softens Tamil consonants between vowels (நாடு reads *nadu*), and leaves Urdu and other scripts to macOS's built-in transliteration. Turn on **Sarvam romanization** in Settings and each finished line is also sent to Sarvam's transliterate API, which is better at names, loanwords and mixed Hindi-English speech.

## Requirements

- macOS 14.2 or later (process taps arrived in 14.2)
- Apple's Command Line Tools (`xcode-select --install`). Xcode isn't required.
- At least one speech-to-text key:
  - [Sarvam](https://dashboard.sarvam.ai) for Indian languages (also used for translation and romanization)
  - [ElevenLabs](https://elevenlabs.io) for Scribe, 90+ languages
- Optional, for translating non-Indian languages: a Google Cloud Translation key or an Anthropic API key

You pay the providers directly for what you use. The gate keeps silence off the bill, but music with no speech still opens the gate.

## Install

```sh
git clone https://github.com/ayanisone/LiveSubs.git
cd LiveSubs
bash build.sh
```

`build.sh` checks your macOS and SDK versions, compiles a release build, wraps it in an app bundle with its icon, signs it, installs it to `~/Applications/LiveSubs.app` and opens it. The first build takes a minute or two. If the build fails, the error lines are copied to your clipboard.

On first launch:

1. Paste your keys into **Settings** and click **Save and Start Listening**.
2. Allow **System Audio Recording** when macOS asks. If you turn on a microphone, allow that too.

Keys stay on your Mac, in `~/Library/Application Support/LiveSubs/keys.json`, readable only by your user.

## Using it

<p align="center">
  <img src="docs/images/app.webp" alt="The LiveSubs menu and the Settings window">
</p>

Everything lives in the menu bar icon.

| Menu | What it does |
|---|---|
| **Engine** | **Sarvam** for Indian languages, **ElevenLabs Scribe** for anything else |
| **Sarvam Output** | **Original + Romanized + English**, or **English Only**, the fastest, because Sarvam translates as it transcribes |
| **Spoken Language** | Auto-detect, or fix one language for better accuracy |
| **Listen To** | System Audio on or off and which output device; a microphone (off, default input, or any input) |
| **Show** | Toggle the original script, romanized and English lines |
| **Open at Login** | Start LiveSubs when you log in |

**Captions.** Drag the strip anywhere and resize it from any edge. Hover it and click the × to hide it; LiveSubs keeps running in the menu bar. **Click-Through Captions** lets clicks pass through to whatever is underneath.

**Settings.**
- **Gate threshold**: set it just under your quietest dialogue. The live input level is shown next to it.
- **Background**: Glass (blurs what's behind), Dark (a solid tint, best over bright video) or Clear (text only, like film subtitles).
- **Text size**, **lines on screen**, and **how long before the strip clears**.
- **Live English drafts**: faster English, more translation calls.
- **Sarvam romanization**: more accurate romanization of finished lines, at a small extra cost.
- **Ignore background music**: Scribe only.

**Your DAW.** If your DAW plays through an audio interface that isn't the Mac's default output, choose that interface under **Listen To**. A tap only hears the device it taps.

**Lowest latency.** For Indian languages, use Sarvam with **English Only**. For other languages, use Scribe with a Google key; Claude is the slowest translator.

## Privacy

- Audio goes only to the speech-to-text service you choose, and only while the gate is open.
- The text of each line goes only to the translation service that has a key.
- There's no LiveSubs server, account, analytics or telemetry.
- API keys are stored locally with owner-only file permissions.

## Automation

Scripts, Shortcuts and other apps can drive LiveSubs by posting distributed notifications.

| Notification | Does | userInfo |
|---|---|---|
| `com.livesubs.listening.start` / `.stop` / `.toggle` | Start, stop or toggle listening | |
| `com.livesubs.captions.show` / `.hide` | Show or hide the caption strip | |
| `com.livesubs.captions.place` | Size and place the strip | `screen` (`builtin`, `main` or an index), `w`, `h`, `bottom` |
| `com.livesubs.captions.style` | Set the strip background | `style` (`glass`, `dark` or `clear`) |
| `com.livesubs.transcript.clear` | Clear the transcript | |
| `com.livesubs.settings.open` / `.close` | Open or close Settings | |
| `com.livesubs.menu.open` | Open the menu, closing it after a while | `seconds` |

```sh
osascript -l JavaScript -e '$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately("com.livesubs.listening.toggle", $(), $(), true)'
```

## Troubleshooting

| Problem | Fix |
|---|---|
| The strip says "Waiting for speech" while audio plays | Allow LiveSubs in System Settings → Privacy & Security → Screen & System Audio Recording, then restart listening. If your audio goes to a device other than the default output, pick it under **Listen To**. |
| "Sarvam closed the connection (4000)" | Your Sarvam account isn't enabled for realtime speech-to-text yet. Use Scribe meanwhile. |
| macOS asks for the audio permission after every rebuild | The build is signed ad-hoc. Sign in to Xcode with an Apple ID once; `build.sh` then signs with your free Apple Development certificate and the permission sticks. |
| No English line for a non-Indian language | Add a Google Translate or Anthropic key in Settings. |

## Project layout

```
Sources/TapCapture/   Objective-C: Core Audio process tap, output and input capture
Sources/LiveSubs/
  AudioPipeline.swift   resample, mix, gate, leveller
  Engines.swift         Sarvam and Scribe WebSocket clients
  Translator.swift      Sarvam, Google and Claude translation; Sarvam transliterate
  Romanizer.swift       offline romanization
  Controller.swift      the chain: capture, engine, transcript, translation
  CaptionWindow.swift   the floating strip
  AppDelegate.swift     menu bar, hotkeys, automation
Resources/            Info.plist and the app icon
build.sh              build, bundle, sign, install
```

## Roadmap

- Windows, with WASAPI loopback capture
- Signed and notarised downloads

Issues and pull requests are welcome.

## License

[MIT](LICENSE)
