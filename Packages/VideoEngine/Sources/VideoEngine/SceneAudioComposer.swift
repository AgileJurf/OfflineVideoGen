import AVFoundation
import Foundation

/// Adds a local soundtrack to a new MP4. The original file and compressed video
/// samples are preserved; only audio is encoded to AAC. No networking is used.
public enum SceneAudioComposer {
    public static func compose(video: URL, audio: URL, output: URL, control: GenerationControl) async throws {
        let fm = FileManager.default
        guard [video, audio, output].allSatisfy(\.isFileURL),
              video.standardizedFileURL != output.standardizedFileURL,
              audio.standardizedFileURL != output.standardizedFileURL,
              !fm.fileExists(atPath: output.path) else { throw SceneAudioError.compositionFailed }
        try await control.checkpoint()
        let videoAsset = AVURLAsset(url: video), audioAsset = AVURLAsset(url: audio)
        let videoTracks = try await videoAsset.loadTracks(withMediaType: .video)
        let sourceAudioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
        guard videoTracks.count == 1, sourceAudioTracks.count == 1,
              try await videoAsset.loadTracks(withMediaType: .audio).isEmpty else {
            throw SceneAudioError.invalidOutput
        }
        let duration = try await videoAsset.load(.duration)
        let audioRange = try await sourceAudioTracks[0].load(.timeRange)
        guard duration.isNumeric, (1.9...9.1).contains(duration.seconds),
              audioRange.start == .zero, audioRange.duration.isNumeric,
              audioRange.duration.seconds + 1.0 / 44_100 >= duration.seconds else {
            throw SceneAudioError.invalidOutput
        }
        let encodedAudio = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".m4a")
        var complete = false
        defer {
            try? fm.removeItem(at: encodedAudio)
            if !complete { try? fm.removeItem(at: output) }
        }
        guard let audioExport = AVAssetExportSession(asset: audioAsset, presetName: AVAssetExportPresetAppleM4A) else {
            throw SceneAudioError.compositionFailed
        }
        audioExport.timeRange = CMTimeRange(start: .zero, duration: duration)
        try await export(audioExport, to: encodedAudio, type: .m4a)
        try await control.checkpoint()
        let encodedAsset = AVURLAsset(url: encodedAudio)
        guard let audioTrack = try await encodedAsset.loadTracks(withMediaType: .audio).first else {
            throw SceneAudioError.invalidOutput
        }
        let composition = AVMutableComposition()
        guard let picture = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw SceneAudioError.compositionFailed
        }
        let range = CMTimeRange(start: .zero, duration: duration)
        try picture.insertTimeRange(range, of: videoTracks[0], at: .zero)
        picture.preferredTransform = try await videoTracks[0].load(.preferredTransform)
        try sound.insertTimeRange(range, of: audioTrack, at: .zero)
        guard let movieExport = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw SceneAudioError.compositionFailed
        }
        movieExport.timeRange = range
        try await export(movieExport, to: output, type: .mp4)
        try Task.checkCancellation()
        let result = AVURLAsset(url: output)
        let resultDuration = try await result.load(.duration)
        guard try await result.loadTracks(withMediaType: .video).count == 1,
              try await result.loadTracks(withMediaType: .audio).count == 1,
              resultDuration.isNumeric, abs(resultDuration.seconds - duration.seconds) <= 1.0 / 24 else {
            throw SceneAudioError.compositionFailed
        }
        complete = true
    }

    // AVFoundation supports cancellation from another thread; isolate that explicit
    // contract rather than asserting that every AVAssetExportSession is Sendable.
    private final class ExportCancellation: @unchecked Sendable {
        let session: AVAssetExportSession
        init(_ session: AVAssetExportSession) { self.session = session }
        func cancel() { session.cancelExport() }
    }
    private static func export(_ session: AVAssetExportSession, to url: URL, type: AVFileType) async throws {
        let cancellation = ExportCancellation(session)
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await session.export(to: url, as: type)
            try Task.checkCancellation()
        } onCancel: { cancellation.cancel() }
    }
}
