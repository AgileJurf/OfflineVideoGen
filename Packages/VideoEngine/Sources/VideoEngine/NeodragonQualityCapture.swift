import CoreML
import CoreVideo
import CryptoKit
import Foundation

/// Explicit test-only capture of real inference intermediates. The normal engine
/// initializer never creates this object. No networking or image modification.
/// Files are bounded, local, and contain generated content; never opt-in telemetry.
final class NeodragonQualityCapture {
    let directory: URL
    private let historyPolicy: NeodragonHistoryPolicy
    private let selected = Set([0, 24, 48, 72, 96, 120, 144, 168, 192, 215])
    private var frames: [[String: Any]] = []
    private var pixels: [[String: Any]] = []
    private var manifest: [String: Any] = ["schemaVersion": 1, "status": "incomplete",
        "sourceRevision": NeodragonModel.sourceRevision, "weightsRevision": NeodragonModel.weightsRevision,
        "format": "little-endian-float32-contiguous", "scope": "real generated intermediates; not a quality score"]

    init(directory: URL, historyPolicy: NeodragonHistoryPolicy = .fullHistory) throws {
        guard !FileManager.default.fileExists(atPath: directory.path) else { throw GenerationError.invalidTensor }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        self.historyPolicy = historyPolicy
        manifest["historyPolicy"] = historyPolicy.rawValue
    }

    func latents(_ tensor: MLShapedArray<Float32>) throws {
        guard tensor.shape == [1, 16, 28, 40, 64] else { throw GenerationError.invalidTensor }
        manifest["latentShape"] = tensor.shape
        manifest["normalizedLatentsSHA256"] = try floats(tensor, file: "normalized-latents.bin")
        try saveManifest()
    }

    func motion(unit: Int, stage: Int, grids: [(grid: NeodragonGrid, scale: Int)],
                encoding: NeodragonTextEncoding, timestep: Float32, flow: MLShapedArray<Float32>) throws {
        // Original upstream parity is meaningful for the full-history input.
        // Candidate decoding/compression can still be checked independently.
        guard historyPolicy == .fullHistory else { return }
        guard unit == 27, stage == 2, grids.count == 28 else { throw GenerationError.invalidTensor }
        var records: [[String: Any]] = []
        for (index, item) in grids.enumerated() {
            let file = String(format: "motion-grid-%02d.f32", index)
            let tensor = MLShapedArray<Float32>(scalars: item.grid.values, shape: [1, 16, 1, item.grid.height, item.grid.width])
            records.append(["file": file, "shape": tensor.shape, "scale": item.scale, "sha256": try floats(tensor, file: file)])
        }
        let record: [String: Any] = ["unit": unit, "stage": stage, "tokenCount": encoding.tokenCount,
            "timestep": timestep, "grids": records,
            "contextFile": "motion-context.f32", "contextShape": encoding.context.shape,
            "contextSHA256": try floats(encoding.context, file: "motion-context.f32"),
            "pooledFile": "motion-pooled.f32", "pooledShape": encoding.pooled.shape,
            "pooledSHA256": try floats(encoding.pooled, file: "motion-pooled.f32"),
            "flowFile": "motion-flow.f32", "flowShape": flow.shape,
            "flowSHA256": try floats(flow, file: "motion-flow.f32")]
        manifest["motionStageSHA256"] = try json(record, file: "motion-stage.json")
        try saveManifest()
    }

    func decoded(_ tensor: MLShapedArray<Float32>, index: Int) throws {
        guard selected.contains(index) else { return }
        guard tensor.shape == [1, 3, 1, 320, 512], !frames.contains(where: { $0["index"] as? Int == index }) else {
            throw GenerationError.invalidTensor
        }
        let file = String(format: "frame-%03d.f32", index)
        frames.append(["index": index, "file": file, "shape": tensor.shape, "sha256": try floats(tensor, file: file)])
        try saveManifest()
    }

    /// Called with the exact encoder pixel buffer locked, after quantization.
    func encoderPixels(_ buffer: CVPixelBuffer, index: Int) throws {
        guard selected.contains(index) else { return }
        guard CVPixelBufferGetWidth(buffer) == 512, CVPixelBufferGetHeight(buffer) == 320,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self),
              !pixels.contains(where: { $0["index"] as? Int == index }) else { throw GenerationError.invalidTensor }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var rgb = [UInt8](repeating: 0, count: 512 * 320 * 3)
        for y in 0..<320 {
            for x in 0..<512 {
                for c in 0..<3 { rgb[(y * 512 + x) * 3 + c] = base[y * stride + x * 4 + 2 - c] }
            }
        }
        let file = String(format: "frame-%06d.rgb8", index), data = Data(rgb)
        try data.write(to: directory.appendingPathComponent(file), options: .atomic)
        pixels.append(["index": index, "path": file, "sha256": hash(data)])
        _ = try json(["schemaVersion": 1, "kind": "pre-encode-rgb8", "width": 512, "height": 320,
                      "frames": pixels], file: "pre-encode.json")
    }

    func finish() throws {
        guard Set(frames.compactMap { $0["index"] as? Int }) == selected,
              Set(pixels.compactMap { $0["index"] as? Int }) == selected,
              manifest["normalizedLatentsSHA256"] != nil,
              historyPolicy != .fullHistory || manifest["motionStageSHA256"] != nil else {
            throw GenerationError.invalidTensor
        }
        manifest["status"] = "completed"
        try saveManifest()
    }

    private func saveManifest() throws {
        manifest["selectedFrames"] = frames
        _ = try json(manifest, file: "manifest.json")
    }

    private func floats(_ tensor: MLShapedArray<Float32>, file: String) throws -> String {
        let values = tensor.scalars
        guard values.count <= 1_200_000, values.allSatisfy(\.isFinite) else { throw GenerationError.invalidTensor }
        let words = values.map { $0.bitPattern.littleEndian }
        let data = words.withUnsafeBytes { Data($0) }
        try data.write(to: directory.appendingPathComponent(file), options: .atomic)
        return hash(data)
    }

    private func json(_ value: [String: Any], file: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .prettyPrinted])
        try data.write(to: directory.appendingPathComponent(file), options: .atomic)
        return hash(data)
    }

    private func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
