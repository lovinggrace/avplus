import AVFoundation
import SwiftUI

#if canImport(UIKit)
import UIKit

/// Hosts the engine-owned mpv layer. The layer can move between host views without
/// recreating the mpv instance.
///
/// Only a host view in a window takes the layer. SwiftUI can create a host view that never goes on
/// screen (it does while a foldable unfolds); taking the layer there would leave the picture black
/// in the visible view until the next layout change.
final class MPVHostView: UIView {
    var videoLayer: MPVMetalLayer? {
        didSet {
            guard videoLayer !== oldValue else { return }
            if oldValue?.superlayer === layer { oldValue?.removeFromSuperlayer() }
            claimLayer(fromVisibleHolder: true)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // The newest host view on screen takes the layer, even from one that is about to go away.
        claimLayer(fromVisibleHolder: true)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .black
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Take the layer back from a host view that is no longer on screen.
        claimLayer(fromVisibleHolder: false)
        // A host view that gave the layer away may still be laid out before it goes; resizing
        // the layer then would give it this view's frame inside the other view.
        guard let videoLayer, videoLayer.superlayer === layer else { return }
        videoLayer.update(bounds: bounds, scale: traitCollection.displayScale)
    }

    private func claimLayer(fromVisibleHolder: Bool) {
        guard let videoLayer, videoLayer.superlayer !== layer, window != nil else { return }
        if !fromVisibleHolder, let holder = videoLayer.superlayer?.delegate as? UIView, holder.window != nil {
            return
        }
        layer.addSublayer(videoLayer)
        setNeedsLayout()
    }
}

struct MPVVideoSurface: UIViewRepresentable {
    let videoLayer: MPVMetalLayer

    func makeUIView(context: Context) -> MPVHostView {
        let view = MPVHostView()
        view.videoLayer = videoLayer
        return view
    }

    func updateUIView(_ view: MPVHostView, context: Context) {
        view.videoLayer = videoLayer
    }
}

final class AVPlayerLayerHostView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// A bare `AVPlayerLayer`, for apps that draw their own controls.
struct AVPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> AVPlayerLayerHostView {
        let view = AVPlayerLayerHostView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: AVPlayerLayerHostView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

#elseif canImport(AppKit)
import AppKit

/// Only a host view in a window takes the layer; see the UIKit host view.
final class MPVHostView: NSView {
    var videoLayer: MPVMetalLayer? {
        didSet {
            guard videoLayer !== oldValue else { return }
            if let layer, oldValue?.superlayer === layer { oldValue?.removeFromSuperlayer() }
            claimLayer(fromVisibleHolder: true)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        claimLayer(fromVisibleHolder: true)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    override func layout() {
        super.layout()
        claimLayer(fromVisibleHolder: false)
        guard let layer, let videoLayer, videoLayer.superlayer === layer else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        videoLayer.update(bounds: bounds, scale: scale)
    }

    private func claimLayer(fromVisibleHolder: Bool) {
        guard let layer, let videoLayer, videoLayer.superlayer !== layer, window != nil else { return }
        if !fromVisibleHolder, let holder = videoLayer.superlayer?.delegate as? NSView, holder.window != nil {
            return
        }
        layer.addSublayer(videoLayer)
        needsLayout = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
}

struct MPVVideoSurface: NSViewRepresentable {
    let videoLayer: MPVMetalLayer

    func makeNSView(context: Context) -> MPVHostView {
        let view = MPVHostView()
        view.videoLayer = videoLayer
        return view
    }

    func updateNSView(_ view: MPVHostView, context: Context) {
        view.videoLayer = videoLayer
    }
}

final class AVPlayerLayerHostView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = playerLayer
        playerLayer.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// A bare `AVPlayerLayer`, for apps that draw their own controls.
struct AVPlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerLayerHostView {
        let view = AVPlayerLayerHostView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerLayerHostView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}
#endif
