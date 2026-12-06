import SwiftUI
import AVFoundation

/// UIKit host for AVCaptureVideoPreviewLayer. The layer is aspect-FILL, so the sensor image
/// is scaled+cropped to the screen. `ViewfinderMapper` (CameraViewModel.swift) reproduces
/// exactly this scaling so Vision rects land on the right pixels.
struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        v.backgroundColor = .black
        return v
    }
    func updateUIView(_ uiView: PreviewUIView, context: Context) {}
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let c = previewLayer.connection, c.isVideoRotationAngleSupported(90) {
            c.videoRotationAngle = 90 // portrait
        }
    }
}
