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

    /// A clip whose PCM length gives it a real duration, so buffered-audio
    /// arithmetic can be exercised. 24 kHz, 16-bit mono: 48000 bytes = 1s.
    private func clip(_ text: String, seconds: Double, rid: String? = nil) -> SpokenAudio {
        SpokenAudio(requestID: rid,
                    words: [WordTiming(text: text, start: 0, end: seconds)],
                    pcm: Data(count: Int(seconds * 24_000) * 2), sampleRate: 24_000)
    }

    func testFirstSentenceDispatchesImmediately() {
        let d = makeDirector(); let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 0 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. Two. Three. "), now: 0.1)
        co.pump()
        // Nothing audible yet, so exactly one sentence goes out and the rest are held.
        XCTAssertEqual(synth.fetches.count, 1)
        XCTAssertEqual(synth.fetches[0].batch.count, 1)
        XCTAssertEqual(synth.fetches[0].batch[0].text, "One.")
    }

    /// The bug this task fixes: while a fetch is in flight, more audio is coming,
    /// so queued sentences must accumulate instead of each getting its own request.
    func testHoldsBackWhileAFetchIsInFlight() {
        let d = makeDirector(); let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 0 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. Two. Three. "), now: 0.1)
        co.pump()
        co.pump(); co.pump()
        XCTAssertEqual(synth.fetches.count, 1, "sentences 2-3 must accumulate, not dispatch")
    }

    func testDispatchesFullBatchOnceBufferFills() {
        let d = makeDirector(); let synth = FakeSynth()
        var clock: TimeInterval = 0
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { clock })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. "), now: 0.1)
        co.pump()
        // First clip is 10s long, so there is plenty of audio in hand.
        synth.fetches[0].completion(.success([clip("One.", seconds: 10)]))
        XCTAssertEqual(synth.played.count, 1)
        synth.playCallbacks[0].onStarted()
        // Four more sentences arrive: the buffer is full, so they go as ONE batch.
        d.handle(.textDelta(run: "r", session: "m", text: "Two. Three. Four. Five. "), now: 0.2)
        clock = 1.0
        co.pump()
        XCTAssertEqual(synth.fetches.count, 2)
        XCTAssertEqual(synth.fetches[1].batch.map(\.text), ["Two.", "Three.", "Four.", "Five."])
    }

    func testDispatchesWhatIsQueuedWhenPlaybackRunsDry() {
        let d = makeDirector(); let synth = FakeSynth()
        var clock: TimeInterval = 0
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { clock })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. "), now: 0.1)
        co.pump()
        synth.fetches[0].completion(.success([clip("One.", seconds: 4)]))
        synth.playCallbacks[0].onStarted()
        d.handle(.textDelta(run: "r", session: "m", text: "Two. Three. "), now: 0.2)
        clock = 1.0
        co.pump()
        XCTAssertEqual(synth.fetches.count, 1, "3s of audio left — still accumulating")
        // Past the floor: under 1.5s of audio remains, so send what we have.
        clock = 3.0
        co.pump()
        XCTAssertEqual(synth.fetches.count, 2)
        XCTAssertEqual(synth.fetches[1].batch.map(\.text), ["Two.", "Three."])
    }

    /// Accumulation must never leave the speaker silent with work queued.
    func testNeverHoldsBackWhenNothingIsAudible() {
        let d = makeDirector(); let synth = FakeSynth()
        var clock: TimeInterval = 0
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { clock })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. "), now: 0.1)
        co.pump()
        synth.fetches[0].completion(.success([clip("One.", seconds: 1)]))
        synth.playCallbacks[0].onStarted()
        synth.playCallbacks[0].onFinished()      // playback done, pipeline empty
        d.handle(.textDelta(run: "r", session: "m", text: "Two. "), now: 0.2)
        clock = 2.0
        co.pump()
        XCTAssertEqual(synth.fetches.count, 2, "must dispatch at once — nothing is playing")
        XCTAssertEqual(synth.fetches[1].batch.count, 1)
    }

    /// A clip whose sample rate is 0 but whose PCM is non-empty is exactly the
    /// division-by-zero shape a wire-parsed rate (a future provider) could hand
    /// back. If the playing clip's remaining time were ever derived by dividing
    /// raw PCM bytes by `sampleRate` without a guard, this would become +infinity
    /// and `bufferedAudioSeconds()` would never drop below the dispatch floor —
    /// stranding the queue behind a "playing" clip that in reality has already
    /// finished. `playingClipSeconds` must come from the guarded `clipSeconds`
    /// helper, so this must resolve to 0 and let rule 3 fire normally.
    func testZeroSampleRateClipDoesNotWedgeTheQueue() {
        let d = makeDirector(); let synth = FakeSynth()
        var clock: TimeInterval = 0
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { clock })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. "), now: 0.1)
        co.pump()
        let zeroRateClip = SpokenAudio(requestID: nil,
                                       words: [WordTiming(text: "One.", start: 0, end: 1)],
                                       pcm: Data(count: 48_000), sampleRate: 0)
        synth.fetches[0].completion(.success([zeroRateClip]))
        synth.playCallbacks[0].onStarted()
        d.handle(.textDelta(run: "r", session: "m", text: "Two. "), now: 0.2)
        clock = 1.0
        co.pump()
        XCTAssertEqual(synth.fetches.count, 2,
                       "buffered seconds must stay finite so rule 3 can still dispatch")
    }

    func testBatchClipsArePairedToTheirRequestsInOrder() {
        let d = makeDirector()
        let synth = FakeSynth()
        var clock: TimeInterval = 0
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { clock })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. "), now: 0.1)
        co.pump()
        // Fill the buffer first (as in testDispatchesFullBatchOnceBufferFills)
        // so the second dispatch is a real multi-clip batch to pair in order.
        synth.fetches[0].completion(.success([clip("One.", seconds: 10)]))
        XCTAssertEqual(synth.played.count, 1)
        synth.playCallbacks[0].onStarted()
        d.handle(.textDelta(run: "r", session: "m", text: "Two. Three. Four. Five. "), now: 0.2)
        clock = 1.0
        co.pump()
        XCTAssertEqual(synth.fetches.count, 2)
        synth.playCallbacks[0].onFinished()
        synth.fetches[1].completion(.success([clip("Two.", seconds: 1), clip("Three.", seconds: 1),
                                              clip("Four.", seconds: 1), clip("Five.", seconds: 1)]))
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
        XCTAssertEqual(synth.fetches.count, 1, "solo first sentence; Two./Three. held back")
        synth.fetches[0].completion(.success([clip("One.")]))
        // Freeing the slot with buffered audio still ~0 (the fake clip is
        // near-instant) releases the held-back batch immediately.
        XCTAssertEqual(synth.fetches.count, 2)
        XCTAssertEqual(synth.played.count, 1)
        synth.fetches[1].completion(.failure(NSError(domain: "t", code: 1)))
        XCTAssertEqual(synth.played.count, 1)
        synth.playCallbacks[0].onFinished()
        // Both batched sentences fell back to display-only pacing, so nothing
        // further is played...
        XCTAssertEqual(synth.played.count, 1)
        // ...but neither "Two." nor "Three." is silently stranded in
        // `awaitingPlay`. An implementation that failed only `ids.first` and
        // left the rest sitting unresolved would pass the assertion above
        // identically — a stranded id plays nothing either way, which is
        // exactly the unbounded-backlog class that already OOM-killed this
        // process — so both must actually surface via the director's pacer
        // fallback (same pattern as SpeechCoordinatorTests' circuit test).
        var words = Set<String>()
        for t in stride(from: 1.0, through: 8.0, by: 0.1) {
            if let w = d.tick(now: t).word { words.insert(w) }
        }
        XCTAssertTrue(words.contains("Two."))
        XCTAssertTrue(words.contains("Three."))
    }

    /// A wrong clip count would mis-pair audio with sentences, so it is a failure.
    func testMismatchedClipCountIsTreatedAsFailure() {
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. Two. Three. "), now: 0.1)
        co.pump()
        XCTAssertEqual(synth.fetches.count, 1)
        synth.fetches[0].completion(.success([clip("One.")]))
        // Freeing the slot with buffered audio still ~0 releases the
        // held-back batch immediately.
        XCTAssertEqual(synth.fetches.count, 2)
        XCTAssertEqual(synth.played.count, 1)
        synth.fetches[1].completion(.success([clip("Two.")]))   // 1 clip for 2 requests
        XCTAssertEqual(synth.played.count, 1)
        synth.playCallbacks[0].onFinished()
        XCTAssertEqual(synth.played.count, 1)
        // Same trap as the pure-failure case: a mismatched clip count must
        // fail every id the batch covered, not strand the rest silently —
        // both "Two." and "Three." must surface via the pacer fallback.
        var words = Set<String>()
        for t in stride(from: 1.0, through: 8.0, by: 0.1) {
            if let w = d.tick(now: t).word { words.insert(w) }
        }
        XCTAssertTrue(words.contains("Two."))
        XCTAssertTrue(words.contains("Three."))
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


    /// A single failed batch covering 4 sentences must count once against the
    /// breaker, not once per sentence — "a batch is one call" is the whole
    /// point of failBatch's accounting. testThreeFailedBatchesOpenTheCircuit
    /// only ever fails solo (1-sentence) batches, so it can't tell per-call
    /// counting from per-sentence counting; this fails one 4-sentence batch
    /// and checks the circuit is still closed afterward.
    func testOneBatchFailureCountsOnceNotPerSentence() {
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m",
                            text: "One. Two. Three. Four. Five. "), now: 0.1)
        co.pump()
        XCTAssertEqual(synth.fetches[1].batch.count, 4)   // "Two."–"Five." batched into one call
        synth.fetches[1].completion(.failure(NSError(domain: "t", code: 1)))
        // Free the other in-flight slot too — otherwise "Six." is correctly
        // held back while "One." is still inbound (that guard is the point
        // of testHoldsBackWhileAFetchIsInFlight).
        synth.fetches[0].completion(.success([clip("One.")]))
        // If this counted per-sentence, consecutiveFailures would already be
        // 4 and the circuit would be open. It must still be closed after one
        // failed call, so a new sentence still reaches the network.
        d.handle(.textDelta(run: "r", session: "m", text: "Six. "), now: 0.2)
        co.pump()
        XCTAssertEqual(synth.fetches.count, 3, "circuit still closed — the next sentence still fetches")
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
