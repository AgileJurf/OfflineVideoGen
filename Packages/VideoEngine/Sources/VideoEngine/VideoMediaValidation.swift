import AVFoundation
import Foundation

/// Acceptance at the save boundary. This checks media integrity and requested
/// geometry/timing; it is not a perceptual quality or AI-authenticity score.
public enum VideoMediaValidation {
    public static func validate(_ url: URL, width: Int, height: Int, fps: Int, seconds: Int,
                                hasAudio: Bool = false) async throws {
        guard width > 0, height > 0, fps > 0, (2...9).contains(seconds) else {
            throw GenerationError.encodingFailed("Invalid output metadata")
        }
        do {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard tracks.count == 1, let track = tracks.first else { throw invalid("Missing or unexpected video track") }
            let size = try await track.load(.naturalSize)
            let rate = try await track.load(.nominalFrameRate)
            let duration = try await asset.load(.duration).seconds
            guard size == CGSize(width: width, height: height), rate.isFinite,
                  abs(Double(rate) - Double(fps)) < 0.01, duration.isFinite,
                  abs(duration - Double(seconds)) < 1.0 / Double(fps) else {
                throw invalid("The saved dimensions, frame rate or duration do not match the requested video")
            }
            let audio = try await asset.loadTracks(withMediaType: .audio)
            guard audio.count == (hasAudio ? 1 : 0) else { throw invalid("Unexpected soundtrack") }
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw invalid("Cannot inspect the saved video") }
            reader.add(output)
            guard reader.startReading() else { throw invalid("Cannot decode the saved video") }
            defer { if reader.status == .reading { reader.cancelReading() } }
            var frames = 0
            while true {
                try Task.checkCancellation()
                // Release each decompressed image before reading another one.
                let timestamp: CMTime? = try autoreleasepool {
                    guard let sample = output.copyNextSampleBuffer() else { return nil }
                    guard let image = CMSampleBufferGetImageBuffer(sample),
                          CVPixelBufferGetWidth(image) == width, CVPixelBufferGetHeight(image) == height else {
                        throw invalid("A frame could not be decoded")
                    }
                    return CMSampleBufferGetPresentationTimeStamp(sample)
                }
                guard let timestamp else { break }
                guard frames < seconds * fps, timestamp.seconds.isFinite,
                      abs(timestamp.seconds - Double(frames) / Double(fps)) < 0.001 else {
                    throw invalid("The saved frame sequence is incomplete or has invalid timing")
                }
                frames += 1
            }
            guard reader.status == .completed, frames == seconds * fps else {
                throw invalid("The saved video is truncated or contains the wrong number of frames")
            }
            if let soundtrack = audio.first { try await validateSoundtrack(asset, track: soundtrack, seconds: seconds) }
        } catch is CancellationError { throw CancellationError() }
        catch let error as GenerationError { throw error }
        catch { throw invalid("Media verification failed: " + error.localizedDescription) }
    }

    private static func validateSoundtrack(_ asset: AVAsset, track: AVAssetTrack, seconds: Int) async throws {
        let range = try await track.load(.timeRange)
        let descriptions = try await track.load(.formatDescriptions)
        guard let format = descriptions.first, let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format),
              stream.pointee.mSampleRate == 44_100, stream.pointee.mChannelsPerFrame == 2 else {
            throw invalid("The soundtrack does not have the expected stereo sample format")
        }
        // Judge coverage from decoded samples, not the AAC track header. Our
        // verified passthrough export reports 1.952109 seconds for a complete
        // 88,200-frame soundtrack: encoder priming is represented by edit lists.
        // Header-only checks would reject this valid two-second recording.
        let tolerance = 1_024.0 / 44_100.0
        guard range.start.seconds.isFinite, range.duration.seconds.isFinite,
              abs(range.start.seconds) <= tolerance,
              range.duration.seconds > 0 else {
            throw invalid("The soundtrack has an invalid time range")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw invalid("Cannot inspect the soundtrack") }
        reader.add(output)
        guard reader.startReading() else { throw invalid("Cannot decode the soundtrack") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        let expectedFrames = seconds * 44_100
        var frames = 0
        while true {
            try Task.checkCancellation()
            let count: Int? = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return nil }
                let count = CMSampleBufferGetNumSamples(sample)
                if count == 0 { return 0 }
                guard count > 0, count <= expectedFrames + 1_024 - frames,
                      let block = CMSampleBufferGetDataBuffer(sample) else { throw invalid("The soundtrack contains invalid samples") }
                let timestamp = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard timestamp.isFinite, abs(timestamp - Double(frames) / 44_100.0) <= tolerance else {
                    throw invalid("The soundtrack has a gap or invalid timing")
                }
                let bytes = CMBlockBufferGetDataLength(block)
                guard bytes == count * 2 * MemoryLayout<Float32>.size else { throw invalid("The decoded soundtrack is incomplete") }
                var values = [Float32](repeating: 0, count: count * 2)
                let status = values.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!)
                }
                guard status == kCMBlockBufferNoErr, values.allSatisfy(\.isFinite) else {
                    throw invalid("The soundtrack could not be decoded safely")
                }
                return count
            }
            guard let count else { break }
            frames += count
        }
        guard reader.status == .completed, abs(frames - expectedFrames) <= 1_024 else {
            throw invalid("The soundtrack is truncated")
        }
    }

    private static func invalid(_ message: String) -> GenerationError { .encodingFailed(message) }
}
