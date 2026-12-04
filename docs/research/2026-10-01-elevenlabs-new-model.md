# ElevenLabs Eleven v4 / v4 Turbo: what it is and what we would gain (2026-10-01)

**Decision (2026-12-04):** keep the current voice model. No v4 trial.

Read-only research. No ElevenLabs API calls were made. Facts come from WebFetch summaries of the pages listed below (a small model summarised each page, so exact wording and numbers deserve a re-check before relying on them).

## 1. What was released

Released 2026-09-28 (three days ago):

- `eleven_v4`: expressive, emotive model with 90+ languages and improved voice cloning. 10,000 character limit per request. Docs say it is available through the **Text to Dialogue API**.
- `eleven_v4_turbo`: real-time variant with about 100 ms median inference latency. Docs say it is available through the **Text to Dialogue WebSocket**.
- Both are GA. The docs and blog show no alpha or beta label. This is the docs' own wording, but I did not find a statement of "GA" as such.
- Changelog entries on the same date:
  - Text to Dialogue gained `previous_text`, `future_text`, `previous_request_ids` and `next_request_ids`, and a `similarity` setting.
  - The multi-context TTS WebSocket now emits an `is_final_audio_for_turn` marker. On 2026-09-21 this was extended to MP3 and Opus output.
- Launch promotion: 3x credits on Creator+ until 2026-10-12, and a 72% API price discount until 2026-10-12.

Not released: no new Flash-class model. No deprecation of `eleven_flash_v2_5` or of `/with-timestamps` was found. The docs still list Flash v2.5 (about 75 ms, 40,000 character limit, 32 languages, 50% lower per-character price) as the fast, cheap option.

Sources (primary):
- https://elevenlabs.io/docs/changelog
- https://elevenlabs.io/docs/overview/models
- https://elevenlabs.io/blog/eleven-v4
- https://elevenlabs.io/pricing/api

## 2. Fit against our needs

Our setup: `POST /v1/text-to-speech/{voice_id}/with-timestamps`, `model_id=eleven_flash_v2_5`, `output_format=pcm_24000`.

| Question | eleven_v4 | eleven_v4_turbo | eleven_flash_v2_5 (today) |
|---|---|---|---|
| Documented endpoint | Text to Dialogue (REST) | Text to Dialogue WebSocket | TTS REST, with-timestamps, TTS WebSocket |
| Works on TTS REST `/with-timestamps`? | **Not documented, unverified** | **Not documented, unverified** | Yes (current use) |
| TTS WebSocket `/stream-input` | **No.** Docs: "does not support the eleven_v3 or eleven_v4 models" | **No.** Same statement | Yes |
| Timestamps | Only via `/v1/text-to-dialogue/with-timestamps` (char-level `alignment` and `normalized_alignment`, plus `voice_segments`). Default model there is `eleven_v3`. Whether v4 is accepted there was not confirmed. | Dialogue WebSocket: `sync_alignment=true` returns `alignment` on chunks "when available". One voice per connection. | Yes, char-level, REST and WebSocket |
| PCM output | The with-timestamps endpoint lists `pcm_8000` through `pcm_48000`, `pcm_24000` included. The dialogue endpoint lists PCM at 8-48 kHz. The TTS reference notes 44.1 kHz PCM needs the Pro tier. 24 kHz does not carry that restriction. | Not documented for the dialogue WebSocket | Yes |
| Latency (ElevenLabs figures) | Not published for v4. One secondary source says ~100 ms, which looks like a mix-up with Turbo. | About 100 ms median inference (docs). About 150 ms median time to first speech (blog, vs competitors at 262-814 ms). Excludes network. | About 75 ms (docs) |
| Italian | Yes, named in the blog. 90+ languages. | Yes | Yes (32 languages) |
| Italian quality | No Italian-specific evidence found | No Italian-specific evidence found | n/a |
| Price (API, per 1K chars) | $0.022 promo, 72% off until 2026-10-12. A secondary source says about $0.08 after promo. | $0.011 promo. A secondary source says about $0.04 after promo. | $0.04 (pricing page) |
| Limits | 10,000 characters per request, up to 10 voices per dialogue connection | Not stated. One voice per connection. | 40,000 characters |

Notes:
- The pricing page numbers came from a summariser and the post-promo prices come from a secondary source. Treat them as unconfirmed.
- Reading those prices: after the promo, v4 Turbo would be about the same as Flash v2.5 ($0.04) and v4 about 2x. Today's promo prices are well below Flash.
- Not verified: concurrency limits for v4 and plan availability. The blog says access is included on a free tier. The free-tier claim comes from secondary coverage.

Primary sources for this section:
- https://elevenlabs.io/docs/eleven-api/guides/how-to/websockets/realtime-tts (TTS WebSocket rejects v3/v4)
- https://elevenlabs.io/docs/eleven-api/guides/how-to/websockets/realtime-tdd (dialogue WebSocket, v4 Turbo, `sync_alignment`, one voice)
- https://elevenlabs.io/docs/api-reference/text-to-dialogue/convert-with-timestamps
- https://elevenlabs.io/docs/api-reference/text-to-speech/convert-with-timestamps
- https://elevenlabs.io/docs/api-reference/text-to-speech/convert

