import AVFoundation
import CoreML
import CryptoKit
import Foundation
import XCTest
@testable import VideoEngine

/// Test-only orchestration of genuine model predictions. The caller owns opt-in,
/// installation, timeout, observers, AV acceptance and control/quality assertions.
/// No model download, background task or production continuation API is added.
@MainActor
enum NeodragonContinuationPilot {
    struct Result {
        let metrics: GenerationMetrics
        let videoURL: URL
        let evidenceDirectory: URL
        let firstSevenLatentsSHA256: String
        /// Little-endian Float32 N,C,T,H,W hashes, indexed by exported frame 0...95.
        let rawFrameHashes: [String]
    }

    private static let width = 512, height = 320, frameCount = 96
    private static let frameShape = [1, 3, 1, 320, 512]
    private static let latentShape = [1, 16, 7, 40, 64]
    private static let motionSeedOffset: UInt64 = 0x4E454F445241474F
    private static let snapshotIndices: Set<Int> = [0, 24, 45, 46, 47, 48, 49, 50, 72, 95]

    static func generate(_ request: NeodragonGenerationRequest, modelsAt baseDirectory: URL,
                         attentionVariantAt variantDirectory: URL, output: URL, evidenceDirectory: URL,
                         firstNoiseBankLatentFrames: Int = 28, benchmark: BenchmarkLog? = nil,
                         control: GenerationControl = GenerationControl(), computeOnCPUOnly: Bool = true,
                         progress: @escaping @Sendable (GenerationProgress) -> Void) async throws -> Result {
        let started = ProcessInfo.processInfo.systemUptime
        let pausedAtStart = control.totalPausedSeconds
        try request.validate()
        try require(request.duration == 4 && request.seed == 42, "The pilot requires duration 4 and seed 42")
        try require((7...28).contains(firstNoiseBankLatentFrames), "First noise bank must contain 7...28 latent units")
        try validatePaths(output: output, evidence: evidenceDirectory, protected: [baseDirectory, variantDirectory])
        let evidence = try Evidence(directory: evidenceDirectory, request: request,
                                    firstNoiseBank: firstNoiseBankLatentFrames, forceCPU: computeOnCPUOnly)
        var encoder: VideoEncoder?
        var attemptedWriter = false
        do {
            let installed = try NeodragonEngine.validateInstallation(at: baseDirectory)
            let variant = try NeodragonAttentionVariant.validateInstallation(at: variantDirectory)
            try variant.validateGeneration(seconds: 4, baseMaximumSeconds: installed.maximumSeconds,
                                           motionComputePolicy: .cpuCompatibility)
            try require(Set(variant.modelNames).isSubset(of: Set(installed.modelNames)), "Attention partitions do not match the base package")
            let maximum = try NeodragonModel.geometry(seconds: installed.maximumSeconds).latentFrames
            try require(firstNoiseBankLatentFrames <= maximum, "Noise bank exceeds the installed range")
            let overrides = Dictionary(uniqueKeysWithValues: variant.modelNames.map {
                ($0, variantDirectory.appendingPathComponent($0 + ".mlmodelc"))
            })
            let runner = ModelRunner(directory: baseDirectory, benchmark: benchmark, control: control,
                                     retainingSmallModels: Set(NeodragonModel.decoderNames),
                                     forceCPUOnly: computeOnCPUOnly, modelOverrides: overrides)
            try await runner.checkpoint()
            _ = try NeodragonEngine.promptTokenCount(request.effectivePrompt, modelsAt: baseDirectory)
            try evidence.recordPreflight(seconds: ProcessInfo.processInfo.systemUptime - started,
                                         pausedSeconds: control.totalPausedSeconds - pausedAtStart)
            benchmark?.record("continuation_pilot_started", fields: evidence.policy)

            // Keep the original seed-42 image path, including its posterior RNG advance.
            let first = try await evidence.measure("first-image", runner: runner) {
                try await NeodragonFirstFrame(runner: runner).generate(prompt: request.effectivePrompt, seed: 42,
                    progress: mapped(progress, from: 0...0.17, into: 0...0.20, label: "Pilot first image"))
            }
            let encoding = try await evidence.measure("motion-text", runner: runner) {
                try await NeodragonTextEncoder(runner: runner).video(request.effectivePrompt)
            }
            attemptedWriter = true
            let writer = try VideoEncoder(output: output, width: width, height: height, fps: 24)
            encoder = writer
            var anchor: [Float32]?

            let firstLatents = try await evidence.measure("segment-0-motion", runner: runner) {
                try await NeodragonDenoiser(runner: runner, maximumLatentFrames: maximum,
                    motionComputePolicy: .cpuCompatibility, noiseBankLatentFrames: firstNoiseBankLatentFrames).generate(
                        firstFrame: first, encoding: encoding, latentFrames: 7, seed: 42 &+ motionSeedOffset,
                        progress: mapped(progress, from: 0.2...0.84, into: 0.20...0.45, label: "Pilot segment 1"))
            }
            let firstRecord = try evidence.tensor(firstLatents, shape: latentShape, name: "segment-0-latents.f32")
            evidence.firstSevenLatentsSHA256 = firstRecord.sha256
            try evidence.flush()
            try await evidence.measure("segment-0-decode-and-encode", runner: runner) {
                var local = 0
                try await NeodragonDecoder(runner: runner).frames(firstLatents,
                    progress: mapped(progress, from: 0.85...0.99, into: 0.45...0.50, label: "Pilot segment 1")) { frame in
                    let values = try validated(frame, shape: frameShape)
                    if let global = try globalFrame(segment: 0, local: local) {
                        try require(writer.frameCount == global, "Segment 1 writer index differs from routing")
                        try await writer.append(frame, limit: frameCount)
                        try evidence.frame(values, global: global, segment: 0, local: local)
                        if local == 47 { anchor = values }
                    }
                    local += 1
                }
                try require(local == 49 && writer.frameCount == 48 && anchor != nil, "Segment 1 did not produce the required anchor")
            }
            guard let anchor else { throw invalid("Missing last emitted frame 47") }
            // The encoder's quantizer, followed by the upstream RGB8-to-image
            // normalization. Do not pass this 512x320 image through the SSD resize.
            let input = try conditioningPixels(anchor)
            _ = try evidence.tensor(.init(scalars: input, shape: frameShape), shape: frameShape,
                                    name: "conditioning-input.f32")
            let secondFirst = try await evidence.measure("continuation-image-conditioning", runner: runner) {
                try await runner.checkpoint()
                progress(.init(0.52, "Encoding the last emitted frame for continuation"))
                let result = try await runner.predict("image_encoder", ["image": feature(.init(scalars: input, shape: frameShape))])
                let moments = try tensor(result, "moments")
                let values = try validated(moments, shape: [1, 32, 1, 40, 64])
                _ = try evidence.tensor(moments, shape: [1, 32, 1, 40, 64], name: "conditioning-moments.f32")
                var random = NeodragonRandom(seed: 43)
                let count = 16 * 40 * 64, noise = random.normals(count: 16 * 40 * 64)
                var latent = [Float32](repeating: 0, count: count)
                for index in 0..<count {
                    let logVariance = min(max(values[count + index], -30), 20)
                    let sample = values[index] + exp(0.5 * logVariance) * noise[index]
                    latent[index] = (sample - 0.1490) * 0.5430
                }
                let value = MLShapedArray<Float32>(scalars: latent, shape: [1, 16, 1, 40, 64])
                _ = try evidence.tensor(value, shape: [1, 16, 1, 40, 64], name: "conditioning-latent.f32")
                return value
            }
            let secondLatents = try await evidence.measure("segment-1-motion", runner: runner) {
                // Nil means the normal seven-unit bank; it must not inherit bank 28.
                try await NeodragonDenoiser(runner: runner, maximumLatentFrames: maximum,
                    motionComputePolicy: .cpuCompatibility).generate(firstFrame: secondFirst, encoding: encoding,
                        latentFrames: 7, seed: 43 &+ motionSeedOffset,
                        progress: mapped(progress, from: 0.2...0.84, into: 0.55...0.80, label: "Pilot segment 2"))
            }
            _ = try evidence.tensor(secondLatents, shape: latentShape, name: "segment-1-latents.f32")
            try await evidence.measure("segment-1-decode-and-encode", runner: runner) {
                var local = 0
                // A new instance deliberately resets the causal decoder once at the boundary.
                try await NeodragonDecoder(runner: runner).frames(secondLatents,
                    progress: mapped(progress, from: 0.85...0.99, into: 0.80...0.98, label: "Pilot segment 2")) { frame in
                    let values = try validated(frame, shape: frameShape)
                    if local == 0 {
                        _ = try evidence.tensor(frame, shape: frameShape, name: "omitted-conditioning-reconstruction.f32")
                        try evidence.reconstruction(values)
                    }
                    if let global = try globalFrame(segment: 1, local: local) {
                        try require(writer.frameCount == global, "Segment 2 writer index differs from routing")
                        try await writer.append(frame, limit: frameCount)
                        try evidence.frame(values, global: global, segment: 1, local: local)
                    }
                    local += 1
                }
                try require(local == 49 && writer.frameCount == frameCount, "Continuation did not produce exactly 96 exported frames")
            }
            try await evidence.measure("finish-and-media-metadata", runner: runner) {
                try await writer.finish(expectedFrames: frameCount)
                try await validateMovie(output)
                try Task.checkCancellation()
            }
            var metrics = GenerationMetrics(elapsedSeconds: ProcessInfo.processInfo.systemUptime - started,
                peakSampledMemoryBytes: max(runner.peakMemory, benchmark?.peakSampledMemoryBytes ?? 0),
                thermalStates: runner.thermalStates.sorted(), environment: environment(forceCPU: computeOnCPUOnly),
                modelRevision: NeodragonModel.weightsRevision, pausedSeconds: control.totalPausedSeconds - pausedAtStart,
                decoderExecutionPolicy: NeodragonDecoder.executionPolicy, modelLoadSeconds: runner.modelLoadSeconds,
                modelPredictionSeconds: runner.modelPredictionSeconds, diffusionEvaluations: 40,
                profileID: evidence.policy["profileID"], precision: "Production mixed FP16/FP32; no precision override")
            try evidence.complete(metrics: &metrics, output: output, started: started)
            benchmark?.record("continuation_pilot_completed", fields: ["exportFrames": "96", "diffusionEvaluations": "40",
                "firstSevenLatentsSHA256": firstRecord.sha256, "qualityStatus": "unvalidated"])
            progress(.init(1, "Four-second continuation pilot encoded"))
            return Result(metrics: metrics, videoURL: output, evidenceDirectory: evidenceDirectory,
                          firstSevenLatentsSHA256: firstRecord.sha256, rawFrameHashes: evidence.frames.map(\.rawFloat32SHA256))
        } catch {
            // Only this invocation's new movie is removed. Partial evidence is retained.
            if let encoder { encoder.cancel() }
            else if attemptedWriter { try? FileManager.default.removeItem(at: output) }
            evidence.fail(error)
            benchmark?.record("continuation_pilot_failed", fields: ["error": error.localizedDescription])
            throw error
        }
    }

