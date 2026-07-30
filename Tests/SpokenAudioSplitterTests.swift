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
        XCTAssertEqual(out[1].words[0].start, 0.0, accuracy: 0.0001)
        XCTAssertEqual(out[1].words[0].end, 0.2, accuracy: 0.0001)
        XCTAssertEqual(out[1].words[1].start, 0.2, accuracy: 0.0001)
        XCTAssertEqual(out[1].words[1].end, 0.5, accuracy: 0.0001)
    }

    func testPCMIsCutAtTheNextSentenceStartAndIsLossless() {
        let a = batch()
        let out = SpokenAudioSplitter.split(a, tokenCounts: [1, 2])
        // "Two" starts at 0.5s → frame 12000 → byte 24000.
        XCTAssertEqual(out[0].pcm.count, 24_000)
        XCTAssertEqual(out[1].pcm.count, 24_000)
        XCTAssertEqual(out[0].pcm.count + out[1].pcm.count, a.pcm.count)
    }

    func testEnvelopeIsSlicedProportionally() {
        let out = SpokenAudioSplitter.split(batch(), tokenCounts: [1, 2])
        XCTAssertEqual(out[0].envelope.count, 30)   // 0.5s at 60 Hz
        XCTAssertEqual(out[1].envelope.count, 30)
        XCTAssertEqual(out[0].envelopeRate, 60)
    }

    func testRequestIDLandsOnFirstPieceOnly() {
        let out = SpokenAudioSplitter.split(batch(), tokenCounts: [1, 2])
        XCTAssertEqual(out[0].requestID, "rid")
        XCTAssertNil(out[1].requestID)
    }
}
