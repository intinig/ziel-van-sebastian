import XCTest

final class AlignmentReconcileTests: XCTestCase {
    func testTokensSplitsOnWhitespace() {
        XCTAssertEqual(AlignmentMapper.tokens("  Hello   brave world \n"),
                       ["Hello", "brave", "world"])
        XCTAssertEqual(AlignmentMapper.tokens("   "), [])
    }

    func testEqualCountsKeepsOurTextAndProviderTimings() {
        // fish strips the apostrophe; the face must still display "can't".
        let timings = [WordTiming(text: "I", start: 0.0, end: 0.2),
                       WordTiming(text: "cant", start: 0.2, end: 0.6)]
        let out = AlignmentMapper.reconcile(timings, displayTokens: ["I", "can't"])
        XCTAssertEqual(out, [WordTiming(text: "I", start: 0.0, end: 0.2),
                             WordTiming(text: "can't", start: 0.2, end: 0.6)])
    }

    func testMismatchedCountsDistributeProportionallyByCharacterLength() {
        // One segment spanning 0…1s, two tokens of 1 and 3 characters.
        let timings = [WordTiming(text: "abbb", start: 0.0, end: 1.0)]
        let out = AlignmentMapper.reconcile(timings, displayTokens: ["a", "bbb"])
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out[0].text, "a")
        XCTAssertEqual(out[0].start, 0.0, accuracy: 0.0001)
        XCTAssertEqual(out[0].end, 0.25, accuracy: 0.0001)
        XCTAssertEqual(out[1].text, "bbb")
        XCTAssertEqual(out[1].start, 0.25, accuracy: 0.0001)
        XCTAssertEqual(out[1].end, 1.0, accuracy: 0.0001)
    }

    func testMismatchedCountsAlwaysReturnsOnePerToken() {
        let timings = [WordTiming(text: "one", start: 0.0, end: 0.5),
                       WordTiming(text: "two", start: 0.5, end: 1.0)]
        let out = AlignmentMapper.reconcile(timings, displayTokens: ["a", "b", "c", "d", "e"])
        XCTAssertEqual(out.count, 5)
        XCTAssertEqual(out.map(\.text), ["a", "b", "c", "d", "e"])
    }

    func testEmptyInputsYieldEmpty() {
        XCTAssertTrue(AlignmentMapper.reconcile([], displayTokens: []).isEmpty)
        // No timings at all: reconciliation is impossible, so the caller must
        // treat the response as malformed rather than invent a timeline.
        XCTAssertTrue(AlignmentMapper.reconcile([], displayTokens: ["a"]).isEmpty)
    }

    func testDegenerateSpanYieldsEmpty() {
        let timings = [WordTiming(text: "x", start: 1.0, end: 1.0)]
        XCTAssertTrue(AlignmentMapper.reconcile(timings, displayTokens: ["a", "b"]).isEmpty)
    }
}
