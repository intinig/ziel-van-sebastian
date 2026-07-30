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
}
