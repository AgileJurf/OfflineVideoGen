import AVFoundation
import CoreML
import CryptoKit
import UIKit
import XCTest
@testable import LocalFrames
@testable import VideoEngine

/// Opt-in integration test, NOT a fixture or a production generation fallback.
/// Select the RealModel9sAV plan explicitly. Ordinary tests never download weights.
@MainActor
final class FullModelCloudTests: XCTestCase {
    func testNineSecondVideoWithRealAudio() async throws {
        guard ProcessInfo.processInfo.environment["LOCALFRAMES_REAL_NINE_SECOND_AV"] == "download-and-run-once" else {
            throw XCTSkip("Real model download/inference requires the dedicated RealModel9sAV test plan")
        }
        executionTimeAllowance = 5_400
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("LocalFrames-RealModel-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let prompt = "A small sailboat glides across a calm lake at sunrise."
        let request = try NeodragonGenerationRequest(prompt: prompt, duration: 9, seed: 42)
        let audioRequest = try SceneAudioRequest(prompt: prompt, duration: 9, seed: 42)
        let base = try NeodragonManifest.bundled()
        let attention = try NeodragonManifest.bundled(attentionTrial: true)
        let audio = try SceneAudioManifest.bundled()
        let environment: [String: String] = [
            "scope": "Xcode Cloud simulator real-model integration; NOT physical iPhone validation",
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "hostPhysicalMemoryBytes": String(ProcessInfo.processInfo.physicalMemory),
            "logicalProcessors": String(ProcessInfo.processInfo.processorCount),
            "freeStorageBytes": String(try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0),
            "downloadBytes": String(base.downloadBytes + attention.downloadBytes + audio.downloadBytes),
            "videoModel": base.modelVersion, "attentionModel": attention.modelVersion, "audioModel": audio.modelVersion,
            "commit": ProcessInfo.processInfo.environment["CI_COMMIT"] ?? "local",
            "cloudBuild": ProcessInfo.processInfo.environment["CI_BUILD_NUMBER"] ?? "local",
            "inferenceNetwork": "Installed Core ML components only; no inference service",
            "prompt": prompt, "seed": "42", "durationSeconds": "9", "timeoutSeconds": "5400"]
        attach(try JSONEncoder().encode(environment), name: "environment.json")
        print("REAL_MODEL_PREFLIGHT \(environment)")
        let installationURL = root.appendingPathComponent("installation.jsonl")
        let installationLog = try BenchmarkLog(url: installationURL, kind: "installation", metadata: environment)
        let generationURL = root.appendingPathComponent("generation.jsonl")
        var generationLog: BenchmarkLog?
        defer {
            attach(installationURL)
            attach(generationURL)
        }
        let reporter = Reporter()
        let report: @Sendable (GenerationProgress) -> Void = { reporter.report($0) }
        let worker = Task {
            let installer = NeodragonInstaller(root: root.appendingPathComponent("Video"))
            try await installer.install(base, benchmark: installationLog, stage: { print("REAL_MODEL_INSTALL \($0.rawValue)") }, progress: report)
            let baseDirectory = await installer.installed
            let variant = NeodragonInstaller(root: root.appendingPathComponent("Attention"))
            try await variant.install(attention, baseAt: baseDirectory, benchmark: installationLog,
                                      stage: { print("REAL_MODEL_INSTALL \($0.rawValue)") }, progress: report)
            let variantDirectory = await variant.installed
            let audioInstaller = SceneAudioInstaller(root: root.appendingPathComponent("Audio"))
            try await audioInstaller.install(audio, benchmark: installationLog,
                                             stage: { print("REAL_MODEL_INSTALL \($0.rawValue)") }, progress: report)
            let audioDirectory = await audioInstaller.installed
            try installationLog.finish(status: "succeeded")
            attach(installationURL)
            let installed = try NeodragonEngine.validateInstallation(at: baseDirectory)
            var metadata = environment
            metadata["modelRevision"] = NeodragonModel.weightsRevision
            metadata["profileID"] = NeodragonAttentionVariant.profileID
            metadata["requestedSceneAudio"] = "true"
            metadata["expectedPartitions"] = installed.modelNames.joined(separator: ",")
            metadata["expectedEvaluations"] = String(4 + (try NeodragonModel.geometry(seconds: 9).latentFrames - 1) * 3)
            metadata["width"] = "512"; metadata["height"] = "320"; metadata["fps"] = "24"
            let log = try BenchmarkLog(url: generationURL, kind: "generation", metadata: metadata)
            generationLog = log
            let control = GenerationControl()
            let libraryRoot = root.appendingPathComponent("Library")
            let library = VideoLibrary(root: libraryRoot)
            let output = root.appendingPathComponent("generated.mp4")
            let outcome = try await SceneGenerationJob.run(audioRequest: audioRequest,
                provider: StableSceneAudio(directory: audioDirectory), temporaryDirectory: root,
                library: library, control: control, benchmark: log, originalSaved: { original in
                    self.attach(library.videoURL(original.id), name: "nine-second-original.mp4")
                    self.attach(library.metadataURL(original.id), name: "nine-second-original.json")
                }, progress: report) {
                    let metrics = try await NeodragonEngine().generate(request, modelsAt: baseDirectory,
                        output: output, benchmark: log, control: control,
                        motionComputePolicy: .cpuCompatibility, attentionVariantAt: variantDirectory,
                        progress: report)
                    log.record("video_save_begin")
                    let saved = try await library.addNeodragon(temporaryURL: output, request: request,
                        metrics: metrics, requestedSceneAudio: audioRequest)
                    log.record("video_save_complete", fields: ["originalVideoID": saved.id.uuidString])
                    return saved
                }
            guard case .withSound(let original, let combined) = outcome else {
                if case .soundIncomplete(_, let message, _) = outcome {
                    throw GenerationError.encodingFailed("Real audio job incomplete: " + message)
                }
                throw GenerationError.encodingFailed("Expected real video and audio")
            }
            let originalURL = library.videoURL(original.id), combinedURL = library.videoURL(combined.id)
            self.attach(combinedURL, name: "nine-second-with-real-audio.mp4")
            self.attach(library.metadataURL(combined.id), name: "nine-second-with-real-audio.json")
            try await VideoMediaValidation.validate(combinedURL, width: 512, height: 320, fps: 24, seconds: 9, hasAudio: true)
            let before = try await Self.pictureHashes(originalURL, decoded: false)
            let after = try await Self.pictureHashes(combinedURL, decoded: false)
            guard before.count == 216, before == after else {
                throw GenerationError.encodingFailed("Audio composition changed or lost generated pictures")
            }
            let decoded = try await Self.pictureHashes(combinedURL, decoded: true)
            guard decoded.count == 216, Set(decoded).count > 1 else {
                throw GenerationError.encodingFailed("The output is incomplete or entirely static")
            }
            let rms = try await Self.soundRMS(combinedURL)
            guard rms > 0.000_001 else { throw SceneAudioError.invalidOutput }
            let reopened = try await VideoLibrary(root: libraryRoot).list()
            guard Set(reopened.map(\.id)) == Set([original.id, combined.id]) else {
                throw GenerationError.encodingFailed("Completed library records could not be reopened")
            }
            let exports = LocalExports(root: root.appendingPathComponent("Exports"), historyURL: root.appendingPathComponent("exports.json"))
            let exported = try await exports.publish([.init(url: combinedURL, folder: .videos, filename: "nine-second-with-real-audio.mp4")])
            let copy = try XCTUnwrap(exported.first)
            guard try FileIntegrity.sha256(copy) == FileIntegrity.sha256(combinedURL) else {
                throw GenerationError.encodingFailed("Export did not preserve the combined movie")
            }
            let evidence: [String: String] = ["decodedFrames": String(decoded.count),
                "distinctDecodedFrames": String(Set(decoded).count), "audioRMS": String(rms),
                "originalSHA256": try FileIntegrity.sha256(originalURL), "combinedSHA256": try FileIntegrity.sha256(combinedURL),
                "videoInferenceSeconds": String(original.metrics.elapsedSeconds),
                "peakSampledMemoryBytes": String(original.metrics.peakSampledMemoryBytes),
                "audioInferenceSeconds": String(combined.sceneAudio?.metrics.elapsedSeconds ?? 0),
                "qualityReview": "Human motion/prompt-adherence review still required", "physicalDevice": "Not tested"]
            attach(try JSONEncoder().encode(evidence), name: "media-evidence.json")
            try log.finish(status: "succeeded", fields: evidence)
            print("REAL_MODEL_NINE_SECOND_AV_COMPLETED \(evidence)")
        }
        let observer = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: .main) { _ in
                Task { @MainActor in
                    (generationLog ?? installationLog).record("memory_warning", fields: ["visibleStage": reporter.lastMessage])
                    worker.cancel()
                }
            }
        defer { NotificationCenter.default.removeObserver(observer) }
        do { try await worker.value }
        catch {
            var fields = BenchmarkLog.diagnosticErrorFields(error)
            fields["error"] = String(describing: error); fields["visibleStage"] = reporter.lastMessage
            try? (generationLog ?? installationLog).finish(status: "failed", fields: fields)
            print("REAL_MODEL_NINE_SECOND_AV_FAILED \(fields)")
            throw error
        }
    }