    /// Local indices already exclude each decoder's seven causal warmup frames.
    static func globalFrame(segment: Int, local: Int) throws -> Int? {
        try require((0...1).contains(segment) && (0...48).contains(local), "Invalid segment/frame index")
        if segment == 0 { return local < 48 ? local : nil }
        return local == 0 ? nil : local + 47
    }

    static func conditioningPixels(_ planarRGB: [Float32]) throws -> [Float32] {
        try require(planarRGB.count == width * height * 3 && planarRGB.allSatisfy(\.isFinite), "Invalid anchor pixels")
        return planarRGB.map { Float32(quantize($0)) / 255 * 2 - 1 }
    }

    private static func quantize(_ value: Float32) -> UInt8 { UInt8(max(0, min(255, (value + 1) * 127.5))) }
    private static func invalid(_ message: String) -> NSError {
        NSError(domain: "NeodragonContinuationPilot", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw invalid(message) }
    }
    private static func validated(_ tensor: MLShapedArray<Float32>, shape: [Int]) throws -> [Float32] {
        try require(tensor.shape == shape, "Unexpected tensor shape: \(tensor.shape), expected \(shape)")
        let values = tensor.scalars
        try require(values.count == shape.reduce(1, *) && values.allSatisfy(\.isFinite), "Tensor is nonfinite or incomplete")
        return values
    }
    private static func mapped(_ progress: @escaping @Sendable (GenerationProgress) -> Void,
                               from source: ClosedRange<Double>, into target: ClosedRange<Double>, label: String)
        -> @Sendable (GenerationProgress) -> Void {
        { value in
            let fraction = min(1, max(0, (value.fraction - source.lowerBound) / (source.upperBound - source.lowerBound)))
            progress(.init(target.lowerBound + fraction * (target.upperBound - target.lowerBound), label + " · " + value.message))
        }
    }
    private static func environment(forceCPU: Bool) -> String {
        #if targetEnvironment(simulator)
        return "simulator-cpu"
        #elseif os(macOS)
        return forceCPU ? "macos-cpu" : "macos-cpu-gpu"
        #else
        return forceCPU ? "physical-device-cpu" : "physical-device-cpu-gpu"
        #endif
    }
    private static func validatePaths(output: URL, evidence: URL, protected: [URL]) throws {
        let fm = FileManager.default
        for url in [output, evidence] {
            try require(url.isFileURL && !fm.fileExists(atPath: url.path)
                && (try? fm.destinationOfSymbolicLink(atPath: url.path)) == nil, "Output/evidence must be new local paths")
            let parent = try url.deletingLastPathComponent().resourceValues(forKeys: [.isDirectoryKey])
            try require(parent.isDirectory == true, "The output/evidence parent directory must exist")
        }
        func contains(_ parent: URL, _ child: URL) -> Bool {
            child.resolvingSymlinksInPath().standardizedFileURL.pathComponents.starts(with:
                parent.resolvingSymlinksInPath().standardizedFileURL.pathComponents)
        }
        try require(!contains(output, evidence) && !contains(evidence, output), "Movie and evidence paths must be separate")
        try require(protected.allSatisfy { !contains($0, output) && !contains($0, evidence) }, "Cannot write inside installed models")
    }
    private static func validateMovie(_ url: URL) async throws {
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        try require(properties.isRegularFile == true && properties.isSymbolicLink != true && (properties.fileSize ?? 0) > 0,
                    "Completed movie is missing or invalid")
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        try require(tracks.count == 1, "Expected one video track")
        let size = try await tracks[0].load(.naturalSize), fps = try await tracks[0].load(.nominalFrameRate)
        let duration = try await asset.load(.duration).seconds
        try require(size == CGSize(width: width, height: height) && abs(fps - 24) < 0.001
                    && duration.isFinite && abs(duration - 4) < 1.0 / 240, "Completed movie metadata does not describe the four-second pilot")
    }

