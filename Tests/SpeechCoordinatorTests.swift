import XCTest

final class SpeechCoordinatorTests: XCTestCase {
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

    private func audio(_ words: [WordTiming], rid: String? = nil) -> SpokenAudio {
        SpokenAudio(requestID: rid, words: words, pcm: Data(count: 4), sampleRate: 24_000)
    }

    func testPlaysInRequestOrderEvenIfFetchesResolveOutOfOrder() {
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. Two. "), now: 0.1)
        co.pump()
        XCTAssertEqual(synth.fetches.count, 2)
        synth.fetches[1].completion(.success([audio([WordTiming(text: "Two.", start: 0, end: 0.4)])]))
        XCTAssertTrue(synth.played.isEmpty)                  // head not ready yet
        synth.fetches[0].completion(.success([audio([WordTiming(text: "One.", start: 0, end: 0.4)])]))
        XCTAssertEqual(synth.played.count, 1)
        XCTAssertEqual(synth.played[0].words.first?.text, "One.")
        synth.playCallbacks[0].onStarted()
        XCTAssertEqual(d.tick(now: 5.1).word, "One.")        // director got speechStarted
        synth.playCallbacks[0].onFinished()
        XCTAssertEqual(synth.played.count, 2)                // second sentence follows
    }

    func testFetchFailureReportsAndPlaysNext() {
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. Two. "), now: 0.1)
        co.pump()
        synth.fetches[0].completion(.failure(NSError(domain: "t", code: 1)))
        synth.fetches[1].completion(.success([audio([WordTiming(text: "Two.", start: 0, end: 0.4)])]))
        XCTAssertEqual(synth.played.count, 1)
        XCTAssertEqual(synth.played[0].words.first?.text, "Two.")
        // Director shows sentence one as paced fallback before the timeline:
        XCTAssertEqual(d.tick(now: 5.0).word, "One.")
    }

    func testPreviousRequestIDsStitchUpToThree() {
        // Note: single-letter words ("A.", "B.") are treated as initials by
        // SentenceChunker and never emitted, so use multi-character sentences.
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "Hello. "), now: 0.1)
        co.pump()
        XCTAssertEqual(synth.fetches.count, 1)
        synth.fetches[0].completion(.success([audio([WordTiming(text: "Hello.", start: 0, end: 0.1)], rid: "x1")]))
        d.handle(.textDelta(run: "r", session: "m", text: "World. "), now: 0.2)
        co.pump()
        XCTAssertEqual(synth.fetches[1].prev, ["x1"])
    }

    func testCircuitOpensAfterThreeConsecutiveFailures() {
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. Two. Three. "), now: 0.1)
        co.pump()
        XCTAssertEqual(synth.fetches.count, 2)               // concurrency cap holds the burst
        synth.fetches[0].completion(.failure(NSError(domain: "t", code: 1)))
        synth.fetches[1].completion(.failure(NSError(domain: "t", code: 1)))
        XCTAssertEqual(synth.fetches.count, 3)               // freed slots fetch the third
        synth.fetches[2].completion(.failure(NSError(domain: "t", code: 1)))
        d.handle(.textDelta(run: "r", session: "m", text: "Four. "), now: 0.2)
        co.pump()
        XCTAssertEqual(synth.fetches.count, 3)               // circuit open: no new network calls
        // "Four." was failed straight to the director → it displays via the pacer.
        var words = Set<String>()
        for t in stride(from: 1.0, through: 8.0, by: 0.1) {
            if let w = d.tick(now: t).word { words.insert(w) }
        }
        XCTAssertTrue(words.contains("Four."))
    }

    func testCancelAllStopsPlaybackAndIgnoresStaleCompletions() {
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. "), now: 0.1)
        co.pump()
        co.cancelAll()
        XCTAssertEqual(synth.stopped, 1)
        synth.fetches[0].completion(.success([audio([WordTiming(text: "One.", start: 0, end: 0.4)])]))
        XCTAssertTrue(synth.played.isEmpty)                  // stale generation dropped
    }

    func testFetchConcurrencyIsCappedAtTwo() {
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. Two. Three. Four. Five. "), now: 0.1)
        co.pump()
        XCTAssertEqual(synth.fetches.count, 2)               // burst capped, not 5 parallel calls
        synth.fetches[0].completion(.success([audio([WordTiming(text: "One.", start: 0, end: 0.4)])]))
        XCTAssertEqual(synth.fetches.count, 3)               // a slot freed → next fetch starts
        synth.fetches[1].completion(.failure(NSError(domain: "t", code: 429)))
        XCTAssertEqual(synth.fetches.count, 4)               // failure also frees its slot
        XCTAssertEqual(synth.fetches[3].batch[0].text, "Four.")   // strict request order preserved
    }

    func testCancelAllDropsQueuedFetches() {
        let d = makeDirector()
        let synth = FakeSynth()
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { 5 })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m", text: "One. Two. Three. Four. "), now: 0.1)
        co.pump()
        XCTAssertEqual(synth.fetches.count, 2)
        co.cancelAll()
        synth.fetches[0].completion(.success([audio([WordTiming(text: "One.", start: 0, end: 0.4)])]))
        XCTAssertEqual(synth.fetches.count, 2)               // queued fetches discarded, none started
    }

    // A lost playback completion — e.g. AVAudioEngine stops on an audio
    // route/config change mid-buffer, so the player node's `.dataPlayedBack`
    // callback never fires — leaves `playing` set forever. Every later sentence
    // still fetches successfully and is retained in `ready` (each holding PCM),
    // but playback never advances. The backlog grows unbounded with traffic
    // until the process is OOM-killed. This characterizes the crash; once fixed,
    // the final assertion flips to "playback recovers".
    // A lost playback completion — e.g. AVAudioEngine stops on an audio
    // route/config change mid-buffer, so the player node's `.dataPlayedBack`
    // callback never fires — must not strand the pipeline. The per-frame
    // watchdog advances once the current clip has run past its audio length
    // plus a grace margin, so playback recovers and the fetched-but-unplayed
    // backlog drains instead of growing until the process is OOM-killed.
    func testWatchdogRecoversFromLostPlaybackCompletion() {
        let d = makeDirector()
        let synth = FakeSynth()
        var clock: TimeInterval = 0
        let co = SpeechCoordinator(director: d, synth: synth, volume: 1, now: { clock })
        d.handle(.connectionUp, now: 0)
        d.handle(.textDelta(run: "r", session: "m",
                            text: "One. Two. Three. Four. Five. Six. "), now: 0.1)
        co.pump()

        // First sentence plays and starts — but its completion is lost.
        synth.fetches[0].completion(.success([audio([WordTiming(text: "One.", start: 0, end: 0.4)])]))
        XCTAssertEqual(synth.played.count, 1)
        synth.playCallbacks[0].onStarted()
        // (deliberately NO onFinished — the engine never reported playback done)

        // Every remaining sentence fetches successfully as fetch slots free up.
        var i = 1
        while i < synth.fetches.count {
            synth.fetches[i].completion(.success([audio([WordTiming(text: "w", start: 0, end: 0.4)])]))
            i += 1
        }
        XCTAssertEqual(synth.fetches.count, 6, "all six sentences were fetched")

        // Before the clip's deadline, the pipeline correctly keeps waiting.
        clock = 1.0
        co.pump()
        XCTAssertEqual(synth.played.count, 1, "must not cut a clip short before its deadline")

        // Past the audio length + grace, the watchdog advances and playback resumes.
        clock = 5.0
        co.pump()
        XCTAssertEqual(synth.played.count, 2, "watchdog recovered the stalled pipeline")
    }
}
