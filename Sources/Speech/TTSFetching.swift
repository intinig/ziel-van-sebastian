import Foundation

public enum TTSError: Error {
    case httpStatus(Int)
    case malformedResponse
}

/// The provider-specific half of speech: text in, timed audio out. Playback is
/// deliberately not here — it is shared across providers (see AudioPlayback).
/// Contract: `completion` must be invoked on the main thread.
public protocol TTSFetching: AnyObject {
    func fetch(_ batch: [SpeechRequest], previousRequestIDs: [String],
               completion: @escaping (Result<[SpokenAudio], Error>) -> Void)
}