    private func attach(_ data: Data, name: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func attach(_ url: URL, name: String? = nil) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let attachment = XCTAttachment(contentsOfFile: url)
        attachment.name = name ?? url.lastPathComponent; attachment.lifetime = .keepAlways; add(attachment)
    }

    private final class Reporter: @unchecked Sendable {
        private let lock = NSLock()
        private var message = "preparing"
        private var lastPrint = 0.0
        var lastMessage: String { lock.withLock { message } }
        func report(_ progress: GenerationProgress) {
            lock.withLock {
                let now = ProcessInfo.processInfo.systemUptime
                if message != progress.message || now - lastPrint >= 30 {
                    print("REAL_MODEL_PROGRESS \(progress.fraction) \(progress.message)"); lastPrint = now
                }
                message = progress.message
            }
        }
    }

    private static func pictureHashes(_ url: URL, decoded: Bool) async throws -> [String] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: decoded ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] : nil)
        output.alwaysCopiesSampleData = false; reader.add(output)
        guard reader.startReading() else { throw GenerationError.invalidTensor }
        var hashes: [String] = []
        while let hash: String = try autoreleasepool(invoking: {
            guard let sample = output.copyNextSampleBuffer() else { return nil }
            if CMSampleBufferGetNumSamples(sample) == 0 { return "" }
            var digest = SHA256()
            if decoded {
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { throw GenerationError.invalidTensor }
                CVPixelBufferLockBaseAddress(buffer, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
                guard let bytes = CVPixelBufferGetBaseAddress(buffer) else { throw GenerationError.invalidTensor }
                for row in 0..<CVPixelBufferGetHeight(buffer) {
                    digest.update(data: Data(bytes: bytes.advanced(by: row * CVPixelBufferGetBytesPerRow(buffer)), count: CVPixelBufferGetWidth(buffer) * 4))
                }
            } else {
                guard let buffer = CMSampleBufferGetDataBuffer(sample) else { throw GenerationError.invalidTensor }
                var data = Data(count: CMBlockBufferGetDataLength(buffer))
                let status = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
                guard status == kCMBlockBufferNoErr else { throw GenerationError.invalidTensor }
                digest.update(data: data)
            }
            return digest.finalize().map { String(format: "%02x", $0) }.joined()
        }) { if !hash.isEmpty { hashes.append(hash) } }
        guard reader.status == .completed else { throw GenerationError.invalidTensor }
        return hashes
    }

    private static func soundRMS(_ url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false])
        reader.add(output); guard reader.startReading() else { throw SceneAudioError.invalidOutput }
        var count = 0, energy = 0.0
        while let result: (Int, Double) = try autoreleasepool(invoking: {
            guard let sample = output.copyNextSampleBuffer() else { return nil }
            if CMSampleBufferGetNumSamples(sample) == 0 { return (0, 0) }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { throw SceneAudioError.invalidOutput }
            var values = [Float32](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            let status = values.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            guard status == kCMBlockBufferNoErr, values.allSatisfy(\.isFinite) else { throw SceneAudioError.invalidOutput }
            return (values.count, values.reduce(0.0) { $0 + Double($1) * Double($1) })
        }) { count += result.0; energy += result.1 }
        guard reader.status == .completed, count > 0 else { throw SceneAudioError.invalidOutput }
        return sqrt(energy / Double(count))
    }
}
