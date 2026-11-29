import CoreML
import Foundation

public enum StableSceneAudioModel {
    public static let identifier = "stable-audio-open-small"
    public static let revision = "ea2772170fc06f80dfd02bea6e57a44d9d4bc9d3"
    public static let packageVersion = "scene-audio-cpu-v1"
    public static let modelNames = ["StableAudioT5MaskedFP32", "StableAudioNumberEmbedder", "StableAudioDiT_FP32", "StableAudioVAEDecoder"]
    public static let metadataFilename = "scene-audio-runtime.json"
    public static var licenseNotices: String {
        guard let url = Bundle.module.url(forResource: "SceneAudio-LICENSE", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "License text unavailable. Do not install the audio package." }
        return text
    }

    public struct Metadata: Codable, Sendable {
        public let schemaVersion: Int
        public let modelID: String
        public let modelVersion: String
        public let weightsRevision: String
        public let checkpointSHA256: String
        public let modelNames: [String]
        public let sampler: String
        public let steps: Int
        public let maximumSeconds: Int
        public let sampleRate: Int
        public let channels: Int
    }

    @discardableResult
    public static func validateInstallation(at directory: URL) throws -> Metadata {
        let url = directory.appendingPathComponent(metadataFilename)
        let data = try Data(contentsOf: url)
        guard data.count < 32_000 else { throw SceneAudioError.unavailable }
        let metadata = try JSONDecoder().decode(Metadata.self, from: data)
        guard metadata.schemaVersion == 1, metadata.modelID == identifier, metadata.modelVersion == packageVersion,
              metadata.weightsRevision == revision,
              metadata.checkpointSHA256 == "0ee8b9edbe3104cb079dd163b62589d67d9c321ea8942cbbd81e6f7d3f390be2",
              metadata.modelNames == modelNames, metadata.sampler == "pingpong-linear-8", metadata.steps == 8,
              metadata.maximumSeconds == 9, metadata.sampleRate == 44_100, metadata.channels == 2 else {
            throw SceneAudioError.unavailable
        }
        for name in modelNames {
            let values = try directory.appendingPathComponent(name + ".mlmodelc").resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw SceneAudioError.unavailable }
        }
        _ = try SceneAudioTokenizer(directory: directory)
        return metadata
    }
}

/// Experimental local CPU runtime. No network, synthetic fallback or video model
/// changes. Each function scope releases its models before the next stage loads.
public struct StableSceneAudio: SceneAudioProviding {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    public func validate(_ request: SceneAudioRequest) async throws {
        try request.validate()
        try StableSceneAudioModel.validateInstallation(at: directory)
        _ = try SceneAudioTokenizer(directory: directory).encode(request.prompt)
    }

    public func generate(_ request: SceneAudioRequest, output: URL, control: GenerationControl,
                         benchmark: BenchmarkLog?, progress: @escaping @Sendable (GenerationProgress) -> Void) async throws -> SceneAudioMetrics {
        try await validate(request)
        guard output.isFileURL, !FileManager.default.fileExists(atPath: output.path) else { throw SceneAudioError.invalidOutput }
        let start = ProcessInfo.processInfo.systemUptime
        benchmark?.record("audio_configuration", fields: ["modelID": StableSceneAudioModel.identifier,
            "modelRevision": StableSceneAudioModel.revision, "packageVersion": StableSceneAudioModel.packageVersion,
            "sampler": "pingpong-linear-8", "guidance": "1", "steps": "8", "seconds": String(request.duration),
            "randomGenerator": "SplitMix64-BoxMuller-v1; not PyTorch or NumPy seed-equivalent",
            "requestedComputeUnits": "cpuOnly", "conditioning": "original-scene-prompt", "deviceValidation": "experimental"])
        let tokens = try SceneAudioTokenizer(directory: directory).encode(request.prompt)
        progress(.init(0, "Preparing scene audio · encoding the original prompt"))
        let text = try await encodeText(tokens, control: control, benchmark: benchmark)
        progress(.init(0, "Preparing scene audio · duration conditioning"))
        let seconds = try await encodeDuration(request.duration, control: control, benchmark: benchmark)
        let latent = try await diffuse(text: text, seconds: seconds, seed: request.seed, control: control,
                                       benchmark: benchmark, progress: progress)
        progress(.init(0, "Decoding scene audio · original video saved"))
        let waveform = try await decode(latent, control: control, benchmark: benchmark)
        try await control.checkpoint(benchmark: benchmark)
        try Self.writeWave(waveform, sampleFrames: request.duration * 44_100, to: output)
        try Task.checkCancellation()
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        benchmark?.record("audio_waveform_saved", duration: elapsed, fields: ["sampleFrames": String(request.duration * 44_100),
            "sampleRate": "44100", "channels": "2", "normalization": "peak-normalized PCM16; no NaN replacement"])
        return .init(modelID: StableSceneAudioModel.identifier, revision: StableSceneAudioModel.revision,
            precision: "FP32 text/DiT; FP16 duration/decoder", sampler: "pingpong-linear-8", steps: 8,
            elapsedSeconds: elapsed, sampleRate: 44_100, channels: 2, sampleFrames: request.duration * 44_100)
    }