    private struct TensorFile: Codable {
        let path: String
        let shape: [Int]
        let bytes: Int
        let sha256: String
    }
    private struct FrameRecord: Encodable {
        let index: Int
        let segment: Int
        let localIndex: Int
        let presentationValue: Int
        let presentationTimescale = 24
        let rawFloat32SHA256: String
        let rgb8SHA256: String
    }
    private struct Timing: Codable {
        let stage: String
        let wallSecondsIncludingPauses: Double
        let pausedSeconds: Double
        let modelLoadSeconds: Double
        let modelPredictionSeconds: Double
        let completed: Bool
    }

    @MainActor
    private final class Evidence {
        let directory: URL
        let policy: [String: String]
        var frames: [FrameRecord] = []
        var firstSevenLatentsSHA256: String?
        private var files: [String: TensorFile] = [:]
        private var timings: [Timing] = []
        private var status = "incomplete"
        private var failure: String?
        private var metrics: GenerationMetrics?
        private var movieSHA256: String?
        private var rgbSnapshots: [[String: Any]] = []

        init(directory: URL, request: NeodragonGenerationRequest, firstNoiseBank: Int, forceCPU: Bool) throws {
            self.directory = directory
            policy = ["profileID": NeodragonAttentionVariant.profileID + "+continuation-2x2s-bank\(firstNoiseBank)-v1",
                "scope": "Genuine segmented I2V trial; generation completion is not control, visual-quality or phone acceptance",
                "originalPrompt": request.prompt, "effectivePrompt": request.effectivePrompt,
                "sourceRevision": NeodragonModel.sourceRevision, "weightsRevision": NeodragonModel.weightsRevision,
                "attentionVariant": NeodragonAttentionVariant.identifier, "historyPolicy": NeodragonHistoryPolicy.fullHistory.rawValue,
                "baseSeed": "42", "posteriorSeedSegment1": "43",
                "motionSeedSegment0": String(42 &+ motionSeedOffset), "motionSeedSegment1": String(43 &+ motionSeedOffset),
                "firstNoiseBankLatentFrames": String(firstNoiseBank), "secondNoiseBankLatentFrames": "7",
                "segmentLatentFrames": "7,7", "nativeFramesAfterWarmup": "49,49", "exportFrames": "96",
                "anchorGlobalFrame": "47", "routing": "s0 local0...47 -> global0...47; s1 local1...48 -> global48...95",
                "conditioning": "writer RGB8 clamp/truncate, then Float32 byte/255*2-1; no resize",
                "rawTensorFormat": "little-endian-float32-contiguous-NCTHW", "posterior": "sample with logvar clamped[-30,20]; (sample-0.1490)*0.5430",
                "decoder": NeodragonDecoder.executionPolicy, "decoderState": "reset once between segments; normal warmup removal per segment",
                "motionComputePolicy": NeodragonMotionComputePolicy.cpuCompatibility.rawValue,
                "forceAllComponentsCPUOnly": String(forceCPU), "environment": environment(forceCPU: forceCPU),
                "appCommit": ProcessInfo.processInfo.environment["CI_COMMIT"] ?? "not supplied",
                "precision": "Production mixed FP16/FP32; no precision override", "qualityStatus": "unvalidated",
                "timingBoundary": "Stage durations include in-stage captures; subsequent manifest checkpoint is outside that stage. Total is through final evidence validation, before final manifest commit."]
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try flush()
        }

