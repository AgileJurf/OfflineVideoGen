import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Local, sequential decoding only: no model execution, seeking, or network access.
// Build: xcrun swiftc -O -parse-as-library tools/neodragon/inspect_quality.swift -o inspect-quality
// Run: inspect-quality input.mp4 new-output-directory [--frames 0,24,48] [--reference-manifest pre-encode.json]
// Reference JSON: {"schemaVersion":1,"kind":"pre-encode-rgb8","width":512,"height":320,
//   "frames":[{"index":0,"path":"frame-000000.rgb8","sha256":"<optional SHA-256>"}]}
// RGB8 files contain width * height * 3 bytes, top row first, interleaved R/G/B.
// Indices are exported frame order, after decoder warmup/cropping. No temporal alignment is inferred.
// Use kind "decoded-rgb8" for decoded-video comparisons; these cannot isolate encoding loss.

private func fail(_ message: String) -> NSError {
    NSError(domain: "ExactFrameInspection", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

private func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func fileSHA256(_ url: URL) throws -> String {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var digest = SHA256()
    while let block = try file.read(upToCount: 1_048_576), !block.isEmpty { digest.update(data: block) }
    return digest.finalize().map { String(format: "%02x", $0) }.joined()
}

private struct Options {
    let input: URL
    let output: URL
    var frames: Set<Int>?
    var reference: URL?

    init(_ arguments: [String]) throws {
        guard arguments.count >= 3 else { throw fail(Self.usage) }
        input = URL(fileURLWithPath: arguments[1]).standardizedFileURL
        output = URL(fileURLWithPath: arguments[2], isDirectory: true).standardizedFileURL
        var position = 3
        while position < arguments.count {
            guard position + 1 < arguments.count else { throw fail(Self.usage) }
            let value = arguments[position + 1]
            switch arguments[position] {
            case "--frames":
                let parts = value.split(separator: ",", omittingEmptySubsequences: false)
                let indices = parts.compactMap { Int($0) }
                guard frames == nil, !indices.isEmpty, indices.count == parts.count,
                      indices.count <= 64, indices.allSatisfy({ $0 >= 0 }),
                      Set(indices).count == indices.count else { throw fail("Supply 1–64 distinct nonnegative frame indices") }
                frames = Set(indices)
            case "--reference-manifest":
                guard reference == nil else { throw fail("Only one reference manifest is supported") }
                reference = URL(fileURLWithPath: value).standardizedFileURL
            default: throw fail(Self.usage)
            }
            position += 2
        }
        guard !FileManager.default.fileExists(atPath: output.path) else { throw fail("Use a new output directory; existing evidence is never overwritten") }
    }

    static let usage = "Usage: inspect-quality input.mp4 new-output-directory [--frames 0,24,48] [--reference-manifest pre-encode.json]"
}

private struct Snapshot: Codable {
    let index: Int
    let path: String
    let sha256: String?
}

private struct Manifest: Codable {
    let schemaVersion: Int
    let kind: String
    let width: Int
    let height: Int
    let frames: [Snapshot]
}

private struct Reference {
    let url: URL
    let hash: String
    let manifest: Manifest
    let frames: [Int: Snapshot]

    init(url: URL) throws {
        self.url = url
        let data = try Data(contentsOf: url)
        hash = sha256(data)
        manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard manifest.schemaVersion == 1,
              ["pre-encode-rgb8", "decoded-rgb8"].contains(manifest.kind),
              manifest.width > 0, manifest.height > 0,
              !manifest.frames.isEmpty, manifest.frames.count <= 64,
              manifest.frames.allSatisfy({ $0.index >= 0 && !$0.path.isEmpty }),
              Set(manifest.frames.map(\.index)).count == manifest.frames.count else {
            throw fail("Unsupported or invalid RGB8 reference manifest")
        }
        frames = Dictionary(uniqueKeysWithValues: manifest.frames.map { ($0.index, $0) })
    }

    func pixels(_ snapshot: Snapshot, width: Int, height: Int) throws -> (Data, String) {
        guard width == manifest.width, height == manifest.height else { throw fail("Reference dimensions differ; no resizing is allowed") }
        let file = URL(fileURLWithPath: snapshot.path, relativeTo: url.deletingLastPathComponent()).standardizedFileURL
        let expectedCount = width * height * 3
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard (attributes[.size] as? NSNumber)?.intValue == expectedCount else { throw fail("Reference frame \(snapshot.index) has the wrong RGB8 byte count") }
        let data = try Data(contentsOf: file)
        guard data.count == expectedCount else { throw fail("Reference frame \(snapshot.index) changed while reading") }
        let hash = sha256(data)
        if let expected = snapshot.sha256 {
            guard expected.count == 64, expected.lowercased() == hash else { throw fail("SHA-256 mismatch for reference frame \(snapshot.index)") }
        }
        return (data, hash)
    }
}

private struct Timestamp: Codable, Equatable {
    let value: Int64
    let timescale: Int32
    let seconds: Double
    init(_ time: CMTime) throws {
        guard time.isNumeric, time.seconds.isFinite else { throw fail("Non-numeric sample time") }
        value = time.value
        timescale = time.timescale
        seconds = time.seconds
    }
}

private struct PixelMeasures: Codable {
    let meanRGB0To255: [Double]
    let standardDeviationRGB0To255: [Double]
    let rmsContrastRGB0To255: Double
    let horizontalEdgeMeanAbsoluteRGB0To255: Double
    let verticalEdgeMeanAbsoluteRGB0To255: Double

    init(_ pixels: [UInt8], width: Int, height: Int) {
        var sums = [Double](repeating: 0, count: 3), squares = sums
        var horizontal = 0.0, vertical = 0.0
        let rowBytes = width * 3
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * rowBytes + x * 3
                for channel in 0..<3 {
                    let value = Double(pixels[offset + channel])
                    sums[channel] += value
                    squares[channel] += value * value
                    if x > 0 { horizontal += abs(value - Double(pixels[offset + channel - 3])) }
                    if y > 0 { vertical += abs(value - Double(pixels[offset + channel - rowBytes])) }
                }
            }
        }
        let count = Double(width * height)
        meanRGB0To255 = sums.map { $0 / count }
        let variances = (0..<3).map { max(0, squares[$0] / count - pow(sums[$0] / count, 2)) }
        standardDeviationRGB0To255 = variances.map(sqrt)
        rmsContrastRGB0To255 = sqrt(variances.reduce(0, +) / 3)
        horizontalEdgeMeanAbsoluteRGB0To255 = width > 1 ? horizontal / Double((width - 1) * height * 3) : 0
        verticalEdgeMeanAbsoluteRGB0To255 = height > 1 ? vertical / Double(width * (height - 1) * 3) : 0
    }
}

