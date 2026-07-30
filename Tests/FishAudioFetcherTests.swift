import XCTest

final class FishAudioFetcherTests: XCTestCase {
    private func config(speed: Double = 1.0) -> SpeechConfig {
        var cfg = SpeechConfig()
        cfg.provider = .fish
        cfg.speed = speed
        cfg.fish.apiKey = "fk"
        cfg.fish.referenceId = "ref123"
        cfg.fish.model = "s2.1-pro"
        cfg.fish.latency = "balanced"
        cfg.fish.temperature = 0.6
        return cfg
    }

    func testMakeRequestShape() throws {
        let req = FishAudioFetcher.makeRequest(text: "Ciao.", config: config())
        XCTAssertEqual(req.url?.absoluteString,
                       "https://api.fish.audio/v1/tts/stream/with-timestamp")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer fk")
        // fish takes the model as a header, not a body field.
        XCTAssertEqual(req.value(forHTTPHeaderField: "model"), "s2.1-pro")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(req.httpBody)) as? [String: Any])
        XCTAssertEqual(body["text"] as? String, "Ciao.")
        XCTAssertEqual(body["reference_id"] as? String, "ref123")
        XCTAssertEqual(body["format"] as? String, "pcm")
        XCTAssertEqual(body["sample_rate"] as? Int, 24_000)
        XCTAssertEqual(body["latency"] as? String, "balanced")
        XCTAssertEqual(body["temperature"] as? Double, 0.6)
        XCTAssertNil(body["model"])
        let prosody = try XCTUnwrap(body["prosody"] as? [String: Any])
        XCTAssertEqual(prosody["speed"] as? Double, 1.0)
    }

    func testSpeedIsClampedToFishRange() throws {
        for (input, expected) in [(0.1, 0.5), (3.0, 2.0), (1.5, 1.5)] {
            let req = FishAudioFetcher.makeRequest(text: "x", config: config(speed: input))
            let body = try XCTUnwrap(
                JSONSerialization.jsonObject(with: XCTUnwrap(req.httpBody)) as? [String: Any])
            let prosody = try XCTUnwrap(body["prosody"] as? [String: Any])
            XCTAssertEqual(prosody["speed"] as? Double, expected)
        }
    }

    /// Two 16-bit samples per chunk, base64'd the way fish sends them.
    ///
    /// NOTE: this prefixes `data: ` onto *every* line of an event, not just its
    /// first. The multi-line JSON literals below are written across several
    /// source lines purely for readability, but Swift multi-line string
    /// literals embed real `\n`s — a single "data: " prefix on the whole event
    /// would leave the continuation lines unprefixed, and `events(in:)`
    /// (correctly, per the SSE spec — see `testMultiLineDataPayloadsAreJoined`)
    /// only keeps lines that start with `data:`, silently truncating the JSON
    /// to its first line. Prefixing every line reconstructs the payload the
    /// way fish actually frames a multi-line `data:` event.
    private func sse(_ events: [String]) -> Data {
        Data(events.map { event in
            event.split(separator: "\n", omittingEmptySubsequences: true)
                .map { "data: \($0)" }
                .joined(separator: "\n")
        }.joined(separator: "\n\n").utf8)
    }

    private var chunkA: String { Data([0x01, 0x00, 0x02, 0x00]).base64EncodedString() }
    private var chunkB: String { Data([0x03, 0x00, 0x04, 0x00]).base64EncodedString() }

    func testParseResponseConcatenatesAudioAndMapsWords() throws {
        let body = sse([
            """
            {"audio_base64": "\(chunkA)", "chunk_seq": 0, "chunk_audio_offset_sec": 0.0,
             "content": "Hi there.",
             "alignment": {"audio_duration": 0.4,
                           "segments": [{"text": "Hi", "start": 0.0, "end": 0.2}]}}
            """,
            """
            {"audio_base64": "\(chunkB)", "chunk_seq": 0, "chunk_audio_offset_sec": 0.0,
             "content": "Hi there.",
             "alignment": {"audio_duration": 0.4,
                           "segments": [{"text": "Hi", "start": 0.0, "end": 0.2},
                                        {"text": "there", "start": 0.2, "end": 0.4}]}}
            """,
        ])
        let clips = try FishAudioFetcher.parseResponse(
            body, batch: [SpeechRequest(id: 1, text: "Hi there.")])
        XCTAssertEqual(clips.count, 1)
        // Audio from both events, in arrival order.
        XCTAssertEqual(clips[0].pcm, Data([0x01, 0x00, 0x02, 0x00, 0x03, 0x00, 0x04, 0x00]))
        // The later snapshot REPLACED the earlier one (2 segments, not 3).
        XCTAssertEqual(clips[0].words.count, 2)
        // Our punctuation survives: fish's segment text is stripped.
        XCTAssertEqual(clips[0].words.map(\.text), ["Hi", "there."])
        XCTAssertEqual(clips[0].sampleRate, 24_000)
        XCTAssertFalse(clips[0].envelope.isEmpty)
        XCTAssertNil(clips[0].requestID)   // fish has no request-stitching id
    }

    func testChunkOffsetsMakeTimesAbsolute() throws {
        let body = sse([
            """
            {"audio_base64": "\(chunkA)", "chunk_seq": 0, "chunk_audio_offset_sec": 0.0,
             "alignment": {"audio_duration": 0.2,
                           "segments": [{"text": "One", "start": 0.0, "end": 0.2}]}}
            """,
            """
            {"audio_base64": "\(chunkB)", "chunk_seq": 1, "chunk_audio_offset_sec": 0.5,
             "alignment": {"audio_duration": 0.2,
                           "segments": [{"text": "Two", "start": 0.0, "end": 0.2}]}}
            """,
        ])
        let clips = try FishAudioFetcher.parseResponse(
            body, batch: [SpeechRequest(id: 1, text: "One Two")])
        XCTAssertEqual(clips[0].words[1].start, 0.5, accuracy: 0.0001)
        XCTAssertEqual(clips[0].words[1].end, 0.7, accuracy: 0.0001)
    }

    func testBatchIsSplitIntoOneClipPerSentence() throws {
        let body = sse([
            """
            {"audio_base64": "\(Data(count: 48_000).base64EncodedString())",
             "chunk_seq": 0, "chunk_audio_offset_sec": 0.0,
             "alignment": {"audio_duration": 1.0,
                           "segments": [{"text": "One", "start": 0.0, "end": 0.4},
                                        {"text": "Two", "start": 0.5, "end": 1.0}]}}
            """,
        ])
        let clips = try FishAudioFetcher.parseResponse(body, batch: [
            SpeechRequest(id: 1, text: "One."),
            SpeechRequest(id: 2, text: "Two."),
        ])
        XCTAssertEqual(clips.count, 2)
        XCTAssertEqual(clips[0].words.map(\.text), ["One."])
        XCTAssertEqual(clips[1].words.map(\.text), ["Two."])
        // Rebased relative to clip 1's own first sample, not to 0: the splitter
        // (Task 2/4c, unchanged here) keeps a fixed lead-in before a piece's
        // first word, clamped by the previous piece's tail-cut end. Here the
        // 0.1s inter-word gap (0.4→0.5) is narrower than lead-in+tail-cut
        // (0.03+0.08=0.11s), so only 0.02s of lead-in survives the clamp.
        XCTAssertEqual(clips[1].words[0].start, 0.02, accuracy: 0.0001)
    }

    func testMultiLineDataPayloadsAreJoined() throws {
        let json = """
        {"audio_base64": "\(chunkA)", "chunk_seq": 0,
         "alignment": {"audio_duration": 0.2,
                       "segments": [{"text": "Hi", "start": 0.0, "end": 0.2}]}}
        """
        // One SSE event whose JSON is spread over several `data:` lines.
        let body = Data(json.split(separator: "\n")
            .map { "data: \($0)" }.joined(separator: "\n").utf8)
        let clips = try FishAudioFetcher.parseResponse(
            body, batch: [SpeechRequest(id: 1, text: "Hi")])
        XCTAssertEqual(clips[0].words.map(\.text), ["Hi"])
    }

    func testEmptyBodyThrows() {
        XCTAssertThrowsError(try FishAudioFetcher.parseResponse(
            Data(), batch: [SpeechRequest(id: 1, text: "Hi")]))
    }

    func testAudioWithoutAlignmentThrows() {
        let body = sse([#"{"audio_base64": "\#(chunkA)", "chunk_seq": 0}"#])
        XCTAssertThrowsError(try FishAudioFetcher.parseResponse(
            body, batch: [SpeechRequest(id: 1, text: "Hi")]))
    }

    func testGarbageEventsAreSkippedRatherThanFatal() throws {
        let body = sse([
            "not json at all",
            """
            {"audio_base64": "\(chunkA)", "chunk_seq": 0,
             "alignment": {"audio_duration": 0.2,
                           "segments": [{"text": "Hi", "start": 0.0, "end": 0.2}]}}
            """,
        ])
        let clips = try FishAudioFetcher.parseResponse(
            body, batch: [SpeechRequest(id: 1, text: "Hi")])
        XCTAssertEqual(clips[0].words.map(\.text), ["Hi"])
    }
}
