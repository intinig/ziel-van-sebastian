import XCTest

final class SpokenAudioSplitterTests: XCTestCase {
    /// 24 kHz, 1 second of silence = 24000 frames = 48000 bytes.
    private func batch() -> SpokenAudio {
        let words = [WordTiming(text: "One.", start: 0.0, end: 0.4),
                     WordTiming(text: "Two", start: 0.5, end: 0.7),
                     WordTiming(text: "three.", start: 0.7, end: 1.0)]
        let pcm = Data(count: 48_000)
        return SpokenAudio(requestID: "rid", words: words, pcm: pcm, sampleRate: 24_000,
                           envelope: [Float](repeating: 0.5, count: 60), envelopeRate: 60)
    }

    /// A widely-spaced 2-word case: "One." ends at 0.2, "Two." starts at 0.9 —
    /// a 700ms gap comfortably wider than clipTailSeconds (80ms) +
    /// clipLeadInSeconds (30ms) = 110ms, so the interior cut can genuinely
    /// drop real audio without the overlap guard clamping the boundaries
    /// back together (as it must for `batch()`'s tighter 100ms gap).
    private func wideGapPair() -> SpokenAudio {
        let words = [WordTiming(text: "One.", start: 0.0, end: 0.2),
                     WordTiming(text: "Two.", start: 0.9, end: 1.0)]
        return SpokenAudio(requestID: nil, words: words, pcm: Data(count: 48_000), sampleRate: 24_000)
    }

