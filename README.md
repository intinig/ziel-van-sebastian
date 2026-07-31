# Ziel van Sebastian

A CRT soul for a Mac mini appliance. The Wokyis M5 dock looks like a 1984
Macintosh; this app completes it: the happy-Mac face idles on a simulated
phosphor tube, wakes amber when OpenClaw thinks, and speaks replies one big
glowing word at a time — literally, if you give it a voice (see
[Speech](#speech-optional-tts)). It mirrors every conversation OpenClaw has —
direct chats stream live, and channel sessions (WhatsApp, iMessage) speak each
reply as it lands.

![Demo — full lifecycle under the CRT pipeline (hello theme)](docs/screenshots/demo.gif)

*Media above uses a heavier-than-default shader config so the CRT effects survive image scaling — defaults in [config.example.json](config.example.json) are subtler. Every knob is live-tunable.*

## What it looks like

| Idle | Thinking |
|---|---|
| ![Idle — dim off-white happy-Mac face (hello theme)](docs/screenshots/idle.png) | ![Thinking — brighter off-white face with activity hint (hello theme)](docs/screenshots/thinking.png) |

| Speaking | Demo under the CRT pipeline |
|---|---|
| ![Speaking — bright off-white, one big RSVP word (hello theme)](docs/screenshots/speaking.png) | ![Demo — CRT scanlines, bloom, afterglow (hello theme)](docs/screenshots/demo-crt.png) |

## Themes

The look is a named theme, selected at launch. Two built-in themes ship:

| Theme | Description |
|---|---|
| `hello` (default) | Original-Macintosh "hello." — off-white on dark warm gray, hard offset drop shadow, monochrome CRT (no RGB triads). States read through brightness: dim idle, mid thinking, bright speaking. |
| `classic` | The original Ziel look — green idle / amber thinking / white speaking phosphor on black, RGB aperture grille. |

![Classic theme — green happy-Mac face](docs/screenshots/classic.png)

Select in `config.json`:

```json
"look": { "theme": "classic" }
```

Or override at launch (takes precedence over config):

    "./build/…/Ziel van Sebastian" --theme classic

Any other `look` key in config acts as an override on top of the active theme — for example `"idleTint": "#ff00ff"` tints the idle state, or `"shader": { "bloomStrength": 0.8 }` cranks up the bloom. Unknown theme names fail at startup and print the list of valid ones. Switching themes requires a relaunch; the config watcher hot-reloads shader parameters only.

## Build

    brew install xcodegen
    make build          # builds the app + mock-gateway
    make test           # unit + integration tests
    make run            # windowed demo loop, no gateway needed

## Configure

    mkdir -p ~/Library/Application\ Support/Ziel\ van\ Sebastian
    cp config.example.json ~/Library/Application\ Support/Ziel\ van\ Sebastian/config.json
    # put your OpenClaw gateway token in it

Config is watched: shader knobs and pacing reload live while the app runs
(edit the file in place; delete+recreate is not detected until restart).

### Speech (optional TTS)

With a TTS provider configured, the appliance reads replies through the
speaker while the display stays in sync — each word appears exactly when it
is heard (the provider's timestamps drive the RSVP pacing). Select the
provider with `speech.provider`; add the shared keys plus that provider's
block to `config.json`:

```json
"speech": {
  "enabled": true,
  "provider": "fish",
  "volume": 1.0,
  "fish": {
    "apiKey": "...",
    "referenceId": "..."
  }
}
```

| Key | Default | Notes |
|---|---|---|
| `enabled` | `false` | hot-reloads — flip to mute without restarting |
| `provider` | `fish` | `fish` or `elevenlabs`; read at launch (restart to change) |
| `speed` | `1.0` | voice speed multiplier |
| `volume` | `1.0` | hot-reloads |

**[fish.audio](https://fish.audio) (default)** — roughly 3-7x cheaper than
ElevenLabs, but each request is independent (no cross-request prosody
conditioning), so continuity across sentences relies on `SpeechCoordinator`
batching them into one generation rather than on any provider-side memory.
Get an API key from your fish.audio account, then pick a `reference_id` from
the [voice library](https://fish.audio/discovery) — or list your own cloned
voices with `GET https://api.fish.audio/model?self=true` — and paste both
into `speech.fish`:

| Key | Default | Notes |
|---|---|---|
| `apiKey` / `referenceId` | — | required; read at launch (restart to change) |
| `model` | `s2.1-pro` | `s1` \| `s2-pro` \| `s2.1-pro` \| `s2.1-pro-free` — the free tier may be used to improve fish's models |
| `latency` | `balanced` | `low` \| `normal` \| `balanced` |
| `temperature` | `0.6` | below fish's 0.7 default, to reduce take-to-take variance between batches |

**[ElevenLabs](https://elevenlabs.io)** — browse the
[voice library](https://elevenlabs.io/app/voice-library) (prefer voices
tagged multilingual) for a `voiceId`, get an API key from your ElevenLabs
account, set `"provider": "elevenlabs"`, and fill in `speech.elevenlabs`:

| Key | Default | Notes |
|---|---|---|
| `apiKey` / `voiceId` | — | required; read at launch (restart to change) |
| `modelId` | `eleven_flash_v2_5` | 32 languages, auto-detected per sentence |
| `languageCode` | unset | optional ISO 639-1 pin when replies are mostly one language |

> **Upgrading:** `speech` moved from flat keys to per-provider blocks and now
> defaults to `provider: "fish"`. An existing `config.json` with
> `speech.apiKey`/`speech.voiceId` will log that those keys are ignored and
> fall back to display-only pacing until you either add a `speech.fish` block
> or set `"provider": "elevenlabs"` and move the old keys under
> `speech.elevenlabs`.

Speech never blocks the face: any failure (missing key, network, rate limit,
HTTP error, bad audio) falls back to the normal reading-pace display for that
sentence, and three consecutive failures mute speech until the next
reconnect.

### Voice input (Phase 2a)

An optional `voice-gateway` process — separate from the app, off by default —
listens for "Sebastian, …" through the mic, transcribes it locally with
whisper.cpp (no cloud), and emits wake/heard events over a loopback
WebSocket. It runs independently: nothing in the app consumes those events
yet (that wiring is Phase 3), so building or running it has no effect on the
face either way.

See [docs/voice-gateway.md](docs/voice-gateway.md) for building it, fetching
models, the microphone-permission first-run step, and installing it as a
launchd agent on the appliance.

### Device pairing (one-time)

The app authenticates with a token **plus** an Ed25519 device identity
(generated on first run, stored next to the config). The first connect lands
in the gateway's pairing queue with empty scopes; approve it once on the
gateway host:

    openclaw devices list       # find the pending request
    openclaw devices approve <request-id>

The approval is durable for the device key — reconnects and reinstalls that
keep the identity file need no re-approval.

### Troubleshooting the gateway

    ./scripts/probe-gateway.sh           # handshake + pairing/scope verdict
    ./scripts/probe-gateway.sh ui 60     # …then listen 60s and dump live frames

The probe uses the same identity and auth path as the app; if it reports
`SCOPES GRANTED`, the app will work.

## Run against a mock gateway

    ./build/Build/Products/Debug/mock-gateway --scenario MockGateway/Scenarios/happy-path.json
    "./build/Build/Products/Debug/Ziel van Sebastian.app/Contents/MacOS/Ziel van Sebastian" --window

## Appliance install

    "…/Ziel van Sebastian" --install-login-item

## Flags

| Flag | Effect |
|---|---|
| `--window` | 960×540 window instead of claiming a display |
| `--demo` | looping scripted lifecycle, no gateway |
| `--theme <name>` | select a look theme (`hello`, `classic`), overrides config |
| `--state idle\|thinking\|speaking\|offline` | jump to a state for tuning |
| `--config <path>` | alternate config file |
| `--install-login-item` | register for launch at login |

## License

MIT — see [LICENSE](LICENSE).
