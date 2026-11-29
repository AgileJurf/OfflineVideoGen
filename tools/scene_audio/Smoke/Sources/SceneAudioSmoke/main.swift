import CoreML
import AVFoundation
import CryptoKit
import Foundation
import VideoEngine

@main
struct AudioSmoke {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count >= 4 else { throw SceneAudioError.invalidRequest }
        switch args[1] {
        case "prepare":
            let source = URL(fileURLWithPath: args[2]), output = URL(fileURLWithPath: args[3])
            let fm = FileManager.default
            try fm.createDirectory(at: output, withIntermediateDirectories: true)
            for name in StableSceneAudioModel.modelNames {
                let destination = output.appendingPathComponent(name + ".mlmodelc")
                if fm.fileExists(atPath: destination.path) { continue }
                print("Compiling \(name)")
                let compiled = try await MLModel.compileModel(at: source.appendingPathComponent(name + ".mlpackage"))
                try fm.moveItem(at: compiled, to: destination)
            }
            for name in [StableSceneAudioModel.metadataFilename, "sentencepiece-native.json", "LICENSE.txt", "Notice.txt"] {
                let destination = output.appendingPathComponent(name)
                if !fm.fileExists(atPath: destination.path) {
                    try fm.copyItem(at: source.appendingPathComponent(name), to: destination)
                }
            }
            try StableSceneAudioModel.validateInstallation(at: output)
            print("Prepared verified local runtime")
        case "generate":
            guard args.count == 6, let seconds = Int(args[5]) else { throw SceneAudioError.invalidRequest }
            let output = URL(fileURLWithPath: args[3])
            let log = try BenchmarkLog(url: output.appendingPathExtension("jsonl"), kind: "audio-research",
                metadata: ["modelRevision": StableSceneAudioModel.revision, "modelID": StableSceneAudioModel.identifier])
            do {
                let request = try SceneAudioRequest(prompt: args[4], duration: seconds, seed: 42)
                let metrics = try await StableSceneAudio(directory: URL(fileURLWithPath: args[2])).generate(request,
                    output: output, control: GenerationControl(), benchmark: log) { print($0.message) }
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(metrics).write(to: output.appendingPathExtension("json"))
                try log.finish(status: "succeeded")
                print("Real local audio saved; Mac validation only")
            } catch { try? log.finish(status: "failed", fields: BenchmarkLog.diagnosticErrorFields(error)); throw error }
        case "compose":
            guard args.count == 5 else { throw SceneAudioError.invalidRequest }
            try await SceneAudioComposer.compose(video: URL(fileURLWithPath: args[2]), audio: URL(fileURLWithPath: args[3]),
                output: URL(fileURLWithPath: args[4]), control: GenerationControl())
            print("Combined copy saved; input video unchanged")
        case "inspect":
            guard args.count == 4 else { throw SceneAudioError.invalidRequest }
            let original = AVURLAsset(url: URL(fileURLWithPath: args[2]))
            let combined = AVURLAsset(url: URL(fileURLWithPath: args[3]))
            let before = try await pictures(original), after = try await pictures(combined)
            guard !before.isEmpty, before == after else { throw SceneAudioError.invalidOutput }
            let originalAudio = try await original.loadTracks(withMediaType: .audio)
            let tracks = try await combined.loadTracks(withMediaType: .audio)
            guard originalAudio.isEmpty, tracks.count == 1 else { throw SceneAudioError.invalidOutput }
            let reader = try AVAssetReader(asset: combined)
            let output = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false])
            reader.add(output); guard reader.startReading() else { throw SceneAudioError.invalidOutput }
            var count = 0, energy = 0.0
            while let sample = output.copyNextSampleBuffer() {
                guard CMSampleBufferGetNumSamples(sample) > 0, let buffer = CMSampleBufferGetDataBuffer(sample) else { continue }
                let length = CMBlockBufferGetDataLength(buffer)
                var data = Data(count: length)
                let status = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
                guard status == kCMBlockBufferNoErr else { throw SceneAudioError.invalidOutput }
                for offset in stride(from: 0, to: data.count, by: 4) {
                    let bits = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
                    let value = Float(bitPattern: UInt32(littleEndian: bits))
                    guard value.isFinite else { throw SceneAudioError.invalidOutput }
                    energy += Double(value) * Double(value); count += 1
                }
            }
            guard reader.status == .completed, count > 0, energy > 0 else { throw SceneAudioError.invalidOutput }
            let duration = try await combined.load(.duration)
            print("Verified \(after.count) unchanged compressed video samples; decoded \(count) audio values; RMS \(sqrt(energy / Double(count))); duration \(duration.seconds) seconds")
        default: throw SceneAudioError.invalidRequest
        }
    }

    static func pictures(_ asset: AVAsset) async throws -> [String] {
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard tracks.count == 1 else { throw SceneAudioError.invalidOutput }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: nil)
        reader.add(output); guard reader.startReading() else { throw SceneAudioError.invalidOutput }
        var hashes: [String] = []
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0, let buffer = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(buffer)
            var data = Data(count: length)
            let status = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            guard status == kCMBlockBufferNoErr else { throw SceneAudioError.invalidOutput }
            hashes.append(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        }
        guard reader.status == .completed else { throw SceneAudioError.invalidOutput }
        return hashes
    }
}
