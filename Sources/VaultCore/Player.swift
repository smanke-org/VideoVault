import AVFoundation
import Combine

/// Makes the pieces one renderer plays, in order.
private protocol Source: AnyObject {
    func seek(_ t: Double) throws
    /// The next piece with its start and end, or nil at the end.
    func next() throws -> (CMSampleBuffer, Double, Double)?
    func cancel()
}
private protocol Sink: AnyObject { var isReadyForMoreMediaData: Bool { get }; func enqueue(_ s: CMSampleBuffer); func flush() }
extension AVSampleBufferVideoRenderer: Sink {}
extension AVSampleBufferAudioRenderer: Sink {}
private func stamp(_ t: Double) -> CMTime { CMTime(seconds: t, preferredTimescale: 90_000) }

private final class PictureSource: Source {
    let d: TrackDecoder; private var format: CMVideoFormatDescription?
    init(_ d: TrackDecoder) { self.d = d }
    func cancel() { d.cancel() }
    func seek(_ t: Double) throws { try d.seek(t) }
    func next() throws -> (CMSampleBuffer, Double, Double)? {
        guard let p = try d.picture() else { return nil }
        if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: p.buffer) { format = nil; CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: p.buffer, formatDescriptionOut: &format) }
        var s: CMSampleBuffer?, t = CMSampleTimingInfo(duration: stamp(p.duration), presentationTimeStamp: stamp(p.pts), decodeTimeStamp: .invalid)
        guard let format, CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: p.buffer, formatDescription: format, sampleTiming: &t, sampleBufferOut: &s) == 0, let s else { throw VaultError.media("This video can't be shown.") }
        return (s, p.pts, p.pts + p.duration)
    }
}
private final class SoundSource: Source {
    let d: TrackDecoder; private var held: TrackDecoder.Sound?, at: Int64 = -1, format: CMAudioFormatDescription?, shape = (0, 0, UInt32(0))
    init(_ d: TrackDecoder) { self.d = d }
    func cancel() { d.cancel() }
    // Sound starts a little early: some formats need a moment before they come out right.
    func seek(_ t: Double) throws { try d.seek(max(0, t - 0.3)); held = nil; at = -1 }
    func next() throws -> (CMSampleBuffer, Double, Double)? {
        guard var s = try held ?? d.sounds() else { return nil }; held = nil
        // Some formats come in tiny pieces; together they cost far less to play.
        while s.frames < s.rate / 20, let n = try d.sounds() {
            if n.rate == s.rate, n.channels == s.channels, n.mask == s.mask, abs(n.pts - s.pts - Double(s.frames) / Double(s.rate)) < 0.02 { s.samples.append(n.samples); s.frames += n.frames } else { held = n; break }
        }
        // Follow the sample count, so rounded times in the file don't leave clicks; follow the file again after a real gap.
        var start = Int64((s.pts * Double(s.rate)).rounded()); if at >= 0, shape.0 == s.rate, abs(start - at) < Int64(s.rate / 50) { start = at }; at = start + Int64(s.frames)
        if format == nil || shape != (s.rate, s.channels, s.mask) {
            shape = (s.rate, s.channels, s.mask); let b = UInt32(s.channels * 4)
            var a = AudioStreamBasicDescription(mSampleRate: Double(s.rate), mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: b, mFramesPerPacket: 1, mBytesPerFrame: b, mChannelsPerFrame: UInt32(s.channels), mBitsPerChannel: 32, mReserved: 0)
            var l = AudioChannelLayout(); l.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelBitmap; l.mChannelBitmap = AudioChannelBitmap(rawValue: s.mask); format = nil
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &a, layoutSize: s.mask == 0 ? 0 : MemoryLayout<AudioChannelLayout>.size, layout: &l, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        }
        var block: CMBlockBuffer?, out: CMSampleBuffer?; let n = s.samples.count
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: n, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block, let format else { throw VaultError.media("This sound can't be played.") }
        _ = s.samples.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: n) }
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: s.frames, presentationTimeStamp: CMTime(value: start, timescale: CMTimeScale(s.rate)), packetDescriptions: nil, sampleBufferOut: &out) == 0, let out else { throw VaultError.media("This sound can't be played.") }
        return (out, Double(start) / Double(s.rate), Double(at) / Double(s.rate))
    }
}

