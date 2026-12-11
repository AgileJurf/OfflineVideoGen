import AVFoundation
import CoreML
import CryptoKit
import XCTest
@testable import LocalFrames
@testable import VideoEngine

/// These fixtures test orchestration and real media encoding, not AI inference.
/// The tone and colored frames exist only in this test target.
@MainActor
final class SceneAudioTests: XCTestCase {
    private let prompt = "Rain falls on a quiet lake."

    func testBundledAudioPackageIsCompleteAndOptional() throws {
        let manifest = try SceneAudioManifest.bundled()
        XCTAssertEqual(manifest.archives.count, 4)
        XCTAssertEqual(manifest.downloadBytes, 1_618_038_935)
        XCTAssertEqual(Set(manifest.archives.flatMap(\.models)), Set(StableSceneAudioModel.modelNames))
        XCTAssertTrue(StableSceneAudioModel.licenseNotices.contains("STABILITY AI COMMUNITY LICENSE"))
        XCTAssertTrue(StableSceneAudioModel.licenseNotices.contains("Apache License"))
    }

    func testPingpongScheduleAndNumericalFailures() throws {
        // At t=1, tNext=7/8, pingpong blends a denoised estimate with fresh noise.
        // Euler would produce a different answer, so this catches sampler drift.
        XCTAssertEqual(try SceneAudioSampling.pingpong(latent: [2], velocity: [4], noise: [8], step: 0), [6.75])
        XCTAssertEqual(try SceneAudioSampling.pingpong(latent: [2], velocity: [4], noise: [8], step: 7), [1.5])
        XCTAssertThrowsError(try SceneAudioSampling.pingpong(latent: [.nan], velocity: [0], noise: [0], step: 0))
        XCTAssertThrowsError(try SceneAudioSampling.pingpong(latent: [1], velocity: [], noise: [0], step: 0))
        XCTAssertThrowsError(try SceneAudioSampling.pingpong(latent: [1], velocity: [0], noise: [0], step: 8))
    }

