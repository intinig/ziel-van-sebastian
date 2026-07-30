import Foundation

/// Character-level alignment as returned by ElevenLabs `with-timestamps` endpoints.
public struct ElevenLabsAlignment: Codable, Equatable {
    public let characters: [String]
    public let characterStartTimesSeconds: [Double]
    public let characterEndTimesSeconds: [Double]

    enum CodingKeys: String, CodingKey {
        case characters
        case characterStartTimesSeconds = "character_start_times_seconds"
        case characterEndTimesSeconds = "character_end_times_seconds"
    }

    public init(characters: [String],
                characterStartTimesSeconds: [Double],
                characterEndTimesSeconds: [Double]) {
        self.characters = characters
        self.characterStartTimesSeconds = characterStartTimesSeconds
        self.characterEndTimesSeconds = characterEndTimesSeconds
    }
}

public enum AlignmentMapper {
    /// Groups character timings into word timings (whitespace-delimited).
    public static func words(from a: ElevenLabsAlignment) -> [WordTiming] {
        var out: [WordTiming] = []
        var word = ""
        var start = 0.0
        var end = 0.0
        let n = min(a.characters.count,
                    a.characterStartTimesSeconds.count,
                    a.characterEndTimesSeconds.count)
        for k in 0..<n {
            let ch = a.characters[k]
            if ch.allSatisfy({ $0.isWhitespace }) {
                if !word.isEmpty {
                    out.append(WordTiming(text: word, start: start, end: end))
                    word = ""
                }
            } else {
                if word.isEmpty { start = a.characterStartTimesSeconds[k] }
                word += ch
                end = a.characterEndTimesSeconds[k]
            }
        }
        if !word.isEmpty { out.append(WordTiming(text: word, start: start, end: end)) }
        return out
    }

    /// Whitespace-delimited display tokens — the units the face shows one at a
    /// time, and the unit every provider's timings get mapped onto.
    public static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// Maps provider word timings onto our own display tokens.
    ///
    /// Providers normalize text — fish strips punctuation and apostrophes
    /// ("can't" → "cant") — and `WordTiming.text` is what the face displays, so
    /// text always comes from `displayTokens` and only timings come from
    /// `timings`. The result is always exactly one timing per token, which is
    /// what lets a batched response be split back at sentence boundaries.
    /// Returns [] when there is no usable timeline; callers treat that as a
    /// malformed response and fall back to display-only pacing.
    public static func reconcile(_ timings: [WordTiming],
                                 displayTokens: [String]) -> [WordTiming] {
        guard !displayTokens.isEmpty else { return [] }
        if timings.count == displayTokens.count {
            return zip(displayTokens, timings).map {
                WordTiming(text: $0.0, start: $0.1.start, end: $0.1.end)
            }
        }
        guard let first = timings.first, let last = timings.last,
              last.end > first.start else { return [] }
        NSLog("speech: alignment mismatch — %d segments vs %d tokens; distributing proportionally",
              timings.count, displayTokens.count)
        // Proportional rather than index-aligning the first N: one dropped
        // segment makes index alignment progressively wrong for the rest of the
        // sentence, whereas proportional is uniformly slightly off.
        let span = last.end - first.start
        let weights = displayTokens.map { Double(max(1, $0.count)) }
        let total = weights.reduce(0, +)
        var out: [WordTiming] = []
        out.reserveCapacity(displayTokens.count)
        var t = first.start
        for (token, w) in zip(displayTokens, weights) {
            let d = span * (w / total)
            out.append(WordTiming(text: token, start: t, end: t + d))
            t += d
        }
        return out
    }
}
