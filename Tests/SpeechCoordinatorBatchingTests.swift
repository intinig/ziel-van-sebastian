import XCTest

final class SpeechCoordinatorBatchingTests: XCTestCase {
    private final class FakeSynth: SpeechSynthesizing {
        var fetches: [(batch: [SpeechRequest], prev: [String],
                       completion: (Result<[SpokenAudio], Error>) -> Void)] = []
        var played: [SpokenAudio] = []
        var playCallbacks: [(onStarted: () -> Void, onFinished: () -> Void)] = []
        var stopped = 0

        func fetch(_ batch: [SpeechRequest], previousRequestIDs: [String],
                   completion: @escaping (Result<[SpokenAudio], Error>) -> Void) {
            fetches.append((batch, previousRequestIDs, completion))
        }
        func play(_ audio: SpokenAudio, volume: Double,
                  onStarted: @escaping () -> Void, onFinished: @escaping () -> Void) {
            played.append(audio)
            playCallbacks.append((onStarted, onFinished))
        }
        func stopPlayback() { stopped += 1 }
    }

    private func makeDirector() -> Director {
        var cfg = ZielConfig()
        cfg.speech.enabled = true
        var look = LookConfig()
        look.theme = "classic"
        return Director(config: cfg, look: try! ResolvedLook.resolve(look))
    }

    private func clip(_ text: String, rid: String? = nil) -> SpokenAudio {
        SpokenAudio(requestID: rid,
                    words: [WordTiming(text: text, start: 0, end: 0.4)],
                    pcm: Data(count: 4), sampleRate: 24_000)
    }

    /// Six sentences arrive at once. The first must go alone so
    /// time-to-first-audio does not regress; the rest coalesce up to the cap.
    func testFirstSentenceGoesAloneThenBatchesUpToCap() {
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m",
                            text: "One. Two. Three. Four. Five. Six. "), now: 0.1)
        co.pump()
        XCTAssertEqual(synth.fetches.count, 2)          // concurrency cap is 2
        XCTAssertEqual(synth.fetches[0].batch.count, 1)
        XCTAssertEqual(synth.fetches[0].batch[0].text, "One.")
        XCTAssertEqual(synth.fetches[1].batch.count, 4) // maxBatchSentences
        XCTAssertEqual(synth.fetches[1].batch.map(\.text), ["Two.", "Three.", "Four.", "Five."])
    }

    func testBatchClipsArePairedToTheirRequestsInOrder() {
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. Two. Three. "), now: 0.1)
        co.pump()
        synth.fetches[0].completion(.success([clip("One.")]))
        XCTAssertEqual(synth.played.count, 1)
        synth.playCallbacks[0].onFinished()
        synth.fetches[1].completion(.success([clip("Two."), clip("Three.")]))
        XCTAssertEqual(synth.played.count, 2)
        XCTAssertEqual(synth.played[1].words.first?.text, "Two.")
        synth.playCallbacks[1].onFinished()
        XCTAssertEqual(synth.played.count, 3)
        XCTAssertEqual(synth.played[2].words.first?.text, "Three.")
    }

    func testFailedBatchFailsEveryIdItCovered() {
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. Two. Three. "), now: 0.1)
        co.pump()
        synth.fetches[1].completion(.failure(NSError(domain: "t", code: 1)))
        synth.fetches[0].completion(.success([clip("One.")]))
        XCTAssertEqual(synth.played.count, 1)
        synth.playCallbacks[0].onFinished()
        // Both batched sentences fell back to display-only pacing, so nothing
        // further is played.
        XCTAssertEqual(synth.played.count, 1)
    }

    /// A wrong clip count would mis-pair audio with sentences, so it is a failure.
    func testMismatchedClipCountIsTreatedAsFailure() {
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. Two. Three. "), now: 0.1)
        co.pump()
        synth.fetches[1].completion(.success([clip("Two.")]))   // 1 clip for 2 requests
        synth.fetches[0].completion(.success([clip("One.")]))
        XCTAssertEqual(synth.played.count, 1)
        synth.playCallbacks[0].onFinished()
        XCTAssertEqual(synth.played.count, 1)
    }

    /// Three consecutive failed *batches* open the circuit — a batch is one call.
    func testThreeFailedBatchesOpenTheCircuit() {
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        for (i, t) in ["Alpha. ", "Bravo. ", "Charlie. "].enumerated() {
            d.handle(.textDelta(run: "r", session: "m", text: t), now: 0.1 + Double(i) * 0.1)
            co.pump()
            synth.fetches[i].completion(.failure(NSError(domain: "t", code: 1)))
        }
        let before = synth.fetches.count
        d.handle(.textDelta(run: "r", session: "m", text: "Delta. "), now: 1.0)
        co.pump()
        XCTAssertEqual(synth.fetches.count, before)   // circuit open: no new fetches
    }

    func testRequestIDFromBatchStitchesForwardOnce() {
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "Hello. "), now: 0.1)
        co.pump()
        synth.fetches[0].completion(.success([clip("Hello.", rid: "x1")]))
        d.handle(.textDelta(run: "r", session: "m", text: "World. "), now: 0.2)
        co.pump()
        XCTAssertEqual(synth.fetches[1].prev, ["x1"])
    }
}
