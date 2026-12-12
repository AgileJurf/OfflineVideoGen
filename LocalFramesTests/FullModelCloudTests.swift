import AVFoundation
import CoreML
import CryptoKit
import UIKit
import XCTest
@testable import LocalFrames
@testable import VideoEngine

/// Opt-in staged installation followed by explicitly selected real-model cases,
/// in lexical order without parallelization or retries. Installation alone is
/// not generation acceptance. Ordinary tests skip expensive Cloud cases before
/// downloading models. test02 is the production nine-second AV case; test04,
/// test05, test07, test08 and test09 are gated quality experiments, not validated app settings.
/// test06 replays one captured prediction; it is not video-quality acceptance.
/// test03 uses installed physical-device models and never downloads.
@MainActor
final class FullModelCloudTests: XCTestCase {
    private static let trialID = UUID().uuidString
    private static var trialRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("LocalFrames-RealModel-" + trialID)
    }
    private static let prompt = "A small sailboat glides across a calm lake at sunrise."

    func test01InstallRealModels() async throws {
        try requireOptIn()
        executionTimeAllowance = 1_800
        let root = Self.trialRoot, fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let base = try NeodragonManifest.bundled()
        let attention = try NeodragonManifest.bundled(attentionTrial: true)
        let audio = try SceneAudioManifest.bundled()
        let environment = try environment(root: root, base: base, attention: attention, audio: audio, stage: "installation-only")
        attach(try JSONEncoder().encode(environment), name: "installation-environment.json")
        let installationURL = root.appendingPathComponent("installation.jsonl")
        let log = try BenchmarkLog(url: installationURL, kind: "installation", metadata: environment)
        var completed = false
        defer {
            attach(installationURL)
            if !completed { try? fm.removeItem(at: root) }
        }
        let reporter = Reporter()
        let report: @Sendable (GenerationProgress) -> Void = { reporter.report($0) }
        try await monitored(log: log, reporter: reporter, stage: "INSTALLATION") {
            let installer = NeodragonInstaller(root: root.appendingPathComponent("Video"))
            try await installer.install(base, benchmark: log, stage: { print("REAL_MODEL_INSTALL \($0.rawValue)") }, progress: report)
            let baseDirectory = await installer.installed
            let variant = NeodragonInstaller(root: root.appendingPathComponent("Attention"))
            try await variant.install(attention, baseAt: baseDirectory, benchmark: log,
                                      stage: { print("REAL_MODEL_INSTALL \($0.rawValue)") }, progress: report)
            let audioInstaller = SceneAudioInstaller(root: root.appendingPathComponent("Audio"))
            try await audioInstaller.install(audio, benchmark: log,
                                             stage: { print("REAL_MODEL_INSTALL \($0.rawValue)") }, progress: report)
            _ = try Self.validateInstalled(root: root, base: base, attention: attention, audio: audio)
            try Task.checkCancellation()
            try log.finish(status: "succeeded", fields: ["scope": "installation only; no generation result"])
            let receipt = InstallationReceipt(schemaVersion: 1, status: "installation-complete",
                identity: try Self.identity(base: base, attention: attention, audio: audio), completedAt: Date(),
                installationJournalSHA256: try FileIntegrity.sha256(installationURL))
            let receiptURL = root.appendingPathComponent("installation-receipt.json")
            try JSONEncoder().encode(receipt).write(to: receiptURL, options: .atomic)
            self.attach(receiptURL)
            print("REAL_MODEL_INSTALLATION_COMPLETED; generation acceptance remains pending test02")
        }
        completed = true
    }

    func test02NineSecondVideoWithRealAudio() async throws {
        try requireOptIn()
        executionTimeAllowance = 1_800
        let root = Self.trialRoot
        // The explicitly selected comparison reuses this verified installation.
        defer {
            if ProcessInfo.processInfo.environment["LOCALFRAMES_NINE_SECOND_CONTEXT_COMPARISON"] != "1" {
                try? FileManager.default.removeItem(at: root)
            }
        }
        let base = try NeodragonManifest.bundled()
        let attention = try NeodragonManifest.bundled(attentionTrial: true)
        let audio = try SceneAudioManifest.bundled()
        let receiptURL = root.appendingPathComponent("installation-receipt.json")
        guard FileManager.default.fileExists(atPath: receiptURL.path) else {
            throw Self.handoffError("Completed installation receipt is missing. Run test01 then test02 together, in order and in the same test process. Generation was not started.")
        }
        let receiptData = try Data(contentsOf: receiptURL)
        guard receiptData.count < 65_536 else { throw Self.handoffError("Installation receipt is oversized") }
        let receipt = try JSONDecoder().decode(InstallationReceipt.self, from: receiptData)
        try receipt.validate(expected: Self.identity(base: base, attention: attention, audio: audio),
                             journalSHA256: FileIntegrity.sha256(root.appendingPathComponent("installation.jsonl")))
        attach(receiptURL)
        let installed = try Self.validateInstalled(root: root, base: base, attention: attention, audio: audio)
        let baseDirectory = root.appendingPathComponent("Video/Installed")
        let variantDirectory = root.appendingPathComponent("Attention/Installed")
        let audioDirectory = root.appendingPathComponent("Audio/Installed")
        let environment = try environment(root: root, base: base, attention: attention, audio: audio, stage: "one-uninterrupted-production-av-job")
        try await runAVJob(duration: 9, root: root, baseDirectory: baseDirectory, variantDirectory: variantDirectory,
                           audioDirectory: audioDirectory, installed: installed, environment: environment, physical: false)
    }

    func test04NineSecondAnchoredContextComparison() async throws {
        try requireOptIn()
        guard ProcessInfo.processInfo.environment["LOCALFRAMES_NINE_SECOND_CONTEXT_COMPARISON"] == "1" else {
            throw XCTSkip("Experimental nine-second context comparison is opt-in")
        }
        executionTimeAllowance = 1_800
        let root = Self.trialRoot
        defer { try? FileManager.default.removeItem(at: root) }
        let base = try NeodragonManifest.bundled(), attention = try NeodragonManifest.bundled(attentionTrial: true)
        let audio = try SceneAudioManifest.bundled()
        let receipt = try JSONDecoder().decode(InstallationReceipt.self,
            from: Data(contentsOf: root.appendingPathComponent("installation-receipt.json")))
        try receipt.validate(expected: Self.identity(base: base, attention: attention, audio: audio),
                             journalSHA256: FileIntegrity.sha256(root.appendingPathComponent("installation.jsonl")))
        let installed = try Self.validateInstalled(root: root, base: base, attention: attention, audio: audio)
        let outputRoot = root.appendingPathComponent("AnchoredContextComparison")
        try FileManager.default.createDirectory(at: outputRoot, withIntermediateDirectories: true)
        var metadata = try environment(root: root, base: base, attention: attention, audio: audio,
                                       stage: "experimental-anchored-context-comparison")
        metadata["qualityStatus"] = "unvalidated conditioning experiment; review actual output"
        try await runAVJob(duration: 9, root: outputRoot, baseDirectory: root.appendingPathComponent("Video/Installed"),
            variantDirectory: root.appendingPathComponent("Attention/Installed"), audioDirectory: root.appendingPathComponent("Audio/Installed"),
            installed: installed, environment: metadata, physical: false, historyPolicy: .anchoredRecentSix)
    }

    func test03InstalledPhysicalDeviceVideoWithRealAudio() async throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Installed-model AV acceptance requires a physical iPhone")
        #else
        guard let selection = ProcessInfo.processInfo.environment["LOCALFRAMES_INSTALLED_DEVICE_AV"] else {
            throw XCTSkip("Installed physical-device inference requires explicit LOCALFRAMES_INSTALLED_DEVICE_AV=2 or 9")
        }
        guard let duration = Int(selection), [2, 9].contains(duration) else {
            throw Self.handoffError("LOCALFRAMES_INSTALLED_DEVICE_AV must be 2 or 9; no inference was started")
        }
        executionTimeAllowance = 1_800
        let base = try NeodragonManifest.bundled()
        let attention = try NeodragonManifest.bundled(attentionTrial: true)
        let audio = try SceneAudioManifest.bundled()
        // Installed model roots are read-only inputs. All job/library/export
        // writes use this test's separate disposable directory, never user data.
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalFrames/OptionalModels")
        let baseDirectory = support.appendingPathComponent("Neodragon/Installed")
        let variantDirectory = support.appendingPathComponent("Neodragon/Variants/Head8-v1/Installed")
        let audioDirectory = support.appendingPathComponent("SceneAudio/Installed")
        let installed = try Self.validateInstalled(baseDirectory: baseDirectory, variantDirectory: variantDirectory,
            audioDirectory: audioDirectory, base: base, attention: attention, audio: audio, duration: duration)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LocalFrames-InstalledDevice-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = previousIdleTimer }
        let environment = try environment(root: root, base: base, attention: attention, audio: audio,
            stage: "installed-models-one-uninterrupted-production-av-job", duration: duration, physical: true)
        try await runAVJob(duration: duration, root: root, baseDirectory: baseDirectory, variantDirectory: variantDirectory,
                           audioDirectory: audioDirectory, installed: installed, environment: environment, physical: true)
        #endif
    }

    /// A short, explicitly experimental preview of genuine single-frame
    /// continuation. This is not the production nine-second acceptance case.
    func test05FourSecondContinuationPilot() async throws {
        try requireOptIn()
        guard ProcessInfo.processInfo.environment["LOCALFRAMES_FOUR_SECOND_CONTINUATION_PILOT"] == "1" else {
            throw XCTSkip("Genuine single-frame continuation pilot is opt-in")
        }
        try await runContinuationTrial(duration: 4)
    }

    func test07NineSecondContinuationTrial() async throws {
        try requireOptIn()
        guard ProcessInfo.processInfo.environment["LOCALFRAMES_NINE_SECOND_CONTINUATION_TRIAL"] == "1" else {
            throw XCTSkip("Genuine nine-second continuation trial is opt-in")
        }
        try await runContinuationTrial(duration: 9)
    }

    /// Only the continuation image encoder uses higher precision. The same
    /// pinned weights, first image, motion, decoder and routing are preserved.
    func test08NineSecondFP32ConditioningTrial() async throws {
        try requireOptIn()
        guard ProcessInfo.processInfo.environment["LOCALFRAMES_FP32_CONDITIONING_TRIAL"] == "1" else {
            throw XCTSkip("FP32 continuation conditioning is an explicit Cloud-only experiment")
        }
        try await runContinuationTrial(duration: 9, fp32Conditioning: true)
    }

    /// Keep consecutive recent latent history and one continuous decoder.
    /// This changes conditioning only; weights, scheduler and RNG stay fixed.
    func test09NineSecondRollingContextComparison() async throws {
        try requireOptIn()
        guard ProcessInfo.processInfo.environment["LOCALFRAMES_NINE_SECOND_ROLLING_CONTEXT"] == "1",
              ProcessInfo.processInfo.environment["LOCALFRAMES_NINE_SECOND_QUALITY_CAPTURE"] == "1" else {
            throw XCTSkip("Rolling-context generation requires explicit opt-in and real intermediate capture")
        }
        executionTimeAllowance = 1_800
        let root = Self.trialRoot
        defer { try? FileManager.default.removeItem(at: root) }
        let base = try NeodragonManifest.bundled(), attention = try NeodragonManifest.bundled(attentionTrial: true)
        let audio = try SceneAudioManifest.bundled()
        let receiptData = try Data(contentsOf: root.appendingPathComponent("installation-receipt.json"))
        guard receiptData.count < 65_536 else { throw Self.handoffError("Installation receipt is oversized") }
        let receipt = try JSONDecoder().decode(InstallationReceipt.self, from: receiptData)
        try receipt.validate(expected: Self.identity(base: base, attention: attention, audio: audio),
            journalSHA256: FileIntegrity.sha256(root.appendingPathComponent("installation.jsonl")))
        let installed = try Self.validateInstalled(root: root, base: base, attention: attention, audio: audio)
        let outputRoot = root.appendingPathComponent("RollingContextComparison")
        try FileManager.default.createDirectory(at: outputRoot, withIntermediateDirectories: true)
        var metadata = try environment(root: root, base: base, attention: attention, audio: audio,
                                       stage: "experimental-continuous-rolling-context-comparison")
        metadata["qualityStatus"] = "Unvalidated conditioning experiment; successful media encoding is not visual acceptance"
        metadata["changedComponent"] = "After six past latent units, condition on six consecutive recent units; no stale initial anchor"
        metadata["unchangedComponents"] = "Weights, precision, scheduler, random stream, all output latent units, continuous decoder and real audio"
        try await runAVJob(duration: 9, root: outputRoot, baseDirectory: root.appendingPathComponent("Video/Installed"),
            variantDirectory: root.appendingPathComponent("Attention/Installed"), audioDirectory: root.appendingPathComponent("Audio/Installed"),
            installed: installed, environment: metadata, physical: false, historyPolicy: .rollingRecentSix)
    }

    private func runContinuationTrial(duration: Int, fp32Conditioning: Bool = false) async throws {
        executionTimeAllowance = 1_800
        guard [4, 9].contains(duration) else { throw Self.handoffError("Unsupported continuation trial duration") }
        let expectedFrames = duration * 24
        let root = Self.trialRoot
        defer { try? FileManager.default.removeItem(at: root) }
        let base = try NeodragonManifest.bundled(), attention = try NeodragonManifest.bundled(attentionTrial: true)
        let audio = try SceneAudioManifest.bundled()
        let receiptURL = root.appendingPathComponent("installation-receipt.json")
        let receiptData = try Data(contentsOf: receiptURL)
        guard receiptData.count < 65_536 else { throw Self.handoffError("Installation receipt is oversized") }
        let receipt = try JSONDecoder().decode(InstallationReceipt.self, from: receiptData)
        try receipt.validate(expected: Self.identity(base: base, attention: attention, audio: audio),
            journalSHA256: FileIntegrity.sha256(root.appendingPathComponent("installation.jsonl")))
        _ = try Self.validateInstalled(root: root, base: base, attention: attention, audio: audio)
        let jobRoot = root.appendingPathComponent("ContinuationPilot")
        try FileManager.default.createDirectory(at: jobRoot, withIntermediateDirectories: true)
        let evidence = jobRoot.appendingPathComponent("Evidence")
        let precisionDirectory = jobRoot.appendingPathComponent("EncoderPrecision")
        let journal = jobRoot.appendingPathComponent("generation.jsonl")
        let prefix = fp32Conditioning ? "nine-second-fp32-conditioning" :
            (duration == 4 ? "four-second-continuation-pilot" : "nine-second-continuation-trial")
        defer {
            attach(journal, name: prefix + "-generation.jsonl")
            if fp32Conditioning {
                attach(precisionDirectory.appendingPathComponent("report.json"), name: prefix + "-encoder-parity.json")
                attach(jobRoot.appendingPathComponent("encoder-precision.jsonl"), name: prefix + "-encoder-precision.jsonl")
            }
            for file in (try? FileManager.default.contentsOfDirectory(at: evidence, includingPropertiesForKeys: nil)) ?? [] {
                attach(file, name: prefix + "-" + file.lastPathComponent)
            }
        }
        var metadata = try environment(root: root, base: base, attention: attention, audio: audio,
            stage: "experimental-single-frame-continuation-trial", duration: duration)
        metadata["workflow"] = "One \(duration)-second video-only trial; no production setting changes"
        metadata["qualityStatus"] = "Unvalidated; successful encoding is not visual acceptance"
        metadata["control"] = "First segment uses noise bank 28 to match the Cloud60 nine-second prefix"
        metadata["secondSegmentPosteriorSeed"] = "43"
        metadata["requestedSceneAudio"] = "false"
        metadata["downloadPolicy"] = fp32Conditioning ?
            "Pinned test-only FP32 encoder downloads during preflight; all predictions use local files" :
            "Only installation test downloads; pilot uses installed models only"
        metadata["conditioningPrecision"] = fp32Conditioning ? "FP32 continuation encoder only; numerical gate precedes generation" : "unchanged mixed precision"
        metadata["generationMetricScope"] = "Video execution only; encoder download, compilation and numerical replay are recorded separately"
        attach(try JSONEncoder().encode(metadata), name: prefix + "-environment.json")
        attach(receiptURL, name: prefix + "-installation-receipt.json")
        let control = GenerationControl()
        var precision: NeodragonEncoderPrecisionReplay.Result?
        if fp32Conditioning {
            let precisionLog = try BenchmarkLog(url: jobRoot.appendingPathComponent("encoder-precision.jsonl"), kind: "diagnostic", metadata: metadata)
            let precisionReporter = Reporter()
            try await monitored(log: precisionLog, reporter: precisionReporter, stage: "ENCODER_PRECISION") {
                guard duration == 9, let fixture = Bundle(for: Self.self).url(forResource: "Cloud62Conditioning", withExtension: nil) else {
                    throw Self.handoffError("The bounded conditioning fixture is missing")
                }
                precision = try await NeodragonEncoderPrecisionReplay.prepare(fixtureAt: fixture, destination: precisionDirectory,
                    baseModelsAt: root.appendingPathComponent("Video/Installed"), benchmark: precisionLog, control: control,
                    progress: { precisionReporter.report($0) })
                // Attach the numerical result before the long video job begins.
                if let precision { self.attach(try Data(contentsOf: precision.reportURL), name: prefix + "-encoder-parity-checkpoint.json") }
                try precisionLog.finish(status: "succeeded", fields: ["scope": "Encoder numerical gate only; video quality not assessed"])
            }
        }
        let log = try BenchmarkLog(url: journal, kind: "generation", metadata: metadata)
        let reporter = Reporter(checkpoint: { name in self.attachJournalSnapshot(journal, name: prefix + "-" + name) })
        let progress: @Sendable (GenerationProgress) -> Void = { reporter.report($0) }
        try await monitored(log: log, reporter: reporter, stage: "CONTINUATION_PILOT") { [self] in
            let request = try NeodragonGenerationRequest(prompt: Self.prompt, duration: duration, seed: 42)
            let result = try await NeodragonContinuationPilot.generate(request,
                modelsAt: root.appendingPathComponent("Video/Installed"),
                attentionVariantAt: root.appendingPathComponent("Attention/Installed"),
                output: jobRoot.appendingPathComponent("generated.mp4"), evidenceDirectory: evidence,
                firstNoiseBankLatentFrames: 28, benchmark: log, control: control,
                computeOnCPUOnly: true, conditioningModelAt: precision?.compiledModelURL,
                conditioningAssetSHA256: precision?.assetSHA256, progress: progress)
            let libraryRoot = jobRoot.appendingPathComponent("Library")
            let library = VideoLibrary(root: libraryRoot)
            let saved = try await library.addNeodragon(temporaryURL: result.videoURL, request: request, metrics: result.metrics)
            let videoURL = library.videoURL(saved.id)
            // Attach completed evidence before any control/quality assertion.
            self.attach(videoURL, name: prefix + ".mp4")
            self.attach(library.metadataURL(saved.id), name: prefix + "-metadata.json")
            try await VideoMediaValidation.validate(videoURL, width: 512, height: 320, fps: 24, seconds: duration, hasAudio: false)
            let decoded = try await Self.pictureHashes(videoURL, decoded: true)
            guard decoded.count == expectedFrames, Set(decoded).count == expectedFrames,
                  result.rawFrameHashes.count == expectedFrames,
                  Set(result.rawFrameHashes).count == expectedFrames else {
                throw GenerationError.encodingFailed("Continuation trial must contain \(expectedFrames) distinct real frames")
            }
            let reopened = try await VideoLibrary(root: libraryRoot).list()
            guard reopened.count == 1, reopened.first?.id == saved.id else {
                throw GenerationError.encodingFailed("Continuation pilot could not be reopened from the library")
            }
            let exports = LocalExports(root: jobRoot.appendingPathComponent("Exports"), historyURL: jobRoot.appendingPathComponent("exports.json"))
            let copied = try await exports.publish([.init(url: videoURL, folder: .videos, filename: prefix + ".mp4")])
            guard let copy = copied.first, try FileIntegrity.sha256(copy) == FileIntegrity.sha256(videoURL) else {
                throw GenerationError.encodingFailed("Continuation pilot export differs from the generated movie")
            }
            // These identities come from the completed, pinned Cloud60 capture.
            // The pilot explicitly preserves that run's first noise allocation.
            guard result.firstSevenLatentsSHA256 == "85beb9b7749d491f9fe8d98ac95d8fde98d8874eca8eb89ef38300874f3ed9b6",
                  result.rawFrameHashes[0] == "67bec3c61ec4d3233322822fe3c8d427365ec5263d25fd1e8077cf37a36f773a",
                  result.rawFrameHashes[24] == "446ccbb1fe290f0357e14d832473f078217b76e53b78dac1bf577c2139dbaaa4",
                  result.rawFrameHashes[47] == "ec272bbff21c56a6c68d69c7bee16445426af789ba2aa2357d076fbb63999305" else {
                throw Self.handoffError("The continuation pilot did not reproduce the Cloud60 control prefix. Evidence is retained; do not attribute differences solely to continuation.")
            }
            if duration == 9 && !fp32Conditioning {
                let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: evidence.appendingPathComponent("manifest.json"))) as? [String: Any]
                let files = manifest?["files"] as? [String: [String: Any]]
                guard result.rawFrameHashes[47] == "ec272bbff21c56a6c68d69c7bee16445426af789ba2aa2357d076fbb63999305",
                      result.rawFrameHashes[48] == "5a06958ab7ac0e4671cfb4daed3958507da4eba3c3c5e7a082ec7f5fc9b47525",
                      result.rawFrameHashes[95] == "de9c496ac9f3f7eadeeb4169701710ead59ae4dcde12ea98ec9720d8e6010747",
                      files?["segment-1-latents.f32"]?["sha256"] as? String == "7abf18cc5817b443ac4af4c35eab205ae49560ae68174118ddfda8b6952827ce" else {
                    throw Self.handoffError("Nine-second continuation did not reproduce the completed Cloud61 four-second control. Evidence is retained; visual comparisons need investigation.")
                }
            }
            let fields = ["scope": "\(duration)-second video-only trial; visual quality and physical device not validated",
                          "videoSHA256": try FileIntegrity.sha256(videoURL), "decodedFrames": String(decoded.count),
                          "controlPrefix": "bit-identical to Cloud60 at first seven latents and raw frames 0,24",
                          "continuationControl": fp32Conditioning ? "Cloud62 first segment preserved; only continuation encoder precision changed after actual-input parity passed" :
                            (duration == 9 ? "Cloud61 second-segment latents and raw frames 47,48,95 match exactly" : "not applicable to initial pilot"),
                          "conditioningAssetSHA256": precision?.assetSHA256 ?? "unchanged installed encoder",
                          "qualityReview": "Human review of reflection, detail, motion and the join remains required"]
            attach(try JSONEncoder().encode(fields), name: prefix + "-media-evidence.json")
            try log.finish(status: "succeeded", fields: fields)
        }
    }

    /// Compare identical late-stage inputs through both installed attention
    /// implementations. This never changes production generation or its models.
    func test06CapturedMotionReproduction() async throws {
        try requireOptIn()
        guard ProcessInfo.processInfo.environment["LOCALFRAMES_CAPTURED_MOTION_REPLAY"] == "1" else {
            throw XCTSkip("Captured motion numerical diagnostic is opt-in")
        }
        executionTimeAllowance = 1_800
        let root = Self.trialRoot
        defer {
            if ProcessInfo.processInfo.environment["LOCALFRAMES_NINE_SECOND_CONTINUATION_TRIAL"] != "1"
                && ProcessInfo.processInfo.environment["LOCALFRAMES_NINE_SECOND_ROLLING_CONTEXT"] != "1" {
                try? FileManager.default.removeItem(at: root)
            }
        }
        let base = try NeodragonManifest.bundled(), attention = try NeodragonManifest.bundled(attentionTrial: true)
        let audio = try SceneAudioManifest.bundled()
        let receiptURL = root.appendingPathComponent("installation-receipt.json")
        let receiptData = try Data(contentsOf: receiptURL)
        guard receiptData.count < 65_536 else { throw Self.handoffError("Installation receipt is oversized") }
        let receipt = try JSONDecoder().decode(InstallationReceipt.self, from: receiptData)
        try receipt.validate(expected: Self.identity(base: base, attention: attention, audio: audio),
            journalSHA256: FileIntegrity.sha256(root.appendingPathComponent("installation.jsonl")))
        _ = try Self.validateInstalled(root: root, base: base, attention: attention, audio: audio)
        guard let fixture = Bundle(for: Self.self).url(forResource: "Cloud60Motion", withExtension: nil) else {
            throw Self.handoffError("Captured motion fixture is missing from the test bundle")
        }
        let jobRoot = root.appendingPathComponent("CapturedMotionReplay")
        try FileManager.default.createDirectory(at: jobRoot, withIntermediateDirectories: true)
        let evidence = jobRoot.appendingPathComponent("Evidence")
        let journal = jobRoot.appendingPathComponent("diagnostic.jsonl")
        let prefix = "captured-motion-replay"
        defer {
            attach(journal, name: prefix + "-diagnostic.jsonl")
            for file in (try? FileManager.default.contentsOfDirectory(at: evidence, includingPropertiesForKeys: nil)) ?? [] {
                attach(file, name: prefix + "-" + file.lastPathComponent)
            }
        }
        var metadata = try environment(root: root, base: base, attention: attention, audio: audio,
            stage: "captured-unit27-stage2-numerical-diagnostic")
        metadata["scope"] = "One motion prediction through head8 and original24; no complete video or quality acceptance"
        metadata["requestedSceneAudio"] = "false"
        metadata["downloadPolicy"] = "Only installation test downloads; diagnostic uses installed models only"
        attach(try JSONEncoder().encode(metadata), name: prefix + "-environment.json")
        attach(receiptURL, name: prefix + "-installation-receipt.json")
        let log = try BenchmarkLog(url: journal, kind: "diagnostic", metadata: metadata)
        let reporter = Reporter(checkpoint: { name in self.attachJournalSnapshot(journal, name: prefix + "-" + name) })
        let progress: @Sendable (GenerationProgress) -> Void = { reporter.report($0) }
        try await monitored(log: log, reporter: reporter, stage: "CAPTURED_MOTION_REPLAY") { [self] in
            let result = try await NeodragonMotionReplay.replay(fixtureAt: fixture,
                modelsAt: root.appendingPathComponent("Video/Installed"),
                attentionVariantAt: root.appendingPathComponent("Attention/Installed"),
                evidenceDirectory: evidence, benchmark: log,
                head8Checkpoint: { report, flow in
                    self.attach(try Data(contentsOf: report), name: prefix + "-head8-checkpoint.json")
                    self.attach(try Data(contentsOf: flow), name: prefix + "-head8-checkpoint.f32", type: "public.data")
                }, progress: progress)
            // Evidence is attached by defer even if the exact control fails.
            guard result.head8MatchesCapturedBitwise, result.bothFlowsFinite else {
                throw Self.handoffError("Captured motion control was not reproduced or a flow was nonfinite. Diagnostic evidence is retained; no quality conclusion is justified.")
            }
            try log.finish(status: "succeeded", fields: [
                "scope": "Captured control reproduction and finite outputs only",
                "qualityAcceptance": "not assessed; no complete video generated",
                "reportSHA256": try FileIntegrity.sha256(result.reportURL)])
        }
    }

    private func runAVJob(duration: Int, root: URL, baseDirectory: URL, variantDirectory: URL, audioDirectory: URL,
                          installed: NeodragonEngine.Installation, environment: [String: String], physical: Bool,
                          historyPolicy: NeodragonHistoryPolicy = .fullHistory) async throws {
        let request = try NeodragonGenerationRequest(prompt: Self.prompt, duration: duration, seed: 42)
        let audioRequest = try SceneAudioRequest(prompt: Self.prompt, duration: duration, seed: 42)
        var metadata = environment
        metadata["modelRevision"] = NeodragonModel.weightsRevision
        metadata["profileID"] = NeodragonAttentionVariant.profileID + (historyPolicy == .fullHistory ? "" : "+" + historyPolicy.rawValue)
        metadata["historyPolicy"] = historyPolicy.rawValue
        metadata["requestedSceneAudio"] = "true"
        metadata["expectedPartitions"] = installed.modelNames.joined(separator: ",")
        metadata["expectedEvaluations"] = String(4 + (try NeodragonModel.geometry(seconds: duration).latentFrames - 1) * 3)
        metadata["sourceRevision"] = NeodragonModel.sourceRevision
        metadata["precision"] = "Production mixed FP16/FP32; no test override"
        metadata["motionComputePolicy"] = NeodragonMotionComputePolicy.cpuCompatibility.rawValue
        metadata["attentionVariant"] = NeodragonAttentionVariant.identifier
        metadata["audioModelRevision"] = StableSceneAudioModel.revision
        metadata["audioPrecision"] = "Production FP32 text/diffusion; FP16 duration/decoder"
        metadata["computePlacement"] = "Production compute requests; actual GPU/ANE placement not measured"
        metadata["width"] = "512"; metadata["height"] = "320"; metadata["fps"] = "24"
        let suffix: String
        switch historyPolicy {
        case .fullHistory: suffix = ""
        case .anchoredRecentSix: suffix = "-anchored-context"
        case .rollingRecentSix: suffix = "-rolling-context"
        }
        let artifactPrefix = (duration == 9 ? "nine-second" : "two-second") + suffix
        let expectedFrames = duration * 24
        let generationURL = root.appendingPathComponent("generation.jsonl")
        defer { attach(generationURL, name: artifactPrefix + "-generation.jsonl") }
        attach(try JSONEncoder().encode(metadata), name: artifactPrefix + "-environment.json")
        print("REAL_MODEL_PREFLIGHT \(metadata)")
        let log = try BenchmarkLog(url: generationURL, kind: "generation", metadata: metadata)
        // Six bounded snapshots, triggered by real progress no more often than
        // every five minutes. No timer/task survives this test or copies each block.
        let reporter = Reporter(checkpoint: { name in self.attachJournalSnapshot(generationURL, name: artifactPrefix + "-" + name) })
        let report: @Sendable (GenerationProgress) -> Void = { reporter.report($0) }
        let control = GenerationControl()
        let captureQuality = !physical && ProcessInfo.processInfo.environment["LOCALFRAMES_NINE_SECOND_QUALITY_CAPTURE"] == "1"
        let capture = try captureQuality ? NeodragonQualityCapture(directory: root.appendingPathComponent("QualityEvidence"), historyPolicy: historyPolicy) : nil
        defer {
            if let capture {
                for file in (try? FileManager.default.contentsOfDirectory(at: capture.directory, includingPropertiesForKeys: nil)) ?? [] {
                    attach(file, name: artifactPrefix + "-quality-" + file.lastPathComponent)
                }
            }
        }
        let engine = capture.map { NeodragonEngine(qualityCapture: $0, historyPolicy: historyPolicy) } ?? NeodragonEngine(historyPolicy: historyPolicy)
        try await monitored(log: log, reporter: reporter, stage: "AV_\(duration)S", control: physical ? control : nil) { [self] in
            let libraryRoot = root.appendingPathComponent("Library")
            let library = VideoLibrary(root: libraryRoot)
            let output = root.appendingPathComponent("generated.mp4")
            let outcome = try await SceneGenerationJob.run(audioRequest: audioRequest,
                provider: StableSceneAudio(directory: audioDirectory), temporaryDirectory: root,
                library: library, control: control, benchmark: log, originalSaved: { original in
                    self.attach(library.videoURL(original.id), name: artifactPrefix + "-original.mp4")
                    self.attach(library.metadataURL(original.id), name: artifactPrefix + "-original.json")
                }, progress: report) {
                    let metrics = try await engine.generate(request, modelsAt: baseDirectory,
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
            self.attach(combinedURL, name: artifactPrefix + "-with-real-audio.mp4")
            self.attach(library.metadataURL(combined.id), name: artifactPrefix + "-with-real-audio.json")
            if historyPolicy == .rollingRecentSix {
                guard let capture else { throw Self.handoffError("Rolling-context control evidence is missing") }
                let prefix = try Self.validateRollingControl(capture.directory)
                self.attach(try JSONEncoder().encode(prefix), name: artifactPrefix + "-control-prefix.json")
            }
            try await VideoMediaValidation.validate(combinedURL, width: 512, height: 320, fps: 24, seconds: duration, hasAudio: true)
            let before = try await Self.pictureHashes(originalURL, decoded: false)
            let after = try await Self.pictureHashes(combinedURL, decoded: false)
            guard before.count == expectedFrames, before == after else {
                throw GenerationError.encodingFailed("Audio composition changed or lost generated pictures")
            }
            let decoded = try await Self.pictureHashes(combinedURL, decoded: true)
            guard decoded.count == expectedFrames, Set(decoded).count > 1 else {
                throw GenerationError.encodingFailed("The output is incomplete or entirely static")
            }
            if historyPolicy == .rollingRecentSix, Set(decoded).count != expectedFrames {
                throw GenerationError.encodingFailed("The rolling-context trial contains duplicated decoded frames")
            }
            let rms = try await Self.soundRMS(combinedURL)
            guard rms > 0.000_001 else { throw SceneAudioError.invalidOutput }
            let reopened = try await VideoLibrary(root: libraryRoot).list()
            guard Set(reopened.map(\.id)) == Set([original.id, combined.id]) else {
                throw GenerationError.encodingFailed("Completed library records could not be reopened")
            }
            let exports = LocalExports(root: root.appendingPathComponent("Exports"), historyURL: root.appendingPathComponent("exports.json"))
            let exported = try await exports.publish([.init(url: combinedURL, folder: .videos, filename: artifactPrefix + "-with-real-audio.mp4")])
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
                "qualityReview": "Human motion/prompt-adherence review still required", "physicalDevice": physical ? "Executed on physical iPhone" : "Not tested",
                "durationSeconds": String(duration)]
            attach(try JSONEncoder().encode(evidence), name: artifactPrefix + "-media-evidence.json")
            try log.finish(status: "succeeded", fields: evidence)
            print("REAL_MODEL_AV_\(duration)S_COMPLETED \(evidence)")
        }
    }

    private static func validateRollingControl(_ directory: URL) throws -> [String: String] {
        // NCTHW storage: select units 0...6 separately inside each channel.
        // A contiguous prefix of the 28-unit file would select the wrong values.
        let unitBytes = 40 * 64 * MemoryLayout<Float32>.size
        let all = try Data(contentsOf: directory.appendingPathComponent("normalized-latents.bin"))
        guard all.count == 16 * 28 * unitBytes else { throw handoffError("Unexpected control latent byte count") }
        var prefix = Data(capacity: 16 * 7 * unitBytes)
        for channel in 0..<16 {
            let start = channel * 28 * unitBytes
            prefix.append(contentsOf: all[start..<(start + 7 * unitBytes)])
        }
        let digest = SHA256.hash(data: prefix).map { String(format: "%02x", $0) }.joined()
        guard digest == "85beb9b7749d491f9fe8d98ac95d8fde98d8874eca8eb89ef38300874f3ed9b6" else {
            throw handoffError("Rolling-context initial latents differ from Cloud60; do not attribute changes solely to history selection")
        }
        let expected = [0: "67bec3c61ec4d3233322822fe3c8d427365ec5263d25fd1e8077cf37a36f773a",
                        24: "446ccbb1fe290f0357e14d832473f078217b76e53b78dac1bf577c2139dbaaa4",
                        48: "b6ce0827cd7f570e7f1b5eb2dc2984ef89040c4f1247e2879215e8f09b9cf615"]
        for (index, hash) in expected {
            let file = directory.appendingPathComponent(String(format: "frame-%03d.f32", index))
            guard try FileIntegrity.sha256(file) == hash else { throw handoffError("Rolling-context raw control frame \(index) changed") }
        }
        return ["firstSevenLatentsSHA256": digest, "rawControlFrames": "0,24,48 match Cloud60 bitwise",
                "scope": "Control integrity only; late-video visual quality remains unvalidated"]
    }

    private func requireOptIn() throws {
        guard ProcessInfo.processInfo.environment["LOCALFRAMES_REAL_NINE_SECOND_AV"] == "download-and-run-once" else {
            throw XCTSkip("Real model download/inference requires the dedicated RealModel9sAV test plan")
        }
    }

    private struct InstallationIdentity: Codable, Equatable {
        let trialID: String
        let commit: String
        let cloudBuild: String
        let manifestSHA256: [String: String]
        let modelVersions: [String: String]
        let weightsRevisions: [String: String]
        let videoSourceRevision: String
    }
    private struct InstallationReceipt: Codable {
        let schemaVersion: Int
        let status: String
        let identity: InstallationIdentity
        let completedAt: Date
        let installationJournalSHA256: String
        func validate(expected: InstallationIdentity, journalSHA256: String) throws {
            guard schemaVersion == 1, status == "installation-complete", identity == expected,
                  installationJournalSHA256 == journalSHA256 else {
                throw FullModelCloudTests.handoffError("Installation receipt does not match this completed trial, bundled manifests/revisions, or installation journal. Generation was not started.")
            }
        }
    }
    private nonisolated static func handoffError(_ message: String) -> NSError {
        NSError(domain: "LocalFrames.RealModelTrial", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func identity(base: NeodragonManifest, attention: NeodragonManifest, audio: SceneAudioManifest) throws -> InstallationIdentity {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        func fingerprint<T: Encodable>(_ value: T) throws -> String {
            SHA256.hash(data: try encoder.encode(value)).map { String(format: "%02x", $0) }.joined()
        }
        return InstallationIdentity(trialID: trialID,
            commit: ProcessInfo.processInfo.environment["CI_COMMIT"] ?? "local",
            cloudBuild: ProcessInfo.processInfo.environment["CI_BUILD_NUMBER"] ?? "local",
            manifestSHA256: ["video": try fingerprint(base), "attention": try fingerprint(attention), "audio": try fingerprint(audio)],
            modelVersions: ["video": base.modelVersion, "attention": attention.modelVersion, "audio": audio.modelVersion],
            weightsRevisions: ["video": base.weightsRevision, "attention": attention.weightsRevision, "audio": audio.weightsRevision],
            videoSourceRevision: base.sourceRevision)
    }
    private static func validateInstalled(root: URL, base: NeodragonManifest, attention: NeodragonManifest,
                                          audio: SceneAudioManifest) throws -> NeodragonEngine.Installation {
        try validateInstalled(baseDirectory: root.appendingPathComponent("Video/Installed"),
            variantDirectory: root.appendingPathComponent("Attention/Installed"), audioDirectory: root.appendingPathComponent("Audio/Installed"),
            base: base, attention: attention, audio: audio, duration: 9)
    }
    private static func validateInstalled(baseDirectory: URL, variantDirectory: URL, audioDirectory: URL,
                                          base: NeodragonManifest, attention: NeodragonManifest,
                                          audio: SceneAudioManifest, duration: Int) throws -> NeodragonEngine.Installation {
        let installed = try NeodragonEngine.validateInstallation(at: baseDirectory)
        let variant = try NeodragonAttentionVariant.validateInstallation(at: variantDirectory)
        let sound = try StableSceneAudioModel.validateInstallation(at: audioDirectory)
        guard installed.maximumSeconds == base.maximumSeconds,
              Set(installed.modelNames) == Set(base.archives.flatMap(\.models)),
              variant.variantID == attention.modelVersion, variant.weightsRevision == attention.weightsRevision,
              Set(variant.modelNames) == Set(attention.archives.flatMap(\.models)),
              sound.modelVersion == audio.modelVersion, sound.weightsRevision == audio.weightsRevision,
              Set(sound.modelNames) == Set(audio.archives.flatMap(\.models)) else {
            throw handoffError("Installed components do not match the completed manifest receipt")
        }
        try variant.validateGeneration(seconds: duration, baseMaximumSeconds: installed.maximumSeconds, motionComputePolicy: .cpuCompatibility)
        return installed
    }
    private func environment(root: URL, base: NeodragonManifest, attention: NeodragonManifest,
                             audio: SceneAudioManifest, stage: String, duration: Int = 9, physical: Bool = false) throws -> [String: String] {
        ["scope": physical ? "Physical iPhone installed-model integration" : "Xcode Cloud simulator real-model integration; NOT physical iPhone validation",
         "workflow": physical ? "Existing installed models; one uninterrupted production video+audio job" : "Staged installation; then one uninterrupted production video+audio job", "stage": stage,
         "trialID": Self.trialID, "os": ProcessInfo.processInfo.operatingSystemVersionString,
         "hostPhysicalMemoryBytes": String(ProcessInfo.processInfo.physicalMemory),
         "logicalProcessors": String(ProcessInfo.processInfo.processorCount),
         "freeStorageBytes": String(try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0),
         "manifestDownloadBytes": String(base.downloadBytes + attention.downloadBytes + audio.downloadBytes),
         "downloadPolicy": physical ? "No downloads; read existing installed models" : "Only test01 installs; test02 never downloads",
         "videoModel": base.modelVersion, "attentionModel": attention.modelVersion, "audioModel": audio.modelVersion,
         "commit": ProcessInfo.processInfo.environment["CI_COMMIT"] ?? "local",
         "cloudBuild": ProcessInfo.processInfo.environment["CI_BUILD_NUMBER"] ?? "local",
         "inferenceNetwork": "Installed Core ML components only; no inference service",
         "prompt": Self.prompt, "seed": "42", "durationSeconds": String(duration), "timeoutSecondsPerCase": "1800"]
    }
    private func monitored(log: BenchmarkLog, reporter: Reporter, stage: String, control: GenerationControl? = nil,
                           operation: @escaping @MainActor () async throws -> Void) async throws {
        if let control {
            control.setForeground(UIApplication.shared.applicationState == .active)
            control.allowBackgroundExecution(false)
        }
        let worker = Task { try await operation() }
        var observers: [NSObjectProtocol] = []
        let observer = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: .main) { _ in
                log.record("memory_warning", fields: ["visibleStage": reporter.lastMessage])
                worker.cancel()
            }
        observers.append(observer)
        if let control {
            observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                object: nil, queue: .main) { _ in
                    control.setForeground(false)
                    log.record("test_app_backgrounded", fields: ["policy": "foreground required; checkpoints pause"])
                })
            observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                object: nil, queue: .main) { _ in
                    control.setForeground(true)
                    log.record("test_app_foregrounded")
                })
        }
        defer { observers.forEach(NotificationCenter.default.removeObserver); worker.cancel() }
        do {
            // Cancellation is forwarded, and worker.value is awaited on every
            // exit path. No install/inference worker is left running after return.
            try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        } catch {
            var fields = BenchmarkLog.diagnosticErrorFields(error)
            fields["error"] = String(describing: error); fields["visibleStage"] = reporter.lastMessage
            try? log.finish(status: "failed", fields: fields)
            print("REAL_MODEL_\(stage)_FAILED \(fields)")
            throw error
        }
    }
    private nonisolated func attach(_ data: Data, name: String, type: String = "public.json") {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private nonisolated func attach(_ url: URL, name: String? = nil) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let attachment = XCTAttachment(contentsOfFile: url)
        attachment.name = name ?? url.lastPathComponent; attachment.lifetime = .keepAlways; add(attachment)
    }
    private nonisolated func attachJournalSnapshot(_ url: URL, name: String) {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let total = try handle.seekToEnd(), limit = 2 * 1_024 * 1_024
            let offset = total > UInt64(limit) ? total - UInt64(limit) : 0
            try handle.seek(toOffset: offset)
            var data = try handle.read(upToCount: limit) ?? Data()
            if offset > 0, let newline = data.firstIndex(of: 0x0A) { data = Data(data[data.index(after: newline)...]) }
            if let newline = data.lastIndex(of: 0x0A) { data = Data(data[...newline]) } else { data = Data() }
            attach(data, name: name + ".jsonl", type: "public.plain-text")
            attach(try JSONEncoder().encode(["status": "in-progress; not a completed generation result",
                "sourceBytes": String(total), "snapshotBytes": String(data.count), "tailOffsetBytes": String(offset),
                "maximumSnapshotBytes": String(limit)]), name: name + ".json")
        } catch { print("REAL_MODEL_JOURNAL_SNAPSHOT_FAILED \(error)") }
    }
    private final class Reporter: @unchecked Sendable {
        private let lock = NSLock()
        private var message = "preparing"
        private var lastPrint = 0.0
        private var nextCheckpoint = 0.0
        private var checkpointCount = 0
        private let checkpoint: (@Sendable (String) -> Void)?
        init(checkpoint: (@Sendable (String) -> Void)? = nil) { self.checkpoint = checkpoint }
        var lastMessage: String { lock.withLock { message } }
        func report(_ progress: GenerationProgress) {
            let name: String? = lock.withLock {
                let now = ProcessInfo.processInfo.systemUptime
                if message != progress.message || now - lastPrint >= 30 {
                    print("REAL_MODEL_PROGRESS \(progress.fraction) \(progress.message)"); lastPrint = now
                }
                message = progress.message
                guard checkpoint != nil, checkpointCount < 6, now >= nextCheckpoint else { return nil }
                checkpointCount += 1; nextCheckpoint = now + 300
                return String(format: "generation-checkpoint-%02d", checkpointCount)
            }
            if let name { checkpoint?(name) }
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