/// Keeps one renderer supplied from its own thread, a fraction of a second ahead.
private final class Feed: @unchecked Sendable {
    struct Jump { var to: Double, turn: Int, preview: Bool }
    private let c = NSCondition(), source: Source, out: any Sink, clock: CMTimebase, ahead: Double
    private var jump: Jump?, stopped = false, end = -1.0, over = false, idle = true, refused = false
    private let done = DispatchSemaphore(value: 0)
    private let ready: @Sendable (Int) -> Void, failed: @Sendable (Error) -> Void
    init(_ s: Source, _ o: any Sink, clock: CMTimebase, ahead: Double, ready: @escaping @Sendable (Int) -> Void, failed: @escaping @Sendable (Error) -> Void) {
        source = s; out = o; self.clock = clock; self.ahead = ahead; self.ready = ready; self.failed = failed
        let t = Thread { [self] in run(); done.signal() }; t.qualityOfService = .userInteractive; t.name = "VideoVault playback"; t.start()
    }
    func go(_ j: Jump) { c.lock(); jump = j; idle = true; end = -1; over = false; c.broadcast(); c.unlock() }
    func stop() { c.lock(); stopped = true; c.broadcast(); c.unlock(); source.cancel() }
    /// Waits until nothing more can reach the renderer, so a successor doesn't share it.
    func finish() async { await withCheckedContinuation { k in DispatchQueue.global().async { [done] in _ = done.wait(timeout: .now() + 5); k.resume() } } }
    /// How far it is prepared, and whether it has reached the end.
    var progress: (end: Double, over: Bool) { c.lock(); defer { c.unlock() }; return (end, over) }
    /// Prepared far enough, or holding as much as the renderer takes, which can be only a few pictures.
    func isFull(_ now: Double) -> Bool { c.lock(); defer { c.unlock() }; return over || end >= 0 && (refused || end - now > ahead * 0.7) }

    private func run() {
        var skip = 0.0, turn = 0, told = true, preview = false
        while true {
            c.lock(); if stopped { c.unlock(); return }
            let j = jump; jump = nil; let rest = idle && j == nil || over; if j != nil { idle = false; end = -1; over = false }
            if j == nil, rest { c.wait(until: Date(timeIntervalSinceNow: 0.5)); c.unlock(); continue }
            let e = end; c.unlock()
            do {
                if let j { out.flush(); try source.seek(j.to); skip = j.preview ? -1 : j.to; turn = j.turn; told = false; preview = j.preview; continue }
                let full = e >= 0 && e - CMTimebaseGetTime(clock).seconds > ahead
                let no = !out.isReadyForMoreMediaData; c.lock(); refused = no; c.unlock()
                if full || no {
                    if !told { told = true; ready(turn) }
                    c.lock(); if jump == nil, !stopped { c.wait(until: Date(timeIntervalSinceNow: 0.01)) }; c.unlock(); continue
                }
                let n = try autoreleasepool { () -> (CMSampleBuffer, Double, Double)? in try source.next() }
                c.lock(); let stale = jump != nil || stopped; c.unlock(); if stale { continue }
                guard let (s, _, stop) = n else { c.lock(); over = true; c.unlock(); if !told { told = true; ready(turn) }; continue }
                if stop <= skip { continue }
                out.enqueue(s); c.lock(); if jump == nil { end = stop }; if preview { idle = true }; c.unlock()
                if !told, preview || stop - skip > min(0.15, ahead / 2) { told = true; ready(turn) }
            } catch {
                c.lock(); let gone = stopped; idle = true; c.unlock(); if gone { return }; failed(error)
            }
        }
    }
}

/// Plays one stored video. It decodes everything itself, so every format plays, nothing is written, and no other program is involved.
@MainActor public final class Player: ObservableObject {
    public let video: Video, layer = AVSampleBufferDisplayLayer(), rotation: Int, aspect: Double
    /// The picture's size as it's shown: turned upright, with its pixels made square.
    public var pixels: CGSize { guard let t = video.tracks.first(where: { $0.kind == .video }) else { return .zero }; let h = Double(rotation % 180 == 0 ? t.height : t.width); return CGSize(width: (h * aspect).rounded(), height: h) }
    @Published public private(set) var time: Double
    @Published public private(set) var isPlaying = false
    @Published public private(set) var isWaiting = true
    @Published public private(set) var hasEnded = false
    @Published public private(set) var problem: String?
    @Published public private(set) var audio: Int?
    @Published public private(set) var subtitle: Int?
    @Published public private(set) var onScreen: [Caption] = []
    @Published public private(set) var rate: Float = 1
    @Published public var volume: Float = 1 { didSet { sound.volume = volume } }
    @Published public var isMuted = false { didSet { sound.isMuted = isMuted } }
    /// Seconds really watched, for the history.
    public private(set) var watched = 0.0
    /// Set when the app went full screen for this video, so closing it goes back.
    public var enteredFullScreen = false
    public var onChange: (() -> Void)?

