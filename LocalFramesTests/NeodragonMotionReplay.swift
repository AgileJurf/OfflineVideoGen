import CoreML
import CryptoKit
import Foundation
@testable import VideoEngine

/// Replays one captured motion prediction, using installed models only. The
/// caller owns opt-in, installation verification, attachment and assertions.
/// A numerical comparison with Float32 is descriptive, never quality acceptance.
@MainActor
enum NeodragonMotionReplay {
    struct Result {
        let reportURL: URL
        let head8FlowURL: URL
        let original24FlowURL: URL
        let head8MatchesCapturedBitwise: Bool
        let bothFlowsFinite: Bool
    }

    private static let sourceRevision = "d2abbe99f46577c4e1db682ad3c26832ec0c23b9"
    private static let weightsRevision = "5bdc87a4895a4fd148ca14c03181345d278d1040"
    private static let captureSHA256 = "75c7d43b49b448c4a62d0f5c32973c5f738ea802a52906f23578eb9083c09a27"
    private static let fixtureSHA256 = "f96e148e0ebb1204d21ff5ad17de502b1c46d36df56edc7dd85e14c77197ea20"
    private static let motionSHA256 = "b89af2ba645b5171aa843e8321af8ca43f9c978ed5b2ec333bd016e31c5c6f2e"
    private static let referenceReportSHA256 = "94686ec1d17557546a8e7cc0e1da7ac2d085c512b1a60c92c8ecf9792f9ece52"
    private static let referenceFlowSHA256 = "6c9efd4aa82a41ad0685cae8c136964b8575f7dee5e587285db8078cca2ca63b"
    private static let flowShape = [1, 16, 1, 40, 64]
    private static let firstBlockFileShapes = [
        "head8-block00-time-embedding-input.f32": [1, 1536],
        "head8-block00-hidden-input.f32": [1, 2440, 1536],
        "head8-block00-context-input.f32": [1, 128, 1536],
        "head8-block00-hidden-output.f32": [1, 2440, 1536],
        "head8-block00-context-output.f32": [1, 128, 1536]]
    private static let firstBlockMaximumBytes = 31_561_728

