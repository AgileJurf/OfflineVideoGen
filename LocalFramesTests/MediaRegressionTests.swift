import AVFoundation
import CoreML
import XCTest
@testable import LocalFrames
@testable import VideoEngine

/// Disposable media fixtures exercise the real writer/library, never AI inference.
@MainActor
final class MediaRegressionTests: XCTestCase {
    func testAnchoredContextKeepsInitialImageAndRecentMotionWithoutDroppingOutputs() {
        for count in 1...28 {
            let original = NeodragonHistoryPolicy.fullHistory.historyIndices(count: count)
            XCTAssertEqual(original, Array(0..<count))
            let candidate = NeodragonHistoryPolicy.anchoredRecentSix.historyIndices(count: count)
            XCTAssertEqual(candidate.first, 0)
            XCTAssertEqual(candidate.last, count - 1)
            XCTAssertEqual(Set(candidate).count, candidate.count)
            XCTAssertEqual(candidate.count, min(count, 6))
            XCTAssertEqual(candidate, count <= 6 ? original : [0] + Array((count - 5)..<count))
        }
    }

    func testRollingContextPreservesFirstSevenLatentControlHorizon() {
        // The first image is already present. Generating latent units 1 through
        // 6 must see exactly the full-history inputs of the seven-latent control.
        for currentUnit in 1...6 {
            XCTAssertEqual(NeodragonHistoryPolicy.rollingRecentSix.historyIndices(count: currentUnit),
                           NeodragonHistoryPolicy.fullHistory.historyIndices(count: currentUnit))
        }
        XCTAssertEqual(NeodragonHistoryPolicy.rollingRecentSix.historyIndices(count: 6), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(NeodragonHistoryPolicy.rollingRecentSix.historyIndices(count: 7), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(NeodragonHistoryPolicy.anchoredRecentSix.historyIndices(count: 7), [0, 2, 3, 4, 5, 6],
                       "The separate anchored experiment must retain its existing behavior")
    }

    func testRollingContextHasChronologicalInRangeHistoryAtBoundaries() {
        let fixtures: [(Int, [Int])] = [
            (0, []), (1, [0]), (5, [0, 1, 2, 3, 4]), (6, [0, 1, 2, 3, 4, 5]),
            (7, [1, 2, 3, 4, 5, 6]), (8, [2, 3, 4, 5, 6, 7]),
            (27, [21, 22, 23, 24, 25, 26]), (28, [22, 23, 24, 25, 26, 27])
        ]
        for (count, expected) in fixtures {
            XCTAssertEqual(NeodragonHistoryPolicy.rollingRecentSix.historyIndices(count: count), expected,
                           "History boundary \(count)")
        }
        for count in 0...28 {
            let indices = NeodragonHistoryPolicy.rollingRecentSix.historyIndices(count: count)
            XCTAssertEqual(indices.count, min(count, 6))
            XCTAssertTrue(indices.allSatisfy { $0 >= 0 && $0 < count }, "No future or invalid latent may condition motion")
            XCTAssertTrue(zip(indices, indices.dropFirst()).allSatisfy { $1 == $0 + 1 },
                          "Temporal neighbors must remain consecutive and chronological")
            XCTAssertEqual(Set(indices).count, indices.count)
            if count > 0 { XCTAssertEqual(indices.last, count - 1) }
            if count > 6 { XCTAssertFalse(indices.contains(0), "Rolling history must not retain the old image") }
        }
    }

    func testRollingContextAdvancesWithoutTemporalGapsOrPrefixRewrites() {
        var selectedPrefixes: [[Int]] = []
        for count in 0...28 {
            let selected = NeodragonHistoryPolicy.rollingRecentSix.historyIndices(count: count)
            if let previous = selectedPrefixes.last {
                XCTAssertEqual(Array(selected.dropLast()), count <= 6 ? previous : Array(previous.dropFirst()),
                               "One new latent advances the window by exactly one; earlier conditioning stays ordered")
            }
            selectedPrefixes.append(selected)
        }
        for (count, prefix) in selectedPrefixes.enumerated() {
            XCTAssertEqual(NeodragonHistoryPolicy.rollingRecentSix.historyIndices(count: count), prefix,
                           "A later selection must not alter an earlier control prefix")
        }
        XCTAssertEqual(selectedPrefixes[28], [22, 23, 24, 25, 26, 27])
    }

    func testUnconfiguredDenoiserStillUsesFullHistory() {
        let runner = ModelRunner(directory: FileManager.default.temporaryDirectory.appendingPathComponent("NoModels-PolicyTest"))
        let denoiser = NeodragonDenoiser(runner: runner, maximumLatentFrames: 28)
        XCTAssertEqual(denoiser.historyPolicy, .fullHistory)
        XCTAssertEqual(denoiser.historyPolicy.historyIndices(count: 28), Array(0..<28),
                       "The ordinary path must retain every historical unit")
        XCTAssertEqual(NeodragonHistoryPolicy.fullHistory.historyIndices(count: 0), [])
        XCTAssertEqual(NeodragonHistoryPolicy.anchoredRecentSix.historyIndices(count: 0), [])
    }

    func testQualityCaptureRejectsOverwriteAndIncompleteEvidence() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("capture")
        let capture = try NeodragonQualityCapture(directory: target)
        XCTAssertThrowsError(try NeodragonQualityCapture(directory: target))
        XCTAssertThrowsError(try capture.finish(), "Incomplete evidence cannot be reported as completed")
        XCTAssertThrowsError(try capture.latents(.init(scalars: [0], shape: [1])))
    }

    func testQualityCaptureRecordsExactEncoderPixels() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let captureRoot = root.appendingPathComponent("capture")
        let capture = try NeodragonQualityCapture(directory: captureRoot)
        let plane = 512 * 320
        let values = Array(repeating: Float32(-1), count: plane)
            + Array(repeating: Float32(0), count: plane) + Array(repeating: Float32(1), count: plane)
        let frame = MLShapedArray<Float32>(scalars: values, shape: [1, 3, 1, 320, 512])
        try capture.decoded(frame, index: 0)
        let encoder = try VideoEncoder(output: root.appendingPathComponent("fixture.mp4"), width: 512, height: 320,
                                       fps: 24, qualityCapture: capture)
        do {
            try await encoder.append(frame, limit: 1)
            try await encoder.finish(expectedFrames: 1)
        } catch { encoder.cancel(); throw error }
        let bytes = try Data(contentsOf: captureRoot.appendingPathComponent("frame-000000.rgb8"))
        XCTAssertEqual(bytes.count, plane * 3)
        XCTAssertTrue(stride(from: 0, to: bytes.count, by: 3).allSatisfy {
            bytes[$0] == 0 && bytes[$0 + 1] == 127 && bytes[$0 + 2] == 255
        })
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: captureRoot.appendingPathComponent("manifest.json"))) as? [String: Any])
        XCTAssertEqual(manifest["status"] as? String, "incomplete")
        XCTAssertEqual(manifest["historyPolicy"] as? String, NeodragonHistoryPolicy.fullHistory.rawValue)
        XCTAssertThrowsError(try capture.finish())
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LocalFrames-Media-QA-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func metrics() -> GenerationMetrics {
        .init(elapsedSeconds: 1, peakSampledMemoryBytes: 0, thermalStates: [],
              environment: "synthetic-media-fixture-NOT-AI", modelRevision: NeodragonModel.weightsRevision)
    }
    private func movie(at url: URL, width: Int = 512, height: Int = 320, fps: Int = 24, seconds: Int = 2) async throws {
        let encoder = try VideoEncoder(output: url, width: width, height: height, fps: fps)
        do {
            for frame in 0..<(fps * seconds) {
                let values = [Float32](repeating: Float32(frame % 8) / 4 - 1, count: 3 * width * height)
                try await encoder.append(.init(scalars: values, shape: [1, 3, 1, height, width]), limit: fps * seconds)
            }
            try await encoder.finish(expectedFrames: fps * seconds)
        } catch { encoder.cancel(); throw error }
    }
    private func save(_ url: URL, library: VideoLibrary, metrics: GenerationMetrics? = nil) async throws -> VideoRecord {
        try await library.addNeodragon(temporaryURL: url,
            request: .init(prompt: "A golden retriever runs through a grassy field.", duration: 2, seed: 42),
            metrics: metrics ?? self.metrics())
    }

    func testCorruptMovieCannotBecomeSuccessfulLibraryItem() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("corrupt.mp4"), bytes = Data("not a playable movie".utf8)
        try bytes.write(to: url)
        let library = VideoLibrary(root: root.appendingPathComponent("Library"))
        do { _ = try await save(url, library: library); XCTFail("Corrupt output was marked as a saved generation") }
        catch { XCTAssertTrue(error is GenerationError) }
        XCTAssertEqual(try? Data(contentsOf: url), bytes, "Failed acceptance must not discard the source")
        let records = try await library.list(); XCTAssertTrue(records.isEmpty)
    }

    func testWrongDimensionsDurationAndFrameRateAreRejected() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let library = VideoLibrary(root: root.appendingPathComponent("Library"))
        for (width, height, fps, seconds) in [(32, 32, 24, 2), (512, 320, 24, 1), (512, 320, 12, 2)] {
            let url = root.appendingPathComponent(UUID().uuidString + ".mp4")
            try await movie(at: url, width: width, height: height, fps: fps, seconds: seconds)
            do { _ = try await save(url, library: library); XCTFail("Saved media disagrees with its generation metadata") }
            catch { XCTAssertTrue(error is GenerationError) }
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        }
        let records = try await library.list(); XCTAssertTrue(records.isEmpty)
    }

    func testMetadataFailurePreservesCompletedTemporaryVideo() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("complete.mp4")
        try await movie(at: url)
        let before = try Data(contentsOf: url)
        var invalid = metrics(); invalid.elapsedSeconds = .nan
        let library = VideoLibrary(root: root.appendingPathComponent("Library"))
        do { _ = try await save(url, library: library, metrics: invalid); XCTFail("Nonfinite metrics must fail serialization") }
        catch { }
        XCTAssertEqual(try? Data(contentsOf: url), before, "A metadata failure deleted the only completed movie")
        let records = try await library.list(); XCTAssertTrue(records.isEmpty)
    }

    func testSavedVideoSurvivesRelaunchExportAndDisposableDeletion() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("complete.mp4")
        try await movie(at: url)
        let before = try Data(contentsOf: url), libraryRoot = root.appendingPathComponent("Library")
        let library = VideoLibrary(root: libraryRoot), record = try await save(url, library: library)
        let reopened = VideoLibrary(root: libraryRoot)
        let records = try await reopened.list(); XCTAssertEqual(records.map(\.id), [record.id])
        XCTAssertEqual(try Data(contentsOf: reopened.videoURL(record.id)), before)
        let exports = LocalExports(root: root.appendingPathComponent("Exports"), historyURL: root.appendingPathComponent("exports.json"))
        let copies = try await exports.publish([.init(url: reopened.videoURL(record.id), folder: .videos, filename: "test.mp4")])
        XCTAssertEqual(copies.count, 1); XCTAssertEqual(try Data(contentsOf: copies[0]), before)
        try await reopened.delete(record)
        let remaining = try await reopened.list(); XCTAssertTrue(remaining.isEmpty)
        XCTAssertEqual(try Data(contentsOf: copies[0]), before, "Private-library deletion must preserve export copies")
    }

    func testDuplicateSidecarDoesNotDuplicateLibraryRecord() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("complete.mp4")
        try await movie(at: url)
        let library = VideoLibrary(root: root.appendingPathComponent("Library"))
        let record = try await save(url, library: library)
        let duplicate = root.appendingPathComponent("Library/extra-copy.json")
        try FileManager.default.copyItem(at: library.metadataURL(record.id), to: duplicate)
        let records = try await library.list(); XCTAssertEqual(records.map(\.id), [record.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: duplicate.path))
    }

    func testLaunchRecoversMarkedOutputWithoutInventingLibrarySuccess() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(root: root)
        try FileManager.default.createDirectory(at: model.temporaryDirectory, withIntermediateDirectories: true)
        let marked = model.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".recoverable.mp4")
        try await movie(at: marked)
        let before = try Data(contentsOf: marked)
        let unrelated = model.temporaryDirectory.appendingPathComponent("unfinished.mp4")
        try Data("unrelated work".utf8).write(to: unrelated)
        let videosFolder = model.exports.root.appendingPathComponent("Videos")
        try FileManager.default.createDirectory(at: videosFolder, withIntermediateDirectories: true)
        let existing = videosFolder.appendingPathComponent("previous-export.mp4")
        try Data("user export".utf8).write(to: existing)
        await model.load()
        XCTAssertTrue(model.ready); XCTAssertTrue(model.videos.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marked.path))
        let recovered = try FileManager.default.contentsOfDirectory(at: videosFolder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Recovered-") }
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(recovered.first)), before)
        XCTAssertEqual(try Data(contentsOf: unrelated), Data("unrelated work".utf8))
        XCTAssertEqual(try Data(contentsOf: existing), Data("user export".utf8))
        XCTAssertTrue(model.notice?.contains("not added to Library") == true)
        let reopened = AppModel(root: root); await reopened.load()
        XCTAssertTrue(reopened.videos.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: videosFolder.path).count, 2)
    }

    func testFailedRecoveryKeepsMarkedOutputForRetry() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let marked = root.appendingPathComponent(UUID().uuidString + ".recoverable.mp4")
        let bytes = Data("disposable encoded-output preservation fixture".utf8)
        try bytes.write(to: marked)
        let blocked = root.appendingPathComponent("Exports")
        try Data("blocked directory fixture".utf8).write(to: blocked)
        let exports = LocalExports(root: blocked, historyURL: root.appendingPathComponent("history.json"))
        do { _ = try await exports.recoverUncommittedVideo(marked); XCTFail("The blocked destination must fail") }
        catch { }
        XCTAssertEqual(try Data(contentsOf: marked), bytes)
        try FileManager.default.removeItem(at: blocked)
        let recovered = try await exports.recoverUncommittedVideo(marked)
        XCTAssertEqual(try Data(contentsOf: recovered), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marked.path))
    }

    func testRecoveryRejectsUnmarkedAndSymbolicLinkInputs() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("user-video.mp4")
        let bytes = Data("user file must stay untouched".utf8); try bytes.write(to: original)
        let link = root.appendingPathComponent(UUID().uuidString + ".recoverable.mp4")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        let exports = LocalExports(root: root.appendingPathComponent("Exports"), historyURL: root.appendingPathComponent("history.json"))
        for source in [original, link] {
            do { _ = try await exports.recoverUncommittedVideo(source); XCTFail("Only an explicitly marked regular job output can be recovered") }
            catch { }
        }
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: link.path))
    }

    func testEmptyExplicitModelPromptIsRejected() throws {
        for modelPrompt in ["", "  \n\t"] {
            XCTAssertThrowsError(try NeodragonGenerationRequest(prompt: "A sailboat crosses a lake.", duration: 2,
                                                               seed: 42, modelPrompt: modelPrompt))
        }
    }

    func testNineSecondMovieSavesAndReopensWithRequestedMetadata() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let output = root.appendingPathComponent("nine-second-fixture.mp4")
        try await movie(at: output, seconds: 9)
        let library = VideoLibrary(root: root.appendingPathComponent("Library"))
        let item = try await library.addNeodragon(temporaryURL: output,
            request: .init(prompt: "Synthetic media regression fixture; not AI inference", duration: 9, seed: 42), metrics: metrics())
        let records = try await library.list()
        XCTAssertEqual(records.map(\.id), [item.id])
        XCTAssertEqual(records.first?.duration, 9)
        try await VideoMediaValidation.validate(library.videoURL(item.id), width: 512, height: 320, fps: 24, seconds: 9)
    }

    func testPresentButShortSoundtrackCannotPassMediaAcceptance() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let videoURL = root.appendingPathComponent("picture.mp4"), soundURL = root.appendingPathComponent("tone.wav")
        try await movie(at: videoURL)
        try SceneAudioTests.writeTone(soundURL, seconds: 1)
        let video = AVURLAsset(url: videoURL), audio = AVURLAsset(url: soundURL)
        let pictures = try await video.loadTracks(withMediaType: .video), sounds = try await audio.loadTracks(withMediaType: .audio)
        let composition = AVMutableComposition()
        let v = try XCTUnwrap(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        let a = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        try v.insertTimeRange(.init(start: .zero, duration: CMTime(seconds: 2, preferredTimescale: 600)), of: XCTUnwrap(pictures.first), at: .zero)
        try a.insertTimeRange(.init(start: .zero, duration: CMTime(seconds: 1, preferredTimescale: 600)), of: XCTUnwrap(sounds.first), at: .zero)
        let output = root.appendingPathComponent("incomplete-sound.mp4")
        let exporter = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality))
        try await exporter.export(to: output, as: .mp4)
        let tracks = try await AVURLAsset(url: output).loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 1, "A soundtrack header is present, but duration is wrong")
        do {
            try await VideoMediaValidation.validate(output, width: 512, height: 320, fps: 24, seconds: 2, hasAudio: true)
            XCTFail("A partial soundtrack was accepted as a complete audiovisual job")
        } catch let error as GenerationError {
            guard case .encodingFailed(let message) = error else { return XCTFail("Unexpected error: \(error)") }
            XCTAssertTrue(message.contains("soundtrack"), message)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path), "Acceptance never deletes the original evidence")
    }

    func testDecodedInvalidRequestFailsBeforeModelLoading() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        for (prompt, duration) in [("  ", 2), (String(repeating: "a", count: 501), 2), ("A sailboat", 99)] {
            let data = try JSONSerialization.data(withJSONObject: ["prompt": prompt, "duration": duration, "seed": 42, "style": "default"])
            let request = try JSONDecoder().decode(NeodragonGenerationRequest.self, from: data)
            do {
                _ = try await NeodragonEngine().generate(request, modelsAt: root, output: root.appendingPathComponent("invalid.mp4")) { _ in
                    XCTFail("Invalid input reached generation progress")
                }
                XCTFail("Invalid decoded request was accepted")
            } catch let error as GenerationError {
                switch error {
                case .invalidPrompt, .invalidDuration, .promptTooLong, .incompatibleModel: break
                default: XCTFail("Request must be rejected before missing-model errors: \(error)")
                }
            } catch { XCTFail("Request reached model-file loading: \(error)") }
        }
    }
}

