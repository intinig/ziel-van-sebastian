import Foundation

/// The `SpeechSynthesizing` the coordinator talks to: one provider fetcher plus
/// the shared player. Swapping providers swaps only the fetcher.
public final class TTSService: SpeechSynthesizing {
    private let fetcher: TTSFetching
    private let player: AudioPlayback

    /// Forwarded so AppDelegate's live config reload keeps working unchanged.
    public var outputDeviceName: String {
        get { player.outputDeviceName }
        set { player.outputDeviceName = newValue }
    }

    public init(fetcher: TTSFetching, player: AudioPlayback = AudioPlayback()) {
        self.fetcher = fetcher
        self.player = player
    }

    public func fetch(_ batch: [SpeechRequest], previousRequestIDs: [String],
                      completion: @escaping (Result<[SpokenAudio], Error>) -> Void) {
        fetcher.fetch(batch, previousRequestIDs: previousRequestIDs, completion: completion)
    }

    public func play(_ audio: SpokenAudio, volume: Double,
                     onStarted: @escaping () -> Void, onFinished: @escaping () -> Void) {
        player.play(audio, volume: volume, onStarted: onStarted, onFinished: onFinished)
    }

    public func stopPlayback() { player.stopPlayback() }
}
