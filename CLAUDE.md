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
| Shell | SwiftUI: `MainWindowController` (an `NSWindow`) + `MenuBarExtra`; regular app, Dock icon |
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
- **Three-tier conversation memory**, ported from the Python app. The message
  window (`historyLimit = 20`) is only tier one; turns rotating out are collected
  in `pendingSummaryInput` and folded into `sessionSummary` by a background Haiku
  call every `summariseEveryTurns`. Dropping them instead — which the first port
  did — is what made him lose the thread past ten exchanges.
- **`lastSpoken` is fed back into the system prompt** as "YOUR LAST RESPONSE — DO
  NOT REPEAT IT". Without it he repeats himself; it is the single strongest lever
  on that, and it must stay at the end of the prompt where recency helps.
- **Recall is searched, not listed.** `MemoryStore.promptBlock(matching:)` runs the
  FTS5 `search` against the current utterance before falling back to `recent()`.
  A topic-blind block rarely surfaces the one memory that matters.
- **History stores the spoken text, not the raw reply.** Action tags are stripped
  before `history.append(.assistant:)` — leaving them in burns context and primes
  him to emit tags for their own sake. An action-only turn still needs a non-empty
  assistant message or the next request is rejected.
- **Windows are AppKit-owned, not SwiftUI `Window` scenes.** `openWindow` is only
  reachable from a SwiftUI environment, and a scene the user closed once is
  remembered as closed and will not reopen on the next launch. See
  `MainWindowController` and `OnboardingWindowController`.
- **Host SwiftUI with `NSHostingController`, not a bare `NSHostingView`.** Assigning
  the view straight to `contentView` leaves it outside the responder chain: the
  controls render but never receive clicks.
- **Closing the window and ⌘Q do not quit.** `applicationShouldTerminate` cancels
  both and retreats to the menu bar; only `AppModel.quit()` (the menu-bar item)
  really terminates. A system logout carries a `'why?'` reason and is allowed
  through, or macOS reports that JARVIS cancelled the logout.

## Models
- Voice turns: `claude-haiku-4-5` — latency matters for one-sentence replies.
- Research, screen vision, deep summarisation: `claude-opus-5` with adaptive thinking.
- The rolling session summary: `claude-haiku-4-5`, 200 tokens — it runs every few
  turns for the whole session, so it has to be cheap.

## Persona rules
British butler, dry wit, one or two sentences maximum spoken — enforced
structurally by `maxTokens: 250` on the voice turn, not just by the prompt. Action tags
(`[ACTION:BUILD]`, `[ACTION:BROWSE]`, …) are appended after the speech and stripped
before TTS. `SpeechText.clean` removes markdown and the banned-phrase list.
