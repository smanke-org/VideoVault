import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Picks a good picture and makes a short silent clip, all on this Mac and in memory.
enum Artwork {
    struct Result: Sendable { var poster: Data, clip: Data?, posterTime: Double, clipStart: Double }
    static let clipLength = 10.0
    /// Goes up when videos that had no usable picture before should be tried again.
    static let way = 1
    enum Choice: Sendable { case best, at(Double), random(not: Double?) }
    private static let context = CIContext(options: [.cacheIntermediates: false]), sdr = CGColorSpace(name: CGColorSpace.itur_709)!

    /// The picture as people see it: turned upright, with square pixels, and brought into the normal brightness range.
    private static func image(_ p: CVPixelBuffer, _ rotation: Int, width: CGFloat) -> CIImage {
        var i = CIImage(cvPixelBuffer: p)
        if let a = CVBufferCopyAttachment(p, kCVImageBufferPixelAspectRatioKey, nil) as? [String: Int], let h = a[kCVImageBufferPixelAspectRatioHorizontalSpacingKey as String], let v = a[kCVImageBufferPixelAspectRatioVerticalSpacingKey as String], v > 0 { i = i.transformed(by: .init(scaleX: CGFloat(h) / CGFloat(v), y: 1)) }
        i = i.oriented(rotation == 90 ? .right : rotation == 180 ? .down : rotation == 270 ? .left : .up)
        if i.contentHeadroom > 1 { i = i.applyingFilter("CIToneMapHeadroom", parameters: ["inputTargetHeadroom": 1.0]) }
        let s = min(1, width / i.extent.width); i = i.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: s, kCIInputAspectRatioKey: 1])
        return i.transformed(by: .init(translationX: -i.extent.minX, y: -i.extent.minY))
    }
    private static func bitmap(_ i: CIImage) -> CGImage? { context.createCGImage(i, from: i.extent.integral, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) }

    /// Brightness, contrast and sharpness of a small gray copy.
    static func measure(_ g: CGImage) -> (mean: Double, spread: Double, sharp: Double) {
        let w = 256, h = max(8, 256 * g.height / max(1, g.width)); var b = [UInt8](repeating: 0, count: w * h)
        b.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.draw(g, in: CGRect(x: 0, y: 0, width: w, height: h)) }
        let n = Double(b.count), mean = b.reduce(0.0) { $0 + Double($1) } / n, v = b.reduce(0.0) { $0 + pow(Double($1) - mean, 2) } / n; var e = 0.0
        for y in 1..<h - 1 { for x in 1..<w - 1 { let i = y * w + x; let l = 4 * Int(b[i]) - Int(b[i - 1]) - Int(b[i + 1]) - Int(b[i - w]) - Int(b[i + w]); e += Double(l * l) } }
        return (mean, v.squareRoot(), e / n)
    }
    private static func score(_ g: CGImage) async -> Double {
        let m = measure(g); var s = min(1, log10(m.sharp + 1) / 3) * 0.6
        if m.mean < 28 || m.mean > 235 { s -= 2 }; if m.spread < 14 { s -= 2 }
        if let a = try? await CalculateImageAestheticsScoresRequest().perform(on: g) { s += Double(a.overallScore); if a.isUtility { s -= 0.5 } }
        if let t = try? await DetectTextRectanglesRequest().perform(on: g), t.count > 2 { s -= min(1, Double(t.count) * 0.15) }   // credits and title cards
        return s
    }

    /// Black, white or empty pictures say nothing about a video.
    private static func isBlank(_ g: CGImage) -> Bool { let m = measure(g); return m.mean < 28 || m.mean > 235 || m.spread < 14 }

    static func make(_ v: Video, _ r: VaultReader, _ choice: Choice, clipAt: Double?, gate: Gate) async throws -> Result {
        var d = try TrackDecoder(r, .video); let turn = d.rotation; var best: (Double, Double, CIImage)?, trouble: Error?
        func exactly(_ at: Double) throws { try d.seek(at); while let p = try d.picture() { try gate.pass(); best = (0, p.pts, image(p.buffer, turn, width: 960)); if p.pts + p.duration > at { break } } }
        switch choice {
        case .at(let at): try exactly(at)
        case .random(let old):
            // Somewhere clearly else, and not a black or empty picture unless there's nothing better.
            let far = min(10, v.duration * 0.1); var spare: (Double, Double, CIImage)?
            for _ in 0..<8 {
                try gate.pass(); var t = 0.0; repeat { t = v.duration * .random(in: 0.02...0.96) } while old.map { abs($0 - t) < far } ?? false
                best = nil; do { try exactly(t) } catch { try gate.pass(); trouble = error; best = nil; d = try TrackDecoder(r, .video); continue }
                guard let b = best, let g = bitmap(b.2) else { continue }; if !isBlank(g) { break }; spare = spare ?? b; best = nil
            }
            best = best ?? spare
        case .best:
            let n = v.duration < 20 ? 8 : 20
            for k in 0..<n {
                try gate.pass()
                // One bad spot doesn't cost the video its picture.
                do {
                    try d.seek(v.duration * (0.06 + 0.76 * Double(k) / Double(n - 1))); guard let p = try d.picture(), best?.1 != p.pts else { continue }
                    let i = image(p.buffer, turn, width: 960); guard let g = bitmap(image(p.buffer, turn, width: 512)) else { continue }; let s = await score(g)
                    if best == nil || s > best!.0 { best = (s, p.pts, i) }
                } catch { try gate.pass(); trouble = error; d = try TrackDecoder(r, .video) }
            }
            if best == nil { try gate.pass(); d = try TrackDecoder(r, .video); if let p = try d.picture() { best = (0, p.pts, image(p.buffer, turn, width: 960)) } }   // as it opens
        }
        if best == nil, let trouble { throw trouble }
        guard let best, let g = bitmap(best.2) else { throw VaultError.media("No picture could be made.") }
        let out = NSMutableData(); guard let dst = CGImageDestinationCreateWithData(out, UTType.heic.identifier as CFString, 1, nil) else { throw VaultError.media("No picture could be made.") }
        CGImageDestinationAddImage(dst, g, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary); guard CGImageDestinationFinalize(dst) else { throw VaultError.media("No picture could be made.") }
        let start = max(0, min(clipAt ?? best.1 - 2, v.duration - clipLength))
        var moving: Data?; do { moving = try await clip(d, turn, start, gate) } catch { try gate.pass() }   // a picture alone is still worth having
        return Result(poster: out as Data, clip: moving, posterTime: best.1, clipStart: start)
    }

    private final class Collector: NSObject, AVAssetWriterDelegate, @unchecked Sendable { var data = Data(); func assetWriter(_ w: AVAssetWriter, didOutputSegmentData d: Data, segmentType: AVAssetSegmentType) { data.append(d) } }
    private static func clip(_ d: TrackDecoder, _ turn: Int, _ start: Double, _ gate: Gate) async throws -> Data? {
        try d.seek(start); var w: AVAssetWriter?, input: AVAssetWriterInput?, into: AVAssetWriterInputPixelBufferAdaptor?, size = CGSize.zero, last = -1.0; let sink = Collector()
        while let p = try d.picture() {
            try gate.pass(); if p.pts < start - 0.001 { continue }; let t = p.pts - start; if t >= clipLength { break }; if last >= 0, t - last < 1 / 31.0 { continue }
            let i = image(p.buffer, turn, width: 960)
            if w == nil {
                size = CGSize(width: CGFloat(Int(i.extent.width) & ~1), height: CGFloat(Int(i.extent.height) & ~1)); let a = AVAssetWriter(contentType: .mpeg4Movie); a.outputFileTypeProfile = .mpeg4AppleHLS; a.preferredOutputSegmentInterval = CMTime(value: 60, timescale: 1); a.initialSegmentStartTime = .zero; a.delegate = sink
                let n = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height, AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_000_000, AVVideoMaxKeyFrameIntervalDurationKey: 2],
                    AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]])
                into = .init(assetWriterInput: n, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height, kCVPixelBufferIOSurfacePropertiesKey as String: [:]])
                a.add(n); guard a.startWriting() else { return nil }; a.startSession(atSourceTime: .zero); w = a; input = n
            }
            var b: CVPixelBuffer?; guard let pool = into?.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b) == 0, let b else { break }
            context.render(i, to: b, bounds: CGRect(origin: .zero, size: size), colorSpace: sdr)
            while input?.isReadyForMoreMediaData == false, w?.status == .writing { try gate.pass(); try await Task.sleep(for: .milliseconds(3)) }
            into?.append(b, withPresentationTime: stampClip(t)); last = t
        }
        guard let w, last >= 0 else { return nil }; input?.markAsFinished(); await w.finishWriting(); return w.status == .completed && !sink.data.isEmpty ? sink.data : nil
    }
    private static func stampClip(_ t: Double) -> CMTime { CMTime(seconds: t, preferredTimescale: 90_000) }
}

