# macOS JARVIS — native Swift app

## What this is
A native macOS menu-bar voice assistant, written in Swift. Everything runs in one
signed process: **no server, no localhost, and no browser needed to hear you.**
Chrome is something JARVIS drives, not something he depends on.

## Build
```bash
./build.sh              # release, signed with your Developer ID
./build.sh debug        # faster compile
./build.sh --notarize   # release + notarize + staple (needs JARVIS_NOTARY_PROFILE)
```
`swift build` alone produces a bare binary that will **not** work — TCC permissions
need a real `.app` bundle with `Info.plist` and a stable signature, and the Metal
shader library is only assembled by `build.sh`.

## Architecture
| Layer | Implementation |
|---|---|
| Shell | SwiftUI `MenuBarExtra`, `LSUIElement` agent (no Dock icon) |
| Hearing | `SFSpeechRecognizer` + `AVAudioEngine`, on-device, custom silence endpointing |
| Voice | Fish Audio REST → `AVAudioPlayerNode`; `AVSpeechSynthesizer` fallback |
| Orb | Metal particle shader driven by a vDSP FFT tap on the output mixer |
| Brain | Anthropic Messages API over `URLSession` (no Swift SDK exists) |
| Calendar | EventKit |
| Mail / Notes / Chrome / Terminal | AppleScript via `osascript`, read-only for Mail |
| Screen | `screencapture` + Claude vision; System Events for the window list |
| Storage | SQLite + FTS5 |
| Dev work | `claude` CLI as a subprocess (`-p` headless, or interactive in Terminal) |

## Key invariants
- **Not sandboxed.** It spawns `claude`, drives other apps, and reads arbitrary
  project directories. App Sandbox breaks all three. Developer ID + notarized,
  direct distribution only — this cannot ship on the Mac App Store.
- **Metal and Swift struct layouts must match.** `OrbRenderer.Particle` is six bare
  `Float`s (stride 24) to match `packed_float3` in `Particles.metal`. A
  `SIMD3<Float>` there is 16-byte aligned (stride 32) and silently collapses the
  orb into a line. Asserts guard both `Particle` and `Uniforms`.
- **The mic pauses while JARVIS speaks**, or he transcribes his own voice back.
  `JarvisState.microphoneShouldRun` is the single source of truth.
- **Keys live in the login keychain**, never in a file.
- **A menu-bar agent cannot take focus** on macOS 14+. Windows that must appear
  use `.floating` level plus `orderFrontRegardless()` — see `OnboardingWindow`.

## Models
- Voice turns: `claude-haiku-4-5` — latency matters for one-sentence replies.
- Research, screen vision, summarisation: `claude-opus-5` with adaptive thinking.

## Persona rules
British butler, dry wit, one or two sentences maximum spoken. Action tags
(`[ACTION:BUILD]`, `[ACTION:BROWSE]`, …) are appended after the speech and stripped
before TTS. `SpeechText.clean` removes markdown and the banned-phrase list.