    private func encodeText(_ tokens: (ids: [Int32], count: Int), control: GenerationControl, benchmark: BenchmarkLog?) async throws -> [Float32] {
        let runner = ModelRunner(directory: directory, benchmark: benchmark, control: control, forceCPUOnly: true)
        let inputs = try autoreleasepool { () -> [String: MLFeatureValue] in
            let ids = try MLMultiArray(shape: [1, 64], dataType: .int32)
            let mask = try MLMultiArray(shape: [1, 64], dataType: .int32)
            for index in 0..<64 { ids[index] = NSNumber(value: tokens.ids[index]); mask[index] = NSNumber(value: index < tokens.count ? 1 : 0) }
            return ["input_ids": MLFeatureValue(multiArray: ids), "attention_mask": MLFeatureValue(multiArray: mask)]
        }
        let values = try await runner.predict("StableAudioT5MaskedFP32", inputs)
        return try Self.read(values, "text_embeddings", shape: [1, 64, 768])
    }

    private func encodeDuration(_ duration: Int, control: GenerationControl, benchmark: BenchmarkLog?) async throws -> [Float32] {
        let runner = ModelRunner(directory: directory, benchmark: benchmark, control: control, forceCPUOnly: true)
        let input = try Self.halfFeature([Float32(duration) / 256], shape: [1])
        let values = try await runner.predict("StableAudioNumberEmbedder", ["normalized_seconds": input])
        return try Self.read(values, "seconds_embedding", shape: [1, 768])
    }

    private func diffuse(text: [Float32], seconds: [Float32], seed: UInt64, control: GenerationControl,
                         benchmark: BenchmarkLog?, progress: @escaping @Sendable (GenerationProgress) -> Void) async throws -> [Float32] {
        let runner = ModelRunner(directory: directory, benchmark: benchmark, control: control,
            retainingSmallModels: ["StableAudioDiT_FP32"], forceCPUOnly: true)
        let cross = feature(MLShapedArray<Float32>(scalars: text + seconds, shape: [1, 65, 768]))
        let global = feature(MLShapedArray<Float32>(scalars: seconds, shape: [1, 768]))
        var random = NeodragonRandom(seed: seed)
        var latent = random.normals(count: 64 * 256)
        for index in 0..<8 {
            try await runner.checkpoint()
            progress(.init(Double(index) / 8, "Generating scene audio · step \(index + 1) of 8"))
            let current = Float32(8 - index) / 8, following = Float32(7 - index) / 8
            let values = try await runner.predict("StableAudioDiT_FP32", [
                "latent": feature(MLShapedArray<Float32>(scalars: latent, shape: [1, 64, 256])),
                "timestep": feature(MLShapedArray<Float32>(scalars: [current], shape: [1])),
                "cross_attn_cond": cross, "global_embed": global])
            let velocity = try Self.read(values, "velocity", shape: [1, 64, 256])
            latent = try SceneAudioSampling.pingpong(latent: latent, velocity: velocity,
                noise: random.normals(count: latent.count), step: index)
            benchmark?.record("audio_diffusion_step", fields: ["step": String(index + 1), "steps": "8",
                "timestep": String(current), "nextTimestep": String(following)])
        }
        return latent
    }