/// Plays a clip's pictures on a layer, over and over, for hovering.
public final class ClipPlayer: @unchecked Sendable {
    private let lock = NSLock(); private var stopped = false
    public let layer = AVSampleBufferDisplayLayer()
    public init(_ data: Data) {
        layer.videoGravity = .resizeAspectFill; var base: CMTimebase?; CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &base); layer.controlTimebase = base; let r = layer.sampleBufferRenderer
        let t = Thread { [weak self] in
            guard let reader = try? VaultReader(memory: data), let d = try? TrackDecoder(reader, .video), let base else { return }
            var shift = 0.0, end = 0.0, count = 0; CMTimebaseSetTime(base, time: .zero); CMTimebaseSetRate(base, rate: 1)
            while let self, !self.isStopped {
                if !r.isReadyForMoreMediaData || end - CMTimebaseGetTime(base).seconds > 0.4 { usleep(8000); continue }
                guard let p = try? autoreleasepool(invoking: { try d.picture() }) else { if count == 0 { return }; shift = end; count = 0; try? d.seek(0); continue }
                count += 1; var f: CMVideoFormatDescription?, s: CMSampleBuffer?; CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: p.buffer, formatDescriptionOut: &f)
                var i = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(seconds: shift + p.pts, preferredTimescale: 90_000), decodeTimeStamp: .invalid); end = shift + p.pts + p.duration
                if let f, CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: p.buffer, formatDescription: f, sampleTiming: &i, sampleBufferOut: &s) == 0, let s { r.enqueue(s) }
            }
        }
        t.qualityOfService = .userInitiated; t.start()
    }
    private var isStopped: Bool { lock.withLock { stopped } }
    public func stop() { lock.withLock { stopped = true } }
}

