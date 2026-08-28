# Contributing

The most useful thing you can add right now is a **provider** — see the
[roadmap](README.md#roadmap). Each one is a self-contained file plus a Settings row.

## Adding a language provider

1. Create `Sources/MacOSJarvis/AI/Providers/<Name>Client.swift`.
2. Mirror the surface of `AnthropicClient.complete(system:messages:model:maxTokens:imageBase64:)`.
   Vision matters — `[ACTION:SCREEN]` sends a base64 PNG on the final user turn.
3. Read the key from `Keychain.get("<name>_api_key")`, never from a file.
4. Add a `ConnectionTest` probe so Settings can verify the key.
5. Add the row to `KeysTab` in `SettingsView.swift`.

## Adding a speech provider

1. Create `Sources/MacOSJarvis/AI/Providers/<Name>Speech.swift`.
2. Return MP3 (or anything `AVAudioFile` decodes) from `synthesize(_:) async -> Data?`.
   Returning `nil` makes JARVIS fall back to the macOS system voice rather than going
   silent — preserve that.
3. Call `UsageLog.shared.recordTTS()` on success.

## Before you open a PR

```bash
swift build -c release   # must be warning-free
./build.sh               # must produce a signed bundle
```

Test the actual voice loop, not just the build. Launch the app, speak to it, and
confirm the round trip. Several failure modes here — mic contention, audio format
mismatches, TCC prompts — only appear at runtime.

## House rules

- Match the surrounding style: full sentences in doc comments, and comments that
  explain *why*, not *what*.
- Metal and Swift struct layouts must stay in lockstep. `Particle` is six bare
  `Float`s on purpose; the asserts in `OrbRenderer.init` exist because getting this
  wrong fails silently.
- Mail stays read-only. Nothing in this app may send, delete, or modify a message.
- Never log transcript or response text as `.public` — it is `.private` throughout.

## Licence

Contributions are accepted under the project's existing terms — source-available,
non-commercial. See [LICENSE](LICENSE). By opening a PR you agree your contribution
ships under those terms.