    private func decode(_ latent: [Float32], control: GenerationControl, benchmark: BenchmarkLog?) async throws -> [Float32] {
        let runner = ModelRunner(directory: directory, benchmark: benchmark, control: control, forceCPUOnly: true)
        let values = try await runner.predict("StableAudioVAEDecoder", ["latent": Self.halfFeature(latent, shape: [1, 64, 256])])
        return try Self.read(values, "audio", shape: [1, 2, 524_288])
    }

    private static func read(_ values: [String: MLFeatureValue], _ key: String, shape: [Int]) throws -> [Float32] {
        try autoreleasepool {
            let value = try tensor(values, key)
            guard value.shape == shape else { throw SceneAudioError.invalidOutput }
            let result = value.scalars
            guard result.allSatisfy(\.isFinite) else { throw SceneAudioError.invalidOutput }
            return result
        }
    }

    private static func halfFeature(_ values: [Float32], shape: [Int]) throws -> MLFeatureValue {
        try autoreleasepool {
            guard values.count == shape.reduce(1, *), values.allSatisfy({ $0.isFinite && abs($0) <= 65_504 }) else {
                throw SceneAudioError.invalidOutput
            }
            let array = try MLMultiArray(shape: shape.map(NSNumber.init), dataType: .float16)
            // NSNumber access follows Core ML's declared layout on Intel as well
            // as ARM; no unaligned Float16 pointer assumptions are necessary.
            for (index, value) in values.enumerated() { array[index] = NSNumber(value: value) }
            return MLFeatureValue(multiArray: array)
        }
    }

    static func writeWave(_ samples: [Float32], sampleFrames: Int, to output: URL) throws {
        guard samples.count == 2 * 524_288, (1...524_288).contains(sampleFrames), output.isFileURL,
              !FileManager.default.fileExists(atPath: output.path), samples.allSatisfy(\.isFinite) else { throw SceneAudioError.invalidOutput }
        var peak: Float32 = 0
        for frame in 0..<sampleFrames { peak = max(peak, abs(samples[frame]), abs(samples[524_288 + frame])) }
        guard peak >= 0.000001 else { throw SceneAudioError.invalidOutput }
        let bytes = UInt32(sampleFrames * 4)
        var data = Data()
        func word<T: FixedWidthInteger>(_ value: T) { var value = value.littleEndian; withUnsafeBytes(of: &value) { data.append(contentsOf: $0) } }
        data.append(contentsOf: "RIFF".utf8); word(bytes + 36); data.append(contentsOf: "WAVEfmt ".utf8)
        word(UInt32(16)); word(UInt16(1)); word(UInt16(2)); word(UInt32(44_100)); word(UInt32(176_400))
        word(UInt16(4)); word(UInt16(16)); data.append(contentsOf: "data".utf8); word(bytes)
        data.reserveCapacity(Int(bytes) + 44)
        for frame in 0..<sampleFrames {
            for channel in 0..<2 { word(Int16(max(-1, min(1, samples[channel * 524_288 + frame] / peak)) * 32_767)) }
        }
        try data.write(to: output, options: .withoutOverwriting)
    }
}

enum SceneAudioSampling {
    /// Upstream rf_denoiser pingpong update, guidance 1, linear schedule. This is
    /// deliberately not Euler and never substitutes zero for a non-finite value.
    static func pingpong(latent: [Float32], velocity: [Float32], noise: [Float32], step: Int) throws -> [Float32] {
        guard (0..<8).contains(step), !latent.isEmpty, latent.count == velocity.count, latent.count == noise.count,
              latent.allSatisfy(\.isFinite), velocity.allSatisfy(\.isFinite), noise.allSatisfy(\.isFinite) else {
            throw SceneAudioError.invalidOutput
        }
        let current = Float32(8 - step) / 8, following = Float32(7 - step) / 8
        let result = latent.indices.map { (1 - following) * (latent[$0] - current * velocity[$0]) + following * noise[$0] }
        guard result.allSatisfy(\.isFinite) else { throw SceneAudioError.invalidOutput }
        return result
    }
}
