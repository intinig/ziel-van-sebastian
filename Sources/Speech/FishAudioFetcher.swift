import Foundation

/// fish.audio TTS: one HTTP request per batch against the timestamped SSE
/// endpoint, ~3-7x cheaper than ElevenLabs. Request building and response
/// parsing are static and unit-tested; the network glue is verified by hand.
///
/// fish has no `previous_request_ids` equivalent, so cross-request continuity
/// does not exist here — continuity comes from batching several sentences into
/// one request (see SpeechCoordinator) and from holding every generation
/// parameter identical across calls.
public final class FishAudioFetcher: TTSFetching {
    static let sampleRate = 24_000.0

    private let config: SpeechConfig
    private let session: URLSession

    public init(config: SpeechConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    private struct TimestampEvent: Decodable {
        let audioBase64: String?
        let alignment: Alignment?
        let chunkSeq: Int?
        let chunkAudioOffsetSec: Double?

        struct Alignment: Decodable {
            let segments: [Segment]
            struct Segment: Decodable {
                let text: String
                let start: Double
                let end: Double
            }
        }

        enum CodingKeys: String, CodingKey {
            case audioBase64 = "audio_base64"
            case alignment
            case chunkSeq = "chunk_seq"
            case chunkAudioOffsetSec = "chunk_audio_offset_sec"
        }
    }

    /// Splits an SSE body into event payloads. Events are separated by a blank
    /// line; several `data:` lines within one event are joined with a newline,
    /// per the SSE spec.
    static func events(in body: Data) -> [Data] {
        guard let text = String(data: body, encoding: .utf8) else { return [] }
        // Normalize CRLF framing (valid per the SSE spec, and several server
        // libraries' default) to LF before splitting on blank lines, or a
        // `\r\n\r\n`-separated body finds no block boundary at all and every
        // event silently merges into one undecodable payload.
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var out: [Data] = []
        for block in normalized.components(separatedBy: "\n\n") {
            let payload = block
                .split(separator: "\n", omittingEmptySubsequences: true)
                .filter { $0.hasPrefix("data:") }
                .map { $0.dropFirst("data:".count).trimmingCharacters(in: .whitespacesAndNewlines) }
                .joined(separator: "\n")
            if !payload.isEmpty, payload != "[DONE]" { out.append(Data(payload.utf8)) }
        }
        return out
    }

    static func makeRequest(text: String, config: SpeechConfig) -> URLRequest {
        var req = URLRequest(
            url: URL(string: "https://api.fish.audio/v1/tts/stream/with-timestamp")!)
        req.httpMethod = "POST"
        // URLSession treats this as an idle-between-packets limit, so it is safe
        // for a streamed (SSE) response.
        req.timeoutInterval = 10
        req.setValue("Bearer \(config.fish.apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue(config.fish.model, forHTTPHeaderField: "model")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "text": text,
            "reference_id": config.fish.referenceId,
            "format": "pcm",
            "sample_rate": Int(sampleRate),
            "latency": config.fish.latency,
            "temperature": config.fish.temperature,
            "prosody": ["speed": min(2.0, max(0.5, config.speed))],
        ]
        req.httpBody = try! JSONSerialization.data(withJSONObject: body)
        return req
    }

    static func parseResponse(_ data: Data, batch: [SpeechRequest]) throws -> [SpokenAudio] {
        var pcm = Data()
        // chunk_seq → the latest cumulative alignment snapshot for that chunk.
        var snapshots: [Int: (segments: [TimestampEvent.Alignment.Segment], offset: Double)] = [:]

        for raw in events(in: data) {
            guard let ev = try? JSONDecoder().decode(TimestampEvent.self, from: raw) else {
                continue   // a malformed event is not worth losing the whole reply over
            }
            if let b64 = ev.audioBase64, let chunk = Data(base64Encoded: b64) {
                pcm.append(chunk)
            }
            if let a = ev.alignment {
                // fish sends a cumulative snapshot per chunk: replace, never
                // append, or every word would be duplicated.
                // `?? 0` assumes a single chunk when chunk_seq is absent;
                // several real chunks all missing chunk_seq would collapse
                // onto that one key, last write winning over the rest.
                snapshots[ev.chunkSeq ?? 0] = (a.segments, ev.chunkAudioOffsetSec ?? 0)
            }
        }
        guard !pcm.isEmpty else { throw TTSError.malformedResponse }

        var timings: [WordTiming] = []
        for (_, snap) in snapshots.sorted(by: { $0.key < $1.key }) {
            for seg in snap.segments {
                timings.append(WordTiming(text: seg.text,
                                          start: seg.start + snap.offset,
                                          end: seg.end + snap.offset))
            }
        }

        let tokenLists = batch.map { AlignmentMapper.tokens($0.text) }
        // fish's segment text is punctuation- and apostrophe-stripped, so only
        // its timings are used; the displayed text stays ours.
        let words = AlignmentMapper.reconcile(timings,
                                              displayTokens: tokenLists.flatMap { $0 })
        guard !words.isEmpty else { throw TTSError.malformedResponse }

        let envelope = AmplitudeEnvelope.from(pcm: pcm, sampleRate: sampleRate, rate: 60)
        let whole = SpokenAudio(requestID: nil, words: words, pcm: pcm,
                                sampleRate: sampleRate, envelope: envelope, envelopeRate: 60)
        return SpokenAudioSplitter.split(whole, tokenCounts: tokenLists.map(\.count))
    }

    public func fetch(_ batch: [SpeechRequest], previousRequestIDs: [String],
                      completion: @escaping (Result<[SpokenAudio], Error>) -> Void) {
        func finish(_ r: Result<[SpokenAudio], Error>) {
            DispatchQueue.main.async { completion(r) }
        }
        guard !batch.isEmpty else {
            finish(.failure(TTSError.malformedResponse))
            return
        }
        // previousRequestIDs is deliberately unused: fish has no cross-request
        // conditioning. Continuity comes from the batch itself.
        let text = batch.map(\.text).joined(separator: " ")
        let task = session.dataTask(with: Self.makeRequest(text: text, config: config)) {
            data, response, error in
            if let error {
                finish(.failure(error))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                finish(.failure(TTSError.malformedResponse))
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                if http.statusCode == 402 {
                    NSLog("speech: fish.audio returned 402 — the account is out of credit")
                } else {
                    NSLog("speech: fish.audio request failed with HTTP %d", http.statusCode)
                }
                finish(.failure(TTSError.httpStatus(http.statusCode)))
                return
            }
            do {
                finish(.success(try Self.parseResponse(data ?? Data(), batch: batch)))
            } catch {
                finish(.failure(error))
            }
        }
        task.resume()
    }
}