    static func replay(fixtureAt fixtureDirectory: URL, modelsAt baseDirectory: URL,
                       attentionVariantAt variantDirectory: URL, evidenceDirectory: URL,
                       benchmark: BenchmarkLog? = nil, control: GenerationControl = GenerationControl(),
                       head8Checkpoint: ((URL, URL) throws -> Void)? = nil,
                       progress: @escaping @Sendable (GenerationProgress) -> Void = { _ in }) async throws -> Result {
        try validateOutput(evidenceDirectory, protected: [fixtureDirectory, baseDirectory, variantDirectory])
        let evidence = try Evidence(directory: evidenceDirectory)
        do {
            let fixture = try loadFixture(fixtureDirectory)
            evidence.report.fixtureManifestSHA256 = fixtureSHA256
            evidence.report.captureManifestSHA256 = captureSHA256
            evidence.report.sourceRevision = sourceRevision
            evidence.report.weightsRevision = weightsRevision
            evidence.report.motionStageSHA256 = motionSHA256
            evidence.report.referenceReportSHA256 = referenceReportSHA256
            evidence.report.firstBlockCapture.sourceRevision = sourceRevision
            evidence.report.firstBlockCapture.weightsRevision = weightsRevision
            evidence.report.firstBlockCapture.captureManifestSHA256 = captureSHA256
            evidence.report.firstBlockCapture.fixtureManifestSHA256 = fixtureSHA256
            evidence.report.firstBlockCapture.motionStageSHA256 = motionSHA256
            try fixture.manifestData.write(to: evidenceDirectory.appendingPathComponent("fixture-manifest.json"), options: .withoutOverwriting)
            try fixture.motionData.write(to: evidenceDirectory.appendingPathComponent("motion-stage.json"), options: .withoutOverwriting)
            _ = try evidence.saveFlow(fixture.capturedFlow, shape: flowShape, name: "captured-head8-flow.f32")
            _ = try evidence.saveFlow(fixture.referenceFlow, shape: flowShape, name: "upstream-float32-flow.f32")

            let base = try NeodragonEngine.validateInstallation(at: baseDirectory)
            let variant = try NeodragonAttentionVariant.validateInstallation(at: variantDirectory)
            try variant.validateGeneration(seconds: 9, baseMaximumSeconds: base.maximumSeconds, motionComputePolicy: .cpuCompatibility)
            try require(base.sourceRevision == sourceRevision && base.weightsRevision == weightsRevision && base.maximumSeconds == 9,
                        "Installed base provenance differs from the captured motion fixture")
            try require(Set(variant.modelNames).isSubset(of: Set(base.modelNames)), "Attention partitions do not match the base installation")
            evidence.report.baseMetadataSHA256 = try fileSHA256(baseDirectory.appendingPathComponent("neodragon-runtime.json"))
            evidence.report.attentionMetadataSHA256 = try fileSHA256(variantDirectory.appendingPathComponent(NeodragonAttentionVariant.metadataFilename))
            evidence.report.firstBlockCapture.baseMetadataSHA256 = evidence.report.baseMetadataSHA256
            evidence.report.firstBlockCapture.attentionMetadataSHA256 = evidence.report.attentionMetadataSHA256
            evidence.report.status = "fixture-and-installation-validated"
            try evidence.flush()
            progress(.init(0.02, "Validating captured late motion inputs"))

            let auxiliary = ModelRunner(directory: baseDirectory, benchmark: benchmark, control: control, forceCPUOnly: true)
            let prepared = try await prepare(fixture, runner: auxiliary, evidence: evidence)
            evidence.report.auxiliaryLoadSeconds = auxiliary.modelLoadSeconds
            evidence.report.auxiliaryPredictionSeconds = auxiliary.modelPredictionSeconds
            evidence.report.status = "auxiliary-inputs-prepared"
            try evidence.flush()
            let overrides = Dictionary(uniqueKeysWithValues: variant.modelNames.map {
                ($0, variantDirectory.appendingPathComponent($0 + ".mlmodelc"))
            })
            let head8 = try await runChain("head8", groupSize: 8, prepared: prepared, fixture: fixture,
                runner: ModelRunner(directory: baseDirectory, benchmark: benchmark, control: control,
                                    forceCPUOnly: true, modelOverrides: overrides),
                evidence: evidence, progress: progress, progressStart: 0.10)
            // Retain the head8 result and its exact control comparison before
            // original24 starts. A mismatch is recorded, not asserted here.
            evidence.report.comparisons["head8VersusCaptured"] = try compare(head8, fixture.capturedFlow)
            evidence.report.comparisons["head8VersusUpstreamFloat32"] = try compare(head8, fixture.referenceFlow)
            evidence.report.head8MatchesCapturedBitwise = evidence.report.comparisons["head8VersusCaptured"]!.bitwiseIdentical
            try evidence.flush()
            // Preserve completed control evidence before the other model chain
            // can fail, time out or terminate the test process.
            try head8Checkpoint?(evidence.reportURL, evidenceDirectory.appendingPathComponent("head8-flow.f32"))

            let original24 = try await runChain("original24", groupSize: 24, prepared: prepared, fixture: fixture,
                runner: ModelRunner(directory: baseDirectory, benchmark: benchmark, control: control, forceCPUOnly: true),
                evidence: evidence, progress: progress, progressStart: 0.55)
            evidence.report.comparisons["original24VersusCaptured"] = try compare(original24, fixture.capturedFlow)
            evidence.report.comparisons["original24VersusUpstreamFloat32"] = try compare(original24, fixture.referenceFlow)
            evidence.report.comparisons["original24VersusHead8"] = try compare(original24, head8)
            evidence.report.firstDifferentBlock = (0..<18).first { index in
                let a = evidence.report.blocks.filter { $0.variant == "head8" && $0.index == index }.first!
                let b = evidence.report.blocks.filter { $0.variant == "original24" && $0.index == index }.first!
                return a.hidden.sha256 != b.hidden.sha256 || a.context?.sha256 != b.context?.sha256
            }
            let reproduced = evidence.report.comparisons["head8VersusCaptured"]!.bitwiseIdentical
            let finite = head8.allSatisfy(\.isFinite) && original24.allSatisfy(\.isFinite)
            evidence.report.head8MatchesCapturedBitwise = reproduced
            evidence.report.bothFlowsFinite = finite
            evidence.report.status = reproduced && finite ? "completed-control-reproduced" : "completed-control-mismatch"
            evidence.report.phase = "completed"
            try evidence.flush()
            progress(.init(1, "Captured motion comparison saved"))
            return Result(reportURL: evidence.reportURL,
                head8FlowURL: evidenceDirectory.appendingPathComponent("head8-flow.f32"),
                original24FlowURL: evidenceDirectory.appendingPathComponent("original24-flow.f32"),
                head8MatchesCapturedBitwise: reproduced, bothFlowsFinite: finite)
        } catch {
            evidence.report.status = "failed"
            evidence.report.error = String(describing: error)
            try? evidence.flush()
            throw error
        }
    }

