import AVFoundation
import Accelerate
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Bounded, local decoding for media_analyze on iOS and the Mac. All times are in source seconds.
/// A second request for a video_read segment decodes only the requested frames.
enum MediaExcerpt {
    struct Request: Decodable {
        let path: String
        let start: Double
        let seconds: Double
        let frames: Int
        let audio: Bool
        let native: Bool
        var fps: Double?
        var size: Size?
        var crop: Crop?
    }
    struct Size: Decodable { let width, height: Int }
    struct Crop: Decodable { let x, y, width, height: Int }
    struct Frame: Encodable { let at: Double; let jpeg: Data }
    struct Band: Encodable {
        let at: Double
        let rms, sub, bass, mid, high: Int
    }
    struct Measurements: Encodable {
        let bands: [Band]
        let onsets: [Double]
        let bpm: Double?
        let peak: Int
    }
    struct Excerpt: Encodable {
        let duration, start, seconds: Double
        var width = 0, height = 0
        var fps = 0.0
        var frames: [Frame] = []
        var hasAudio = false
        var sound: Measurements?
        var pcm: Data?
    }
    enum Failure: Error { case unreadable }
    static let rate = 16_000

    static func temporaryFile(_ id: UUID) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "pallas-excerpt-\(id.uuidString).json")
    }

    static func export(_ request: Request, id: UUID, attachments: URL) async throws -> URL {
        let path = URL(fileURLWithPath: request.path).resolvingSymlinksInPath().path
        let workspace = URL.documentsDirectory.appending(path: "workspace")
        guard [attachments, workspace].contains(where: { path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }) else {
            throw Failure.unreadable
        }
        let data = try await decode(request)
        let url = temporaryFile(id)
        try Task.checkCancellation()
        try JSONEncoder().encode(data).write(to: url, options: [.atomic, .completeFileProtection])
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: url)
            throw CancellationError()
        }
        return url
    }

    static func decode(_ request: Request) async throws -> Excerpt {
        let url = URL(fileURLWithPath: request.path)
        guard request.start.isFinite, request.start >= 0, request.seconds > 0, request.seconds <= 60,
              (0...48).contains(request.frames), (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true
        else { throw Failure.unreadable }
        let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > request.start else { throw Failure.unreadable }
        let length = min(request.seconds, duration - request.start)
        var result = Excerpt(duration: duration, start: request.start, seconds: length)
        if let track = try await asset.loadTracks(withMediaType: .audio).first {
            result.hasAudio = true
            if request.audio, let samples = try? await readAudio(asset, track, request.start, length) {
                result.sound = try measure(samples, start: request.start)
                if request.native { result.pcm = samples.withUnsafeBytes { Data($0) } }
            }
        }
        try Task.checkCancellation()
        if let video = try await asset.loadTracks(withMediaType: .video).first {
            let (size, transform, fps) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate)
            let oriented = size.applying(transform)
            result.width = Int(abs(oriented.width))
            result.height = Int(abs(oriented.height))
            result.fps = fps.isFinite ? Double(fps) : 0
            if request.frames > 0 {
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                if request.crop == nil {
                    generator.maximumSize = request.size.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 640, height: 640)
                }
                let step = request.fps.map { 1 / $0 } ?? length / Double(request.frames)
                guard step > 0, step.isFinite else { throw Failure.unreadable }
                let tolerance = CMTime(seconds: min(0.1, step * 0.49), preferredTimescale: 60000)
                generator.requestedTimeToleranceAfter = tolerance
                generator.requestedTimeToleranceBefore = tolerance
                var total = 0
                for i in 0..<request.frames {
                    try Task.checkCancellation()
                    let time = request.start + (Double(i) + (request.fps == nil ? 0.5 : 0)) * step
                    guard time < request.start + length else { break }
                    // AVAssetImageGenerator returns the frame covering a time, often with a
                    // presentation timestamp just before it. At the excerpt boundary, ask
                    // for the first complete frame instead of leaking the preceding one.
                    let stamp = CMTime(seconds: time, preferredTimescale: 60000)
                    generator.requestedTimeToleranceBefore = i == 0 ? .zero : tolerance
                    guard var frame = try? await generator.image(at: stamp) else { continue }
                    if frame.actualTime.seconds < request.start, result.fps > 0 {
                        let next = frame.actualTime.seconds + 1 / result.fps
                        guard next < request.start + length,
                              let first = try? await generator.image(at: CMTime(seconds: next, preferredTimescale: 60000)) else { continue }
                        frame = first
                    }
                    guard frame.actualTime.seconds >= request.start - 0.0001, frame.actualTime.seconds < request.start + length,
                          let data = encode(frame.image, request) else { continue }
                    total += data.count
                    guard total <= 8 * 1024 * 1024 else { throw Failure.unreadable }
                    result.frames.append(Frame(at: frame.actualTime.seconds, jpeg: data))
                }
            }
        }
        try Task.checkCancellation()
        guard result.sound != nil || !result.frames.isEmpty || (result.width > 0 && request.frames == 0) else { throw Failure.unreadable }
        return result
    }

    private static func encode(_ input: CGImage, _ request: Request) -> Data? {
        var image = input
        if let crop = request.crop {
            guard crop.x >= 0, crop.y >= 0, crop.width > 0, crop.height > 0,
                  crop.x <= input.width - crop.width, crop.y <= input.height - crop.height,
                  let part = input.cropping(to: CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height)) else { return nil }
            image = part
        }
        if let size = request.size {
            guard (1...1920).contains(size.width), (1...1920).contains(size.height),
                  let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
            guard let scaled = context.makeImage() else { return nil }
            image = scaled
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private static func readAudio(_ asset: AVAsset, _ track: AVAssetTrack, _ start: Double, _ seconds: Double) async throws -> [Int16] {
        // Resampling AAC in AVAssetReader can reset the filter at different packet
        // boundaries on each run, introducing spurious attacks. Convert one continuous buffer.
        guard let description = try await track.load(.formatDescriptions).first,
              let sourceRate = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee.mSampleRate,
              (1000...192000).contains(sourceRate),
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sourceRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, (seconds * sourceRate).rounded()))),
              let samples = buffer.int16ChannelData?[0] else { throw Failure.unreadable }
        buffer.frameLength = buffer.frameCapacity
        let length = Int(buffer.frameLength)
        samples.initialize(repeating: 0, count: length)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sourceRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ])
        guard reader.canAdd(output) else { throw Failure.unreadable }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 60000),
                                       duration: CMTime(seconds: seconds, preferredTimescale: 60000))
        guard reader.startReading() else { throw Failure.unreadable }
        defer { reader.cancelReading() }
        var copied = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let delta = CMSampleBufferGetPresentationTimeStamp(sample).seconds - start
            guard delta.isFinite, abs(delta) < 120 else { continue }
            let offset = Int((delta * sourceRate).rounded())
            let skip = max(0, -offset), target = max(0, offset)
            let count = min(CMBlockBufferGetDataLength(block) / 2 - skip, length - target)
            guard count > 0 else { continue }
            let status = CMBlockBufferCopyDataBytes(block, atOffset: skip * 2, dataLength: count * 2, destination: samples.advanced(by: target))
            guard status == noErr else { throw Failure.unreadable }
            copied += count
        }
        guard reader.status == .completed, copied > 0 else { throw Failure.unreadable }
        if sourceRate == Double(rate) { return Array(UnsafeBufferPointer(start: samples, count: length)) }
        try Task.checkCancellation()
        let frames = Int((seconds * Double(rate)).rounded())
        guard frames > 0, let mono = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(rate), channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: mono),
              let result = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(frames)) else { throw Failure.unreadable }
        var supplied = false
        let status = converter.convert(to: result, error: nil) { _, state in
            if supplied { state.pointee = .endOfStream; return nil }
            supplied = true
            state.pointee = .haveData
            return buffer
        }
        guard status != .error, result.frameLength > 0, let pcm = result.int16ChannelData?[0] else { throw Failure.unreadable }
        return Array(UnsafeBufferPointer(start: pcm, count: Int(result.frameLength)))
    }

    // A Hann-windowed FFT every 10 ms. Integrate power, not dB, within each band.
    // Positive spectral flux gives onset candidates; repeated intervals suggest a tempo.
    private static func measure(_ input: [Int16], start: Double) throws -> Measurements {
        let n = 1024, hop = rate / 100, half = n / 2
        guard let fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self) else { throw Failure.unreadable }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        let samples = input.map { Float($0) / 32768 }
        let scale = 1 / (2 * Float(n) * vDSP.sumOfSquares(window))
        var bands: [Band] = [], flux: [Float] = [], last = [Float](repeating: 0, count: half)
        var real = last, imag = last, fr = last, fi = last
        var power = [Float](repeating: 0, count: 4)
        var peak: Float = 0, frames = 0
        func db(_ p: Float) -> Int { Int((10 * log10(max(1e-10, p))).rounded()) }
        let interval = input.count <= 20 * rate ? 25 : 50
        for offset in stride(from: 0, to: input.count, by: hop) {
            try Task.checkCancellation()
            for i in 0..<half {
                let pos = offset + i * 2 - half
                real[i] = pos >= 0 && pos < samples.count ? samples[pos] * window[2*i] : 0
                imag[i] = pos >= 0 && pos + 1 < samples.count ? samples[pos + 1] * window[2*i + 1] : 0
            }
            real.withUnsafeMutableBufferPointer { r in imag.withUnsafeMutableBufferPointer { j in
                fr.withUnsafeMutableBufferPointer { a in fi.withUnsafeMutableBufferPointer { b in
                    let source = DSPSplitComplex(realp: r.baseAddress!, imagp: j.baseAddress!)
                    var destination = DSPSplitComplex(realp: a.baseAddress!, imagp: b.baseAddress!)
                    fft.forward(input: source, output: &destination)
                }}
            }}
            var rise: Float = 0
            for i in 1..<half {
                let p = (fr[i]*fr[i] + fi[i]*fi[i]) * scale
                let hz = i * rate / n
                power[hz < 60 ? 0 : hz < 160 ? 1 : hz < 2000 ? 2 : 3] += p
                let magnitude = sqrt(p)
                rise += max(0, magnitude - last[i])
                last[i] = magnitude
            }
            flux.append(rise)
            frames += 1
            if frames == interval || offset + hop >= input.count {
                let lo = offset - (frames - 1) * hop
                let slice = samples[lo..<min(offset + hop, samples.count)]
                peak = max(peak, vDSP.maximumMagnitude(slice))
                let p = power.map { db($0 / Float(frames)) }
                bands.append(Band(at: start + Double(lo) / Double(rate), rms: db(vDSP.meanSquare(slice)),
                                  sub: p[0], bass: p[1], mid: p[2], high: p[3]))
                power = [0, 0, 0, 0]
                frames = 0
            }
        }
        var hits: [Int] = []
        let floor = max(0.004, (flux.dropFirst(3).dropLast(3).max() ?? 0) * 0.035)
        for i in flux.indices where i > 2 && i + 3 < flux.count && flux[i] >= floor {
            let local = flux[max(0, i-12)...min(flux.count-1, i+12)]
            guard flux[i] >= (local.max() ?? 0), flux[i] > 1.8 * vDSP.mean(local) else { continue }
            if let prev = hits.last, i - prev < 13 { continue }
            hits.append(i)
        }
        var best = 0, bpm: Double?
        if hits.count >= 6 {
            // Accept only a pulse supported by a substantial fraction of the observed attacks.
            var histogram = [Int](repeating: 0, count: 103)
            var adjacent = histogram
            for (index, hit) in hits.enumerated() {
                for j in (index + 1)..<hits.count {
                    let distance = hits[j] - hit
                    if distance > 102 { break }
                    histogram[distance] += 1
                    if j == index + 1 { adjacent[distance] += 1 }
                }
            }
            for lag in 30...100 {
                let range = (lag-2)...(lag+2)
                let support = histogram[range].reduce(0, +)
                // Slight jitter in compressed audio can make every second beat look more
                // regular than the pulse. Give intervals between successive attacks a bonus.
                let score = range.reduce(0) { $0 + histogram[$1] * (3 - abs($1 - lag)) + adjacent[$1] }
                if score > best && support * 2 >= hits.count {
                    best = score
                    let sum = range.reduce(0) { $0 + histogram[$1] * $1 }
                    bpm = (60000 * Double(support) / Double(sum)).rounded() / 10
                }
            }
        }
        return Measurements(bands: bands, onsets: hits.map { start + Double($0) / 100 }, bpm: bpm, peak: db(peak*peak))
    }
}