        func recordPreflight(seconds: Double, pausedSeconds: Double) throws {
            timings.append(.init(stage: "preflight", wallSecondsIncludingPauses: seconds, pausedSeconds: pausedSeconds,
                                 modelLoadSeconds: 0, modelPredictionSeconds: 0, completed: true))
            try flush()
        }
        func measure<T>(_ stage: String, runner: ModelRunner, operation: () async throws -> T) async throws -> T {
            let start = ProcessInfo.processInfo.systemUptime, pause = runner.control.totalPausedSeconds
            let load = runner.modelLoadSeconds, prediction = runner.modelPredictionSeconds
            runner.benchmark?.record("continuation_stage_started", fields: ["stage": stage])
            func record(_ completed: Bool) {
                let duration = ProcessInfo.processInfo.systemUptime - start
                timings.append(.init(stage: stage, wallSecondsIncludingPauses: duration,
                    pausedSeconds: runner.control.totalPausedSeconds - pause, modelLoadSeconds: runner.modelLoadSeconds - load,
                    modelPredictionSeconds: runner.modelPredictionSeconds - prediction, completed: completed))
                runner.benchmark?.record("continuation_stage_finished", duration: duration,
                    fields: ["stage": stage, "completed": String(completed)])
            }
            do { let value = try await operation(); record(true); try flush(); return value }
            catch { if timings.last?.stage != stage { record(false) }; try? flush(); throw error }
        }
        func tensor(_ value: MLShapedArray<Float32>, shape: [Int], name: String) throws -> TensorFile {
            let values = try validated(value, shape: shape)
            return try store(floatData(values), shape: shape, name: name)
        }
        func frame(_ values: [Float32], global: Int, segment: Int, local: Int) throws {
            try require(global == frames.count && global < frameCount && values.count == width * height * 3
                        && values.allSatisfy(\.isFinite), "Nonsequential or invalid frame evidence")
            let raw = floatData(values), rgb = rgbData(values)
            if snapshotIndices.contains(global) {
                let stem = String(format: "frame-%06d", global)
                let file = try store(rgb, shape: [height, width, 3], name: stem + ".rgb8")
                rgbSnapshots.append(["index": global, "path": file.path, "sha256": file.sha256])
                if (45...50).contains(global) { _ = try store(raw, shape: frameShape, name: stem + ".f32") }
                try json(["schemaVersion": 1, "kind": "pre-encode-rgb8", "width": width, "height": height,
                          "frames": rgbSnapshots], name: "pre-encode.json")
            }
            frames.append(.init(index: global, segment: segment, localIndex: local, presentationValue: global,
                                rawFloat32SHA256: hash(raw), rgb8SHA256: hash(rgb)))
            try flush()
        }
        func reconstruction(_ values: [Float32]) throws {
            _ = try store(rgbData(values), shape: [height, width, 3], name: "omitted-conditioning-reconstruction.rgb8")
        }
        func complete(metrics: inout GenerationMetrics, output: URL, started: Double) throws {
            let validationStarted = ProcessInfo.processInfo.systemUptime
            try require(frames.count == frameCount && Set(rgbSnapshots.compactMap { $0["index"] as? Int }) == snapshotIndices
                && firstSevenLatentsSHA256 != nil && files["frame-000047.f32"] != nil
                && files["conditioning-input.f32"] != nil && files["omitted-conditioning-reconstruction.f32"] != nil,
                "Incomplete pilot evidence")
            for file in files.values {
                let data = try Data(contentsOf: directory.appendingPathComponent(file.path))
                try require(data.count == file.bytes && hash(data) == file.sha256, "Evidence file changed: \(file.path)")
            }
            movieSHA256 = hash(try Data(contentsOf: output))
            timings.append(.init(stage: "evidence-validation", wallSecondsIncludingPauses: ProcessInfo.processInfo.systemUptime - validationStarted,
                                 pausedSeconds: 0, modelLoadSeconds: 0, modelPredictionSeconds: 0, completed: true))
            metrics.elapsedSeconds = ProcessInfo.processInfo.systemUptime - started
            self.metrics = metrics
            status = "completed"
            try flush()
        }
        func fail(_ error: Error) { status = "failed"; failure = error.localizedDescription; try? flush() }
        func flush() throws {
            var value: [String: Any] = ["schemaVersion": 1, "status": status, "policy": policy,
                "frames": try object(frames), "files": try object(files), "timings": try object(timings)]
            if let firstSevenLatentsSHA256 { value["firstSevenLatentsSHA256"] = firstSevenLatentsSHA256 }
            if let metrics { value["metrics"] = try object(metrics) }
            if let failure { value["error"] = failure }
            if let movieSHA256 { value["movieSHA256"] = movieSHA256 }
            try json(value, name: "manifest.json")
        }
        private func store(_ data: Data, shape: [Int], name: String) throws -> TensorFile {
            try require(!name.contains("/") && !name.contains("\\") && name != "." && name != ".."
                        && files[name] == nil, "Duplicate or unsafe evidence filename")
            let url = directory.appendingPathComponent(name)
            try require(!FileManager.default.fileExists(atPath: url.path), "Evidence file already exists")
            try data.write(to: url, options: .withoutOverwriting)
            let result = TensorFile(path: name, shape: shape, bytes: data.count, sha256: hash(data))
            files[name] = result
            return result
        }
        private func json(_ value: [String: Any], name: String) throws {
            let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        }
        private func object<T: Encodable>(_ value: T) throws -> Any {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
        }
        private func floatData(_ values: [Float32]) -> Data {
            values.map { $0.bitPattern.littleEndian }.withUnsafeBytes { Data($0) }
        }
        private func rgbData(_ values: [Float32]) -> Data {
            let plane = width * height
            var bytes = [UInt8](repeating: 0, count: plane * 3)
            for pixel in 0..<plane { for channel in 0..<3 { bytes[pixel * 3 + channel] = quantize(values[channel * plane + pixel]) } }
            return Data(bytes)
        }
        private func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    }
}

