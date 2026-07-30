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
        // old next-word-start cut).
        XCTAssertEqual(out[0].pcm.count, 23_040)
        // NOTE: out[0].count + out[1].count == batch().pcm.count for this
        // split (see testPiecesNeverOverlap), but that equality is NOT a
        // general law — it holds only because batch()'s 100ms gap is
        // narrower than clipTailSeconds + clipLeadInSeconds (110ms), so the
        // overlap guard clamps piece 1's start back to piece 0's end and
        // nothing is actually dropped at *this* transition.
        // testAudioIsGenuinelyDropped uses the identical two-piece shape
        // with a wider gap and gets a strict inequality instead. The
        // invariant that IS always load-bearing is non-overlap
        // (startFrame(next) >= endFrame(prev), checked by
        // testPiecesNeverOverlap) together with "the last piece always
        // reaches `frames`" (testLastPieceStillRunsToTheEndOfTheAudio) —
        // sum-equals-total is just what those two produce when every
        // interior gap in a split happens to be narrower than the retained
        // margin, not a property of the split in general.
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

    func testMiddlePieceOfAThreePieceSplit() {
        // A middle piece is bounded by both formulas at once: its start is
        // `max(previousEndFrame, leadFrame)`, its end is
        // `min(frames, max(startFrame, min(tailCut, nextWordStart)))`. This
        // fixture's first gap ("One." to "Two.", 0.1s) is narrower than
        // clipTailSeconds + clipLeadInSeconds (0.11s), so the middle
        // piece's start is genuinely clamped to piece 0's end rather than
        // its own (earlier) lead-in point -- exactly the overlap guard
        // this task's fix round added. Its second gap ("Two." to "Three.",
        // 0.8s) is wide, so the middle piece's own end lands on its
        // natural tail cut and the piece1-piece2 transition genuinely
        // drops audio (the next-word-start clamp on a piece's own end is
        // separately proven active by testNeverCutsIntoTheNextSentencesFirstWord).
        let words = [WordTiming(text: "One.", start: 0.0, end: 0.2),
                     WordTiming(text: "Two.", start: 0.3, end: 0.4),
                     WordTiming(text: "Three.", start: 1.2, end: 1.4)]
        let audio = SpokenAudio(requestID: nil, words: words, pcm: Data(count: 67_200), sampleRate: 24_000)
        let out = SpokenAudioSplitter.split(audio, tokenCounts: [1, 1, 1])
        XCTAssertEqual(out.count, 3)

        // Piece 0: frame 0..<6720 (0.2 + 0.08 tail = 0.28s), unclamped.
        XCTAssertEqual(out[0].pcm.count, 13_440)

        // Piece 1 (the middle piece). Its own lead-in point would be
        // (0.3 - 0.03) * 24000 = 6480, but piece 0 ends later, at frame
        // 6720 -- the overlap guard clamps piece 1's start forward to
        // 6720: frame range 6720..<11520. Its own end is
        // (0.4 + 0.08) * 24000 = 11520, well short of "Three."'s frame
        // 28800, so unclamped by the next-word guard here.
        XCTAssertEqual(out[1].pcm.count, 9_600)   // (11520 - 6720) * 2
        // Rebased relative to its own first sample (frame 6720 = 0.28s),
        // not its first word (0.3s) and not a literal zero.
        XCTAssertEqual(out[1].words[0].start, 0.02, accuracy: 0.0001)
        XCTAssertEqual(out[1].words[0].end, 0.12, accuracy: 0.0001)

        // Piece 2 (the last piece), frame range 28080..<33600. Its own
        // lead-in point, (1.2 - 0.03) * 24000 = 28080, is well past piece
        // 1's end (11520), so it is unclamped: the 16560 frames from
        // 11520 to 28080 (0.69s of breath) belong to neither piece --
        // genuinely dropped, not merely relocated.
        XCTAssertEqual(out[2].pcm.count, 11_040)   // (33600 - 28080) * 2
        XCTAssertEqual(out[2].words[0].start, 0.03, accuracy: 0.0001)

        // No frame appears in two pieces: the three frame ranges above
        // (0..<6720, 6720..<11520, 28080..<33600) are strictly increasing
        // and never overlap -- confirmed here by the fact that the pieces'
        // combined length falls well short of the original, which could
        // only happen if real frames were skipped, not double-counted or
        // relocated.
        XCTAssertLessThan(out[0].pcm.count + out[1].pcm.count + out[2].pcm.count, audio.pcm.count)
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
