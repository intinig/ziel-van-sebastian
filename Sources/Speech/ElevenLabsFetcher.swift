import Foundation

/// Real synthesizer: ElevenLabs with-timestamps over URLSession. Kept thin —
/// request building and response parsing are static and unit-tested; the
/// network glue is verified manually (`make run`). Playback lives in
/// AudioPlayback, shared across providers.
public final class ElevenLabsFetcher: TTSFetching {
    private static let sampleRate = 24_000.0

    private let config: SpeechConfig
    private let session: URLSession

    public init(config: SpeechConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    private struct ResponseBody: Decodable {
        let audioBase64: String
        let alignment: ElevenLabsAlignment?
        enum CodingKeys: String, CodingKey {
            case audioBase64 = "audio_base64"
            case alignment
        }
    }

    static func makeRequest(text: String, previousRequestIDs: [String], config: SpeechConfig) -> URLRequest {
        var comps = URLComponents(string: "https://api.elevenlabs.io/v1/text-to-speech/\(config.elevenlabs.voiceId)/with-timestamps")!
        comps.queryItems = [URLQueryItem(name: "output_format", value: "pcm_24000")]
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue(config.elevenlabs.apiKey, forHTTPHeaderField: "xi-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "text": text,
            "model_id": config.elevenlabs.modelId,
            "voice_settings": ["speed": config.speed],
        ]
        if let lang = config.elevenlabs.languageCode { body["language_code"] = lang }
        if !previousRequestIDs.isEmpty { body["previous_request_ids"] = previousRequestIDs }
        req.httpBody = try! JSONSerialization.data(withJSONObject: body)
        return req
    }

    static func parseResponse(_ data: Data, requestID: String?,
                              batch: [SpeechRequest]) throws -> [SpokenAudio] {
        guard let body = try? JSONDecoder().decode(ResponseBody.self, from: data),
              let pcm = Data(base64Encoded: body.audioBase64), !pcm.isEmpty,
              let alignment = body.alignment
        else { throw TTSError.malformedResponse }
        let tokenLists = batch.map { AlignmentMapper.tokens($0.text) }
        // Route through reconcile even though ElevenLabs' characters come from
        // our own text: it makes the word list exactly one entry per token,
        // which is what SpokenAudioSplitter needs to cut a batch apart.
        let words = AlignmentMapper.reconcile(AlignmentMapper.words(from: alignment),
                                              displayTokens: tokenLists.flatMap { $0 })
        guard !words.isEmpty else { throw TTSError.malformedResponse }
        let envelope = AmplitudeEnvelope.from(pcm: pcm, sampleRate: sampleRate, rate: 60)
        let whole = SpokenAudio(requestID: requestID, words: words, pcm: pcm,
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
        // One request covering several sentences is one generation, so prosody
        // carries across them — real continuity, unlike previous_request_ids.
        let text = batch.map(\.text).joined(separator: " ")
        let urlReq = Self.makeRequest(text: text, previousRequestIDs: previousRequestIDs,
                                      config: config)
        let task = session.dataTask(with: urlReq) { data, response, error in
            if let error {
                finish(.failure(error))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                finish(.failure(TTSError.malformedResponse))
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                NSLog("speech: TTS request failed with HTTP %d", http.statusCode)
                finish(.failure(TTSError.httpStatus(http.statusCode)))
                return
            }
            do {
                let requestID = http.value(forHTTPHeaderField: "request-id")
                finish(.success(try Self.parseResponse(data ?? Data(), requestID: requestID,
                                                       batch: batch)))
            } catch {
                finish(.failure(error))
            }
        }
        task.resume()
    }
}