    private let sync = AVSampleBufferRenderSynchronizer(), sound = AVSampleBufferAudioRenderer(), reader: VaultReader, extra: VaultReader?
    private var pictures: Feed?, sounds: Feed?, turn = 0, waitingFor: Set<Int> = [], stalled = false, timer: Timer?, last = Date(), captions: [Caption] = [], observer: Any?, retried = Date.distantPast, choice = 0, scrubbing = false

    public var audioTracks: [Track] { video.tracks.filter { $0.kind == .audio && $0.stored } }
    public var subtitleTracks: [Track] { video.tracks.filter { $0.kind == .subtitle && $0.stored } }

    private init(_ v: Video, _ r: VaultReader, _ x: VaultReader?, _ p: TrackDecoder, _ a: TrackDecoder?, _ n: Int?, at: Double) {
        video = v; reader = r; extra = x; rotation = p.rotation; aspect = p.aspect; time = at; audio = n
        layer.videoGravity = .resizeAspect; layer.preventsDisplaySleepDuringVideoPlayback = true
        sync.delaysRateChangeUntilHasSufficientMediaData = false; sound.audioTimePitchAlgorithm = .timeDomain
        sync.addRenderer(layer.sampleBufferRenderer); sync.addRenderer(sound)
        // A 4K picture takes 25 MB, so fewer of those are kept ready.
        let big = (v.tracks.first { $0.kind == .video }?.width ?? 0) > 2600
        pictures = feed(PictureSource(p), layer.sampleBufferRenderer, 0, big ? 0.4 : 1); if let a { sounds = feed(SoundSource(a), sound, 1, 1) }
        timer = Timer(timeInterval: 1 / 15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }; RunLoop.main.add(timer!, forMode: .common)
        // Happens when the speakers or headphones change.
        observer = NotificationCenter.default.addObserver(forName: .AVSampleBufferAudioRendererWasFlushedAutomatically, object: sound, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self.map { $0.seek(to: $0.now) } } }
        seek(to: at)
    }
    /// Opens a video. `preferred` lists languages in order.
    public static func open(_ v: Video, main: URL, companion: URL?, at: Double = 0) async throws -> Player {
        let audio = v.tracks.filter { $0.kind == .audio && $0.stored }, n = audio.firstIndex(where: \.isDefault) ?? (audio.isEmpty ? nil : 0)
        let (r, x, p, a) = try await Task.detached { () -> (VaultReader, VaultReader?, TrackDecoder, TrackDecoder?) in
            let r = try VaultReader(url: main, file: v.main, ahead: 24); var x: VaultReader?; if let c = v.companion, let companion { x = try VaultReader(url: companion, file: c) }
            return (r, x, try TrackDecoder(r, .video), try n.map { try TrackDecoder(r, .audio, $0) })
        }.value
        return Player(v, r, x, p, a, n, at: max(0, min(at, v.duration - 1)))
    }
    private func feed(_ s: Source, _ o: any Sink, _ id: Int, _ ahead: Double) -> Feed {
        Feed(s, o, clock: sync.timebase, ahead: ahead, ready: { [weak self] t in DispatchQueue.main.async { MainActor.assumeIsolated { self?.ready(id, t) } } }, failed: { [weak self] e in DispatchQueue.main.async { MainActor.assumeIsolated { self?.fail(e) } } })
    }
    private var now: Double { isWaiting && !stalled || scrubbing ? time : max(0, sync.currentTime().seconds) }

    // MARK: Controls

    public func play() { guard problem == nil else { return }; if hasEnded { hasEnded = false; isPlaying = true; return seek(to: 0) }; isPlaying = true; if !isWaiting { run() }; onChange?() }
    public func pause() { isPlaying = false; if !isWaiting { sync.rate = 0; time = now }; onChange?() }
    public func toggle() { isPlaying ? pause() : play() }
    public func setRate(_ r: Float) { rate = r; if isPlaying, !isWaiting { sync.rate = r } }
    public func skip(_ s: Double) { seek(to: now + s) }
    /// Exact to the picture. `preview` shows the nearest picture that's quick to get, for dragging along the bar.
    public func seek(to t: Double, preview: Bool = false) {
        guard problem == nil else { return }
        let t = max(0, min(t, max(0, video.duration - 0.05))); turn += 1; time = t; hasEnded = false; stalled = false; isWaiting = true; scrubbing = preview; sync.setRate(0, time: stamp(t))
        waitingFor = preview || sounds == nil ? [0] : [0, 1]; pictures?.go(.init(to: t, turn: turn, preview: preview)); if !preview { sounds?.go(.init(to: t, turn: turn, preview: false)) }
        showCaptions()
    }
    /// Holds the picture while something is swapped. A jump asked for meanwhile replaces `t`.
    private func pausedFor(_ t: Double) { turn += 1; time = t; stalled = false; isWaiting = true; waitingFor = [-1]; sync.setRate(0, time: stamp(t)) }
    private func run() { last = Date(); sync.setRate(rate, time: sync.currentTime()) }
    private func ready(_ id: Int, _ t: Int) {
        guard t == turn, waitingFor.remove(id) != nil, waitingFor.isEmpty, !scrubbing else { return }
        isWaiting = false; if isPlaying { run() }
    }
    private func fail(_ e: Error) { guard problem == nil else { return }; isPlaying = false; sync.rate = 0; problem = e.localizedDescription; isWaiting = false; onChange?() }

    public func selectAudio(_ n: Int) {
        guard n != audio, audioTracks.indices.contains(n) else { return }; let old = audio; audio = n; choice += 1; let c = choice, r = reader
        Task { do {
            let d = try await Task.detached { try TrackDecoder(r, .audio, n) }.value; guard c == choice, problem == nil, timer != nil else { return }
            let t = now; pausedFor(t); if let old = sounds { sounds = nil; old.stop(); await old.finish() }; guard c == choice, timer != nil else { return }
            sounds = feed(SoundSource(d), sound, 1, 1); seek(to: time)
        } catch { if c == choice { audio = old } } }
    }
    public func selectSubtitle(_ n: Int?) {
        subtitle = n; captions = []; onScreen = []; guard let n, let x = extra else { return }
        Task { let list = await Task.detached { (try? Caption.load(x, n, stop: { false })) ?? [] }.value; if subtitle == n { captions = list; showCaptions() } }
    }
    private func showCaptions() { let t = time, s = captions.filter { $0.start <= t && t < $0.end }; if s != onScreen { onScreen = s } }

    private func tick() {
        let d = Date(), step = min(0.5, d.timeIntervalSince(last)); last = d; guard problem == nil else { return }
        if layer.sampleBufferRenderer.status == .failed || sound.status == .failed {
            if d.timeIntervalSince(retried) < 5 { return fail(layer.sampleBufferRenderer.error ?? sound.error ?? VaultError.media("This video can't be played.")) }
            retried = d; return seek(to: time)
        }
        guard let p = pictures, !scrubbing else { return }
        let t = sync.currentTime().seconds, feeds = [p, sounds].compactMap { $0 }
        if stalled { if feeds.allSatisfy({ $0.isFull(t) }) { stalled = false; isWaiting = false; if isPlaying { run() } }; return }
        guard !isWaiting, isPlaying else { return }
        watched += step; if abs(t - time) >= 0.25 || !captions.isEmpty { time = t; showCaptions() }
        let ends = feeds.map(\.progress)
        if ends.allSatisfy(\.over), t >= (ends.map(\.end).max() ?? 0) - 0.02 { sync.rate = 0; time = video.duration; isPlaying = false; hasEnded = true; onChange?(); return }
        // The drive or network can't keep up: wait for a small reserve instead of stuttering.
        if ends.contains(where: { !$0.over && $0.end >= 0 && $0.end < t }) { sync.rate = 0; stalled = true; isWaiting = true; stalls += 1 }
    }
    /// For tests: how smooth it has been.
    public private(set) var stalls = 0
    public func shownAndDropped() async -> (Int, Int) { let m = await layer.sampleBufferRenderer.videoPerformanceMetrics; return (m?.totalNumberOfFrames ?? 0, m?.numberOfDroppedFrames ?? 0) }
    var isStalled: Bool { stalled }
    var clock: Double { sync.currentTime().seconds }

    public func close() {
        guard timer != nil else { return }
        timer?.invalidate(); timer = nil; if let observer { NotificationCenter.default.removeObserver(observer) }; isPlaying = false; sync.rate = 0; pictures?.stop(); sounds?.stop(); pictures = nil; sounds = nil
        layer.sampleBufferRenderer.flush(removingDisplayedImage: true); sound.flush(); captions = []; onScreen = []
    }
}

extension Library {
    /// Opens a video for playing, at the place it was left unless told otherwise.
    public func player(for id: UUID, at: Double? = nil) async throws -> Player {
        guard state == .open, let v = videos.first(where: { $0.id == id }) else { throw VaultError.locked }
        guard let m = url(v.main, in: v.location) else { throw VaultError.unavailable(name(v.location)) }
        return try await Player.open(v, main: m, companion: v.companion.flatMap { url($0, in: v.location) }, at: at ?? v.position ?? 0)
    }
}
