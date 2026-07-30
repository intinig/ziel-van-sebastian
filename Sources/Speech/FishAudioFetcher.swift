import Foundation

/// fish.audio TTS: one HTTP request per batch against the timestamped SSE
/// endpoint, ~3-7x cheaper than ElevenLabs. Request building and response
/// parsing are static and unit-tested; the network glue is verified by hand.
///
/// fish has no `previous_request_ids` equivalent, so cross-request continuity
/// does not exist here — continuity comes from batching several sentences into
/// one request (see SpeechCoordinator) and from holding every generation
/// parameter identical across calls.
/// Conformance to `TTSFetching` is added in Task 7, together with `fetch`.
public final class FishAudioFetcher {
    static let sampleRate = 24_000.0

    private let config: SpeechConfig
    private let session: URLSession

    public init(config: SpeechConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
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
}
