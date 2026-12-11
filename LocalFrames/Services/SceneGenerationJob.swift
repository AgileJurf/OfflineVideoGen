import Foundation
import VideoEngine

/// One job, two sequential model stages. The optional verified audio package is
/// required before sound can be requested; test fixtures never ship as providers.
@MainActor
enum SceneGenerationJob {
    enum Outcome {
        case videoOnly(VideoRecord)
        case withSound(original: VideoRecord, combined: VideoRecord)
        case soundIncomplete(original: VideoRecord, message: String, cancelled: Bool)
    }

    static func run(audioRequest: SceneAudioRequest?, provider: (any SceneAudioProviding)?,
                    temporaryDirectory: URL, library: VideoLibrary, control: GenerationControl,
                    benchmark: BenchmarkLog?, originalSaved: (VideoRecord) -> Void,
                    progress: @escaping @Sendable (GenerationProgress) -> Void,
                    generateAndSaveVideo: () async throws -> VideoRecord) async throws -> Outcome {
        // Fail before a potentially long video job if audio cannot run. Never
        // silently truncate an audio prompt or downgrade a request to video-only.
        if let audioRequest {
            try audioRequest.validate()
            guard let provider else { throw SceneAudioError.unavailable }
            try await provider.validate(audioRequest)
        }
        try await control.checkpoint(benchmark: benchmark)
        let original = try await generateAndSaveVideo()
        originalSaved(original)
        guard let audioRequest, let provider else { return .videoOnly(original) }
        let audio = temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let combined = temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer {
            try? FileManager.default.removeItem(at: audio)
            try? FileManager.default.removeItem(at: combined)
        }
        do {
            // The video engine has returned and its model runners have been
            // released before a sound model can be loaded.
            try await control.checkpoint(benchmark: benchmark)
            progress(.init(0, "Generating scene audio · original video saved"))
            benchmark?.record("scene_audio_begin", fields: ["originalVideoID": original.id.uuidString])
            let metrics = try await provider.generate(audioRequest, output: audio, control: control,
                                                     benchmark: benchmark, progress: progress)
            try metrics.validate(for: audioRequest)
            try await control.checkpoint(benchmark: benchmark)
            progress(.init(0, "Combining video and sound · original video saved"))
            benchmark?.record("scene_audio_composition_begin", fields: ["originalVideoID": original.id.uuidString])
            let start = ProcessInfo.processInfo.systemUptime
            try await SceneAudioComposer.compose(video: library.videoURL(original.id), audio: audio,
                                                  output: combined, control: control)
            let provenance = try SceneAudioProvenance(request: audioRequest, metrics: metrics,
                compositionSeconds: ProcessInfo.processInfo.systemUptime - start)
            try Task.checkCancellation()
            let saved = try await library.addSceneAudio(temporaryURL: combined, original: original, audio: provenance)
            benchmark?.record("scene_audio_complete", fields: ["originalVideoID": original.id.uuidString, "videoID": saved.id.uuidString])
            progress(.init(1, "Video with sound saved"))
            return .withSound(original: original, combined: saved)
        } catch {
            let cancelled = error is CancellationError || Task.isCancelled
            var fields = BenchmarkLog.diagnosticErrorFields(error)
            fields["originalVideoID"] = original.id.uuidString
            fields["error"] = String(describing: error)
            benchmark?.record(cancelled ? "scene_audio_cancelled" : "scene_audio_failed", fields: fields)
            return .soundIncomplete(original: original, message: error.localizedDescription, cancelled: cancelled)
        }
    }
}