Secondary sources:
- https://github.com/pipecat-ai/pipecat/pull/5959 (confirms the TTS WebSocket still rejects v4; v4 Turbo adds 10 languages to v3's 74)
- https://www.orcarouter.ai/blog/eleven-v4-vs-elevenlabs
- Artificial Analysis Provider Voice Arena, reported by others (Elo 1319 for v4, ahead of Cartesia Sonic 3.6 at 1276). I read this only through search snippets, not the leaderboard itself. The "75% preferred" claim is ElevenLabs' own test.

## 3. Other API changes of interest

- Nothing new for word-level timestamps on the normal TTS endpoints. Alignment stays character-level, with `alignment` and `normalized_alignment`.
- The TTS WebSocket docs describe `alignment` as usable to get word-level timestamps. This is the existing mechanism.
- The existing `previous_text` and `next_text` / request-ID stitching for sentence continuity already exists on TTS REST. v4 Turbo is documented as having these on dialogue only.
- `language_code` (ISO 639-1) on TTS REST enforces language and text normalisation. It is ignored when the model does not support it. This is existing and not new. It is not helpful for mixed IT/EN replies.
- Text normalisation: `apply_text_normalization` (auto / on / off) is unchanged. `apply_language_text_normalization` is Japanese-only.
- A pronunciation benchmark figure (v4 Turbo 91.7% vs v3 85.6%) appears in a secondary source only. Not verified.

## 4. fish.audio, briefly (public information)

- Price: $15 per million UTF-8 bytes (docs.fish.audio pricing). Italian is mostly ASCII with a few accented letters, so the byte count runs slightly above the character count.
- Latency: marketing says about 70 ms, and about 100 ms for S2.1 Pro. Secondary sources only.
- Word-level timestamps: claimed by secondary sources.
- Languages: 80+.
- Concurrency tiers: 5, 15 or 50 concurrent requests depending on prepaid spend.
- Cost comparison: ElevenLabs Flash v2.5 at $0.04 per 1K characters is $40 per million characters. fish.audio is $15 per million bytes. fish.audio is therefore cheaper by roughly 2.5x on text that is mostly one byte per character. Whether v4 Turbo is closer or not depends on the post-promo price, which is unconfirmed.
- Sources: https://docs.fish.audio/developer-guide/models-pricing/pricing-and-rate-limits (primary); search-result summaries of other fish.audio pages (secondary).

## 5. Recommendation

What we would gain: likely better expressiveness and a leaderboard-leading voice. For our use case the gain is unproven, because we have no Italian or mixed-language evidence.

What it costs, and the blocker:
- The documented routes for v4 and v4 Turbo are the **Text to Dialogue** endpoints. Our integration uses `/v1/text-to-speech/{voice}/with-timestamps`.
- I could not confirm that either v4 model is accepted by that endpoint. The docs do not say. The ElevenLabs reference only says to query `GET /v1/models` and check `can_do_text_to_speech`. This is a **hard unknown**.
- A swap of `model_id` alone may simply return an error. The safe assumption is that it needs a different request and response shape.
- The TTS WebSocket will not accept v4.
- Dialogue-based use would mean a new request shape, one voice per connection for Turbo, and the dialogue `with-timestamps` endpoint for alignment, whose v4 acceptance is unconfirmed.
- Latency: Turbo (about 100 to 150 ms) is slower than Flash v2.5 (about 75 ms), so we would not gain latency.

Verdict:
1. Do not change the production default. We already chose fish.audio by listening, and nothing here changes the latency, price or timestamp picture in favour of v4.
2. An A/B listening test is cheap but optional. Run it before 2026-10-12 only if the owner wants to hear it, because of the promo pricing.
3. First step for anyone with a key, in this order:
   a. `GET /v1/models` and check whether `eleven_v4` and `eleven_v4_turbo` have `can_do_text_to_speech` true.
   b. Try one POST to `/v1/text-to-speech/{voice}/with-timestamps` with `model_id=eleven_v4`, `output_format=pcm_24000`. Everything else stays the same.
   c. If it fails, try `/v1/text-to-dialogue/with-timestamps` with a single input line.
4. If step (b) works, the only change needed is `model_id`, and optionally the 10,000-character limit allowing larger sentence batches. If (b) fails, v4 is not a drop-in and I would not pursue it for Ziel.
5. For the listening test, include Italian, English and mixed-language replies. That is where the evidence is missing.

## Unverified items

- Whether `/v1/text-to-speech` and `/with-timestamps` accept v4 and v4 Turbo.
- Whether `/v1/text-to-dialogue/with-timestamps` accepts v4 (its documented default is `eleven_v3`).
- PCM support on the Turbo dialogue WebSocket.
- Post-promo prices and any credit multiplier.
- Concurrency limits and plan restrictions for v4.
- Latency for non-Turbo v4.
- Italian quality for v4.
- fish.audio latency and timestamp claims (secondary only).