    func testWaveWriterInterleavesStereoAndPreservesExistingOutput() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let output = root.appendingPathComponent("verified.wav")
        var samples = [Float32](repeating: 0.25, count: 524_288) + [Float32](repeating: -0.5, count: 524_288)
        try StableSceneAudio.writeWave(samples, sampleFrames: 88_200, to: output)
        let data = try Data(contentsOf: output)
        XCTAssertEqual(data.count, 44 + 88_200 * 4)
        XCTAssertEqual(String(data: data.prefix(4), encoding: .ascii), "RIFF")
        // First left/right PCM16 pair: +0.5, -1.0 after shared peak normalization.
        XCTAssertEqual(Array(data[44..<48]), [255, 63, 1, 128])
        let audio = try AVAudioFile(forReading: output)
        XCTAssertEqual(audio.length, 88_200)
        XCTAssertEqual(audio.fileFormat.sampleRate, 44_100)
        XCTAssertEqual(audio.fileFormat.channelCount, 2)
        XCTAssertThrowsError(try StableSceneAudio.writeWave(samples, sampleFrames: 88_200, to: output))
        XCTAssertEqual(try Data(contentsOf: output), data)
        samples[0] = .infinity
        XCTAssertThrowsError(try StableSceneAudio.writeWave(samples, sampleFrames: 88_200, to: root.appendingPathComponent("invalid.wav")))
    }

    func testAudioManifestRejectsUnexpectedModelsAndRemovalPreservesVideoData() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let audioRoot = root.appendingPathComponent("OptionalModels/SceneAudio")
        try FileManager.default.createDirectory(at: audioRoot, withIntermediateDirectories: true)
        let original = root.appendingPathComponent("original.mp4")
        try Data("preserved video fixture".utf8).write(to: original)
        try Data("audio model fixture".utf8).write(to: audioRoot.appendingPathComponent("weights"))
        try await SceneAudioInstaller(root: audioRoot).remove()
        XCTAssertEqual(try Data(contentsOf: original), Data("preserved video fixture".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioRoot.path))
        func manifest(models: [String], url: String) -> SceneAudioManifest {
            .init(schemaVersion: 1, modelID: StableSceneAudioModel.identifier, modelVersion: StableSceneAudioModel.packageVersion,
                weightsRevision: StableSceneAudioModel.revision, minimumAppVersion: "0.1.0", minimumFreeBytes: 7_000_000_000,
                archives: [.init(name: "audio.zip", url: URL(string: url)!, bytes: 100, expandedBytes: 200,
                    sha256: String(repeating: "a", count: 64), models: models, supportFiles: Array(SceneAudioManifest.supportFiles))])
        }
        let allowed = "https://github.com/AgileJurf/OfflineVideoGen/releases/download/scene-audio-cpu-v1/audio.zip"
        XCTAssertNoThrow(try manifest(models: StableSceneAudioModel.modelNames, url: allowed).validate())
        XCTAssertThrowsError(try manifest(models: ["DifferentModel"], url: allowed).validate())
        XCTAssertThrowsError(try manifest(models: StableSceneAudioModel.modelNames, url: allowed + "?token=unexpected").validate())
    }

    func testOnePromptJobKeepsOriginalAndAddsPlayableSoundWithoutReencodingVideo() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = VideoLibrary(root: root.appendingPathComponent("Library"))
        let request = try SceneAudioRequest(prompt: prompt, duration: 2, seed: 42)
        let provider = FixtureAudio()
        var originalID: UUID?
        let result = try await SceneGenerationJob.run(audioRequest: request, provider: provider, temporaryDirectory: root,
            library: library, control: nominalControl(), benchmark: nil, originalSaved: { originalID = $0.id }, progress: { _ in }) {
            try await self.saveFixtureVideo(root: root, library: library, request: request)
        }
        guard case .withSound(let original, let combined) = result else { return XCTFail("Expected a combined fixture") }
        XCTAssertEqual(originalID, original.id)
        XCTAssertEqual(combined.parentVideoID, original.id)
        XCTAssertNotEqual(original.id, combined.id)
        XCTAssertEqual(combined.sceneAudio?.request, request)
        XCTAssertEqual(original.requestedSceneAudio, request)
        XCTAssertNil(original.sceneAudio)
        let observed = await provider.requests
        XCTAssertEqual(observed, [request, request], "The exact scene and seed reach validation and audio inference")
        let records = try await library.list()
        XCTAssertEqual(records.count, 2)
        let originalSamples = try await compressedSamples(library.videoURL(original.id))
        let combinedSamples = try await compressedSamples(library.videoURL(combined.id))
        XCTAssertEqual(originalSamples.count, 48)
        XCTAssertEqual(originalSamples, combinedSamples, "Compressed picture data must remain unchanged")
        let originalTracks = try await AVURLAsset(url: library.videoURL(original.id)).loadTracks(withMediaType: .audio)
        XCTAssertTrue(originalTracks.isEmpty)
        let asset = AVURLAsset(url: library.videoURL(combined.id))
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 2, accuracy: 1.0 / 24)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let audioTrack = try XCTUnwrap(audioTracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false])
        reader.add(output); XCTAssertTrue(reader.startReading())
        var samples = 0, energy = 0.0
        while let buffer = output.copyNextSampleBuffer() {
            samples += CMSampleBufferGetNumSamples(buffer)
            if let block = CMSampleBufferGetDataBuffer(buffer) {
                let bytes = CMBlockBufferGetDataLength(block)
                var pcm = [Float32](repeating: 0, count: bytes / 4)
                let status = pcm.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) }
                XCTAssertEqual(status, kCMBlockBufferNoErr)
                for value in pcm { XCTAssertTrue(value.isFinite); energy += Double(value * value) }
            }
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertGreaterThanOrEqual(samples, 88_200 - 1_024)
        XCTAssertLessThanOrEqual(samples, 88_200 + 1_024)
        XCTAssertGreaterThan(energy, 1, "Decode an actual non-silent soundtrack, not just an audio-track header")
        let before = try Data(contentsOf: library.videoURL(original.id))
        try await library.delete(combined)
        XCTAssertEqual(try Data(contentsOf: library.videoURL(original.id)), before)
        let remaining = try await library.list()
        XCTAssertEqual(remaining.map(\.id), [original.id])
    }

    func testAudioFailureAndCancellationKeepCompletedVideo() async throws {
        for mode in [FixtureAudio.Mode.failure, .cancelled] {
            let root = try directory()
            defer { try? FileManager.default.removeItem(at: root) }
            let library = VideoLibrary(root: root.appendingPathComponent("Library"))
            let request = try SceneAudioRequest(prompt: prompt, duration: 2, seed: 42)
            var originalBytes: Data?
            let result = try await SceneGenerationJob.run(audioRequest: request, provider: FixtureAudio(mode: mode), temporaryDirectory: root,
                library: library, control: nominalControl(), benchmark: nil, originalSaved: { item in
                    originalBytes = try? Data(contentsOf: library.videoURL(item.id))
                }, progress: { _ in }) {
                    try await self.saveFixtureVideo(root: root, library: library, request: request)
                }
            guard case .soundIncomplete(let original, _, let cancelled) = result else { return XCTFail("Expected a partial job") }
            XCTAssertEqual(cancelled, mode == .cancelled)
            XCTAssertEqual(try Data(contentsOf: library.videoURL(original.id)), originalBytes)
            let records = try await library.list()
            XCTAssertEqual(records.map(\.id), [original.id])
            let temporaryFiles = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            XCTAssertFalse(temporaryFiles.contains { ["wav", "m4a", "mp4"].contains($0.pathExtension) })
        }
    }

    func testNineSecondFixtureAudioJobPreservesOriginalAndFullDuration() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let library = VideoLibrary(root: root.appendingPathComponent("Library"))
        let request = try SceneAudioRequest(prompt: prompt, duration: 9, seed: 42)
        let outcome = try await SceneGenerationJob.run(audioRequest: request, provider: FixtureAudio(), temporaryDirectory: root,
            library: library, control: nominalControl(), benchmark: nil, originalSaved: { _ in }, progress: { _ in }) {
                try await self.saveFixtureVideo(root: root, library: library, request: request)
            }
        guard case .withSound(let original, let combined) = outcome else { return XCTFail("Nine-second media fixture did not complete") }
        XCTAssertEqual(original.duration, 9); XCTAssertEqual(combined.sceneAudio?.metrics.sampleFrames, 396_900)
        let originalSamples = try await compressedSamples(library.videoURL(original.id))
        let combinedSamples = try await compressedSamples(library.videoURL(combined.id))
        XCTAssertEqual(originalSamples.count, 216); XCTAssertEqual(originalSamples, combinedSamples)
        try await VideoMediaValidation.validate(library.videoURL(combined.id), width: 512, height: 320, fps: 24, seconds: 9, hasAudio: true)
    }

    func testAudioPreflightFailureDoesNotStartVideo() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let request = try SceneAudioRequest(prompt: prompt, duration: 2, seed: 42)
        let providers: [(any SceneAudioProviding)?] = [nil, FixtureAudio(mode: .invalidPrompt)]
        for provider in providers {
            do {
                _ = try await SceneGenerationJob.run(audioRequest: request, provider: provider, temporaryDirectory: root,
                    library: VideoLibrary(root: root), control: nominalControl(), benchmark: nil,
                    originalSaved: { _ in XCTFail("No video should be saved") }, progress: { _ in }) {
                    XCTFail("Audio preflight must precede video inference")
                    throw SceneAudioError.invalidOutput
                }
                XCTFail("Expected preflight rejection")
            } catch { XCTAssertTrue(error is SceneAudioError) }
        }
        XCTAssertFalse(AppModel(root: root).sceneAudioAvailable, "A release must not register a test tone as an AI audio provider")
    }

    func testVideoOnlyJobDoesNotCallAudioProvider() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = FixtureAudio(mode: .invalidPrompt)
        let library = VideoLibrary(root: root.appendingPathComponent("Library"))
        let request = try SceneAudioRequest(prompt: prompt, duration: 2, seed: 42)
        let result = try await SceneGenerationJob.run(audioRequest: nil, provider: provider, temporaryDirectory: root,
            library: library, control: nominalControl(), benchmark: nil, originalSaved: { _ in }, progress: { _ in }) {
                try await self.saveFixtureVideo(root: root, library: library, request: request)
            }
        guard case .videoOnly = result else { return XCTFail("Expected video only") }
        let calls = await provider.requests
        XCTAssertTrue(calls.isEmpty)
    }

    func testDecodedRequestAndInvalidMetricsAreRejected() throws {
        let decoded = try JSONDecoder().decode(SceneAudioRequest.self, from: Data("""
        {"prompt":"Rain","duration":99,"seed":42}
        """.utf8))
        XCTAssertThrowsError(try decoded.validate())
        XCTAssertThrowsError(try SceneAudioRequest(prompt: " \n", duration: 2, seed: 42))
        XCTAssertThrowsError(try SceneAudioRequest(prompt: String(repeating: "a", count: 501), duration: 2, seed: 42))
        let request = try SceneAudioRequest(prompt: prompt, duration: 2, seed: 42)
        let invalid = SceneAudioMetrics(modelID: "fixture", revision: "fixture", precision: "fixture", sampler: "fixture",
            steps: 1, elapsedSeconds: .nan, sampleRate: 44_100, channels: 2, sampleFrames: 88_200)
        XCTAssertThrowsError(try invalid.validate(for: request))
    }

    func testComposerRejectsShortAudioAndCannotOverwriteOriginal() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = VideoLibrary(root: root.appendingPathComponent("Library"))
        let original = try await saveFixtureVideo(root: root, library: library, request: .init(prompt: prompt, duration: 2, seed: 42))
        let video = library.videoURL(original.id), audio = root.appendingPathComponent("short.wav")
        try Self.writeTone(audio, seconds: 1)
        let before = try Data(contentsOf: video)
        for destination in [video, root.appendingPathComponent("rejected.mp4")] {
            do {
                try await SceneAudioComposer.compose(video: video, audio: audio, output: destination, control: nominalControl())
                XCTFail("Invalid composition must fail")
            } catch { XCTAssertTrue(error is SceneAudioError) }
        }
        XCTAssertEqual(try Data(contentsOf: video), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("rejected.mp4").path))
    }

    private func nominalControl() -> GenerationControl {
        GenerationControl(thermalState: { .nominal }, wait: { throw CancellationError() })
    }
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SceneAudioTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    private func saveFixtureVideo(root: URL, library: VideoLibrary, request: SceneAudioRequest) async throws -> VideoRecord {
        let movie = root.appendingPathComponent(UUID().uuidString + ".mp4")
        // Match the metadata written by the real library, without retaining a
        // full video's worth of uncompressed fixture tensors.
        let encoder = try VideoEncoder(output: movie, width: 512, height: 320, fps: 24)
        let frameCount = request.duration * 24
        for frame in 0..<frameCount {
            let values = [Float32](repeating: Float32(frame % 8) / 4 - 1, count: 3 * 512 * 320)
            try await encoder.append(MLShapedArray(scalars: values, shape: [1, 3, 1, 320, 512]), limit: frameCount)
        }
        try await encoder.finish(expectedFrames: frameCount)
        let metrics = try JSONDecoder().decode(GenerationMetrics.self, from: Data("""
        {"elapsedSeconds":0,"peakSampledMemoryBytes":0,"thermalStates":[],"environment":"synthetic-media-fixture-NOT-AI","modelRevision":"\(NeodragonModel.weightsRevision)"}
        """.utf8))
        return try await library.addNeodragon(temporaryURL: movie,
            request: .init(prompt: request.prompt, duration: request.duration, seed: request.seed), metrics: metrics, requestedSceneAudio: request)
    }
    private func compressedSamples(_ url: URL) async throws -> [String] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var hashes: [String] = []
        while let sample = output.copyNextSampleBuffer() {
            // AVAssetReader can emit a zero-sample timing marker after a
            // passthrough edit. It is not a compressed picture sample.
            if CMSampleBufferGetNumSamples(sample) == 0 { continue }
            let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(sample))
            var bytes = Data(count: CMBlockBufferGetDataLength(block))
            let count = bytes.count
            let status = bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: $0.baseAddress!) }
            XCTAssertEqual(status, kCMBlockBufferNoErr)
            hashes.append(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        }
        XCTAssertEqual(reader.status, .completed)
        return hashes
    }
    nonisolated static func writeTone(_ url: URL, seconds: Int) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let count = AVAudioFrameCount(seconds * 44_100)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
        buffer.frameLength = count
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for channel in 0..<2 {
            for index in 0..<Int(count) { channels[channel][index] = Float32(sin(Double(index) * 2 * .pi * 440 / 44_100) * 0.2) }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}

