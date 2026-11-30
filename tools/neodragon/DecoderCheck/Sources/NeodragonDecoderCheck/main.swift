import AVFoundation
import CoreML
import CryptoKit
import Foundation
@testable import VideoEngine

/// Local real-decoder regression probe, never a claimed text-to-video job.
/// Build with -c release -Xswiftc -enable-testing to access package internals.
@main struct DecoderCheck {
    struct Fixture: Decodable {
        let latentFrames: Int
        let inputSHA256: String
    }
    static func floats(_ url: URL, count: Int) throws -> [Float32] {
        let data = try Data(contentsOf: url)
        guard data.count == count * 4 else { throw GenerationError.invalidTensor }
        var values = [Float32](repeating: 0, count: count)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return values
    }
    static func digest(_ values: [Float32]) -> String {
        values.withUnsafeBytes { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }
    static func main() async throws {
        let options = Array(CommandLine.arguments.dropFirst(5))
        guard CommandLine.arguments.count >= 5, let units = Int(CommandLine.arguments[3]), (1...28).contains(units),
              Set(options).count == options.count, options.allSatisfy({ ["--cpu-and-gpu", "--encode"].contains($0) }) else {
            fatalError("Usage: NeodragonDecoderCheck fixture-directory compiled-model-directory latent-units new-output-directory [--cpu-and-gpu] [--encode]")
        }
        let allowGPU = options.contains("--cpu-and-gpu")
        let encode = options.contains("--encode")
        let unitsLabel = allowGPU ? "cpuAndGPU" : "cpuOnly"
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let models = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let output = URL(fileURLWithPath: CommandLine.arguments[4], isDirectory: true)
        guard !FileManager.default.fileExists(atPath: output.path) else { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let metadata = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: fixture.appendingPathComponent("fixture.json")))
        guard units <= metadata.latentFrames else { throw GenerationError.invalidTensor }
        let all = try floats(fixture.appendingPathComponent("normalized-latents.bin"), count: 16 * metadata.latentFrames * 40 * 64)
        guard digest(all) == metadata.inputSHA256 else { throw GenerationError.invalidTensor }
        var input = [Float32](); input.reserveCapacity(16 * units * 40 * 64)
        for channel in 0..<16 {
            let begin = channel * metadata.latentFrames * 40 * 64
            input.append(contentsOf: all[begin..<(begin + units * 40 * 64)])
        }
        let log = try BenchmarkLog(url: output.appendingPathComponent("decoder.jsonl"), kind: "decoder-fixture", metadata: [
            "scope": "macOS synthetic latent decoder fixture; not complete video generation or iPhone performance",
            "requestedComputeUnits": unitsLabel,
            "latentUnits": String(units), "expectedFrames": String(units * 8 - 7), "encodeMP4": String(encode),
            "inputSHA256": digest(input), "fixtureSHA256": metadata.inputSHA256,
            "expectedPartitions": NeodragonModel.decoderNames.joined(separator: ",")])
        let runner = ModelRunner(directory: models, benchmark: log,
            retainingSmallModels: Set(NeodragonModel.decoderNames), forceCPUOnly: !allowGPU)
        let decoder = NeodragonDecoder(runner: runner)
        let exportFrames = units * 8 - 8
        let movie = output.appendingPathComponent("synthetic-decoder-fixture.mp4")
        let encoder = encode ? try VideoEncoder(output: movie, width: 512, height: 320, fps: 24) : nil
        var exportValidation: [String: Any]?
        var hashes = [String](), errors = [Double](), maximumAbsolute = 0.0
        let started = ProcessInfo.processInfo.systemUptime
        var failure: String?
        do {
            try await decoder.frames(.init(scalars: input, shape: [1, 16, units, 40, 64]), progress: { progress in
                log.record("decoder_fixture_unit", fields: ["message": progress.message])
                print(progress.message)
            }) { frame in
                try autoreleasepool {
                    let actual = frame.scalars
                    let expected = try floats(fixture.appendingPathComponent("frame-\(hashes.count).bin"), count: 3 * 320 * 512)
                    guard actual.count == expected.count, actual.allSatisfy(\.isFinite) else { throw GenerationError.invalidTensor }
                    var delta = 0.0, energy = 0.0
                    for (a, b) in zip(actual, expected) {
                        let d = Double(a) - Double(b)
                        delta += d * d; energy += Double(b) * Double(b)
                        maximumAbsolute = max(maximumAbsolute, abs(d))
                    }
                    let relative = sqrt(delta / max(energy, 1e-30))
                    hashes.append(digest(actual)); errors.append(relative)
                    guard relative <= 0.01 else { throw GenerationError.invalidTensor }
                }
                try await encoder?.append(frame, limit: exportFrames)
                // Bound this research process; never disable app memory safety.
                if (BenchmarkLog.snapshot().footprintBytes ?? 0) > 3_000_000_000 {
                    throw GenerationError.memoryPressure
                }
            }
            guard hashes.count == units * 8 - 7 else { throw GenerationError.invalidTensor }
            if let encoder {
                try await encoder.finish(expectedFrames: exportFrames)
                let asset = AVURLAsset(url: movie)
                let tracks = try await asset.loadTracks(withMediaType: .video)
                guard let track = tracks.first else { throw GenerationError.invalidTensor }
                let size = try await track.load(.naturalSize), fps = try await track.load(.nominalFrameRate)
                let duration = try await asset.load(.duration).seconds
                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
                guard reader.canAdd(output) else { throw GenerationError.invalidTensor }
                reader.add(output)
                guard reader.startReading() else { throw GenerationError.invalidTensor }
                var count = 0
                while autoreleasepool(invoking: { output.copyNextSampleBuffer() != nil }) { count += 1 }
                guard reader.status == .completed, count == exportFrames, size.width == 512, size.height == 320,
                      abs(fps - 24) < 0.001, abs(duration - Double(exportFrames) / 24) < 0.001 else {
                    throw GenerationError.invalidTensor
                }
                exportValidation = ["decodedMP4Frames": count, "width": Int(size.width), "height": Int(size.height),
                                    "fps": fps, "durationSeconds": duration, "kind": "Synthetic latent fixture, not text-to-video"]
            }
        } catch { encoder?.cancel(); failure = String(describing: error) }
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        try log.finish(status: failure == nil ? "completed" : "failed", fields: ["frames": String(hashes.count)])
        var report: [String: Any] = ["scope": "macOS decoder fixture; not physical iPhone inference",
            "requestedComputeUnits": unitsLabel, "placement": "Actual CPU/GPU operation placement and GPU utilization are unmeasured",
            "latentUnits": units, "frames": hashes.count, "expectedFrames": units * 8 - 7, "encodeMP4": encode,
            "elapsedSeconds": elapsed, "peakSampledFootprintBytes": log.peakSampledMemoryBytes,
            "modelLoadSeconds": runner.modelLoadSeconds, "modelPredictionSeconds": runner.modelPredictionSeconds,
            "maximumRelativeL2": errors.max() ?? 0, "maximumAbsoluteError": maximumAbsolute,
            "frameSHA256": hashes, "inputSHA256": digest(input), "referenceSHA256": metadata.inputSHA256,
            "thermalStates": runner.thermalStates.sorted(), "passed": failure == nil,
            "reference": "Independent Core ML CPU fixture previously compared to the original PyTorch decoder"]
        if let exportValidation { report["exportValidation"] = exportValidation }
        if let failure { report["error"] = failure }
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("report.json"), options: .withoutOverwriting)
        print("DECODER_CHECK \(failure == nil ? "PASSED" : "FAILED") frames=\(hashes.count) elapsed=\(elapsed) peak=\(log.peakSampledMemoryBytes)")
        if failure != nil { throw GenerationError.invalidTensor }
    }
}