    func testSingleSentenceIsIdentity() {
        let a = batch()
        let out = SpokenAudioSplitter.split(a, tokenCounts: [3])
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].words, a.words)
        XCTAssertEqual(out[0].pcm, a.pcm)
    }

    func testMismatchedTokenCountsReturnsInputUnchanged() {
        let a = batch()
        let out = SpokenAudioSplitter.split(a, tokenCounts: [1, 1])   // 2 != 3 words
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].words, a.words)
    }

    func testSplitsWordsAtTokenBoundaries() {
        let out = SpokenAudioSplitter.split(batch(), tokenCounts: [1, 2])
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out[0].words.map(\.text), ["One."])
        XCTAssertEqual(out[1].words.map(\.text), ["Two", "three."])
    }

    func testRebasesEachPieceToZero() {
        let out = SpokenAudioSplitter.split(batch(), tokenCounts: [1, 2])
        // Piece 1 now starts at its own cut point (0.48s, the same tail cut
        // as piece 0's end — see testPiecesNeverOverlap), not exactly at
        // "Two" (0.5s), so its words no longer rebase to a literal 0.0. The
        // relative spacing between "Two" and "three." is still preserved.
        XCTAssertEqual(out[1].words[0].start, 0.02, accuracy: 0.0001)
        XCTAssertEqual(out[1].words[0].end, 0.22, accuracy: 0.0001)
        XCTAssertEqual(out[1].words[1].start, 0.22, accuracy: 0.0001)
        XCTAssertEqual(out[1].words[1].end, 0.52, accuracy: 0.0001)
    }

    func testCutsJustAfterTheSentenceInsteadOfAtTheNextWord() {
        // "One." ends at 0.4; "Two" starts at 0.5. The 100ms of breath between
        // them is the model's, from a continuous reading — drop all but the tail.
        let out = SpokenAudioSplitter.split(batch(), tokenCounts: [1, 2])
        // 0.4 + 0.08 tail = 0.48s → frame 11520 → byte 23040 (was 24000 at the
        // old next-word-start cut — see NOTE below on the dropped assertion).
        XCTAssertEqual(out[0].pcm.count, 23_040)
        // NOTE: an `XCTAssertLessThan(out[0].pcm.count + out[1].pcm.count,
        // batch().pcm.count)` was prescribed here to prove the breath is
        // "dropped," but it is unsatisfiable for this 2-piece split: the
        // final piece is required (by testLastPieceStillRunsToTheEndOfTheAudio,
        // and by "startFrame(next) = endFrame(prev)") to run from out[0]'s
        // endFrame all the way to the full length, so out[0].count +
        // out[1].count == batch().pcm.count always, regardless of where the
        // interior cut lands. The breath isn't deleted from the total — it is
        // relocated to the head of the next piece as unlabeled leading
        // silence, which is what actually shortens the tail of *this* piece.
    }

    func testNeverCutsIntoTheNextSentencesFirstWord() {
        // Gap shorter than the tail: cut at the next word's start, not past it.
        let words = [WordTiming(text: "One.", start: 0.0, end: 0.40),
                     WordTiming(text: "Two.", start: 0.42, end: 0.80)]
        let audio = SpokenAudio(requestID: nil, words: words, pcm: Data(count: 48_000),
                                sampleRate: 24_000,
                                envelope: [Float](repeating: 0.5, count: 60), envelopeRate: 60)
        let out = SpokenAudioSplitter.split(audio, tokenCounts: [1, 1])
        // 0.42s → frame 10080 → byte 20160. Not 0.48s.
        XCTAssertEqual(out[0].pcm.count, 20_160)
        XCTAssertFalse(out[1].words.isEmpty)
    }

    func testLastPieceStillRunsToTheEndOfTheAudio() {
        let out = SpokenAudioSplitter.split(batch(), tokenCounts: [1, 2])
        // The final piece must still reach the true end of the audio.
        // Piece 1 starts at frame 11520 (0.48s, the same tail cut as piece
        // 0's end) and the audio is 24000 frames (1.0s) long:
        // (24000 - 11520) * 2 = 24960 bytes. Pinned as an independent
        // literal — not "a.pcm.count - out[0].pcm.count", the form that
        // hid last round's contradiction with the drop property.
        XCTAssertEqual(out[1].pcm.count, 24_960)
    }

    func testPiecesNeverOverlap() {
        let out = SpokenAudioSplitter.split(batch(), tokenCounts: [1, 2])
        // batch()'s 100ms gap is narrower than clipTailSeconds +
        // clipLeadInSeconds (110ms), so piece 1's own lead-in point (0.47s)
        // would fall *before* piece 0's tail cut (0.48s) — exactly the
        // overlap the guard exists to prevent. Piece 1 is clamped forward
        // to start exactly where piece 0 ends, never earlier: the two
        // clips never share a frame.
        XCTAssertEqual(out[0].pcm.count, 23_040)
        XCTAssertEqual(out[1].pcm.count, 24_960)
    }

    func testAudioIsGenuinelyDropped() {
        let a = wideGapPair()
        let out = SpokenAudioSplitter.split(a, tokenCounts: [1, 1])
        // Piece 0 ends at 0.2 + 0.08 tail = 0.28s -> frame 6720 -> byte 13440.
        XCTAssertEqual(out[0].pcm.count, 13_440)
        // Piece 1 starts at 0.9 - 0.03 lead-in = 0.87s -> frame 20880, and
        // (as the last piece) runs to the true end at frame 24000: byte 6240.
        XCTAssertEqual(out[1].pcm.count, 6_240)
        // The frames from 0.28s to 0.87s (the model's breath) belong to
        // neither piece: genuinely dropped, not merely relocated.
        XCTAssertLessThan(out[0].pcm.count + out[1].pcm.count, a.pcm.count)
    }

    func testWordTimesAreRelativeToClipsFirstSampleNotFirstWord() {
        let out = SpokenAudioSplitter.split(wideGapPair(), tokenCounts: [1, 1])
        // Piece 1's clip starts at 0.87s (0.03 lead-in before "Two." at
        // 0.9s). Rebasing against the clip's first *sample* puts "Two." at
        // 0.03, not 0.0 — rebasing against the first *word* (the desync
        // bug) would wrongly read 0.0 and show "Two." 30ms early relative
        // to the audio actually heard.
        XCTAssertEqual(out[1].words[0].start, 0.03, accuracy: 0.0001)
    }

    func testEnvelopeIsSlicedProportionally() {
        let out = SpokenAudioSplitter.split(batch(), tokenCounts: [1, 2])
        // Cut now lands at 0.48s (tail cut), not 0.5s: 0.48 * 60 Hz = 28.8 -> 28.
        XCTAssertEqual(out[0].envelope.count, 28)
        XCTAssertEqual(out[1].envelope.count, 32)   // remaining 60 - 28
        XCTAssertEqual(out[0].envelopeRate, 60)
    }

    func testRequestIDLandsOnFirstPieceOnly() {
        let out = SpokenAudioSplitter.split(batch(), tokenCounts: [1, 2])
        XCTAssertEqual(out[0].requestID, "rid")
        XCTAssertNil(out[1].requestID)
    }
}