    private struct FileRecord: Decodable { let file: String; let bytes: Int; let sha256: String }
    private struct Manifest: Decodable {
        let schemaVersion: Int
        let fixtureID, format, sourceRevision, weightsRevision, historyPolicy: String
        let captureManifestSHA256, motionStageSHA256, referenceReportSHA256, referenceFlowSHA256: String
        let referenceFlowShape: [Int]
        let files: [FileRecord]
    }
    private struct Motion: Decodable {
        struct Grid: Decodable { let file: String; let shape: [Int]; let scale: Int; let sha256: String }
        let unit, stage, tokenCount: Int
        let timestep: Float32
        let grids: [Grid]
        let contextFile, contextSHA256, pooledFile, pooledSHA256, flowFile, flowSHA256: String
        let contextShape, pooledShape, flowShape: [Int]
    }
    private struct Fixture {
        let manifestData, motionData: Data
        let motion: Motion
        let grids: [[Float32]]
        let context, pooled, capturedFlow, referenceFlow: [Float32]
    }

    private static func loadFixture(_ directory: URL) throws -> Fixture {
        let manifestData = try checkedFile(directory, name: "manifest.json", maximumBytes: 65_536)
        try require(sha256(manifestData) == fixtureSHA256, "Motion fixture manifest digest mismatch")
        let manifest = try JSONDecoder().decode(Manifest.self, from: manifestData)
        try require(manifest.schemaVersion == 1 && manifest.fixtureID == "cloud60-unit27-stage2-v1" &&
            manifest.format == "little-endian-float32-contiguous" && manifest.historyPolicy == "full-history-v1" &&
            manifest.sourceRevision == sourceRevision && manifest.weightsRevision == weightsRevision &&
            manifest.captureManifestSHA256 == captureSHA256 && manifest.motionStageSHA256 == motionSHA256 &&
            manifest.referenceReportSHA256 == referenceReportSHA256 && manifest.referenceFlowSHA256 == referenceFlowSHA256 &&
            manifest.referenceFlowShape == flowShape, "Motion fixture provenance mismatch")
        let expectedNames = Set((0..<28).map { String(format: "motion-grid-%02d.f32", $0) } +
            ["motion-context.f32", "motion-pooled.f32", "motion-flow.f32", "reference-flow.f32", "motion-stage.json"])
        try require(manifest.files.count == 33 && Set(manifest.files.map(\.file)) == expectedNames,
                    "Motion fixture file inventory mismatch")
        let contents = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        try require(contents == expectedNames.union(["manifest.json"]), "Unexpected motion fixture files")
        var files: [String: Data] = [:]
        var byteCount = manifestData.count
        for item in manifest.files {
            let data = try checkedFile(directory, name: item.file, maximumBytes: 1_000_000)
            try require(data.count == item.bytes && sha256(data) == item.sha256, "Motion fixture digest or size mismatch: \(item.file)")
            files[item.file] = data
            byteCount += data.count
        }
        try require(byteCount < 2_000_000, "Motion fixture exceeds its bounded size")
        let motionData = files["motion-stage.json"]!
        try require(sha256(motionData) == motionSHA256, "Captured stage metadata digest mismatch")
        let motion = try JSONDecoder().decode(Motion.self, from: motionData)
        try require(motion.unit == 27 && motion.stage == 2 && motion.tokenCount == 15 && motion.timestep == 386 && motion.grids.count == 28,
                    "Unexpected captured motion stage")
        var grids: [[Float32]] = []
        for (index, grid) in motion.grids.enumerated() {
            let scale = index < 25 ? 0 : (index == 25 ? 1 : 2)
            let dimensions = [(10, 16), (20, 32), (40, 64)][scale]
            let shape = [1, 16, 1, dimensions.0, dimensions.1]
            try require(grid.file == String(format: "motion-grid-%02d.f32", index) && grid.scale == scale && grid.shape == shape,
                        "Unexpected captured grid shape or order")
            grids.append(try floats(files[grid.file]!, shape: shape, checksum: grid.sha256))
        }
        try require(motion.contextFile == "motion-context.f32" && motion.contextShape == [1, 128, 1536] &&
            motion.pooledFile == "motion-pooled.f32" && motion.pooledShape == [1, 2048] &&
            motion.flowFile == "motion-flow.f32" && motion.flowShape == flowShape, "Captured conditioning shape mismatch")
        return Fixture(manifestData: manifestData, motionData: motionData, motion: motion, grids: grids,
            context: try floats(files[motion.contextFile]!, shape: motion.contextShape, checksum: motion.contextSHA256),
            pooled: try floats(files[motion.pooledFile]!, shape: motion.pooledShape, checksum: motion.pooledSHA256),
            capturedFlow: try floats(files[motion.flowFile]!, shape: flowShape, checksum: motion.flowSHA256),
            referenceFlow: try floats(files["reference-flow.f32"]!, shape: flowShape, checksum: referenceFlowSHA256))
    }

