import CoreML
import CryptoKit
import Foundation
import ZIPFoundation
@testable import LocalFrames
@testable import VideoEngine

/// Test-only preparation and numerical replay. The caller owns opt-in,
/// installation, timeout and attachments. Success is not video-quality acceptance.
@MainActor
enum NeodragonEncoderPrecisionReplay {
    struct Result {
        let compiledModelURL: URL
        let assetSHA256: String
        let reportURL: URL
    }

    nonisolated private static let sourceRevision = "d2abbe99f46577c4e1db682ad3c26832ec0c23b9"
    nonisolated private static let weightsRevision = "5bdc87a4895a4fd148ca14c03181345d278d1040"
    private static let imageShape = [1, 3, 1, 320, 512]
    private static let momentsShape = [1, 32, 1, 40, 64]
    private static let meanShape = [1, 16, 1, 40, 64]
    private static let maximumArchiveBytes: Int64 = 512 * 1_024 * 1_024
    private static let maximumExpandedBytes: Int64 = 1_024 * 1_024 * 1_024
    nonisolated private static let diagnosticLimit = 0.001

    static func prepare(fixtureAt fixture: URL, destination: URL, baseModelsAt base: URL,
                        benchmark: BenchmarkLog?, control: GenerationControl,
                        progress: @escaping @Sendable (GenerationProgress) -> Void) async throws -> Result {
        // Never overwrite an existing destination, including a dangling symlink.
        // Unsafe destinations cannot receive a report without touching user data.
        try validateDestination(destination, protected: [fixture, base])
        let evidence = try Evidence(destination)
        let staging = destination.appendingPathComponent("Staging", isDirectory: true)
        let compiled = destination.appendingPathComponent("image_encoder.mlmodelc", isDirectory: true)
        var succeeded = false
        defer {
            try? FileManager.default.removeItem(at: staging)
            if !succeeded { try? FileManager.default.removeItem(at: compiled) }
        }
        do {
            try await control.checkpoint(benchmark: benchmark)
            let (manifest, manifestData, cases) = try loadFixture(fixture)
            evidence.report.fixtureManifestSHA256 = hash(manifestData)
            evidence.report.asset = manifest.asset
            try manifestData.write(to: destination.appendingPathComponent("fixture-manifest.json"), options: .withoutOverwriting)
            let installed = try NeodragonEngine.validateInstallation(at: base)
            try require(installed.sourceRevision == sourceRevision && installed.weightsRevision == weightsRevision
                && installed.maximumSeconds == 9, "Installed base differs from the pinned nine-second checkpoint")
            evidence.report.baseMetadataSHA256 = try FileIntegrity.sha256(base.appendingPathComponent("neodragon-runtime.json"))
            evidence.report.baseEncoder = try fileIndex(base.appendingPathComponent("image_encoder.mlmodelc"), maximumBytes: maximumExpandedBytes)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            let free = try destination.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
            try require(free >= manifest.asset.bytes + manifest.asset.expandedBytes * 3 + 256 * 1_024 * 1_024,
                        "Insufficient storage for the private encoder preparation")

            let zip = staging.appendingPathComponent("image-encoder.zip")
            try await evidence.measure("download", benchmark: benchmark) {
                progress(.init(0.02, "Downloading the pinned FP32 image encoder diagnostic asset"))
                let state = DownloadState(limit: manifest.asset.bytes)
                defer { evidence.report.observedDownloadBytes = state.observedBytes }
                let bytes = try await download(manifest.asset, to: zip,
                    resume: staging.appendingPathComponent("image-encoder.resume"), state: state, progress: progress)
                evidence.report.downloadedBytes = bytes
            }
            try await evidence.measure("archive-verification", benchmark: benchmark) {
                try await control.checkpoint(benchmark: benchmark)
                let attributes = try zip.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                try require(attributes.isRegularFile == true && attributes.isSymbolicLink != true
                    && Int64(attributes.fileSize ?? -1) == manifest.asset.bytes, "Downloaded archive size/type mismatch")
                let digest = try FileIntegrity.sha256(zip)
                evidence.report.downloadedSHA256 = digest
                try require(digest == manifest.asset.sha256, "Downloaded archive SHA256 mismatch")
            }
            let extracted = staging.appendingPathComponent("Extracted", isDirectory: true)
            try await evidence.measure("extract-and-index", benchmark: benchmark) {
                progress(.init(0.25, "Validating the complete encoder archive before extraction"))
                let archive = try Archive(url: zip, accessMode: .read)
                let entries = try validatedEntries(archive, asset: manifest.asset)
                try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: false)
                try await extract(entries, from: archive, to: extracted, asset: manifest.asset, control: control, benchmark: benchmark)
                let index = try fileIndex(extracted, maximumBytes: manifest.asset.expandedBytes)
                try require(index == manifest.asset.files.sorted { $0.path < $1.path }, "Extracted file inventory or hash differs from the manifest")
                evidence.report.verifiedSourceFiles = index
                try FileManager.default.copyItem(at: extracted.appendingPathComponent("THIRD-PARTY-NOTICES.txt"),
                                                to: destination.appendingPathComponent("THIRD-PARTY-NOTICES.txt"))
            }
            try await evidence.measure("compile-private-encoder", benchmark: benchmark) {
                try await control.checkpoint(benchmark: benchmark)
                progress(.init(0.35, "Compiling the verified encoder in private diagnostic storage"))
                let temporary = try await MLModel.compileModel(at: extracted.appendingPathComponent("image_encoder.mlpackage"))
                defer { try? FileManager.default.removeItem(at: temporary) }
                try Task.checkCancellation()
                try FileManager.default.moveItem(at: temporary, to: compiled)
                evidence.report.compiledEncoder = try fileIndex(compiled, maximumBytes: maximumExpandedBytes)
            }

            // Download, extraction and compilation have finished. Predictions
            // use only these local URLs and separate, non-retaining CPU runners.
            let baseline = ModelRunner(directory: base, benchmark: benchmark, control: control, forceCPUOnly: true)
            let fp32 = ModelRunner(directory: base, benchmark: benchmark, control: control, forceCPUOnly: true,
                                   modelOverrides: ["image_encoder": compiled])
            defer {
                evidence.report.baseLoadSeconds = baseline.modelLoadSeconds
                evidence.report.basePredictionSeconds = baseline.modelPredictionSeconds
                evidence.report.fp32LoadSeconds = fp32.modelLoadSeconds
                evidence.report.fp32PredictionSeconds = fp32.modelPredictionSeconds
                evidence.report.peakSampledMemoryBytes = max(max(baseline.peakMemory, fp32.peakMemory),
                    benchmark?.peakSampledMemoryBytes ?? 0)
                evidence.report.thermalStates = baseline.thermalStates.union(fp32.thermalStates).sorted()
                try? evidence.flush()
            }
            for (index, item) in cases.enumerated() {
                try await evidence.measure("segment-\(item.segment)-replay", benchmark: benchmark) {
                    progress(.init(0.45 + Double(index) * 0.13, "Comparing image encoders for captured segment \(item.segment) of 4"))
                    let recordIndex = evidence.report.cases.count
                    evidence.report.cases.append(autoreleasepool {
                        CaseResult(segment: item.segment, inputSHA256: item.inputSHA256,
                                   captured: summary(item.captured), reference: summary(item.reference))
                    })
                    try evidence.flush()
                    let original = try await predict(item.input, runner: baseline)
                    autoreleasepool {
                        evidence.report.cases[recordIndex].base = summary(original)
                        evidence.report.cases[recordIndex].baseVersusCaptured = compare(original, item.captured)
                        evidence.report.cases[recordIndex].baseVersusReference = comparisons(original, item.reference)
                    }
                    try evidence.flush()
                    let candidate = try await predict(item.input, runner: fp32)
                    autoreleasepool {
                        evidence.report.cases[recordIndex].fp32 = summary(candidate)
                        evidence.report.cases[recordIndex].fp32VersusReference = comparisons(candidate, item.reference)
                    }
                    let result = evidence.report.cases[recordIndex]
                    let passed = result.base?.allFinite == true && result.fp32?.allFinite == true
                        && result.baseVersusCaptured?.bitwiseIdentical == true
                        && result.fp32VersusReference?.passes(limit: diagnosticLimit) == true
                    evidence.report.cases[recordIndex].passed = passed
                    try evidence.flush()
                    benchmark?.record("encoder_precision_case_completed", fields: ["segment": String(item.segment),
                        "baseBitwiseIdentical": String(result.baseVersusCaptured?.bitwiseIdentical == true),
                        "diagnosticGatePassed": String(passed), "qualityAcceptance": "not assessed"])
                }
            }
            evidence.report.baseLoadSeconds = baseline.modelLoadSeconds
            evidence.report.basePredictionSeconds = baseline.modelPredictionSeconds
            evidence.report.fp32LoadSeconds = fp32.modelLoadSeconds
            evidence.report.fp32PredictionSeconds = fp32.modelPredictionSeconds
            evidence.report.peakSampledMemoryBytes = max(max(baseline.peakMemory, fp32.peakMemory),
                benchmark?.peakSampledMemoryBytes ?? 0)
            evidence.report.thermalStates = baseline.thermalStates.union(fp32.thermalStates).sorted()
            evidence.report.phase = "diagnostic-gate"
            try evidence.flush()
            try require(evidence.report.cases.count == 4 && evidence.report.cases.allSatisfy { $0.passed == true },
                "Encoder diagnostic failed: base must reproduce captured whole moments bitwise; FP32 mean, normalized mean and whole moments must be finite with relativeL2 <= 0.001. This is not a quality score.")
            try Task.checkCancellation()
            evidence.report.status = "completed-diagnostic-gate-passed"
            evidence.report.phase = "completed"
            try evidence.flush()
            succeeded = true
            progress(.init(1, "Encoder precision diagnostic passed; video quality remains untested"))
            return Result(compiledModelURL: compiled, assetSHA256: manifest.asset.sha256, reportURL: evidence.url)
        } catch {
            evidence.report.status = "failed"
            evidence.report.error = String(describing: error)
            try? evidence.flush()
            throw error
        }
    }

    private struct IndexedFile: Codable, Equatable, Sendable { let path: String; let bytes: Int64; let sha256: String }
    private struct Asset: Codable, Sendable {
        let url: URL
        let bytes: Int64
        let sha256: String
        let expandedBytes: Int64
        let files: [IndexedFile]
    }
    private struct TensorFile: Decodable { let path: String; let shape: [Int]; let sha256: String }
    private struct FixtureCase: Decodable { let segment: Int; let input, capturedMoments, referenceMoments: TensorFile }
    private struct Manifest: Decodable {
        let schemaVersion: Int
        let sourceRevision, weightsRevision: String
        let asset: Asset
        let cases: [FixtureCase]
    }
    private struct LoadedCase {
        let segment: Int
        let inputSHA256: String
        let input, captured, reference: [Float32]
    }
    private static func loadFixture(_ directory: URL) throws -> (Manifest, Data, [LoadedCase]) {
        let data = try readFile(directory, path: "manifest.json", maximumBytes: 65_536)
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        try require(manifest.schemaVersion == 1 && manifest.sourceRevision == sourceRevision
            && manifest.weightsRevision == weightsRevision, "Fixture provenance/schema mismatch")
        let asset = manifest.asset
        let components = URLComponents(url: asset.url, resolvingAgainstBaseURL: false)
        let prefix = "/AgileJurf/OfflineVideoGen/releases/download/"
        let suffix = asset.url.path.hasPrefix(prefix) ? String(asset.url.path.dropFirst(prefix.count)) : ""
        try require(components?.scheme == "https" && components?.host == "github.com" && components?.user == nil
            && components?.password == nil && components?.port == nil && components?.query == nil && components?.fragment == nil
            && suffix.split(separator: "/", omittingEmptySubsequences: false).count == 2 && suffix.hasSuffix(".zip"),
            "Asset must be a pinned HTTPS project release ZIP")
        try safePath(suffix)
        try require((1...maximumArchiveBytes).contains(asset.bytes) && (1...maximumExpandedBytes).contains(asset.expandedBytes)
            && (3...256).contains(asset.files.count) && validHash(asset.sha256), "Invalid asset bounds or checksum")
        var total: Int64 = 0, paths = Set<String>(), folded = Set<String>()
        for file in asset.files {
            try safePath(file.path)
            try require(file.path == "THIRD-PARTY-NOTICES.txt" || file.path.hasPrefix("image_encoder.mlpackage/"), "Unexpected asset root")
            try require((1...maximumExpandedBytes).contains(file.bytes) && validHash(file.sha256)
                && paths.insert(file.path).inserted && folded.insert(file.path.lowercased()).inserted, "Invalid or duplicate asset file")
            try require(file.bytes <= asset.expandedBytes - total, "Asset expanded size exceeds its declared bound")
            total += file.bytes
        }
        try require(total == asset.expandedBytes && paths.contains("THIRD-PARTY-NOTICES.txt")
            && paths.contains("image_encoder.mlpackage/Manifest.json") && paths.contains(where: { $0.hasSuffix(".mlmodel") }),
            "Incomplete model package inventory or expanded size mismatch")
        try require(folded.isDisjoint(with: Set(parentPaths(of: paths).map { $0.lowercased() })), "Asset file conflicts with a parent directory")
        try require(manifest.cases.count == 4 && Set(manifest.cases.map(\.segment)) == Set(1...4), "Expected captured continuation segments 1...4")
        var tensorPaths = Set<String>(), loaded: [LoadedCase] = []
        for item in manifest.cases.sorted(by: { $0.segment < $1.segment }) {
            for file in [item.input, item.capturedMoments, item.referenceMoments] {
                try safePath(file.path)
                try require(file.path.hasSuffix(".f32") && validHash(file.sha256) && tensorPaths.insert(file.path.lowercased()).inserted,
                            "Invalid or repeated fixture tensor path/hash")
            }
            loaded.append(LoadedCase(segment: item.segment, inputSHA256: item.input.sha256,
                input: try readTensor(item.input, shape: imageShape, directory: directory),
                captured: try readTensor(item.capturedMoments, shape: momentsShape, directory: directory),
                reference: try readTensor(item.referenceMoments, shape: momentsShape, directory: directory)))
        }
        return (manifest, data, loaded)
    }

    private static func validatedEntries(_ archive: Archive, asset: Asset) throws -> [Entry] {
        let files = Dictionary(uniqueKeysWithValues: asset.files.map { ($0.path, $0) })
        let directories = parentPaths(of: Set(files.keys))
        var entries: [Entry] = [], seen = Set<String>(), seenFiles = Set<String>(), total: Int64 = 0
        var compressedTotal: UInt64 = 0
        for entry in archive {
            try Task.checkCancellation()
            try require(entries.count < 512, "Too many ZIP entries")
            let path = entry.type == .directory && entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
            try safePath(path)
            try require(seen.insert(path.lowercased()).inserted
                && entry.compressedSize <= UInt64(asset.bytes) - compressedTotal, "Duplicate or oversized ZIP entry")
            compressedTotal += entry.compressedSize
            switch entry.type {
            case .directory:
                try require(directories.contains(path) && entry.uncompressedSize == 0, "Unexpected ZIP directory")
            case .file:
                guard let file = files[path] else { throw invalid("Unindexed ZIP file: " + path) }
                try require(entry.uncompressedSize == UInt64(file.bytes) && file.bytes <= asset.expandedBytes - total,
                            "ZIP entry expanded size differs from the index")
                total += file.bytes; seenFiles.insert(path)
            case .symlink: throw invalid("ZIP symlinks are forbidden")
            }
            entries.append(entry)
        }
        try require(seenFiles == Set(files.keys) && total == asset.expandedBytes, "ZIP inventory is incomplete or oversized")
        return entries
    }

    private static func extract(_ entries: [Entry], from archive: Archive, to root: URL, asset: Asset,
                                control: GenerationControl, benchmark: BenchmarkLog?) async throws {
        let extraction = Progress()
        try await withTaskCancellationHandler(operation: {
            var total: Int64 = 0
            for entry in entries where entry.type == .file {
                try await control.checkpoint(benchmark: benchmark)
                let url = root.appendingPathComponent(entry.path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: url, options: .withoutOverwriting)
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                var count: UInt64 = 0
                let crc = try archive.extract(entry, bufferSize: 1_024 * 1_024, progress: extraction) { chunk in
                    try Task.checkCancellation()
                    try require(UInt64(chunk.count) <= entry.uncompressedSize - count
                        && Int64(chunk.count) <= asset.expandedBytes - total, "Decompressed bytes exceed the verified ZIP index")
                    try autoreleasepool { try handle.write(contentsOf: chunk) }
                    count += UInt64(chunk.count); total += Int64(chunk.count)
                }
                try require(count == entry.uncompressedSize && crc == entry.checksum, "Extracted entry length or CRC mismatch")
            }
            try require(total == asset.expandedBytes, "Extracted byte count mismatch")
        }, onCancel: { extraction.cancel() })
    }

    private final class DownloadState: @unchecked Sendable {
        private let lock = NSLock()
        private let limit: Int64
        private var cancel: (@Sendable () -> Void)?
        private var maximum: Int64 = 0
        init(limit: Int64) { self.limit = limit }
        func observe(_ count: Int64) {
            let action = lock.withLock { () -> (@Sendable () -> Void)? in
                maximum = max(maximum, count); return maximum > limit ? cancel : nil
            }
            action?()
        }
        func setCancel(_ action: @escaping @Sendable () -> Void) {
            let exceeded = lock.withLock { cancel = action; return maximum > limit }
            if exceeded { action() }
        }
        func clear() { lock.withLock { cancel = nil } }
        var exceeded: Bool { lock.withLock { maximum > limit } }
        var observedBytes: Int64 { lock.withLock { maximum } }
    }
    private static func download(_ asset: Asset, to url: URL, resume: URL,
                                 state: DownloadState,
                                 progress: @escaping @Sendable (GenerationProgress) -> Void) async throws -> Int64 {
        let worker = Task {
            try await ModelDownloader(destination: url, resumeFile: resume).download(asset.url) { count in
                state.observe(count)
                progress(.init(0.02 + 0.18 * min(1, Double(count) / Double(asset.bytes)), "Downloading pinned encoder · \(count) bytes"))
            }
        }
        state.setCancel { worker.cancel() }
        defer { state.clear() }
        do {
            try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        } catch {
            if state.exceeded { throw invalid("Download exceeded its pinned byte count") }
            throw error
        }
        try require(!state.exceeded, "Download exceeded its pinned byte count")
        return Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1)
    }

    private static func predict(_ input: [Float32], runner: ModelRunner) async throws -> [Float32] {
        let result = try await runner.predict("image_encoder", ["image": feature(.init(scalars: input, shape: imageShape))], cpuOnly: true)
        return try autoreleasepool {
            let value = try tensor(result, "moments")
            try require(value.shape == momentsShape, "Image encoder output shape \(value.shape) differs from captured moments \(momentsShape)")
            return value.scalars
        }
    }

    private struct TensorStats: Codable {
        let shape: [Int]
        let sha256: String
        let count, nonfiniteCount: Int
        let minimum, maximum, average, rms: Double?
        var allFinite: Bool { nonfiniteCount == 0 }
    }
    private struct MomentStats: Codable {
        let fullMoments, mean, normalizedMean: TensorStats
        var allFinite: Bool { fullMoments.allFinite && mean.allFinite && normalizedMean.allFinite }
    }
    private struct Comparison: Codable {
        let bitwiseIdentical: Bool
        let relativeL2, rmse, maximumAbsoluteError: Double?
    }
    private struct Comparisons: Codable {
        let fullMoments, mean, normalizedMean: Comparison
        func passes(limit: Double) -> Bool {
            [fullMoments, mean, normalizedMean].allSatisfy { ($0.relativeL2 ?? .infinity) <= limit }
        }
    }
    private struct CaseResult: Codable {
        let segment: Int
        let inputSHA256: String
        let captured, reference: MomentStats
        var base: MomentStats? = nil
        var fp32: MomentStats? = nil
        var baseVersusCaptured: Comparison? = nil
        var baseVersusReference: Comparisons? = nil
        var fp32VersusReference: Comparisons? = nil
        var passed: Bool? = nil
    }
    private static func mean(_ moments: [Float32]) -> [Float32] { Array(moments.prefix(16 * 40 * 64)) }
    private static func normalized(_ values: [Float32]) -> [Float32] { values.map { ($0 - 0.1490) * 0.5430 } }
    private static func summary(_ values: [Float32]) -> MomentStats {
        let mu = mean(values)
        return .init(fullMoments: stats(values, shape: momentsShape), mean: stats(mu, shape: meanShape),
                     normalizedMean: stats(normalized(mu), shape: meanShape))
    }
    private static func stats(_ values: [Float32], shape: [Int]) -> TensorStats {
        let finite = values.allSatisfy(\.isFinite)
        let data = values.map { $0.bitPattern.littleEndian }.withUnsafeBytes { Data($0) }
        let doubles = finite ? values.map(Double.init) : []
        return TensorStats(shape: shape, sha256: hash(data), count: values.count,
            nonfiniteCount: values.reduce(0) { $0 + ($1.isFinite ? 0 : 1) }, minimum: doubles.min(), maximum: doubles.max(),
            average: finite ? doubles.reduce(0, +) / Double(values.count) : nil,
            rms: finite ? sqrt(doubles.reduce(0) { $0 + $1 * $1 } / Double(values.count)) : nil)
    }
    private static func compare(_ actual: [Float32], _ reference: [Float32]) -> Comparison {
        guard actual.count == reference.count, !actual.isEmpty else { return .init(bitwiseIdentical: false, relativeL2: nil, rmse: nil, maximumAbsoluteError: nil) }
        let identical = zip(actual, reference).allSatisfy { $0.bitPattern == $1.bitPattern }
        guard actual.allSatisfy(\.isFinite), reference.allSatisfy(\.isFinite) else {
            return .init(bitwiseIdentical: identical, relativeL2: nil, rmse: nil, maximumAbsoluteError: nil)
        }
        var squared = 0.0, energy = 0.0, maximum = 0.0
        for (a, b) in zip(actual, reference) {
            let delta = Double(a) - Double(b)
            squared += delta * delta; energy += Double(b) * Double(b); maximum = max(maximum, abs(delta))
        }
        return .init(bitwiseIdentical: identical, relativeL2: energy > 0 ? sqrt(squared / energy) : (squared == 0 ? 0 : nil),
                     rmse: sqrt(squared / Double(actual.count)), maximumAbsoluteError: maximum)
    }
    private static func comparisons(_ actual: [Float32], _ reference: [Float32]) -> Comparisons {
        let a = mean(actual), b = mean(reference)
        return .init(fullMoments: compare(actual, reference), mean: compare(a, b), normalizedMean: compare(normalized(a), normalized(b)))
    }

    private struct Timing: Codable { let stage: String; let seconds: Double; let completed: Bool }
    private struct Report: Encodable {
        let schemaVersion = 1
        let scope = "Four captured continuation image encodings; numerical precision diagnostic only, not video-quality acceptance"
        let sourceRevision = NeodragonEncoderPrecisionReplay.sourceRevision
        let weightsRevision = NeodragonEncoderPrecisionReplay.weightsRevision
        let relativeL2Gate = NeodragonEncoderPrecisionReplay.diagnosticLimit
        let computeUnits = "cpuOnly for both independent runners"
        let memoryMeasurementScope = "Whole-preflight sampled app-process footprint including preparation when a benchmark is supplied; otherwise runner checkpoints only. Excludes separate Core ML service and GPU memory; not a process-lifetime peak."
        let normalizedMean = "(mu - 0.1490) * 0.5430; no posterior sampling"
        let tensorFormat = "little-endian-float32-contiguous-NCTHW"
        let operatingSystem = ProcessInfo.processInfo.operatingSystemVersionString
        var status = "started", phase = "preflight"
        var fixtureManifestSHA256, baseMetadataSHA256, downloadedSHA256: String?
        var asset: Asset?
        var downloadedBytes: Int64?
        var observedDownloadBytes: Int64?
        var baseEncoder: [IndexedFile] = [], verifiedSourceFiles: [IndexedFile] = [], compiledEncoder: [IndexedFile] = []
        var cases: [CaseResult] = [], timings: [Timing] = []
        var baseLoadSeconds = 0.0, basePredictionSeconds = 0.0, fp32LoadSeconds = 0.0, fp32PredictionSeconds = 0.0
        var peakSampledMemoryBytes: UInt64 = 0
        var thermalStates: [String] = []
        var elapsedSeconds = 0.0
        var error: String?
    }
    @MainActor private final class Evidence {
        let url: URL
        private let start = ProcessInfo.processInfo.systemUptime
        var report = Report()
        init(_ directory: URL) throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            url = directory.appendingPathComponent("report.json")
            try flush()
        }
        func flush() throws {
            report.elapsedSeconds = ProcessInfo.processInfo.systemUptime - start
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: url, options: .atomic)
        }
        func measure<T>(_ stage: String, benchmark: BenchmarkLog?, operation: () async throws -> T) async throws -> T {
            report.phase = stage; try flush()
            let start = ProcessInfo.processInfo.systemUptime
            benchmark?.record("encoder_precision_stage_started", fields: ["stage": stage])
            do {
                let value = try await operation()
                report.timings.append(.init(stage: stage, seconds: ProcessInfo.processInfo.systemUptime - start, completed: true))
                try flush(); return value
            } catch {
                if report.timings.last?.stage != stage {
                    report.timings.append(.init(stage: stage, seconds: ProcessInfo.processInfo.systemUptime - start, completed: false))
                }
                try? flush(); throw error
            }
        }
    }

    private static func readTensor(_ file: TensorFile, shape: [Int], directory: URL) throws -> [Float32] {
        try require(file.shape == shape, "Fixture tensor shape mismatch: " + file.path)
        let bytes = shape.reduce(1, *) * 4
        let data = try readFile(directory, path: file.path, maximumBytes: bytes)
        try require(data.count == bytes && hash(data) == file.sha256, "Fixture tensor size/hash mismatch: " + file.path)
        let values = data.withUnsafeBytes { raw in
            (0..<(bytes / 4)).map { Float32(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
        try require(values.allSatisfy(\.isFinite), "Nonfinite fixture tensor: " + file.path)
        return values
    }
    private static func readFile(_ root: URL, path: String, maximumBytes: Int) throws -> Data {
        try safePath(path)
        let components = path.split(separator: "/").map(String.init)
        var url = root
        let rootValues = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        try require(root.isFileURL && rootValues.isDirectory == true && rootValues.isSymbolicLink != true, "Invalid fixture root")
        for (index, component) in components.enumerated() {
            url.appendPathComponent(component)
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            try require(values.isSymbolicLink != true, "Fixture symlinks are forbidden")
            if index < components.count - 1 { try require(values.isDirectory == true, "Invalid fixture parent") }
            else { try require(values.isRegularFile == true && (values.fileSize ?? 0) > 0 && (values.fileSize ?? Int.max) <= maximumBytes, "Fixture file exceeds its bound or is not regular") }
        }
        return try Data(contentsOf: url)
    }
    private static func fileIndex(_ root: URL, maximumBytes: Int64) throws -> [IndexedFile] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let rootValues = try root.resourceValues(forKeys: Set(keys))
        try require(rootValues.isDirectory == true && rootValues.isSymbolicLink != true, "Invalid model directory")
        var enumerationError: Error?
        guard let iterator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, errorHandler: { _, error in enumerationError = error; return false }) else { throw invalid("Could not enumerate model files") }
        let prefix = root.standardizedFileURL.path + "/"
        var index: [IndexedFile] = [], total: Int64 = 0, seen = Set<String>(), count = 0
        for case let url as URL in iterator {
            try Task.checkCancellation(); count += 1
            try require(count <= 512 && url.standardizedFileURL.path.hasPrefix(prefix), "Model file index exceeds its bound")
            let path = String(url.standardizedFileURL.path.dropFirst(prefix.count))
            try safePath(path)
            let values = try url.resourceValues(forKeys: Set(keys))
            try require(values.isSymbolicLink != true && seen.insert(path.lowercased()).inserted, "Model symlink or duplicate path")
            if values.isDirectory == true { continue }
            let bytes = Int64(values.fileSize ?? -1)
            try require(values.isRegularFile == true && bytes >= 0 && bytes <= maximumBytes - total, "Invalid or oversized model file")
            total += bytes
            index.append(.init(path: path, bytes: bytes, sha256: try FileIntegrity.sha256(url)))
        }
        if let enumerationError { throw enumerationError }
        try require(!index.isEmpty, "Model file index is empty")
        return index.sorted { $0.path < $1.path }
    }
    private static func parentPaths(of paths: Set<String>) -> Set<String> {
        var result = Set<String>()
        for path in paths {
            let components = path.split(separator: "/")
            for count in 1..<components.count { result.insert(components.prefix(count).joined(separator: "/")) }
        }
        return result
    }
    private static func safePath(_ path: String) throws {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-/")
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        try require(!path.isEmpty && path.utf8.count <= 512 && components.count <= 12
            && path.unicodeScalars.allSatisfy { allowed.contains($0) }
            && components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }, "Unsafe relative path")
    }
    private static func validHash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func validateDestination(_ destination: URL, protected: [URL]) throws {
        let fm = FileManager.default
        try require(destination.isFileURL && !fm.fileExists(atPath: destination.path)
            && (try? fm.destinationOfSymbolicLink(atPath: destination.path)) == nil, "Diagnostic destination must be a new local path")
        let parent = try destination.deletingLastPathComponent().resourceValues(forKeys: [.isDirectoryKey])
        try require(parent.isDirectory == true, "Diagnostic destination parent must exist")
        let output = destination.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        for url in protected {
            let input = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            try require(!output.starts(with: input) && !input.starts(with: output), "Diagnostic destination overlaps immutable input")
        }
    }
    private static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func invalid(_ detail: String) -> NSError {
        NSError(domain: "NeodragonEncoderPrecisionReplay", code: 1, userInfo: [NSLocalizedDescriptionKey: detail])
    }
    private static func require(_ condition: @autoclosure () -> Bool, _ detail: String) throws {
        guard condition() else { throw invalid(detail) }
    }
}