private struct PixelDifference: Codable {
    let meanAbsoluteRGB0To255: Double
    let rootMeanSquareRGB0To255: Double
    let maximumAbsoluteRGB0To255: Int
    let exactMatch: Bool
    // Omitted for an exact match: mathematical PSNR is positive infinity.
    let psnrDB: Double?

    init(_ lhs: [UInt8], _ rhs: [UInt8]) {
        precondition(lhs.count == rhs.count && !lhs.isEmpty)
        var absolute = 0.0, squared = 0.0, maximum = 0
        for index in lhs.indices {
            let difference = abs(Int(lhs[index]) - Int(rhs[index]))
            absolute += Double(difference)
            squared += Double(difference * difference)
            maximum = max(maximum, difference)
        }
        meanAbsoluteRGB0To255 = absolute / Double(lhs.count)
        rootMeanSquareRGB0To255 = sqrt(squared / Double(lhs.count))
        maximumAbsoluteRGB0To255 = maximum
        exactMatch = maximum == 0
        psnrDB = maximum == 0 ? nil : 10 * log10(255 * 255 / (squared / Double(lhs.count)))
    }
}

private struct Comparison: Codable {
    let referencePath: String
    let referenceSHA256: String
    let referenceMeasures: PixelMeasures
    let decodedMinusReference: PixelDifference
}

private struct Frame: Codable {
    let index: Int
    let presentationTime: Timestamp
    let duration: Timestamp?
    let decodedRGB8SHA256: String
    let decodedMeasures: PixelMeasures
    let adjacentFrameDifference: PixelDifference?
    let referenceComparison: Comparison?
}

