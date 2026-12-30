import AVFoundation
import Foundation

/// A short-lived MP4 for one model request. The attachment store and conversation retain the original.
enum ChatVideoInput {
    struct Request: Decodable {
        let videoRequest: UUID
        let baseURL: String
        let model: String
        let path: String
        let maxBytes: Int
    }

    static func output(_ id: UUID) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "pallas-video-\(id.uuidString).mp4")
    }

    static func discard(_ id: UUID) {
        try? FileManager.default.removeItem(at: output(id))
    }

    /// Only export an actual movie in this profile's attachment store. Media references embedded
    /// in a container must not be able to pull other files or network resources into the export.
    static func export(_ request: Request, attachments: URL) async throws -> URL? {
        try Task.checkCancellation()
        let source = URL(filePath: request.path).resolvingSymlinksInPath()
        let root = attachments.resolvingSymlinksInPath().path
        guard source.path.hasPrefix(root + "/"), request.maxBytes > 0,
              ["mov", "mp4", "m4v"].contains(source.pathExtension.lowercased()) else { return nil }
        let info = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, size > 0 else { return nil }
        let asset = AVURLAsset(url: source, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { return nil }

        // Remux small H.264 clips without re-encoding. iPhone HEVC and larger movies get a
        // lower-bitrate copy with audio. A tighter budget favors resolution that fits the duration.
        var presets: [String] = []
        if size <= request.maxBytes, try await track.load(.formatDescriptions).first?.mediaSubType == .h264 {
            presets.append(AVAssetExportPresetPassthrough)
        }
        let bitsPerSecond = Double(request.maxBytes) * 8 / duration
        if bitsPerSecond >= 2_000_000 { presets.append(AVAssetExportPreset1280x720) }
        presets.append(AVAssetExportPreset640x480)
        presets.append(AVAssetExportPresetLowQuality)

        let target = output(request.videoRequest)
        for preset in presets {
            try Task.checkCancellation()
            guard let session = AVAssetExportSession(asset: asset, presetName: preset),
                  session.supportedFileTypes.contains(.mp4) else { continue }
            session.metadata = []
            session.metadataItemFilter = .forSharing()
            // AVFoundation can overshoot its target, especially on short, high-motion clips.
            if preset != AVAssetExportPresetPassthrough {
                session.fileLengthLimit = Int64(Double(request.maxBytes) * (preset == AVAssetExportPresetLowQuality ? 0.75 : 0.90))
            }
            do {
                try await session.export(to: target, as: .mp4)
                try Task.checkCancellation()
                // A file length limit is a hint. Never silently send only the start of a clip.
                let length = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                let copy = AVURLAsset(url: target)
                if length > 0, length <= request.maxBytes,
                   try await copy.load(.duration).seconds >= duration - 0.1,
                   try await !copy.loadTracks(withMediaType: .video).isEmpty,
                   try await !copy.loadTracks(withMediaType: .audio).isEmpty == hasAudio {
                    return target
                }
            } catch { /* Some sources cannot be remuxed or need a smaller preset. */ }
            discard(request.videoRequest)
            try Task.checkCancellation()
        }
        return nil
    }
}