extension Library {
    /// A picture from somewhere else in the video. A clip that started with the old picture goes along; one that was chosen by hand stays.
    public func makeRandomArtwork(_ id: UUID) async throws {
        guard let v = videos.first(where: { $0.id == id }) else { throw VaultError.locked }
        let own = v.clipStart.flatMap { s in v.posterTime.map { abs(s - max(0, min($0 - 2, v.duration - Artwork.clipLength))) > 0.1 } } ?? false
        try await makeArtwork(id, .random(not: v.posterTime), clipAt: own ? v.clipStart : nil)
    }
    /// Makes the picture and clip for a video and stores them, encrypted, next to it.
    public func makeArtwork(_ id: UUID, at: Double? = nil, clipAt: Double? = nil) async throws { try await makeArtwork(id, at.map { .at($0) } ?? .best, clipAt: clipAt) }
    private func makeArtwork(_ id: UUID, _ choice: Artwork.Choice, clipAt: Double?) async throws {
        guard state == .open, let v = videos.first(where: { $0.id == id }) else { throw VaultError.locked }
        guard !isMoving else { throw VaultError.cancelled }
        guard let dir = directory(v.location), let u = url(v.main, in: v.location) else { throw VaultError.unavailable(name(v.location)) }
        let g = Gate(); artGates.append(g); defer { artGates.removeAll { $0 === g } }
        let made: (Artwork.Result, StoredFile, StoredFile?)
        do {
            made = try await Task.detached(priority: .utility) {
                let a = try await Artwork.make(v, VaultReader(url: u, file: v.main, ahead: 4), choice, clipAt: clipAt, gate: g); try g.pass(); let p = try Media.storeData(a.poster, in: dir)
                do { return (a, p, try a.clip.map { try Media.storeData($0, in: dir) }) } catch { try? FileManager.default.removeItem(at: dir.appending(path: p.fileName)); throw error }
            }.value
        } catch { if case VaultError.media = error, state == .open { try? edit(id) { $0.artFailed = true; $0.artFailedBy = Artwork.way } }; throw error }
        func drop(_ f: [StoredFile?]) { for f in f.compactMap({ $0 }) { try? FileManager.default.removeItem(at: dir.appending(path: f.fileName)) } }
        // The video may have moved, been deleted, or been locked away while this ran.
        guard state == .open, !isMoving, let nowV = videos.first(where: { $0.id == id }), nowV.location == v.location else { drop([made.1, made.2]); throw VaultError.cancelled }
        do { try edit(id) { $0.poster = made.1; $0.clip = made.2; $0.posterTime = made.0.posterTime; $0.clipStart = made.0.clipStart; $0.artFailed = false } } catch { drop([made.1, made.2]); throw error }
        await syncNow(); drop([nowV.poster, nowV.clip])
    }
    public func setArt(_ ids: Set<UUID>, _ k: ArtKind?) throws { try change { c in for i in c.videos.indices where ids.contains(c.videos[i].id) { c.videos[i].art = k } } }
    /// The decrypted bytes of a small stored file, such as a picture or clip.
    public func bytes(_ f: StoredFile, of v: Video) async -> Data? {
        guard f.length < 64 << 20, let u = url(f, in: v.location) else { return nil }
        return await Task.detached { () -> Data? in guard let r = try? VaultReader(url: u, file: f) else { return nil }; var d = Data(); while d.count < f.length { guard let c = try? r.read(at: d.count, max: chunkSize), !c.isEmpty else { return nil }; d.append(c) }; return d }.value
    }
    public func stopArtwork() { for g in artGates { g.cancel() } }
}
extension Media {
    static func storeData(_ d: Data, in dir: URL) throws -> StoredFile {
        let tmp = dir.appending(path: UUID().uuidString.lowercased() + ".vv.part")
        do {
            let w = try VaultWriter(url: tmp); try d.withUnsafeBytes { try w.write($0) }; let f = try w.finish()
            guard rename(tmp.path, dir.appending(path: f.fileName).path) == 0 else { throw posix("The picture could not be saved") }; return f
        } catch { try? FileManager.default.removeItem(at: tmp); throw error }
    }
}
