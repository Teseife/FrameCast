import AVFoundation
import AppKit
import SwiftUI

/// A short onboarding clip from the app bundle, muted and looping. With Reduce Motion it waits
/// on its first frame until the viewer presses play.
struct LoopingClip: View {
    let name: String
    var cornerRadius: CGFloat = 10
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var aspect: CGFloat = 1000.0 / 622.0
    @State private var playedByViewer = false

    static func url(for name: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: "mp4", subdirectory: "Onboarding")
    }

    var body: some View {
        if let url = Self.url(for: name) {
            ClipPlayerView(url: url, playing: !reduceMotion || playedByViewer)
                .aspectRatio(aspect, contentMode: .fit)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1)))
                .overlay(alignment: .bottomLeading) {
                    if reduceMotion {
                        Button { playedByViewer.toggle() } label: {
                            Image(systemName: playedByViewer ? "pause.fill" : "play.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 26, height: 26)
                                .background(.regularMaterial, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(8)
                        .accessibilityLabel(playedByViewer ? "Pause clip" : "Play clip")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Example clip")
                .task(id: name) { aspect = await Self.aspect(of: url) ?? aspect }
        }
    }

    private static func aspect(of url: URL) async -> CGFloat? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize), size.width > 0, size.height > 0 else { return nil }
        return size.width / size.height
    }
}

private struct ClipPlayerView: NSViewRepresentable {
    let url: URL
    let playing: Bool

    func makeNSView(context: Context) -> ClipPlayerNSView { ClipPlayerNSView(url: url) }

    func updateNSView(_ view: ClipPlayerNSView, context: Context) {
        if view.url != url { view.load(url) }
        view.wantsPlaying = playing
    }

    static func dismantleNSView(_ view: ClipPlayerNSView, coordinator: ()) { view.stop() }
}

final class ClipPlayerNSView: NSView {
    private let playerLayer = AVPlayerLayer()
    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private(set) var url: URL?

    var wantsPlaying = false {
        didSet { updatePlayback() }
    }

    init(url: URL) {
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
        load(url)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func load(_ url: URL) {
        self.url = url
        looper?.disableLooping()
        player.removeAllItems()
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        updatePlayback()
    }

    func stop() {
        player.pause()
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updatePlayback()
    }

    private func updatePlayback() {
        if wantsPlaying && window != nil { player.play() } else { player.pause() }
    }
}