private struct Report: Encodable {
    let schemaVersion = 1
    let scope = "Exact sequential decoded-output inspection. RGB edge/contrast/difference measures are not perceptual quality, realism, motion consistency, or prompt-adherence scores. Pre-encode comparisons include encoder and decoder color conversion; decoded-only comparisons cannot isolate encoding loss or establish an inference defect."
    let pixels = "Unscaled 8-bit RGB code values; top row first. AVAssetReader converts video to BGRA, alpha is discarded. No transfer-function linearization, resizing, sharpening, seeking, or display transform is applied. PNG previews are tagged sRGB; RGB8 files are authoritative measurement bytes."
    let inputPath: String
    let inputSHA256: String
    let inputBytes: Int64
    let codec: String
    let width: Int
    let height: Int
    let nominalFramesPerSecond: Float
    let durationSeconds: Double
    let estimatedDataRateBitsPerSecond: Float
    let preferredTransform: [Double]
    let decodedFrames: Int
    let uniqueDecodedFrames: Int
    let snapshotIndices: [Int]
    let referenceManifestPath: String?
    let referenceManifestSHA256: String?
    let referenceKind: String?
    let referenceComparedFrames: Int
    let frames: [Frame]
}

@main private struct InspectQuality {
    static func main() async {
        do { try await run(Options(CommandLine.arguments)) }
        catch {
            FileHandle.standardError.write(Data("Inspection failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func run(_ options: Options) async throws {
        let inputHash = try fileSHA256(options.input)
        let reference = try options.reference.map(Reference.init)
        let asset = AVURLAsset(url: options.input)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw fail("No video track") }
        let fps = try await track.load(.nominalFrameRate)
        let duration = try await asset.load(.duration).seconds
        let dataRate = try await track.load(.estimatedDataRate)
        let transform = try await track.load(.preferredTransform)
        let descriptions = try await track.load(.formatDescriptions)
        guard fps.isFinite, duration.isFinite, duration > 0, dataRate.isFinite else { throw fail("Invalid video metadata") }
        let subtype = descriptions.first.map(CMFormatDescriptionGetMediaSubType) ?? 0
        let codec = String(bytes: [24, 16, 8, 0].map { UInt8((subtype >> $0) & 255) }, encoding: .ascii) ?? "unknown"
        var frames: [Frame] = [], previous: [UInt8]?, previousTime: CMTime?
        var width = 0, height = 0
        try decode(asset, track: track) { index, sample, buffer in
            let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
            if index == 0 { width = w; height = h }
            guard w == width, h == height else { throw fail("Decoded frame dimensions changed") }
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            if let previousTime, CMTimeCompare(time, previousTime) <= 0 { throw fail("Presentation times are not strictly increasing at frame \(index)") }
            let pixels = try rgb8(buffer)
            var comparison: Comparison?
            if let reference, let snapshot = reference.frames[index] {
                let (data, hash) = try reference.pixels(snapshot, width: width, height: height)
                let raw = [UInt8](data)
                comparison = Comparison(referencePath: snapshot.path, referenceSHA256: hash,
                    referenceMeasures: PixelMeasures(raw, width: width, height: height), decodedMinusReference: PixelDifference(pixels, raw))
            }
            frames.append(Frame(index: index, presentationTime: try Timestamp(time),
                duration: try? Timestamp(CMSampleBufferGetDuration(sample)), decodedRGB8SHA256: sha256(Data(pixels)),
                decodedMeasures: PixelMeasures(pixels, width: width, height: height),
                adjacentFrameDifference: previous.map { PixelDifference(pixels, $0) }, referenceComparison: comparison))
            previous = pixels
            previousTime = time
        }
        guard !frames.isEmpty else { throw fail("No decoded video frames") }
        let compared = frames.filter { $0.referenceComparison != nil }.count
        if let reference, compared != reference.frames.count { throw fail("Reference contains frame indices absent from the decoded video") }
        let selected = options.frames ?? Set((0..<min(10, frames.count)).map { $0 * (frames.count - 1) / max(1, min(10, frames.count) - 1) })
        guard selected.allSatisfy({ $0 < frames.count }) else { throw fail("A requested snapshot index exceeds the decoded frame count \(frames.count)") }
        try FileManager.default.createDirectory(at: options.output, withIntermediateDirectories: false)
        var snapshots: [Snapshot] = [], secondPassCount = 0
        try decode(asset, track: track) { index, sample, buffer in
            secondPassCount += 1
            guard index < frames.count, try Timestamp(CMSampleBufferGetPresentationTimeStamp(sample)) == frames[index].presentationTime else { throw fail("Video changed between sequential passes") }
            guard selected.contains(index) else { return }
            let bytes = Data(try rgb8(buffer))
            guard sha256(bytes) == frames[index].decodedRGB8SHA256 else { throw fail("Decoded snapshot differs between sequential passes") }
            let stem = String(format: "frame-%06d", index)
            try bytes.write(to: options.output.appendingPathComponent(stem + ".rgb8"), options: .atomic)
            try writePNG(bytes, width: width, height: height, to: options.output.appendingPathComponent(stem + ".png"))
            snapshots.append(Snapshot(index: index, path: stem + ".rgb8", sha256: frames[index].decodedRGB8SHA256))
        }
        guard secondPassCount == frames.count, try fileSHA256(options.input) == inputHash else { throw fail("Input changed during inspection") }
        let report = Report(inputPath: options.input.path, inputSHA256: inputHash,
            inputBytes: (try FileManager.default.attributesOfItem(atPath: options.input.path)[.size] as? NSNumber)?.int64Value ?? 0,
            codec: codec, width: width, height: height, nominalFramesPerSecond: fps, durationSeconds: duration,
            estimatedDataRateBitsPerSecond: dataRate,
            preferredTransform: [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty].map(Double.init),
            decodedFrames: frames.count, uniqueDecodedFrames: Set(frames.map(\.decodedRGB8SHA256)).count,
            snapshotIndices: selected.sorted(), referenceManifestPath: reference?.url.path,
            referenceManifestSHA256: reference?.hash, referenceKind: reference?.manifest.kind, referenceComparedFrames: compared, frames: frames)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(Manifest(schemaVersion: 1, kind: "decoded-rgb8", width: width, height: height, frames: snapshots))
            .write(to: options.output.appendingPathComponent("decoded-snapshots.json"), options: .atomic)
        // A report is written only after both full sequential passes and every requested comparison succeed.
        try encoder.encode(report).write(to: options.output.appendingPathComponent("inspection.json"), options: .atomic)
        print("Inspected \(frames.count) exact decoded frames at \(width)×\(height); saved \(snapshots.count) snapshots; compared \(compared) references. Pixel measures are not perceptual quality scores.")
    }

    private static func decode(_ asset: AVAsset, track: AVAssetTrack,
                               visit: (Int, CMSampleBuffer, CVPixelBuffer) throws -> Void) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw fail("Cannot attach decoded video reader") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? fail("Cannot start decoded video reader") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var index = 0
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) == 1, let buffer = CMSampleBufferGetImageBuffer(sample) else { throw fail("Expected one image per decoded sample") }
            try autoreleasepool { try visit(index, sample, buffer) }
            index += 1
        }
        guard reader.status == .completed else { throw reader.error ?? fail("Incomplete sequential decode") }
    }

    private static func rgb8(_ buffer: CVPixelBuffer) throws -> [UInt8] {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw fail("Cannot read BGRA pixels") }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0, rowBytes >= width * 4,
              let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { throw fail("Invalid decoded pixel storage") }
        var result = [UInt8](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let source = y * rowBytes + x * 4, destination = (y * width + x) * 3
                result[destination] = base[source + 2]
                result[destination + 1] = base[source + 1]
                result[destination + 2] = base[source]
            }
        }
        return result
    }

    private static func writePNG(_ bytes: Data, width: Int, height: Int, to url: URL) throws {
        guard let provider = CGDataProvider(data: bytes as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
                bytesPerRow: width * 3, space: space, bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw fail("Cannot create PNG snapshot") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw fail("Cannot finish PNG snapshot") }
    }
}
