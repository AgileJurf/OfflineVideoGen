import Foundation

/// Audio uses the original scene, not the visual style template. A concrete local
/// provider must validate its own tokenizer and installed models before video starts.
public struct SceneAudioRequest: Codable, Equatable, Sendable {
    public let prompt: String
    public let duration: Int
    public let seed: UInt64

    public init(prompt: String, duration: Int, seed: UInt64) throws {
        self.prompt = prompt
        self.duration = duration
        self.seed = seed
        try validate()
    }

    public func validate() throws {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              prompt.count <= 500, (2...9).contains(duration) else {
            throw SceneAudioError.invalidRequest
        }
    }
}

public enum SceneAudioError: LocalizedError {
    case unavailable, invalidRequest, invalidOutput, compositionFailed
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "Offline scene audio is not installed and validated yet. Video-only generation remains available."
        case .invalidRequest: return "Scene audio needs a nonempty prompt of at most 500 characters and a supported two- to nine-second duration."
        case .invalidOutput: return "The audio stage did not produce a valid soundtrack of the required length. The original video is preserved."
        case .compositionFailed: return "The video and soundtrack could not be combined. The original video is preserved."
        }
    }
}

public struct SceneAudioMetrics: Codable, Equatable, Sendable {
    public let modelID: String
    public let revision: String
    public let precision: String
    public let sampler: String
    public let steps: Int
    public let elapsedSeconds: Double
    public let sampleRate: Int
    public let channels: Int
    public let sampleFrames: Int

    public init(modelID: String, revision: String, precision: String, sampler: String, steps: Int,
                elapsedSeconds: Double, sampleRate: Int, channels: Int, sampleFrames: Int) {
        self.modelID = modelID; self.revision = revision; self.precision = precision
        self.sampler = sampler; self.steps = steps; self.elapsedSeconds = elapsedSeconds
        self.sampleRate = sampleRate; self.channels = channels; self.sampleFrames = sampleFrames
    }

    public func validate(for request: SceneAudioRequest) throws {
        try request.validate()
        guard !modelID.isEmpty, !revision.isEmpty, !precision.isEmpty, !sampler.isEmpty,
              steps > 0, elapsedSeconds.isFinite, elapsedSeconds >= 0,
              sampleRate == 44_100, channels == 2, sampleFrames == request.duration * sampleRate else {
            throw SceneAudioError.invalidOutput
        }
    }
}

public struct SceneAudioProvenance: Codable, Equatable, Sendable {
    public let request: SceneAudioRequest
    public let metrics: SceneAudioMetrics
    public let compositionSeconds: Double
    /// This is text-conditioned sound. No frame-level synchronization is implied.
    public var conditioning: String { "original-scene-prompt" }

    public init(request: SceneAudioRequest, metrics: SceneAudioMetrics, compositionSeconds: Double) throws {
        try metrics.validate(for: request)
        guard compositionSeconds.isFinite, compositionSeconds >= 0 else { throw SceneAudioError.invalidOutput }
        self.request = request; self.metrics = metrics; self.compositionSeconds = compositionSeconds
    }
}

/// No default, remote implementation, or synthetic fallback is provided.
/// Production registration requires a verified local model package and device trial.
public protocol SceneAudioProviding: Sendable {
    func validate(_ request: SceneAudioRequest) async throws
    func generate(_ request: SceneAudioRequest, output: URL, control: GenerationControl,
                  benchmark: BenchmarkLog?, progress: @escaping @Sendable (GenerationProgress) -> Void) async throws -> SceneAudioMetrics
}
