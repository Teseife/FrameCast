import AVFoundation
import AppKit
import SwiftUI

/// Hosts the coordinator's single preview layer. SwiftUI may rebuild this view (sizing changes,
/// layout switches); the layer moves to the new host instead of being recreated, so the last
/// picture stays on screen and nothing has to be reattached to the capture session.
struct LivePreview: NSViewRepresentable {
    let previewLayer: CALayer

    func makeNSView(context: Context) -> PreviewHostView {
        PreviewHostView(previewLayer: previewLayer)
    }

    func updateNSView(_ nsView: PreviewHostView, context: Context) {
        nsView.adopt()
    }

    static func dismantleNSView(_ nsView: PreviewHostView, coordinator: ()) {
        nsView.release()
    }
}

final class PreviewHostView: NSView {
    private let previewLayer: CALayer

    init(previewLayer: CALayer) {
        self.previewLayer = previewLayer
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        adopt()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Takes the shared layer from whichever host held it before.
    func adopt() {
        guard let layer, previewLayer.superlayer !== layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.removeFromSuperlayer()
        layer.addSublayer(previewLayer)
        previewLayer.frame = bounds
        CATransaction.commit()
    }

    /// Lets go only if a newer host has not already taken the layer.
    func release() {
        if previewLayer.superlayer === layer { previewLayer.removeFromSuperlayer() }
    }

    override func layout() {
        super.layout()
        guard previewLayer.superlayer === layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        CATransaction.commit()
    }
}
