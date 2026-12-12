import CoreML
import Foundation

/// Experimental native decoder for the separately converted Neodragon package.
/// Exposed history preserves the upstream causal decoder across latent frames.
/// No app selection or download is enabled by the presence of this component.
final class NeodragonDecoder {
    static let executionPolicy = "neodragon-streaming-owned-readback-v2"
    private let runner: ModelRunner
    private let qualityCapture: NeodragonQualityCapture?
    private var memories: [[[Float32]]]
    private var producedFrames = 0
    private static let memoryShapes = [[1, 256, 40, 64], [1, 128, 80, 128], [1, 64, 160, 256]]
    private static let outputShapes = [[1, 256, 40, 64], [2, 128, 80, 128], [2, 64, 160, 256], [2, 3, 320, 512]]
    private static let inputShapes = [[1, 16, 40, 64], [1, 256, 40, 64], [1, 128, 80, 128], [1, 64, 160, 256]]

    init(runner: ModelRunner, qualityCapture: NeodragonQualityCapture? = nil) {
        self.runner = runner
        self.qualityCapture = qualityCapture
        memories = Self.memoryShapes.map { shape in
            (0..<3).map { _ in [Float32](repeating: 0, count: shape.reduce(1, *)) }
        }
    }

    /// Input is normalized diffusion latents [1,16,T,40,64]. Only real decoded
    /// frames are sent to the existing encoder; seven causal warm-up frames drop.
    func decode(_ latents: MLShapedArray<Float32>, output: URL, exportFrames: Int,
                progress: @escaping @Sendable (GenerationProgress) -> Void) async throws {
        guard latents.shape.count == 5 else { throw GenerationError.invalidTensor }
        let nativeFrames = latents.shape[2] * 8 - 7
        guard exportFrames > 0, exportFrames <= nativeFrames, nativeFrames - exportFrames < 8 else {
            throw GenerationError.invalidTensor
        }
        let encoder = try VideoEncoder(output: output, width: 512, height: 320, fps: 24, qualityCapture: qualityCapture)
        do {
            try await frames(latents, progress: progress) { frame in
                try await encoder.append(frame, limit: exportFrames)
            }
            try await encoder.finish(expectedFrames: exportFrames)
        } catch {
            encoder.cancel()
            throw error
        }
    }