    private struct Prepared {
        let time, hidden: [Float32]
        let layout: NeodragonAttentionLayout
    }
    private static func prepare(_ fixture: Fixture, runner: ModelRunner, evidence: Evidence) async throws -> Prepared {
        evidence.report.phase = "time-and-patch-inputs"
        try evidence.flush()
        let output = try await runner.predict("time_embedding", [
            "timestep": feature(.init(scalars: [fixture.motion.timestep], shape: [1])),
            "pooled": feature(.init(scalars: fixture.pooled, shape: fixture.motion.pooledShape))])
        let time = try tensor(output, "time_embedding")
        try require(time.shape == [1, 1536] && time.scalars.allSatisfy(\.isFinite), "Invalid replay time embedding")
        evidence.report.auxiliary.append(record(time.scalars, shape: time.shape, name: "time_embedding"))
        var patches: [MLShapedArray<Float32>] = []
        for (index, grid) in fixture.motion.grids.enumerated() {
            let prediction = try await runner.predict("patch_s\(grid.scale)_p2", [
                "latent": feature(.init(scalars: fixture.grids[index], shape: grid.shape))])
            let patch = try tensor(prediction, "hidden")
            try require(patch.shape == [1, grid.shape[3] * grid.shape[4] / 4, 1536] && patch.scalars.allSatisfy(\.isFinite), "Invalid replay patch")
            evidence.report.auxiliary.append(record(patch.scalars, shape: patch.shape, name: String(format: "patch-%02d", index)))
            patches.append(patch)
        }
        let layout = NeodragonAttentionLayout(lengths: patches.map { $0.shape[1] }, textTokenCount: fixture.motion.tokenCount)
        try require(layout.imageTokens == 2440 && layout.totalTokens == 2568, "Unexpected replay attention geometry")
        evidence.report.geometry = [
            "mask": record(layout.mask, shape: [1, 1, 2568, 2568], name: "mask"),
            "cosine": record(layout.cosine, shape: [1, 2568, 1, 32], name: "cosine"),
            "sine": record(layout.sine, shape: [1, 2568, 1, 32], name: "sine")]
        let combined = MLShapedArray<Float32>(concatenating: patches, alongAxis: 1)
        return Prepared(time: time.scalars, hidden: combined.scalars, layout: layout)
    }

