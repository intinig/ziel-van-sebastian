import XCTest

final class ConfigTests: XCTestCase {
    func testDefaults() {
        let c = ZielConfig()
        XCTAssertEqual(c.gateway.url, "ws://127.0.0.1:18789")
        XCTAssertEqual(c.pacing.baseMs, 280)
        XCTAssertEqual(c.behavior.dozeAfterSeconds, 600)
        // look is now a pure overlay: empty by default, values come from the theme.
        XCTAssertEqual(c.look, LookConfig())
        XCTAssertNil(c.look.theme)
        XCTAssertNil(c.look.idleTint)
        XCTAssertNil(c.look.shader)
    }

    func testPartialJSONMergesWithDefaults() throws {
        let json = #"{"gateway":{"token":"sek"},"pacing":{"baseMs":200}}"#
        let c = try ZielConfig.decode(Data(json.utf8))
        XCTAssertEqual(c.gateway.token, "sek")
        XCTAssertEqual(c.gateway.url, "ws://127.0.0.1:18789")   // default survives
        XCTAssertEqual(c.pacing.baseMs, 200)
        XCTAssertEqual(c.pacing.perCharMs, 60)                  // default survives
    }

    func testMissingFileGivesDefaults() {
        let c = ZielConfig.load(from: URL(fileURLWithPath: "/nonexistent/nope.json"))
        XCTAssertEqual(c, ZielConfig())
    }

