<img src="Icon/icon-1024.png" alt="" width="128" align="left" hspace="20" vspace="6">

# macOS JARVIS

**Just A Rather Very Intelligent System — a voice assistant that actually lives on your Mac.**

<br clear="left">


![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-black)
![Swift](https://img.shields.io/badge/Swift-6.0-orange)
![Build](https://img.shields.io/badge/build-Developer%20ID%20signed-blue)
![Licence](https://img.shields.io/badge/licence-source--available%2C%20non--commercial-lightgrey)

A native Mac app that listens continuously, answers in a British butler's voice, and
gets real work done — reads your calendar, browses in Chrome, sees your screen, and
drives Claude Code to build software while you talk.

One signed `.app`. No server, no localhost, no background daemon. It opens as a
real window — the particle orb, full size, with the conversation under it — and
drops back to the menu bar when you close it, still listening.

![macOS JARVIS](docs/screenshot.png)

---

## What it does

- **Talks with you** — speak naturally, hear a spoken answer back
- **Reads your schedule** — "What's on my calendar today?"
- **Reads your mail** — "Any unread messages?" (read-only, by design)
- **Sees your screen** — "What am I looking at?" → screenshot → real description
- **Browses** — "Open GitHub", "Search for Swift concurrency talks"
- **Builds software** — "Build me a landing page" spawns Claude Code and gets on with it
- **Works on your projects** — "Jump into the client engine" runs `claude -p` there and speaks the result
- **Remembers** — "I prefer Swift over Objective-C" sticks, and surfaces on later turns
- **Tracks tasks and notes** — spoken in, stored in SQLite, searchable
- **Shows an orb** — a Metal particle field that ripples with the actual audio spectrum

## Requirements

- macOS 14 or later
- Xcode 15+ command line tools (Swift 6)
- An [Anthropic API key](https://console.anthropic.com/)
- A [Fish Audio API key](https://fish.audio/) — optional; without it JARVIS uses the
  macOS system voice
- The [Claude Code CLI](https://docs.anthropic.com/en/docs/claude-code) for build and
  project actions
- Google Chrome, for browse actions

> Only Anthropic and Fish Audio are wired up today. Multi-provider support for both
> the model and the voice is the next thing on the [roadmap](#roadmap).

## Run it

Build the app, move it to `/Applications`, and launch it. This is the flow you want
— JARVIS is meant to sit there all day, not something you start from a terminal each
time.

```bash
git clone https://github.com/iamnabink/jarvis-macos-app.git
cd jarvis-macos-app

./build.sh                                  # signed .app in build/
cp -R "build/macOS JARVIS.app" /Applications/
open "/Applications/macOS JARVIS.app"
```

`build.sh` compiles the Metal shaders, builds the Swift package, assembles the app
bundle, and signs it with your Developer ID (falling back to ad-hoc).

First launch opens the setup window — [keys, then permissions](#first-run). After
that the orb window is up and JARVIS is listening, with the same mark sitting in
your menu bar.

**Make it permanent:** Settings › **Launch at login**. JARVIS then starts with your
Mac and is listening before you've opened anything else.

Run it from `/Applications` rather than out of `build/`: macOS ties permission
grants to the app's location as well as its signature, so a copy that moves keeps
re-asking for the microphone.

### Developing on it

Build and run in place, skipping the install step:

```bash
./build.sh debug && open "build/macOS JARVIS.app"
```

> **`swift build` alone is not enough.** It produces a bare binary with no
> `Info.plist`, no Metal library, and no signature — macOS will refuse it the
> permissions it needs. Always go through `build.sh`.

> **Opening the package in Xcode?** Set the run destination to **My Mac**. Xcode
> defaults new Swift packages to an iOS destination, where `import AppKit` fails with
> *"No such module 'AppKit'"*. The package is macOS-only.

The app icon is generated from SVG masters in [`Icon/`](Icon/) — edit those and run
`./Icon/build-icons.sh` to regenerate `Resources/AppIcon.icns`, which `build.sh`
picks up on the next build.

To notarize for distribution on other Macs:

```bash
xcrun notarytool store-credentials jarvis --apple-id you@example.com \
    --team-id TEAMID --password <app-specific-password>
JARVIS_NOTARY_PROFILE=jarvis ./build.sh --notarize
```

## First run

A setup window walks you through it:

1. **Keys** — Anthropic (required), Fish Audio (optional), and what JARVIS should
   call you.
2. **Permissions** — macOS prompts once per capability. JARVIS asks for each one and
   explains why:

   | Permission | What it unlocks | Required |
   |---|---|---|
   | Microphone | hearing you | yes |
   | Speech Recognition | on-device transcription | yes |
   | Calendar | "what's on my schedule?" | no |
   | Screen Recording | "what's on my screen?" | no |
   | Automation | Chrome, Mail, Notes, Terminal | no |

3. **Done** — JARVIS greets you and starts listening.

If you decline something, macOS will not ask twice. Settings › Permissions shows the
current state and links straight to the right System Settings pane.

## Using it

JARVIS opens in a window, and lives in the menu bar. The menu-bar glyph is the app's
own mark, reduced for 18pt, and it is the status readout:

| Menu-bar glyph | Meaning |
|---|---|
| hollow ring | idle |
| ring with a lit core | listening |
| segmented ring | thinking |
| ring, core and arcs | speaking |

**Closing the window does not quit.** Neither does ⌘Q — both put JARVIS back in the
menu bar with the microphone still open, which is the point of an assistant. Click
the Dock icon to bring the window back. To actually stop him, use **Quit JARVIS** in
the menu-bar menu.

Just talk. Try:

- "What's on my schedule today?"
- "Any unread mail?"
- "Open GitHub"
- "What am I looking at?"
- "Remind me to call the client tomorrow"
- "Remember that I prefer Swift over Objective-C"
- "Jump into the client engine project"
- "Build me a landing page for a coffee shop"

**The orb** comes in two forms. In the main window it is the whole point: a Metal
particle shell that ripples with the actual audio spectrum while JARVIS listens and
answers. Separately, **the desktop orb** is a full-screen, click-through overlay that
sits just above your wallpaper — always present, never in the way. Toggle it from
the window's control bar or the menu.

**Work Mode** points JARVIS at one project and makes him Claude Code's voice: you
speak, `claude -p` does the work, JARVIS reads back the result.

## Actions

JARVIS decides when something needs *doing* rather than discussing, and appends an
action tag the app executes. The tag is stripped before anything is spoken.

| Tag | Effect |
|---|---|
| `[ACTION:BUILD]` | creates a Desktop project and starts Claude Code in Terminal |
| `[ACTION:BROWSE]` | opens a URL or Google search in Chrome |
| `[ACTION:RESEARCH]` | fetches real sources, writes an HTML report, opens it |
| `[ACTION:PROMPT_PROJECT]` | runs `claude -p` in a project and speaks the summary |
| `[ACTION:SCREEN]` | screenshot → Claude vision → spoken description |
| `[ACTION:ADD_TASK]` / `[ACTION:COMPLETE_TASK]` | task tracking in SQLite |
| `[ACTION:REMEMBER]` | stores a fact, recalled via FTS5 on later turns |
| `[ACTION:ADD_NOTE]` / `[ACTION:CREATE_NOTE]` / `[ACTION:READ_NOTE]` | JARVIS's notes, and Apple Notes |
| `[ACTION:OPEN_TERMINAL]` | a fresh Claude Code terminal |

## How it works

```
microphone → SFSpeechRecognizer → JarvisEngine → Anthropic Messages API
                                       │                    │
                                       │              action tag
                                       │                    ↓
                                       │      EventKit · Apple Events · claude CLI
                                       ↓
                            Fish Audio TTS → AVAudioEngine → speaker
                                                   │
                                              vDSP FFT tap
                                                   ↓
                                        Metal particle orb
```

| Layer | Implementation |
|---|---|
| Shell | SwiftUI: an `NSWindow` main window plus a `MenuBarExtra`; regular app, Dock icon and all |
| Hearing | `SFSpeechRecognizer` + `AVAudioEngine`, on-device, custom silence endpointing |
| Voice | Fish Audio REST → `AVAudioPlayerNode`; `AVSpeechSynthesizer` fallback |
| Orb | Metal particle shader driven by a vDSP FFT tap on the output mixer |
| Brain | Anthropic Messages API over `URLSession` — Haiku for voice latency, Opus for research and vision |
| Calendar | EventKit |
| Mail / Notes / Chrome / Terminal | Apple Events via `osascript`, read-only for Mail |
| Screen | `screencapture` + Claude vision; System Events for the window list |
| Storage | SQLite + FTS5 |
| Dev work | `claude` CLI as a subprocess (`-p` headless, or interactive in Terminal) |

Speech recognition runs **on-device**, so your voice never leaves the Mac on its way
to being transcribed. Only the resulting text reaches the model.

## Where your data lives

```
~/Library/Application Support/macOS JARVIS/
├── jarvis.db        memories, tasks, notes, dispatches (SQLite + FTS5)
└── Reports/         generated research reports
```

API keys are in the login keychain under `ai.jarvis.macos`. Mail is read-only by
design: nothing in this app sends, deletes, or modifies a message.

## Not sandboxed — and why

JARVIS spawns the `claude` CLI, drives other apps over Apple Events, and reads and
writes arbitrary project directories. App Sandbox forbids all three. The app ships
with the hardened runtime, a Developer ID signature, and notarization — the standard
posture for direct distribution. It cannot be shipped through the Mac App Store
without giving up its core features.

## Roadmap

### Bring your own provider — the next milestone

Right now the brain is hard-wired to Anthropic and the voice to Fish Audio. The goal
is to make both swappable from the Settings panel, so you can run JARVIS on whatever
you already pay for — or on nothing at all, fully local.

The shape of it: two protocols, one concrete type per provider, and a picker in
Settings that stores the choice alongside the per-provider key in the keychain.

```swift
protocol LanguageProvider {
    func complete(system: String, messages: [Turn],
                  model: String, maxTokens: Int,
                  imageBase64: String?) async throws -> String
}

protocol SpeechProvider {
    func synthesize(_ text: String) async -> Data?   // nil → fall back to the system voice
}
```

**Language providers wanted**

| Provider | Notes |
|---|---|
| Anthropic | shipped |
| OpenAI | GPT models, plus their vision endpoint for `[ACTION:SCREEN]` |
| Google Gemini | large context, competitive vision |
| Ollama | fully local, no key, no network — the privacy story |
| OpenRouter | one key, many models; cheapest path to breadth |
| Groq | very low latency, which is what the voice loop actually cares about |

**Speech providers wanted**

| Provider | Notes |
|---|---|
| Fish Audio | shipped — the JARVIS voice |
| ElevenLabs | best-in-class quality and voice cloning |
| OpenAI TTS | cheap, good, one fewer account if you already use OpenAI |
| Cartesia | built for low-latency streaming |
| Kokoro / Piper | on-device, no key, no network |
| macOS `AVSpeechSynthesizer` | shipped as the fallback |

**Speech recognition**

`SFSpeechRecognizer` runs on-device today and works offline, which is hard to beat.
Worth adding anyway:

- **whisper.cpp** — better accuracy on technical vocabulary and accents, still local
- **Deepgram / AssemblyAI** — streaming endpoints with real punctuation

### Beyond providers

- **Streaming TTS** — synthesise and play the first clause while the rest generates,
  cutting perceived latency substantially
- **Wake word** — "Hey JARVIS" instead of always-listening, for people who want the
  mic closed by default
- **Structured build planning** — a proper multi-step planner that asks clarifying
  questions before dispatching work, instead of relying on the prompt to do it
- **Multi-display orb** — one overlay per screen instead of the main display
- **Notarized DMG releases** — so people can install without building from source
- **Shortcuts / App Intents** — let JARVIS actions be callable from Shortcuts

Contributions are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md). A new provider is
a self-contained file and a Settings row, which makes it a good first pull request.

## Credits

Made by **Nabraj Khadka** — [@iamnabink](https://github.com/iamnabink).

The JARVIS persona and action-tag design originate in Ethan Rogers's
[JARVIS assistant](https://ethanplus.ai), under whose licence this project ships.

Powered by [Anthropic Claude](https://anthropic.com) and [Fish Audio](https://fish.audio).

## Licence

**Source-available, non-commercial** — see [LICENSE](LICENSE):

- Personal, educational, and non-commercial use: go ahead, no restrictions
- Commercial use requires a licence from the original author — [ethanplus.ai](https://ethanplus.ai)
- The copyright notice must travel with any copy or substantial portion

The source is public and readable by anyone, but this is **not** an OSI-approved
open-source licence, and it is not MIT or Apache. If you plan to build a business on
it, sort the licence out first.

---

> **Disclaimer:** An independent fan project, not affiliated with, endorsed by, or
> connected to Marvel Entertainment, The Walt Disney Company, or any related entity.
> The JARVIS name and character are property of Marvel Entertainment.
