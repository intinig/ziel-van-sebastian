import Foundation

/// Splits one batch-synthesized clip into per-sentence pieces.
///
/// Batching several sentences into one request is what buys prosody continuity —
/// a single generation instead of independent takes. Playback and the Director's
/// speech queue are per sentence, so the batch is cut apart again here: word
/// lists at the sentence token counts, and each piece's own audio spans from
/// its own first word (minus a lead-in) to just after its own last word
/// (plus a tail). The breath between sentences — audible only because a
/// batch is one continuous reading — falls in neither piece and is
/// genuinely discarded, not replayed by either neighbor. Word times are
/// rebased relative to the clip's first *sample* (not its first word,
/// which the clip may now start before), because `Director.speechStarted`
/// stamps `startedAt` when that piece begins playing.
public enum SpokenAudioSplitter {
    /// Kept after a sentence's final word so the cut does not clip its decay.
    /// Everything beyond this — the model's inter-sentence breath, which exists
    /// only because a batch is one continuous reading — is discarded: retaining
    /// it *and* paying the per-clip scheduling gap made pauses audibly too long.
    private static let clipTailSeconds: TimeInterval = 0.08

    /// Kept before a sentence's first word so its onset is not clipped.
    private static let clipLeadInSeconds: TimeInterval = 0.03

    // `clipTailSeconds + clipLeadInSeconds` (110ms) is the silence retained
    // around every interior cut, and therefore the threshold below which no
    // audio is dropped at all: if a sentence gap is narrower than that sum,
    // the two neighboring pieces' desired boundaries would overlap and the
    // overlap guard in `split` clamps them back to touching (see
    // `testPiecesNeverOverlap`) — a no-op for that transition, identical to
    // the pre-fix behavior. Measured ElevenLabs inter-sentence gaps in a
    // batched reading run 209–441ms (median ~325ms), so at 110ms retained
    // this drops roughly 99–331ms of breath per boundary today — but
    // raising either constant narrows that margin, and past ~200ms the fix
    // would become a no-op for a growing share of real sentence gaps.

    public static func split(_ audio: SpokenAudio, tokenCounts: [Int]) -> [SpokenAudio] {
        // Defensive: only split when the token counts exactly account for the
        // word list (AlignmentMapper.reconcile guarantees this). Mis-pairing
        // audio with the wrong sentence would be worse than not splitting.
        // sampleRate must be positive: it is a divisor below when rebasing.
        guard tokenCounts.count > 1,
              tokenCounts.allSatisfy({ $0 > 0 }),
              tokenCounts.reduce(0, +) == audio.words.count,
              audio.sampleRate > 0 else { return [audio] }

        let frames = audio.pcm.count / 2
        var out: [SpokenAudio] = []
        out.reserveCapacity(tokenCounts.count)
        var wordIndex = 0
        var previousEndFrame = 0

        for (i, count) in tokenCounts.enumerated() {
            let words = Array(audio.words[wordIndex..<(wordIndex + count)])
            wordIndex += count
            let isLast = i == tokenCounts.count - 1

            let firstWordStart = words.first?.start ?? 0
            let leadFrame = Int((firstWordStart - Self.clipLeadInSeconds) * audio.sampleRate)
            // Each piece starts at its own first word (minus a lead-in), never
            // overlapping the previous piece's end.
            let startFrame = i == 0 ? 0 : min(frames, max(previousEndFrame, max(0, leadFrame)))

            let endFrame: Int
            if isLast || wordIndex >= audio.words.count {
                endFrame = frames
            } else {
                let lastWordEnd = words.last?.end ?? 0
                let tailCut = Int((lastWordEnd + Self.clipTailSeconds) * audio.sampleRate)
                let nextWordStart = Int(audio.words[wordIndex].start * audio.sampleRate)
                // Never cut into the next sentence's first word.
                endFrame = min(frames, max(startFrame, min(tailCut, nextWordStart)))
            }
            // Rebase relative to this clip's actual first sample (not its
            // first word) — the clip can now start before its first word.
            let clipStartSeconds = Double(startFrame) / audio.sampleRate
            let rebased = words.map {
                WordTiming(text: $0.text, start: $0.start - clipStartSeconds, end: $0.end - clipStartSeconds)
            }
            out.append(SpokenAudio(
                requestID: i == 0 ? audio.requestID : nil,
                words: rebased,
                pcm: audio.pcm.subdata(in: (startFrame * 2)..<(endFrame * 2)),
                sampleRate: audio.sampleRate,
                envelope: sliceEnvelope(audio.envelope, rate: audio.envelopeRate,
                                        fromFrame: startFrame, toFrame: endFrame,
                                        sampleRate: audio.sampleRate),
                envelopeRate: audio.envelopeRate))
            previousEndFrame = endFrame
        }
        return out
    }

    private static func sliceEnvelope(_ env: [Float], rate: Double,
                                      fromFrame: Int, toFrame: Int,
                                      sampleRate: Double) -> [Float] {
        guard !env.isEmpty, sampleRate > 0, rate > 0 else { return [] }
        let lo = min(env.count, max(0, Int(Double(fromFrame) / sampleRate * rate)))
        let hi = min(env.count, max(lo, Int(Double(toFrame) / sampleRate * rate)))
        return Array(env[lo..<hi])
    }
}
