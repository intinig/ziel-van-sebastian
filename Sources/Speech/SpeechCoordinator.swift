import Foundation
import os

/// Main-thread pipeline between the Director's sentence outbox and the
/// synthesizer: fetches pipeline in parallel, playback stays strictly ordered.
public final class SpeechCoordinator {
    public var volume: Double

    /// Batch composition is invisible from outside: a reply that restarts its
    /// pacing every sentence and one that batches correctly differ only in how
    /// they sound, so the dispatch log below is the only way to measure it.
    ///
    /// Dispatch logs at `.debug`, not `.info`, because xctest surfaces os_log
    /// output: at `.info` all 43 dispatches in the suite print during
    /// `make test` and the output stops being pristine.
    ///
    /// `.debug` is not persisted by default, so `log show` after the fact may
    /// return nothing. Capture it live instead, started BEFORE the app:
    ///   /usr/bin/log stream --level debug \
    ///     --predicate 'subsystem == "com.gintini.ZielVanSebastian"'
    /// (`/usr/bin/log` in full — a shell function named `log` shadows it.)
    private let log = Logger(subsystem: "com.gintini.ZielVanSebastian", category: "speech")

    /// ElevenLabs caps concurrent requests per tier (free tier = 2). Fetching
    /// far ahead buys nothing anyway — playback is serial — so stay at the floor.
    private static let maxConcurrentFetches = 2

    /// Sentences coalesced into one request. Batching is what buys prosody
    /// continuity — one request is one generation — but a bigger batch takes
    /// longer to synthesize, and if a batch outlasts the audio playing ahead of
    /// it, playback gaps mid-reply. Four is the starting bound on that.
    private static let maxBatchSentences = 4

    /// Hold sentences back only while at least this much audio is in hand. Must
    /// exceed the time to synthesize a full batch, or the pipeline dispatches too
    /// late and playback gaps mid-reply. Conservative on purpose; tuned by ear.
    private static let dispatchFloorSeconds: TimeInterval = 1.5

    /// If a clip runs past its own audio length by this margin without the synth
    /// reporting completion, assume the completion was lost — e.g. AVAudioEngine
    /// stopped mid-buffer on an audio route/config change, so `.dataPlayedBack`
    /// never fired — and advance anyway. Without this, one lost completion
    /// strands `playing` forever and the fetched-but-unplayed backlog grows
    /// until the process is OOM-killed.
    private static let playbackWatchdogGrace: TimeInterval = 2.0

    private let director: Director
    private let synth: SpeechSynthesizing
    private let now: () -> TimeInterval
    private var fetchQueue: [SpeechRequest] = []  // accepted, waiting for a fetch slot
    private var inFlightFetches = 0
    private var awaitingPlay: [Int] = []          // request ids in arrival order
    private var ready: [Int: SpokenAudio] = [:]   // fetched, not yet played
    private var playing: Int?
    private var playingStartedAt: TimeInterval?   // when the current clip began (watchdog)
    private var playingClipSeconds: TimeInterval = 0 // duration of the current clip alone
    private var playingDeadline: TimeInterval = 0 // audio length + grace, relative to start
    private var previousRequestIDs: [String] = [] // best-effort continuity stitching
    private var generation = 0                    // cancelAll() invalidates callbacks
    private var consecutiveFailures = 0
    private var circuitOpen = false               // bad key/voice/network: stop hammering the API

    public init(director: Director, synth: SpeechSynthesizing,
                volume: Double, now: @escaping () -> TimeInterval) {
        self.director = director
        self.synth = synth
        self.volume = volume
        self.now = now
    }

    /// Called once per frame tick (main thread), after director.tick.
    public func pump() {
        serviceWatchdog()
        for req in director.takeSpeechRequests() {
            if circuitOpen {
                // Spec: invalid key/voice → log once (done when the circuit
                // opened), speech effectively disabled; instant pacer fallback.
                director.speechFailed(id: req.id, now: now())
                continue
            }
            awaitingPlay.append(req.id)
            fetchQueue.append(req)
        }
        startFetchesWithinCap()
        playNextIfReady()
    }

    /// Connection lost / reset: drop everything, silence the speaker.
    /// Also re-arms the failure circuit — a reconnect is a fresh start.
    public func cancelAll() {
        generation += 1
        fetchQueue.removeAll()
        inFlightFetches = 0
        awaitingPlay.removeAll()
        ready.removeAll()
        playing = nil
        playingStartedAt = nil
        playingClipSeconds = 0
        consecutiveFailures = 0
        circuitOpen = false
        synth.stopPlayback()
    }

    /// Recover from a lost playback completion: if the current clip has run past
    /// its audio length + grace and the synth still hasn't reported it finished,
    /// treat it as done so the pipeline drains instead of stranding `playing`.
    private func serviceWatchdog() {
        guard let id = playing, let startedAt = playingStartedAt,
              now() - startedAt > playingDeadline else { return }
        NSLog("speech: playback watchdog fired for id %d — advancing past a lost completion", id)
        synth.stopPlayback()
        playing = nil
        playingStartedAt = nil
        playingClipSeconds = 0
        director.speechFinished(id: id, now: now())
        playNextIfReady()
    }

