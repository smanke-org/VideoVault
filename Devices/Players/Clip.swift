import AVFoundation
import SwiftUI

/// A silent clip played from memory; nothing is written.
@MainActor final class Clip: NSObject, AVAssetResourceLoaderDelegate {
    private nonisolated let data: Data; let player: AVQueuePlayer; private var loop: AVPlayerLooper?
    init(_ d: Data) {
        data = d; player = AVQueuePlayer(); super.init()
        let a = AVURLAsset(url: URL(string: "vvclip://clip.mp4")!); a.resourceLoader.setDelegate(self, queue: .global()); player.isMuted = true
        #if !os(visionOS)
        player.allowsExternalPlayback = false; player.preventsDisplaySleepDuringVideoPlayback = false
        #endif
        loop = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: a)); player.play()
    }
    nonisolated func resourceLoader(_ l: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource r: AVAssetResourceLoadingRequest) -> Bool {
        if let i = r.contentInformationRequest { i.contentType = "public.mpeg-4"; i.contentLength = Int64(data.count); i.isByteRangeAccessSupported = true }
        if let q = r.dataRequest { let a = Int(q.requestedOffset), e = q.requestsAllDataToEndOfResource ? data.count : min(data.count, a + q.requestedLength); if a < e { q.respond(with: data.subdata(in: a..<e)) } }
        r.finishLoading(); return true
    }
}
#if os(macOS)
struct ClipView: NSViewRepresentable {
    let clip: Clip
    func makeNSView(context: Context) -> ClientLayer.V { let v = ClientLayer.V(); v.l.videoGravity = .resizeAspectFill; v.l.player = clip.player; return v }
    func updateNSView(_ v: ClientLayer.V, context: Context) { v.l.player = clip.player }
}
#else
struct ClipView: UIViewRepresentable {
    let clip: Clip
    final class V: UIView { override class var layerClass: AnyClass { AVPlayerLayer.self } }
    func makeUIView(context: Context) -> V { let v = V(), l = v.layer as! AVPlayerLayer; l.videoGravity = .resizeAspectFill; l.player = clip.player; return v }
    func updateUIView(_ v: V, context: Context) { (v.layer as! AVPlayerLayer).player = clip.player }
}
#endif
