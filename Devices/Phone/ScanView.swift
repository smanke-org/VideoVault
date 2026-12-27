import AVFoundation
import SwiftUI

struct ScanView: View {
    let found: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var allowed: Bool?
    var body: some View {
        NavigationStack {
            Group { if allowed == true { Camera(found: found).ignoresSafeArea() } else if allowed == false { ContentUnavailableView("No Camera Access", systemImage: "camera", description: Text("Allow the camera for VideoVault in Settings to scan the code.")) } else { ProgressView() } }
                .navigationTitle("Scan the Code").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }.task { allowed = await AVCaptureDevice.requestAccess(for: .video) }
    }
}
struct Camera: UIViewRepresentable {
    let found: (String) -> Void
    final class V: UIView, AVCaptureMetadataOutputObjectsDelegate {
        nonisolated(unsafe) let session = AVCaptureSession(); var found: ((String) -> Void)?
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        func start() {
            guard let d = AVCaptureDevice.default(for: .video), let i = try? AVCaptureDeviceInput(device: d), session.canAddInput(i) else { return }; session.addInput(i)
            let o = AVCaptureMetadataOutput(); guard session.canAddOutput(o) else { return }; session.addOutput(o); o.setMetadataObjectsDelegate(self, queue: .main); o.metadataObjectTypes = [.qr]
            let l = layer as! AVCaptureVideoPreviewLayer; l.session = session; l.videoGravity = .resizeAspectFill; let s = session; DispatchQueue.global().async { s.startRunning() }
        }
        nonisolated func metadataOutput(_ o: AVCaptureMetadataOutput, didOutput m: [AVMetadataObject], from c: AVCaptureConnection) { guard let s = (m.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }; MainActor.assumeIsolated { let f = found; found = nil; f?(s) } }
    }
    func makeUIView(context: Context) -> V { let v = V(); v.found = found; v.start(); return v }
    func updateUIView(_ v: V, context: Context) {}
    static func dismantleUIView(_ v: V, coordinator: ()) { let s = v.session; DispatchQueue.global().async { s.stopRunning() } }
}
