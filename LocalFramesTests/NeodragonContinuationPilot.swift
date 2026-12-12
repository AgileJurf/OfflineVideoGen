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
        /// Little-endian Float32 N,C,T,H,W hashes in exported frame order.
        let rawFrameHashes: [String]
    }

    private static let width = 512, height = 320
    private static let frameShape = [1, 3, 1, 320, 512]
    private static let latentShape = [1, 16, 7, 40, 64]
    private static let motionSeedOffset: UInt64 = 0x4E454F445241474F
    private static let fourSecondSnapshots: Set<Int> = [0, 24, 45, 46, 47, 48, 49, 50, 51, 72, 95]

    static func generate(_ request: NeodragonGenerationRequest, modelsAt baseDirectory: URL,
                         attentionVariantAt variantDirectory: URL, output: URL, evidenceDirectory: URL,
                         firstNoiseBankLatentFrames: Int = 28, benchmark: BenchmarkLog? = nil,
                         control: GenerationControl = GenerationControl(), computeOnCPUOnly: Bool = true,
                         conditioningModelAt: URL? = nil, conditioningAssetSHA256: String? = nil,
                         progress: @escaping @Sendable (GenerationProgress) -> Void) async throws -> Result {
        let started = ProcessInfo.processInfo.systemUptime
        let pausedAtStart = control.totalPausedSeconds
        try request.validate()
        try require([4, 9].contains(request.duration) && request.seed == 42, "The trial requires duration 4 or 9 and seed 42")
        try require((7...28).contains(firstNoiseBankLatentFrames), "First noise bank must contain 7...28 latent units")
        try require(request.duration == 4 || firstNoiseBankLatentFrames == 28, "The nine-second control requires first noise bank 28")
        let frameCount = request.duration * 24
        let segmentCount = (frameCount + 47) / 48
        let diffusionEvaluations = 4 + segmentCount * 18
        let segmentProgressSpan = 0.78 / Double(segmentCount)
        let firstMotionEnd = request.duration == 4 ? 0.45 : 0.20 + segmentProgressSpan * 0.8
        let firstDecodeEnd = request.duration == 4 ? 0.50 : 0.20 + segmentProgressSpan
        try require((conditioningModelAt == nil) == (conditioningAssetSHA256 == nil), "Conditioning override requires its verified asset identity")
        if let conditioningModelAt, let conditioningAssetSHA256 {
            try require(conditioningModelAt.isFileURL && conditioningModelAt.pathExtension == "mlmodelc"
                && FileManager.default.fileExists(atPath: conditioningModelAt.path)
                && conditioningAssetSHA256.count == 64
                && conditioningAssetSHA256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }), "Invalid conditioning precision override")
            try require(computeOnCPUOnly && request.duration == 9, "The conditioning precision trial requires CPU-only nine-second execution")
        }
        try validatePaths(output: output, evidence: evidenceDirectory,
                          protected: [baseDirectory, variantDirectory] + [conditioningModelAt].compactMap { $0 })
        let evidence = try Evidence(directory: evidenceDirectory, request: request,
                                    firstNoiseBank: firstNoiseBankLatentFrames, forceCPU: computeOnCPUOnly,
                                    conditioningAssetSHA256: conditioningAssetSHA256)
        var encoder: VideoEncoder?
        var attemptedWriter = false
        do {
            let installed = try NeodragonEngine.validateInstallation(at: baseDirectory)
            let variant = try NeodragonAttentionVariant.validateInstallation(at: variantDirectory)
            try variant.validateGeneration(seconds: request.duration, baseMaximumSeconds: installed.maximumSeconds,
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
            // Only continuation image encoding changes. The original first image,
            // motion model, causal decoder, seeds and frame routing remain fixed.
            let precisionRunner = conditioningModelAt.map {
                ModelRunner(directory: baseDirectory, benchmark: benchmark, control: control,
                            forceCPUOnly: true, modelOverrides: ["image_encoder": $0])
            }
            let conditioningRunner = precisionRunner ?? runner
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
                        progress: mapped(progress, from: 0.2...0.84, into: 0.20...firstMotionEnd, label: "Pilot segment 1"))
            }
            let firstRecord = try evidence.tensor(firstLatents, shape: latentShape, name: "segment-0-latents.f32")
            evidence.firstSevenLatentsSHA256 = firstRecord.sha256
            try evidence.flush()
            try await evidence.measure("segment-0-decode-and-encode", runner: runner) {
                var local = 0
                var omitted: [Int] = []
                try await NeodragonDecoder(runner: runner).frames(firstLatents,
                    progress: mapped(progress, from: 0.85...0.99, into: firstMotionEnd...firstDecodeEnd, label: "Pilot segment 1")) { frame in
                    let values = try validated(frame, shape: frameShape)
                    if let global = try globalFrame(segment: 0, local: local, duration: request.duration) {
                        try require(writer.frameCount == global, "Segment 1 writer index differs from routing")
                        try await writer.append(frame, limit: frameCount)
                        try evidence.frame(values, global: global, segment: 0, local: local)
                        if local == 47 { anchor = values }
                    } else { omitted.append(local) }
                    local += 1
                }
                try require(local == 49 && writer.frameCount == 48 && anchor != nil, "Segment 1 did not produce the required anchor")
                try evidence.segment(0, decodedFrames: local, omittedLocalIndices: omitted,
                                     conditioningGlobalFrame: nil, noiseBank: firstNoiseBankLatentFrames)
            }
            for segment in 1..<segmentCount {
                guard let lastEmittedAnchor = anchor else { throw invalid("Missing last emitted anchor frame") }
                let conditioningGlobalFrame = writer.frameCount - 1
                let seed = UInt64(42 + segment)
                let conditioningStem = segment == 1 ? "conditioning" : "segment-\(segment)-conditioning"
                let reconstructionStem = segment == 1 ? "omitted-conditioning-reconstruction" : "segment-\(segment)-omitted-conditioning-reconstruction"
                let conditioningStage = segment == 1 ? "continuation-image-conditioning" : "segment-\(segment)-image-conditioning"
                let progressStart = 0.20 + Double(segment) * segmentProgressSpan
                let conditioningProgress = request.duration == 4 ? 0.52 : progressStart + 0.01
                let motionStart = request.duration == 4 ? 0.55 : progressStart + 0.02
                let motionEnd = request.duration == 4 ? 0.80 : progressStart + segmentProgressSpan * 0.8
                let decodeEnd = request.duration == 4 ? 0.98 : progressStart + segmentProgressSpan
                let label = "Pilot segment \(segment + 1)"
                // The writer's RGB8 quantizer and upstream image normalization;
                // always use the last emitted frame, with no SSD resize.
                let input = try conditioningPixels(lastEmittedAnchor)
                _ = try evidence.tensor(.init(scalars: input, shape: frameShape), shape: frameShape,
                                        name: conditioningStem + "-input.f32")
                let conditionedFirst = try await evidence.measure(conditioningStage, runner: conditioningRunner) {
                    try await conditioningRunner.checkpoint()
                    progress(.init(conditioningProgress, "Encoding the last emitted frame for continuation"))
                    let result = try await conditioningRunner.predict("image_encoder", ["image": feature(.init(scalars: input, shape: frameShape))])
                    let moments = try tensor(result, "moments")
                    let values = try validated(moments, shape: [1, 32, 1, 40, 64])
                    _ = try evidence.tensor(moments, shape: [1, 32, 1, 40, 64], name: conditioningStem + "-moments.f32")
                    var random = NeodragonRandom(seed: seed)
                    let count = 16 * 40 * 64, noise = random.normals(count: 16 * 40 * 64)
                    var latent = [Float32](repeating: 0, count: count)
                    for index in 0..<count {
                        let logVariance = min(max(values[count + index], -30), 20)
                        let sample = values[index] + exp(0.5 * logVariance) * noise[index]
                        latent[index] = (sample - 0.1490) * 0.5430
                    }
                    let value = MLShapedArray<Float32>(scalars: latent, shape: [1, 16, 1, 40, 64])
                    _ = try evidence.tensor(value, shape: [1, 16, 1, 40, 64], name: conditioningStem + "-latent.f32")
                    return value
                }
                let latents = try await evidence.measure("segment-\(segment)-motion", runner: runner) {
                    // Every continuation uses the normal seven-unit noise bank.
                    try await NeodragonDenoiser(runner: runner, maximumLatentFrames: maximum,
                        motionComputePolicy: .cpuCompatibility).generate(firstFrame: conditionedFirst, encoding: encoding,
                            latentFrames: 7, seed: seed &+ motionSeedOffset,
                            progress: mapped(progress, from: 0.2...0.84, into: motionStart...motionEnd, label: label))
                }
                _ = try evidence.tensor(latents, shape: latentShape, name: "segment-\(segment)-latents.f32")
                try await evidence.measure("segment-\(segment)-decode-and-encode", runner: runner) {
                    var local = 0
                    var omitted: [Int] = []
                    // Each genuine inference segment starts a new causal decoder.
                    try await NeodragonDecoder(runner: runner).frames(latents,
                        progress: mapped(progress, from: 0.85...0.99, into: motionEnd...decodeEnd, label: label)) { frame in
                        let values = try validated(frame, shape: frameShape)
                        if local == 0 {
                            _ = try evidence.tensor(frame, shape: frameShape, name: reconstructionStem + ".f32")
                            try evidence.reconstruction(values, name: reconstructionStem + ".rgb8")
                        }
                        if let global = try globalFrame(segment: segment, local: local, duration: request.duration) {
                            try require(writer.frameCount == global, "Segment \(segment + 1) writer index differs from routing")
                            try await writer.append(frame, limit: frameCount)
                            try evidence.frame(values, global: global, segment: segment, local: local)
                            anchor = values
                        } else { omitted.append(local) }
                        local += 1
                    }
                    try require(local == 49 && writer.frameCount == min(frameCount, (segment + 1) * 48),
                                "Continuation segment did not produce its routed frame count")
                    try evidence.segment(segment, decodedFrames: local, omittedLocalIndices: omitted,
                                         conditioningGlobalFrame: conditioningGlobalFrame, noiseBank: 7)
                }
            }
            try await evidence.measure("finish-and-media-metadata", runner: runner) {
                try await writer.finish(expectedFrames: frameCount)
                try await validateMovie(output, seconds: request.duration)
                try Task.checkCancellation()
            }
            var metrics = GenerationMetrics(elapsedSeconds: ProcessInfo.processInfo.systemUptime - started,
                peakSampledMemoryBytes: max(runner.peakMemory, precisionRunner?.peakMemory ?? 0, benchmark?.peakSampledMemoryBytes ?? 0),
                thermalStates: runner.thermalStates.union(precisionRunner?.thermalStates ?? []).sorted(), environment: environment(forceCPU: computeOnCPUOnly),
                modelRevision: NeodragonModel.weightsRevision, pausedSeconds: control.totalPausedSeconds - pausedAtStart,
                decoderExecutionPolicy: NeodragonDecoder.executionPolicy, modelLoadSeconds: runner.modelLoadSeconds + (precisionRunner?.modelLoadSeconds ?? 0),
                modelPredictionSeconds: runner.modelPredictionSeconds + (precisionRunner?.modelPredictionSeconds ?? 0), diffusionEvaluations: diffusionEvaluations,
                profileID: evidence.policy["profileID"], precision: evidence.policy["precision"])
            try evidence.complete(metrics: &metrics, output: output, started: started)
            benchmark?.record("continuation_pilot_completed", fields: ["exportFrames": String(frameCount), "diffusionEvaluations": String(diffusionEvaluations),
                "firstSevenLatentsSHA256": firstRecord.sha256, "qualityStatus": "unvalidated"])
            progress(.init(1, request.duration == 4 ? "Four-second continuation pilot encoded" : "Nine-second continuation trial encoded"))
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
    static func globalFrame(segment: Int, local: Int, duration: Int = 4) throws -> Int? {
        try require([4, 9].contains(duration), "Invalid continuation duration")
        let frameCount = duration * 24, segmentCount = (frameCount + 47) / 48
        try require((0..<segmentCount).contains(segment) && (0...48).contains(local), "Invalid segment/frame index")
        if segment == 0 { return local < 48 ? local : nil }
        guard local > 0 else { return nil }
        let global = segment * 48 + local - 1
        return global < frameCount ? global : nil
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
    private static func validateMovie(_ url: URL, seconds: Int) async throws {
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        try require(properties.isRegularFile == true && properties.isSymbolicLink != true && (properties.fileSize ?? 0) > 0,
                    "Completed movie is missing or invalid")
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        try require(tracks.count == 1, "Expected one video track")
        let size = try await tracks[0].load(.naturalSize), fps = try await tracks[0].load(.nominalFrameRate)
        let duration = try await asset.load(.duration).seconds
        try require(size == CGSize(width: width, height: height) && abs(fps - 24) < 0.001
                    && duration.isFinite && abs(duration - Double(seconds)) < 1.0 / 240, "Completed movie metadata does not describe the requested continuation duration")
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
    private struct SegmentRecord: Encodable {
        let segment: Int
        let nativeFramesAfterWarmup: Int
        let exportedFrames: Int
        let firstGlobalFrame: Int
        let lastGlobalFrame: Int
        let conditioningGlobalFrame: Int?
        let posteriorSeed: UInt64?
        let motionSeed: UInt64
        let noiseBankLatentFrames: Int
        let omittedLocalIndices: [Int]
        let tailTrimmedLocalIndices: [Int]
    }

    @MainActor
    private final class Evidence {
        let directory: URL
        let policy: [String: String]
        private let duration: Int
        private let frameCount: Int
        private let segmentCount: Int
        private let snapshotIndices: Set<Int>
        private let rawSnapshotIndices: Set<Int>
        var frames: [FrameRecord] = []
        var firstSevenLatentsSHA256: String?
        private var files: [String: TensorFile] = [:]
        private var timings: [Timing] = []
        private var status = "incomplete"
        private var failure: String?
        private var metrics: GenerationMetrics?
        private var movieSHA256: String?
        private var rgbSnapshots: [[String: Any]] = []
        private var segments: [SegmentRecord] = []

        init(directory: URL, request: NeodragonGenerationRequest, firstNoiseBank: Int, forceCPU: Bool,
             conditioningAssetSHA256: String? = nil) throws {
            self.directory = directory
            duration = request.duration
            let count = request.duration * 24, numberOfSegments = (count + 47) / 48
            frameCount = count
            segmentCount = numberOfSegments
            let boundaries = (1..<numberOfSegments).map { $0 * 48 }
            let boundaryFrames = Set(boundaries.flatMap { Array(($0 - 3)...($0 + 3)) })
            rawSnapshotIndices = boundaryFrames
            snapshotIndices = request.duration == 4 ? fourSecondSnapshots :
                Set(stride(from: 0, to: count, by: 24)).union(boundaryFrames).union([count - 1])
            var fields = ["profileID": NeodragonAttentionVariant.profileID + "+continuation-2x2s-bank\(firstNoiseBank)-v1",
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
            fields["durationSeconds"] = String(request.duration)
            fields["segmentCount"] = String(numberOfSegments)
            fields["diffusionEvaluations"] = String(4 + numberOfSegments * 18)
            fields["segmentSeeds"] = (0..<numberOfSegments).map { String(42 + $0) }.joined(separator: ",")
            fields["subsequentNoiseBankLatentFrames"] = Array(repeating: "7", count: numberOfSegments - 1).joined(separator: ",")
            fields["exportFramesPerSegment"] = (0..<numberOfSegments).map { String(min(48, count - $0 * 48)) }.joined(separator: ",")
            fields["anchorGlobalFrames"] = boundaries.map { String($0 - 1) }.joined(separator: ",")
            fields["initialSegmentOmittedLocalFrame"] = "48"
            fields["continuationOmittedConditioningLocalFrame"] = "0"
            fields["plannedFinalTailTrimmedFrames"] = request.duration == 4 ? "0" : "24"
            for segment in 1..<numberOfSegments {
                fields["posteriorSeedSegment\(segment)"] = String(42 + segment)
                fields["motionSeedSegment\(segment)"] = String(UInt64(42 + segment) &+ motionSeedOffset)
            }
            if request.duration == 9 {
                fields["profileID"] = NeodragonAttentionVariant.profileID + "+continuation-5x2s-trim9s-bank\(firstNoiseBank)-v1"
                fields["segmentLatentFrames"] = "7,7,7,7,7"
                fields["nativeFramesAfterWarmup"] = "49,49,49,49,49"
                fields["exportFrames"] = "216"
                fields.removeValue(forKey: "anchorGlobalFrame")
                fields["routing"] = "s0 local0...47 -> global0...47; s1...s3 local1...48 -> global48...191; s4 local1...24 -> global192...215; s4 local25...48 discarded"
                fields["decoderState"] = "new causal decoder for each of five segments; normal warmup removal per segment"
            }
            if let conditioningAssetSHA256 {
                fields["profileID"] = fields["profileID", default: ""] + "+conditioning-fp32-v1"
                fields["precision"] = "FP32 continuation image encoder only; original mixed first-image, motion and decoder"
                fields["conditioningAssetSHA256"] = conditioningAssetSHA256
                fields["conditioningOverrideScope"] = "segments1...4 image_encoder only; segment0 unchanged"
            }
            policy = fields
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
                if rawSnapshotIndices.contains(global) { _ = try store(raw, shape: frameShape, name: stem + ".f32") }
                try json(["schemaVersion": 1, "kind": "pre-encode-rgb8", "width": width, "height": height,
                          "frames": rgbSnapshots], name: "pre-encode.json")
            }
            frames.append(.init(index: global, segment: segment, localIndex: local, presentationValue: global,
                                rawFloat32SHA256: hash(raw), rgb8SHA256: hash(rgb)))
            try flush()
        }
        func reconstruction(_ values: [Float32], name: String) throws {
            _ = try store(rgbData(values), shape: [height, width, 3], name: name)
        }
        func segment(_ index: Int, decodedFrames: Int, omittedLocalIndices: [Int],
                     conditioningGlobalFrame: Int?, noiseBank: Int) throws {
            let exported = frames.filter { $0.segment == index }
            let expectedOmissions = try (0..<49).filter { try globalFrame(segment: index, local: $0, duration: duration) == nil }
            try require(index == segments.count && index < segmentCount && decodedFrames == 49
                && exported.count == min(48, frameCount - index * 48)
                && omittedLocalIndices == expectedOmissions
                && (exported.map(\.localIndex) + omittedLocalIndices).sorted() == Array(0..<49)
                && conditioningGlobalFrame == (index == 0 ? nil : index * 48 - 1), "Incomplete actual segment routing evidence")
            segments.append(.init(segment: index, nativeFramesAfterWarmup: decodedFrames, exportedFrames: exported.count,
                firstGlobalFrame: exported.first!.index, lastGlobalFrame: exported.last!.index,
                conditioningGlobalFrame: conditioningGlobalFrame, posteriorSeed: index == 0 ? nil : UInt64(42 + index),
                motionSeed: UInt64(42 + index) &+ motionSeedOffset, noiseBankLatentFrames: noiseBank,
                omittedLocalIndices: omittedLocalIndices,
                tailTrimmedLocalIndices: index == 0 ? [] : omittedLocalIndices.filter { $0 > 0 }))
            try flush()
        }
        func complete(metrics: inout GenerationMetrics, output: URL, started: Double) throws {
            let validationStarted = ProcessInfo.processInfo.systemUptime
            var requiredFiles = (0..<segmentCount).map { "segment-\($0)-latents.f32" }
            requiredFiles += rawSnapshotIndices.map { String(format: "frame-%06d.f32", $0) }
            for segment in 1..<segmentCount {
                let stem = segment == 1 ? "conditioning" : "segment-\(segment)-conditioning"
                requiredFiles += ["input", "moments", "latent"].map { stem + "-" + $0 + ".f32" }
                let reconstruction = segment == 1 ? "omitted-conditioning-reconstruction" : "segment-\(segment)-omitted-conditioning-reconstruction"
                requiredFiles += [reconstruction + ".f32", reconstruction + ".rgb8"]
            }
            try require(frames.count == frameCount && Set(rgbSnapshots.compactMap { $0["index"] as? Int }) == snapshotIndices
                && firstSevenLatentsSHA256 != nil && segments.count == segmentCount
                && Set(requiredFiles).isSubset(of: Set(files.keys))
                && segments.reduce(0, { $0 + $1.tailTrimmedLocalIndices.count }) == (duration == 4 ? 0 : 24),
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
                "frames": try object(frames), "files": try object(files), "timings": try object(timings),
                "segments": try object(segments), "actualExportFrames": frames.count,
                "actualDecodedFramesAfterWarmup": segments.reduce(0, { $0 + $1.nativeFramesAfterWarmup }),
                "actualTailTrimmedFrames": segments.reduce(0, { $0 + $1.tailTrimmedLocalIndices.count })]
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

    func testNineSecondRoutingUsesFiveSegmentsAndTrimsOnlyFinalTail() throws {
        let routed = try (0..<5).map { segment in
            try (0..<49).compactMap { try NeodragonContinuationPilot.globalFrame(segment: segment, local: $0, duration: 9) }
        }
        XCTAssertEqual(routed.map(\.count), [48, 48, 48, 48, 24])
        XCTAssertEqual(routed.flatMap { $0 }, Array(0..<216))
        XCTAssertEqual(routed.dropLast().compactMap(\.last), [47, 95, 143, 191])
        for segment in 0..<2 {
            let control = try (0..<49).compactMap { try NeodragonContinuationPilot.globalFrame(segment: segment, local: $0) }
            XCTAssertEqual(routed[segment], control, "The four-second control prefix must keep its routing")
        }
        XCTAssertNil(try NeodragonContinuationPilot.globalFrame(segment: 0, local: 48, duration: 9))
        for segment in 1..<5 {
            XCTAssertNil(try NeodragonContinuationPilot.globalFrame(segment: segment, local: 0, duration: 9))
        }
        XCTAssertEqual(try NeodragonContinuationPilot.globalFrame(segment: 4, local: 24, duration: 9), 215)
        for local in 25..<49 {
            XCTAssertNil(try NeodragonContinuationPilot.globalFrame(segment: 4, local: local, duration: 9))
        }
        XCTAssertThrowsError(try NeodragonContinuationPilot.globalFrame(segment: 5, local: 0, duration: 9))
        XCTAssertThrowsError(try NeodragonContinuationPilot.globalFrame(segment: 4, local: -1, duration: 9))
        XCTAssertThrowsError(try NeodragonContinuationPilot.globalFrame(segment: 0, local: 0, duration: 3))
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