@MainActor
final class DiagnosticRegressionTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LocalFrames-Diagnostics-QA-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    private func log(_ root: URL, name: String = "generation-fixture.jsonl") throws -> BenchmarkLog {
        try BenchmarkLog(url: root.appendingPathComponent(name), kind: "generation",
            metadata: ["appBuild":"55", "durationSeconds":"9", "requestedSceneAudio":"true"], sampleInterval: 100)
    }

    func testMemoryCancellationRetainsTheReportedStage() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let journal = try log(root)
        journal.record("memory_warning", fields: ["visibleStage":"Motion unit 27 stage 3"])
        try journal.finish(status: "cancelled")
        let result = try BenchmarkSummary.read(root.appendingPathComponent("generation-fixture.jsonl"))
        XCTAssertEqual(result.status, "cancelled"); XCTAssertEqual(result.memoryWarnings, 1)
        XCTAssertEqual(result.errorCategory, "memory-pressure")
        XCTAssertTrue(result.failure?.contains("Motion unit 27 stage 3") == true)
    }

    func testPartialAudioFailureRetainsItsSpecificError() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let journal = try log(root)
        journal.record("scene_audio_begin")
        journal.record("scene_audio_failed", fields: ["error":"fixture audio decode failure", "errorCategory":"audio"])
        try journal.finish(status: "partial", fields: ["audioStatus":"failed"])
        let result = try BenchmarkSummary.read(root.appendingPathComponent("generation-fixture.jsonl"))
        XCTAssertEqual(result.status, "partial"); XCTAssertEqual(result.audioStatus, "failed")
        XCTAssertTrue(result.failure?.contains("fixture audio decode failure") == true)
    }

    func testFinalWrapperCannotEraseTheFailingPartition() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let journal = try log(root)
        let start = journal.begin("transformer_block_17", phase: "predict")
        journal.end("transformer_block_17", phase: "predict", started: start,
            error: NSError(domain: "com.apple.CoreML", code: 1, userInfo: [NSLocalizedDescriptionKey:"specific fixture failure"]))
        try journal.finish(status: "failed", fields: ["error":"generic wrapper", "errorCategory":"other"])
        let result = try BenchmarkSummary.read(root.appendingPathComponent("generation-fixture.jsonl"))
        XCTAssertEqual(result.errorCategory, "inference")
        XCTAssertTrue(result.failure?.contains("transformer_block_17") == true)
    }

    func testDamagedJournalDoesNotHideHealthySessions() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let journal = try log(root); try journal.finish(status: "succeeded")
        let bad = root.appendingPathComponent("generation-damaged.jsonl")
        let bytes = Data(repeating: 65, count: 300_000); try bytes.write(to: bad)
        let sessions = try BenchmarkSummary.list(in: root)
        XCTAssertEqual(sessions.count, 2)
        XCTAssertTrue(sessions.contains { $0.status == "succeeded" })
        XCTAssertTrue(sessions.contains { $0.id == bad.lastPathComponent && $0.status == "unreadable" })
        XCTAssertEqual(try Data(contentsOf: bad), bytes)
    }

    func testNineSecondJournalSeparatesVideoStageFromPendingSound() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let journal = try log(root)
        journal.record("neodragon_decoder_unit_completed", fields: ["completedUnits":"23", "totalUnits":"28", "decodedFrames":"177"])
        try journal.finish(status: "failed", fields: ["error":"fixture decode failure"])
        let result = try BenchmarkSummary.read(root.appendingPathComponent("generation-fixture.jsonl"))
        XCTAssertEqual(result.durationSeconds, "9")
        XCTAssertEqual(result.lastStage, "Decoding video · 23/28 latent units")
        XCTAssertEqual(result.audioStatus, "requested; not started")
    }

    func testRelaunchRestoresLastJobWithoutRestartingInference() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(root: root)
        let journal = try log(model.benchmarkDirectory)
        journal.record("memory_warning", fields: ["visibleStage":"Motion unit 27 stage 3"])
        try journal.finish(status: "cancelled")
        await model.load()
        XCTAssertTrue(model.ready); XCTAssertFalse(model.working); XCTAssertFalse(model.jobLog.recording)
        XCTAssertTrue(model.jobLog.entries.contains { $0.message.contains("Motion unit 27 stage 3") })
        let snapshot = model.jobLog.entries
        await model.load(); XCTAssertEqual(model.jobLog.entries, snapshot)
        model.jobLog.start(); model.jobLog.append("New active job")
        model.jobLog.restore(try BenchmarkSummary.read(model.benchmarkDirectory.appendingPathComponent("generation-fixture.jsonl")))
        XCTAssertFalse(model.jobLog.entries.contains { $0.message.contains("Previous generation") })
        model.jobLog.finish("Test finished")
    }

    func testSuccessfulRunDoesNotBecomeFailureBecauseOfAnEarlierWarning() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let journal = try log(root)
        journal.record("memory_warning", fields: ["visibleStage":"Recorded warning"])
        try journal.finish(status: "succeeded")
        let result = try BenchmarkSummary.read(root.appendingPathComponent("generation-fixture.jsonl"))
        XCTAssertEqual(result.status, "succeeded"); XCTAssertNil(result.failure)
        XCTAssertEqual(result.memoryWarnings, 1)
    }
}