    private static func runChain(_ label: String, groupSize: Int, prepared: Prepared, fixture: Fixture,
                                 runner: ModelRunner, evidence: Evidence,
                                 progress: @escaping @Sendable (GenerationProgress) -> Void,
                                 progressStart: Double) async throws -> [Float32] {
        let start = ProcessInfo.processInfo.systemUptime
        evidence.report.status = "running-" + label
        let layout = prepared.layout
        var hidden = feature(.init(scalars: prepared.hidden, shape: [1, layout.imageTokens, 1536]))
        var context = feature(.init(scalars: fixture.context, shape: fixture.motion.contextShape))
        let time = feature(.init(scalars: prepared.time, shape: [1, 1536]))
        let mask = feature(.init(scalars: layout.mask, shape: [1, 1, layout.totalTokens, layout.totalTokens]))
        let cosine = feature(.init(scalars: layout.cosine, shape: [1, layout.totalTokens, 1, 32]))
        let sine = feature(.init(scalars: layout.sine, shape: [1, layout.totalTokens, 1, 32]))
        if label == "head8" {
            try await runner.checkpoint()
            evidence.report.phase = "head8-block-0-input-capture"
            // Read the actual features supplied below, after tensor wrapping.
            // These files replace no inputs and require no extra predictions.
            try evidence.saveFirstBlockFeature(time, name: "head8-block00-time-embedding-input.f32")
            try evidence.saveFirstBlockFeature(hidden, name: "head8-block00-hidden-input.f32")
            try evidence.saveFirstBlockFeature(context, name: "head8-block00-context-input.f32")
            evidence.report.firstBlockCapture.status = "inputs-captured"
            try evidence.flush()
        }
        for index in 0..<18 {
            evidence.report.phase = "\(label)-block-\(index)"
            try evidence.flush()
            progress(.init(progressStart + Double(index) / 18 * 0.40, "Replaying captured motion · \(label) · block \(index + 1) of 18"))
            runner.benchmark?.record("captured_motion_replay_block_started", fields: ["variant": label, "block": String(index)])
            let output = try await runner.predict(String(format: "transformer_block_%02d", index), [
                "hidden": hidden, "context": context, "time_embedding": time,
                "attention_mask": mask, "rope_cos": cosine, "rope_sin": sine], cpuOnly: true)
            hidden = try independentMotionFeature(output, "hidden_out", shape: [1, layout.imageTokens, 1536])
            let hiddenArray = MLShapedArray<Float32>(converting: hidden.multiArrayValue!)
            var contextRecord: TensorRecord?
            if index < 17 {
                context = try independentMotionFeature(output, "context_out", shape: [1, 128, 1536])
                let array = MLShapedArray<Float32>(converting: context.multiArrayValue!)
                contextRecord = record(array.scalars, shape: array.shape, name: "context_out")
            }
            evidence.report.blocks.append(.init(variant: label, index: index,
                hidden: record(hiddenArray.scalars, shape: hiddenArray.shape, name: "hidden_out"), context: contextRecord))
            if label == "head8" && index == 0 {
                try evidence.saveFirstBlockFeature(hidden, name: "head8-block00-hidden-output.f32")
                try evidence.saveFirstBlockFeature(context, name: "head8-block00-context-output.f32")
                try evidence.completeFirstBlockCapture()
            }
            try evidence.flush()
        }
        evidence.report.phase = label + "-output-head"
        try evidence.flush()
        let tail = Array(MLShapedArray<Float32>(converting: hidden.multiArrayValue!).scalars.suffix(640 * 1536))
        let output = try await runner.predict("output_s2", [
            "hidden": feature(.init(scalars: tail, shape: [1, 640, 1536])), "time_embedding": time])
        let flow = try tensor(output, "predicted_flow")
        let values = flow.scalars
        let saved = try evidence.saveFlow(values, shape: flow.shape, name: label + "-flow.f32")
        evidence.report.chains.append(.init(variant: label, attentionHeadGroupSize: groupSize, flow: saved,
            wallSeconds: ProcessInfo.processInfo.systemUptime - start, modelLoadSeconds: runner.modelLoadSeconds,
            modelPredictionSeconds: runner.modelPredictionSeconds, peakFootprintBytes: runner.peakMemory))
        try evidence.flush()
        // Save the output and partial report before validating final finiteness.
        try require(flow.shape == flowShape && saved.allFinite, "Replay produced an invalid final flow")
        return values
    }