/// Deliberately excluded from the app target. Never used as a generation engine.
private actor FixtureAudio: SceneAudioProviding {
    enum Mode { case success, failure, cancelled, invalidPrompt }
    let mode: Mode
    private(set) var requests: [SceneAudioRequest] = []
    init(mode: Mode = .success) { self.mode = mode }
    func validate(_ request: SceneAudioRequest) throws {
        requests.append(request)
        if mode == .invalidPrompt { throw SceneAudioError.invalidRequest }
    }
    func generate(_ request: SceneAudioRequest, output: URL, control: GenerationControl, benchmark: BenchmarkLog?,
                  progress: @escaping @Sendable (GenerationProgress) -> Void) async throws -> SceneAudioMetrics {
        requests.append(request)
        try await control.checkpoint()
        // A partial file verifies that error/cancellation cleanup is scoped to this job.
        try Data("test-only partial audio".utf8).write(to: output)
        if mode == .failure { throw SceneAudioError.invalidOutput }
        if mode == .cancelled { throw CancellationError() }
        try FileManager.default.removeItem(at: output)
        try SceneAudioTests.writeTone(output, seconds: request.duration)
        return .init(modelID: "TEST-TONE-NOT-AI", revision: "fixture", precision: "fixture", sampler: "fixture", steps: 1,
                     elapsedSeconds: 0, sampleRate: 44_100, channels: 2, sampleFrames: request.duration * 44_100)
    }
}