/// Pure routing/RNG/normalization checks: these tests do not load models or encode video.
@MainActor
final class NeodragonContinuationPilotTests: XCTestCase {
    func testRoutingPreservesLastEmittedAnchorAndAppendsOnlyNewFrames() throws {
        let first = try (0..<49).compactMap { try NeodragonContinuationPilot.globalFrame(segment: 0, local: $0) }
        let second = try (0..<49).compactMap { try NeodragonContinuationPilot.globalFrame(segment: 1, local: $0) }
        XCTAssertEqual(first, Array(0..<48))
        XCTAssertEqual(second, Array(48..<96))
        XCTAssertEqual(first + second, Array(0..<96))
        XCTAssertEqual(try NeodragonContinuationPilot.globalFrame(segment: 0, local: 47), 47)
        XCTAssertNil(try NeodragonContinuationPilot.globalFrame(segment: 0, local: 48))
        XCTAssertNil(try NeodragonContinuationPilot.globalFrame(segment: 1, local: 0))
        XCTAssertThrowsError(try NeodragonContinuationPilot.globalFrame(segment: 2, local: 0))
        XCTAssertThrowsError(try NeodragonContinuationPilot.globalFrame(segment: 1, local: 49))
    }

    func testNoiseBankPreservesLongRunPrefixAndSubsequentRNGState() throws {
        let runner = ModelRunner(directory: URL(fileURLWithPath: "/never-opened-pilot-test-models"))
        let original = NeodragonDenoiser(runner: runner, maximumLatentFrames: 28)
        var prefix = NeodragonDenoiser(runner: runner, maximumLatentFrames: 28, noiseBankLatentFrames: 28)
        let seed: UInt64 = 42 &+ 0x4E454F445241474F
        var fullRandom = NeodragonRandom(seed: seed), prefixRandom = NeodragonRandom(seed: seed)
        let full = try original.makeNoiseBank(latentFrames: 28, random: &fullRandom)
        let short = try prefix.makeNoiseBank(latentFrames: 7, random: &prefixRandom)
        XCTAssertEqual(short.frameCount, 28)
        for channel in 0..<16 { for unit in 0..<7 {
            let expected = (channel * 28 + unit) * 2560, actual = (channel * short.frameCount + unit) * 2560
            XCTAssertTrue(short.values[actual..<actual + 2560].elementsEqual(full.values[expected..<expected + 2560]))
        } }
        XCTAssertTrue(prefixRandom.normals(count: 256).elementsEqual(fullRandom.normals(count: 256)), "Upsampling must start after the full bank draw")
        var defaultRandom = NeodragonRandom(seed: seed), legacyRandom = NeodragonRandom(seed: seed)
        let normal = try original.makeNoiseBank(latentFrames: 7, random: &defaultRandom)
        XCTAssertEqual(normal.frameCount, 7)
        XCTAssertTrue(normal.values.elementsEqual(legacyRandom.normals(count: 16 * 7 * 2560)))
        XCTAssertTrue(defaultRandom.normals(count: 256).elementsEqual(legacyRandom.normals(count: 256)))
        prefix.noiseBankLatentFrames = 6
        XCTAssertThrowsError(try prefix.makeNoiseBank(latentFrames: 7, random: &prefixRandom))
        prefix.noiseBankLatentFrames = 29
        XCTAssertThrowsError(try prefix.makeNoiseBank(latentFrames: 7, random: &prefixRandom))
    }

    func testConditioningUsesWriterTruncationAndRejectsNonfinitePixels() throws {
        let plane = 512 * 320
        var pixels = [Float32](repeating: 0, count: 3 * plane)
        pixels[0] = -2; pixels[1] = -1; pixels[2] = 1; pixels[3] = 2
        let input = try NeodragonContinuationPilot.conditioningPixels(pixels)
        XCTAssertEqual(Array(input.prefix(4)), [-1, -1, 1, 1])
        XCTAssertEqual(input[4], Float32(127) / 255 * 2 - 1, "Zero is truncated to byte 127, not rounded to 128")
        pixels[0] = .nan
        XCTAssertThrowsError(try NeodragonContinuationPilot.conditioningPixels(pixels))
        XCTAssertThrowsError(try NeodragonContinuationPilot.conditioningPixels([0]))
    }
}