    func testInvalidJSONGivesDefaults() throws {
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent("ziel-bad-\(UUID().uuidString).json")
        try Data("not json{{{".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(ZielConfig.load(from: url), ZielConfig())
    }

    func testLookOverlayDecodesOnlyPresentKeys() throws {
        let json = "{\"look\":{\"theme\":\"classic\",\"idleTint\":\"#ff0000\",\"shader\":{\"scanlineIntensity\":0.99}}}"
        let c = try ZielConfig.decode(Data(json.utf8))
        XCTAssertEqual(c.look.theme, "classic")
        XCTAssertEqual(c.look.idleTint, "#ff0000")
        XCTAssertEqual(c.look.shader?.scanlineIntensity, 0.99)
        XCTAssertNil(c.look.shader?.persistence)    // absent key stays nil
        XCTAssertNil(c.look.thinkingTint)           // absent key stays nil
    }

    func testLookOverlayResolvesAgainstTheme() throws {
        let json = "{\"look\":{\"shader\":{\"scanlineIntensity\":0.99}}}"
        let c = try ZielConfig.decode(Data(json.utf8))
        let r = try ResolvedLook.resolve(c.look)    // default theme: hello
        XCTAssertEqual(r.shader.scanlineIntensity, 0.99, accuracy: 0.0001)
        XCTAssertEqual(r.shader.persistence, 0.82, accuracy: 0.0001)  // theme survives
        XCTAssertEqual(r.idleTint, "#8a877c")                          // theme survives
    }

    func testSpeechConfigDecodesNestedProviderBlocks() throws {
        let json = """
        {"speech": {"enabled": true, "provider": "fish", "speed": 1.1, "volume": 0.8,
                    "elevenlabs": {"apiKey": "el-key", "voiceId": "v1"},
                    "fish": {"apiKey": "fish-key", "referenceId": "ref1",
                             "model": "s2.1-pro-free", "latency": "low",
                             "temperature": 0.4}}}
        """
        let cfg = try JSONDecoder().decode(ZielConfig.self, from: Data(json.utf8))
        XCTAssertEqual(cfg.speech.provider, .fish)
        XCTAssertEqual(cfg.speech.speed, 1.1)
        XCTAssertEqual(cfg.speech.volume, 0.8)
        XCTAssertEqual(cfg.speech.elevenlabs.apiKey, "el-key")
        XCTAssertEqual(cfg.speech.elevenlabs.voiceId, "v1")
        XCTAssertEqual(cfg.speech.elevenlabs.modelId, "eleven_flash_v2_5")  // default kept
        XCTAssertEqual(cfg.speech.fish.apiKey, "fish-key")
        XCTAssertEqual(cfg.speech.fish.referenceId, "ref1")
        XCTAssertEqual(cfg.speech.fish.model, "s2.1-pro-free")
        XCTAssertEqual(cfg.speech.fish.latency, "low")
        XCTAssertEqual(cfg.speech.fish.temperature, 0.4)
    }

    /// A typo in `provider` must not fail the whole config load — that would
    /// take the gateway token down with it.
    func testUnknownProviderFallsBackToDefault() throws {
        let json = #"{"speech": {"provider": "elevenlabz"}}"#
        let cfg = try JSONDecoder().decode(ZielConfig.self, from: Data(json.utf8))
        XCTAssertEqual(cfg.speech.provider, SpeechConfig().provider)
    }

    func testSpeechConfigDefaults() throws {
        let cfg = SpeechConfig()
        XCTAssertFalse(cfg.enabled)
        XCTAssertEqual(cfg.provider, .elevenlabs)   // Task 8 flips this to .fish
        XCTAssertEqual(cfg.speed, 1.0)
        XCTAssertEqual(cfg.volume, 1.0)
        XCTAssertEqual(cfg.elevenlabs.apiKey, "")
        XCTAssertEqual(cfg.elevenlabs.voiceId, "")
        XCTAssertEqual(cfg.elevenlabs.modelId, "eleven_flash_v2_5")
        XCTAssertNil(cfg.elevenlabs.languageCode)
        XCTAssertEqual(cfg.fish.apiKey, "")
        XCTAssertEqual(cfg.fish.referenceId, "")
        XCTAssertEqual(cfg.fish.model, "s2.1-pro")
        XCTAssertEqual(cfg.fish.latency, "balanced")
        XCTAssertEqual(cfg.fish.temperature, 0.6)
    }

    func testSpeechConfigDecodes() throws {
        let json = """
        {"speech": {"enabled": true,
                    "elevenlabs": {"apiKey": "k", "voiceId": "v",
                                   "modelId": "eleven_multilingual_v2", "languageCode": "it"},
                    "speed": 1.1, "volume": 0.8}}
        """
        let cfg = try ZielConfig.decode(Data(json.utf8))
        XCTAssertTrue(cfg.speech.enabled)
        XCTAssertEqual(cfg.speech.elevenlabs.apiKey, "k")
        XCTAssertEqual(cfg.speech.elevenlabs.voiceId, "v")
        XCTAssertEqual(cfg.speech.elevenlabs.modelId, "eleven_multilingual_v2")
        XCTAssertEqual(cfg.speech.elevenlabs.languageCode, "it")
        XCTAssertEqual(cfg.speech.speed, 1.1)
        XCTAssertEqual(cfg.speech.volume, 0.8)
    }

    /// The only coverage for the hand-written `encode(to:)` — nothing in the
    /// app encodes config at runtime. Every field (including both nested
    /// provider blocks) is set to a non-default value so a dropped property
    /// would break equality.
    func testSpeechConfigRoundTripsThroughJSON() throws {
        var cfg = SpeechConfig()
        cfg.enabled = true
        cfg.provider = .fish
        cfg.speed = 1.3
        cfg.volume = 0.7
        cfg.elevenlabs.apiKey = "el-key"
        cfg.elevenlabs.voiceId = "v9"
        cfg.elevenlabs.modelId = "eleven_multilingual_v2"
        cfg.elevenlabs.languageCode = "it"
        cfg.fish.apiKey = "fish-key"
        cfg.fish.referenceId = "ref9"
        cfg.fish.model = "s2.1-pro-free"
        cfg.fish.latency = "low"
        cfg.fish.temperature = 0.9

        let data = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(SpeechConfig.self, from: data)
        XCTAssertEqual(decoded, cfg)
    }

    func testWaveformDefaults() {
        let c = ZielConfig()
        XCTAssertTrue(c.waveform.enabled)
        XCTAssertTrue(c.waveform.ripple.enabled)
        XCTAssertEqual(c.waveform.ripple.strength, 0.10, accuracy: 1e-9)
        XCTAssertEqual(c.waveform.ripple.speed, 2.0, accuracy: 1e-9)
    }

    func testWaveformPartialDecodeKeepsDefaults() throws {
        let json = #"{"waveform":{"ripple":{"strength":0.4}}}"#
        let c = try ZielConfig.decode(Data(json.utf8))
        XCTAssertTrue(c.waveform.enabled)
        XCTAssertTrue(c.waveform.ripple.enabled)
        XCTAssertEqual(c.waveform.ripple.strength, 0.4, accuracy: 1e-9)
        XCTAssertEqual(c.waveform.ripple.speed, 2.0, accuracy: 1e-9)
    }

    func testWaveformDisableDecodes() throws {
        let c = try ZielConfig.decode(Data(#"{"waveform":{"enabled":false}}"#.utf8))
        XCTAssertFalse(c.waveform.enabled)
    }

    func testVoiceDefaults() {
        let c = ZielConfig()
        XCTAssertFalse(c.voice.enabled)
        XCTAssertEqual(c.voice.wakeWord, "Sebastian")
        XCTAssertEqual(c.voice.gatewayURL, "ws://127.0.0.1:18790")
        XCTAssertEqual(c.voice.model, "base.en")
        XCTAssertEqual(c.voice.wakeThreshold, 0.5, accuracy: 1e-9)
        XCTAssertEqual(c.voice.followUpWindowSeconds, 8, accuracy: 1e-9)
        XCTAssertTrue(c.voice.bargeIn)
        XCTAssertEqual(c.voice.vadModelPath, "")
        XCTAssertEqual(c.voice.languages, [])
    }

    func testVoicePartialDecode() throws {
        let json = #"{"voice":{"enabled":true,"followUpWindowSeconds":5}}"#
        let c = try ZielConfig.decode(Data(json.utf8))
        XCTAssertTrue(c.voice.enabled)
        XCTAssertEqual(c.voice.followUpWindowSeconds, 5, accuracy: 1e-9)
        XCTAssertEqual(c.voice.wakeWord, "Sebastian")   // untouched default
        XCTAssertEqual(c.voice.vadModelPath, "")         // untouched default
        XCTAssertEqual(c.voice.languages, [])            // untouched default (missing key)
    }

    func testVoiceLanguagesDecode() throws {
        let json = #"{"voice":{"languages":["it","en"]}}"#
        let c = try ZielConfig.decode(Data(json.utf8))
        XCTAssertEqual(c.voice.languages, ["it", "en"])
    }
}