    private struct TensorRecord: Codable {
        let name: String
        let shape: [Int]
        let sha256: String
        let allFinite: Bool
    }
    private struct BlockRecord: Codable { let variant: String; let index: Int; let hidden: TensorRecord; let context: TensorRecord? }
    private struct ChainRecord: Codable {
        let variant: String
        let attentionHeadGroupSize: Int
        let flow: TensorRecord
        let wallSeconds, modelLoadSeconds, modelPredictionSeconds: Double
        let peakFootprintBytes: UInt64
    }
    private struct Comparison: Codable {
        let elements: Int
        let bitwiseIdentical: Bool
        let relativeL2, rmse, maxAbsoluteError: Double
    }
    private struct CaptureTensorFile: Encodable {
        let file: String
        let shape: [Int]
        let bytes: Int
        let sha256: String
        let allFinite: Bool
    }
    private struct FirstBlockCapture: Encodable {
        let schemaVersion = 1
        let scope = "Actual head8 block0 inputs and outputs for matched-input numerical replay; no quality conclusion"
        let format = "little-endian-float32-contiguous"
        let tensorAxes = "NC for time embedding; NTC for hidden and context"
        let variant = "head8"
        let unit = 27, stage = 2, block = 0, tokenCount = 15
        let timestep: Float32 = 386
        let imageTokens = 2440, totalTokens = 2568
        let patchTokenLengths = Array(repeating: 40, count: 25) + [160, 640, 640]
        let maximumFiles = 5
        let maximumBytes = 31_561_728
        let geometryReportField = "geometry"
        let appCommit = ProcessInfo.processInfo.environment["CI_COMMIT"] ?? "local"
        let cloudBuild = ProcessInfo.processInfo.environment["CI_BUILD_NUMBER"] ?? "local"
        var sourceRevision, weightsRevision: String?
        var captureManifestSHA256, fixtureManifestSHA256, motionStageSHA256: String?
        var baseMetadataSHA256, attentionMetadataSHA256: String?
        var status = "pending"
        var files: [String: CaptureTensorFile] = [:]
        var totalBytes = 0
    }
    private struct Report: Encodable {
        let schemaVersion = 1
        let scope = "One captured unit27/stage2 prediction; head8 control reproduction and finite outputs only. No video generation or quality acceptance."
        let referenceInterpretation = "FP32 comparisons are descriptive. Upstream CLI defaults to BF16; the project 1% FP32 screen is not a quality standard."
        let computeUnits = "cpuOnly"
        let operatingSystem = ProcessInfo.processInfo.operatingSystemVersionString
        var status = "started"
        var phase = "preflight"
        var fixtureManifestSHA256, captureManifestSHA256, sourceRevision, weightsRevision: String?
        var motionStageSHA256, referenceReportSHA256, baseMetadataSHA256, attentionMetadataSHA256: String?
        var auxiliary: [TensorRecord] = []
        var geometry: [String: TensorRecord] = [:]
        var firstBlockCapture = FirstBlockCapture()
        var blocks: [BlockRecord] = []
        var chains: [ChainRecord] = []
        var comparisons: [String: Comparison] = [:]
        var auxiliaryLoadSeconds = 0.0
        var auxiliaryPredictionSeconds = 0.0
        var elapsedSeconds = 0.0
        var firstDifferentBlock: Int?
        var head8MatchesCapturedBitwise, bothFlowsFinite: Bool?
        var error: String?
    }
    @MainActor private final class Evidence {
        let directory: URL
        let reportURL: URL
        let started = ProcessInfo.processInfo.systemUptime
        var report = Report()
        init(directory: URL) throws {
            self.directory = directory
            reportURL = directory.appendingPathComponent("report.json")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try flush()
        }
        func flush() throws {
            report.elapsedSeconds = ProcessInfo.processInfo.systemUptime - started
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: reportURL, options: .atomic)
        }
        func saveFlow(_ values: [Float32], shape: [Int], name: String) throws -> TensorRecord {
            let data = NeodragonMotionReplay.bytes(values)
            try data.write(to: directory.appendingPathComponent(name), options: .withoutOverwriting)
            return .init(name: name, shape: shape, sha256: NeodragonMotionReplay.sha256(data), allFinite: values.allSatisfy(\.isFinite))
        }
        func saveFirstBlockFeature(_ value: MLFeatureValue, name: String) throws {
            guard let shape = firstBlockFileShapes[name], let array = value.multiArrayValue else {
                throw GenerationError.invalidTensor
            }
            try require(array.shape.map(\.intValue) == shape
                && report.firstBlockCapture.files[name] == nil
                && report.firstBlockCapture.files.count < firstBlockFileShapes.count,
                "Unexpected or duplicate first-block capture")
            try autoreleasepool {
                let values = MLShapedArray<Float32>(converting: array).scalars
                try require(values.count == shape.reduce(1, *) && values.allSatisfy(\.isFinite),
                            "Invalid first-block capture values")
                let data = NeodragonMotionReplay.bytes(values)
                try require(data.count == shape.reduce(1, *) * 4
                    && report.firstBlockCapture.totalBytes + data.count <= firstBlockMaximumBytes,
                    "First-block capture exceeds its bounded size")
                try data.write(to: directory.appendingPathComponent(name), options: .withoutOverwriting)
                report.firstBlockCapture.files[name] = .init(file: name, shape: shape, bytes: data.count,
                    sha256: NeodragonMotionReplay.sha256(data), allFinite: true)
                report.firstBlockCapture.totalBytes += data.count
                report.firstBlockCapture.status = "partial"
                // Preserve each completed file's identity even if a later write fails.
                try flush()
            }
        }
        func completeFirstBlockCapture() throws {
            try require(Set(report.firstBlockCapture.files.keys) == Set(firstBlockFileShapes.keys)
                && report.firstBlockCapture.totalBytes == firstBlockMaximumBytes,
                "Incomplete first-block numerical capture")
            report.firstBlockCapture.status = "completed"
            try flush()
        }
    }

    private static func compare(_ actual: [Float32], _ reference: [Float32]) throws -> Comparison {
        try require(actual.count == reference.count && !actual.isEmpty && actual.allSatisfy(\.isFinite) && reference.allSatisfy(\.isFinite),
                    "Cannot compare invalid replay outputs")
        var squared = 0.0, energy = 0.0, maximum = 0.0
        var identical = true
        for (a, b) in zip(actual, reference) {
            let delta = Double(a) - Double(b)
            squared += delta * delta
            energy += Double(b) * Double(b)
            maximum = max(maximum, abs(delta))
            identical = identical && a.bitPattern == b.bitPattern
        }
        return .init(elements: actual.count, bitwiseIdentical: identical,
                     relativeL2: sqrt(squared) / max(sqrt(energy), 1e-12), rmse: sqrt(squared / Double(actual.count)), maxAbsoluteError: maximum)
    }
    private static func record(_ values: [Float32], shape: [Int], name: String) -> TensorRecord {
        .init(name: name, shape: shape, sha256: sha256(bytes(values)), allFinite: values.allSatisfy(\.isFinite))
    }
    private static func bytes(_ values: [Float32]) -> Data {
        values.map { $0.bitPattern.littleEndian }.withUnsafeBytes { Data($0) }
    }
    private static func floats(_ data: Data, shape: [Int], checksum: String) throws -> [Float32] {
        try require(shape.allSatisfy { $0 > 0 } && data.count == shape.reduce(1, *) * 4 && sha256(data) == checksum, "Invalid fixture tensor bytes")
        let values = data.withUnsafeBytes { raw in
            (0..<(data.count / 4)).map { Float32(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
        try require(values.allSatisfy(\.isFinite), "Nonfinite motion fixture tensor")
        return values
    }
    private static func checkedFile(_ directory: URL, name: String, maximumBytes: Int) throws -> Data {
        try require(!name.isEmpty && name == URL(fileURLWithPath: name).lastPathComponent && !name.contains("/") && !name.contains("\\"), "Unsafe fixture filename")
        let url = directory.appendingPathComponent(name)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        try require(values.isRegularFile == true && values.isSymbolicLink != true && (values.fileSize ?? 0) > 0 && (values.fileSize ?? Int.max) <= maximumBytes,
                    "Invalid fixture file: \(name)")
        return try Data(contentsOf: url)
    }
    private static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func fileSHA256(_ url: URL) throws -> String { sha256(try Data(contentsOf: url)) }
    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw GenerationError.incompatibleModel("Captured motion replay: " + message) }
    }
    private static func validateOutput(_ output: URL, protected: [URL]) throws {
        try require(!FileManager.default.fileExists(atPath: output.path), "Evidence directory already exists")
        let path = output.resolvingSymlinksInPath().standardizedFileURL.path
        for directory in protected {
            let input = directory.resolvingSymlinksInPath().standardizedFileURL.path
            try require(path != input && !path.hasPrefix(input + "/"), "Evidence directory is inside an immutable input")
        }
    }
}