    private func startFetchesWithinCap() {
        if circuitOpen {
            // A burst still queued behind the cap when the circuit opened:
            // fall back now so the display never waits on dead requests.
            for req in fetchQueue {
                awaitingPlay.removeAll { $0 == req.id }
                director.speechFailed(id: req.id, now: now())
            }
            fetchQueue.removeAll()
            return
        }
        while inFlightFetches < Self.maxConcurrentFetches, !fetchQueue.isEmpty {
            guard let take = nextBatchSize() else { return }   // nil = accumulate
            let batch = Array(fetchQueue.prefix(take))
            fetchQueue.removeFirst(take)
            inFlightFetches += 1
            // privacy: .public throughout — the default redacts every dynamic
            // value to <private>, which would make this log useless for
            // measuring. None of it is sensitive; sentence text is not logged.
            log.debug("""
                dispatch \(take, privacy: .public) sentence(s), \
                \(self.fetchQueue.count, privacy: .public) still queued, \
                buffered \(self.bufferedAudioSeconds(), format: .fixed(precision: 2), privacy: .public)s, \
                inFlight \(self.inFlightFetches, privacy: .public)
                """)
            let gen = generation
            let ids = batch.map(\.id)
            synth.fetch(batch, previousRequestIDs: previousRequestIDs) { [weak self] result in
                self?.fetchCompleted(ids: ids, generation: gen, result: result)
            }
        }
    }

    /// How many queued sentences to send now, or nil to accumulate.
    ///
    /// One request covering several sentences is one generation, which is what
    /// buys prosody continuity. But dispatching the instant a slot frees never
    /// accumulates anything: real streamed deltas deliver one sentence at a
    /// time, so the queue drains as fast as it fills (measured: 0 of 10 deltas
    /// closed two sentences). So sentences are deliberately held back — but only
    /// while there is audio in hand to cover the wait.
    private func nextBatchSize() -> Int? {
        // Nothing audible: dispatch one immediately. Protects time-to-first-audio
        // at the start of a reply, and guarantees we can never sit on a queued
        // sentence while the speaker is silent.
        if playing == nil, ready.isEmpty, inFlightFetches == 0 { return 1 }
        // Buffer full — nothing is gained by waiting longer.
        if fetchQueue.count >= Self.maxBatchSentences { return Self.maxBatchSentences }
        // Running dry with nothing on the way: send what we have before it gaps.
        // The in-flight guard matters — at the start of a reply no audio is
        // playing yet, so buffered time is 0 while a fetch is still inbound;
        // without this guard that would dispatch immediately and never batch.
        if inFlightFetches == 0, bufferedAudioSeconds() < Self.dispatchFloorSeconds {
            return min(Self.maxBatchSentences, fetchQueue.count)
        }
        return nil
    }

    /// Audio still available to play: the unplayed tail of the current clip plus
    /// every fetched-but-unplayed clip.
    private func bufferedAudioSeconds() -> TimeInterval {
        var total = ready.values.reduce(0.0) { $0 + Self.clipSeconds($1) }
        if playing != nil, let startedAt = playingStartedAt {
            total += max(0, playingClipSeconds - (now() - startedAt))
        }
        return total
    }

    private static func clipSeconds(_ audio: SpokenAudio) -> TimeInterval {
        guard audio.sampleRate > 0 else { return 0 }
        return Double(audio.pcm.count / 2) / audio.sampleRate
    }

    private func fetchCompleted(ids: [Int], generation gen: Int,
                                result: Result<[SpokenAudio], Error>) {
        guard gen == generation else { return }
        inFlightFetches -= 1
        switch result {
        case .success(let clips) where clips.count == ids.count:
            consecutiveFailures = 0
            for (id, audio) in zip(ids, clips) {
                ready[id] = audio
                if let rid = audio.requestID {
                    previousRequestIDs = Array((previousRequestIDs + [rid]).suffix(3))
                }
            }
        case .success(let clips):
            // Pairing the wrong clip to a sentence would make the face say one
            // thing and the voice another, so treat it as a failed batch.
            NSLog("speech: batch returned %d clips for %d sentences — failing the batch",
                  clips.count, ids.count)
            failBatch(ids)
        case .failure:
            failBatch(ids)
        }
        startFetchesWithinCap()
        playNextIfReady()
    }

    /// One batch is one API call, so it counts once against the circuit breaker
    /// even though it strands several sentences.
    private func failBatch(_ ids: [Int]) {
        consecutiveFailures += 1
        if consecutiveFailures >= 3 && !circuitOpen {
            circuitOpen = true
            NSLog("speech: %d consecutive TTS failures — display-only until reconnect",
                  consecutiveFailures)
        }
        for id in ids {
            awaitingPlay.removeAll { $0 == id }
            director.speechFailed(id: id, now: now())
        }
    }

    private func playNextIfReady() {
        guard playing == nil,
              let head = awaitingPlay.first,
              let audio = ready[head] else { return }
        awaitingPlay.removeFirst()
        ready[head] = nil
        playing = head
        playingStartedAt = now()
        playingClipSeconds = Self.clipSeconds(audio)
        playingDeadline = playingClipSeconds + Self.playbackWatchdogGrace
        let gen = generation
        synth.play(audio, volume: volume,
            onStarted: { [weak self] in
                guard let self, gen == self.generation, self.playing == head else { return }
                self.director.speechStarted(id: head, words: audio.words,
                                            envelope: audio.envelope, envelopeRate: audio.envelopeRate,
                                            now: self.now())
            },
            onFinished: { [weak self] in
                guard let self, gen == self.generation, self.playing == head else { return }
                self.playing = nil
                self.playingStartedAt = nil
                self.playingClipSeconds = 0
                self.director.speechFinished(id: head, now: self.now())
                self.playNextIfReady()
            })
    }
}