    /// Streams finite RGB tensors before lossy encoding. This also permits
    /// numerical comparison with the original decoder without storing a movie.
    func frames(_ latents: MLShapedArray<Float32>,
                progress: @escaping @Sendable (GenerationProgress) -> Void,
                receive: (MLShapedArray<Float32>) async throws -> Void) async throws {
        guard latents.shape.count == 5, (1...28).contains(latents.shape[2]),
              latents.shape == [1, 16, latents.shape[2], 40, 64], producedFrames == 0 else { throw GenerationError.invalidTensor }
        let latentCount = latents.shape[2]
        let values = autoreleasepool { latents.scalars }
        guard values.allSatisfy(\.isFinite) else { throw GenerationError.invalidTensor }
        let plane = 40 * 64
        let started = ProcessInfo.processInfo.systemUptime
        let pausedAtStart = runner.control.totalPausedSeconds
        var latestEstimate: GenerationEstimate?
        runner.benchmark?.record("neodragon_decoder_started", fields: ["executionPolicy": Self.executionPolicy,
            "latentUnits": String(latentCount), "historyBytes": String(3 * Self.memoryShapes.reduce(0) { $0 + $1.reduce(1, *) } * 4)])
        for time in 0..<latentCount {
            try await runner.checkpoint()
            progress(.init(0.85 + Double(time) / Double(latentCount) * 0.14,
                           "Decoding Neodragon video · \(time + 1) of \(latentCount)", estimate: latestEstimate))
            let scale: Float32 = time == 0 ? 0.5430 : 0.3031
            let shift: Float32 = time == 0 ? 0.1490 : -0.2343
            var input = [Float32](repeating: 0, count: 16 * plane)
            for channel in 0..<16 {
                for pixel in 0..<plane {
                    input[channel * plane + pixel] = values[(channel * latentCount + time) * plane + pixel] / scale + shift
                }
            }
            try await advance(stage: 0, values: input, receive: receive)
            runner.benchmark?.record("neodragon_decoder_unit_completed", fields: ["completedUnits": String(time + 1),
                "totalUnits": String(latentCount), "decodedFrames": String(max(0, producedFrames - 7)),
                "executionPolicy": Self.executionPolicy])
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - started - (runner.control.totalPausedSeconds - pausedAtStart))
            let estimate = GenerationEstimate(seconds: elapsed / Double(time + 1) * Double(latentCount - time - 1),
                                              scope: "Estimated time remaining", isFullJob: true)
            latestEstimate = estimate
            progress(.init(0.85 + Double(time + 1) / Double(latentCount) * 0.14,
                           "Decoding Neodragon video · \(time + 1) of \(latentCount)", estimate: estimate))
        }
        guard producedFrames == latentCount * 8 else { throw GenerationError.invalidTensor }
    }

    /// Return owned CPU values before recursing or awaiting the encoder. The
    /// prediction pool alone cannot release wrappers created by later readback.
    private func readback(stage: Int, values: [Float32]) async throws -> NeodragonDecoderReadback {
        let inputs: [String: MLFeatureValue] = autoreleasepool {
            var inputs = ["value": feature(.init(scalars: values, shape: Self.inputShapes[stage]))]
            if stage < 3 {
                for index in 0..<3 {
                    inputs["past\(index)"] = feature(.init(scalars: memories[stage][index], shape: Self.memoryShapes[stage]))
                }
            }
            return inputs
        }
        let result = try await runner.predict(NeodragonModel.decoderNames[stage], inputs)
        return try NeodragonDecoderReadback(result, outputShape: Self.outputShapes[stage],
                                          historyShape: stage < 3 ? Self.memoryShapes[stage] : nil)
    }

    private func advance(stage: Int, values: [Float32],
                         receive: (MLShapedArray<Float32>) async throws -> Void) async throws {
        let result = try await readback(stage: stage, values: values)
        if stage < 3 { memories[stage] = result.history }
        let rows = Self.outputShapes[stage][0]
        let count = result.output.count / rows
        for row in 0..<rows {
            let frame = Array(result.output[row * count..<(row + 1) * count])
            if stage < 3 {
                try await advance(stage: stage + 1, values: frame, receive: receive)
            } else {
                if producedFrames >= 7 {
                    let tensor = autoreleasepool { MLShapedArray<Float32>(scalars: frame, shape: [1, 3, 1, 320, 512]) }
                    try qualityCapture?.decoded(tensor, index: producedFrames - 7)
                    try await receive(tensor)
                }
                producedFrames += 1
            }
        }
    }
}

/// No prediction-owned tensors or Core ML views cross this boundary. History
/// values are retained exactly; clearing history to save memory would alter video.
struct NeodragonDecoderReadback {
    let output: [Float32]
    let history: [[Float32]]

    init(_ features: [String: MLFeatureValue], outputShape: [Int], historyShape: [Int]?) throws {
        func copy(_ key: String, shape: [Int]) throws -> [Float32] {
            try autoreleasepool {
                let array = try tensor(features, key)
                guard array.shape == shape else { throw GenerationError.invalidTensor }
                let values = array.scalars
                guard values.allSatisfy(\.isFinite) else { throw GenerationError.invalidTensor }
                // Explicit allocation, rather than an Array COW alias, prevents
                // the next causal input from retaining prediction-owned storage.
                var owned = [Float32](repeating: 0, count: values.count)
                values.withUnsafeBufferPointer { source in
                    owned.withUnsafeMutableBufferPointer { destination in
                        if let from = source.baseAddress, let to = destination.baseAddress {
                            to.update(from: from, count: source.count)
                        }
                    }
                }
                return owned
            }
        }
        output = try copy("value_out", shape: outputShape)
        if let historyShape {
            history = try (0..<3).map { try copy("past\($0)_out", shape: historyShape) }
        } else { history = [] }
    }
}
