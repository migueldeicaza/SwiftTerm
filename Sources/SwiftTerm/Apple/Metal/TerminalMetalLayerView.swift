//
//  TerminalMetalLayerView.swift
//  SwiftTerm
//
//  A view backed by a CAMetalLayer that we drive ourselves.
//
//  `MTKView` renders from the view system's display cycle: AppKit calls the
//  delegate on the main thread, and there is no supported way to have it call
//  anywhere else. That is the last structural reason terminal rendering has to
//  happen on the main thread (io-gaps.md G1).
//
//  Owning the layer removes that constraint. `nextDrawable()` and command
//  encoding can be called from any thread, so a render loop can drive frames
//  while the main thread is busy — which the baselines show is exactly when
//  frames stop today.
//
//  This type deliberately does no scheduling of its own: something else (the
//  frame driver now, a render loop in WO-F4) decides when to call
//  `MetalTerminalRenderer.render()`.
//

#if !SWIFTTERM_EMBEDDED
#if os(macOS) || os(iOS) || os(visionOS) || os(macCatalyst)
import Metal
import QuartzCore

#if os(macOS)
import AppKit
typealias TerminalMetalLayerViewBase = NSView
#else
import UIKit
typealias TerminalMetalLayerViewBase = UIView
#endif

/// Render-thread access to a CAMetalLayer configured by the main actor.
///
/// This narrow unchecked boundary relies on the documented CAMetalLayer
/// contract that `nextDrawable()` can run off main when
/// `presentsWithTransaction` is false. Main publishes geometry through
/// `Locked`. This type does not read view state or mutate layer configuration.
private final class TerminalMetalLayerRenderSurface: @unchecked Sendable, MetalRenderSurface {
    private let layer: CAMetalLayer
    private let publishedGeometry: Locked<MetalSurfaceGeometry>
    /// Main's copy of `layer.presentsWithTransaction`, so the render thread
    /// never reads layer configuration.
    private let presentsWithTransaction = Locked(false)

    init(layer: CAMetalLayer, geometry: MetalSurfaceGeometry) {
        self.layer = layer
        publishedGeometry = Locked(geometry)
    }

    func publish(_ geometry: MetalSurfaceGeometry) {
        publishedGeometry.withLock { $0 = geometry }
    }

    func publishPresentsWithTransaction(_ value: Bool) {
        presentsWithTransaction.withLock { $0 = value }
    }

    func acquireDrawableFrame() -> MetalDrawableFrame? {
        let geometry = publishedGeometry.withLock { $0 }
        guard geometry.drawableSize.width > 0,
              geometry.drawableSize.height > 0,
              let drawable = layer.nextDrawable() else { return nil }
        let descriptor = MTLRenderPassDescriptor()
        let color = descriptor.colorAttachments[0]
        color?.texture = drawable.texture
        color?.loadAction = .clear
        color?.storeAction = .store
        return MetalDrawableFrame(drawable: drawable,
                                  renderPassDescriptor: descriptor,
                                  geometry: geometry,
                                  presentsWithTransaction: presentsWithTransaction.withLock { $0 })
    }
}

/// A `CAMetalLayer`-backed view that renders on demand.
@MainActor
final class TerminalMetalLayerView: TerminalMetalLayerViewBase {
    /// Called when the surface wants a frame — a resize, or a layer rebuild.
    /// The host decides how to service it.
    var onNeedsDisplay: (@MainActor () -> Void)?
    private var renderSurfaceStorage: TerminalMetalLayerRenderSurface!

#if !os(macOS)
    override class var layerClass: AnyClass { CAMetalLayer.self }
#endif

    var metalLayer: CAMetalLayer {
#if os(macOS)
        // wantsLayer plus makeBackingLayer guarantees this type.
        return layer as! CAMetalLayer
#else
        return layer as! CAMetalLayer
#endif
    }

    override init(frame frameRect: CGRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
#if os(macOS)
        wantsLayer = true
        // We repaint the whole surface every frame, so AppKit does not need to
        // preserve or redraw layer contents on resize.
        layerContentsRedrawPolicy = .onSetNeedsDisplay
#endif
        let metal = metalLayer
        metal.pixelFormat = .bgra8Unorm
        // Tag the layer sRGB so the compositor color-manages our pixels the
        // same way it manages a layer-backed NSView's backing store. Untagged,
        // CAMetalLayer's bytes are treated as already in the display's gamut
        // and come out oversaturated on a wide-gamut display — most visible on
        // selection highlights and non-default cell backgrounds.
        //
        // This matches `MacTerminalView.makeMetalView`. Note that the
        // MTKView/CAMetalLayer pixel-parity check cannot catch a mismatch
        // here: it compares the raw texture bytes, which are identical either
        // way, while colorspace changes how those bytes are composited.
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        // The renderer only ever writes the color attachment, so let Metal
        // optimise for that.
        metal.framebufferOnly = true
        // Presenting from a thread other than main requires that Core Animation
        // not batch our present into the main thread's transaction.
        metal.presentsWithTransaction = false
        renderSurfaceStorage = TerminalMetalLayerRenderSurface(
            layer: metal,
            geometry: MetalSurfaceGeometry(bounds: bounds,
                                           drawableSize: metal.drawableSize,
                                           contentsScale: metal.contentsScale))
        updateDrawableSize()
    }

    /// Keeps Core Animation geometry changes on the main thread. The render
    /// thread consumes the resulting drawable but does not read view bounds or
    /// mutate layer properties.
    private func updateDrawableSize() {
        let scale = metalLayer.contentsScale
        if scale > 0 {
            let newSize = CGSize(width: bounds.width * scale,
                                 height: bounds.height * scale)
            if newSize.width > 0, newSize.height > 0,
               metalLayer.drawableSize != newSize {
                metalLayer.drawableSize = newSize
            }
        }
        // Bounds can change even when the pixel size does not. Publish every
        // layout result so a render thread never reads stale view geometry.
        publishGeometry()
    }

    private func publishGeometry() {
        renderSurfaceStorage.publish(renderGeometry)
    }

    /// Makes the frames drawn while it is on join the current Core Animation
    /// transaction, so a drawable of a new size reaches the screen together
    /// with the bounds it was drawn for. Only for a frame drawn synchronously
    /// on main, with the render loop suspended: a present that waits for the
    /// transaction cannot come from another thread.
    func setPresentsWithTransaction(_ value: Bool) {
        metalLayer.presentsWithTransaction = value
        renderSurfaceStorage.publishPresentsWithTransaction(value)
    }

#if os(macOS)
    override func makeBackingLayer() -> CALayer {
        let metal = CAMetalLayer()
        metal.needsDisplayOnBoundsChange = true
        return metal
    }

    override var isOpaque: Bool { metalLayer.isOpaque }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let scale = window?.backingScaleFactor {
            renderContentsScale = scale
        } else {
            updateDrawableSize()
        }
        onNeedsDisplay?()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateDrawableSize()
        onNeedsDisplay?()
    }
#else
    /// The scale the host lays its frames out at, or nil to follow the
    /// display's.
    ///
    /// The renderer places cells at the scale of the frame it is given and
    /// sizes its viewport from the drawable, so a host whose scale is not the
    /// display's sets it here to keep the two in step. Set it before the
    /// render loop starts; a later change resizes the drawable, so it must run
    /// with the loop suspended and the GPU idle, as a resize does.
    var hostContentsScale: CGFloat? {
        didSet {
            guard hostContentsScale != oldValue else { return }
            // Applied now, not at the next layout: the render loop can draw
            // before that layout, at a 1x drawable.
            if let scale = hostContentsScale, scale > 0 {
                renderContentsScale = scale
            }
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = hostContentsScale ?? traitCollection.displayScale
        if scale > 0, metalLayer.contentsScale != scale {
            metalLayer.contentsScale = scale
        }
        // A CAMetalLayer keeps the drawable size it was given, so a new size
        // has to be set here: a rotation or a keyboard changes the bounds and
        // not the scale.
        updateDrawableSize()
        onNeedsDisplay?()
    }
#endif
}

extension TerminalMetalLayerView: MetalRenderTarget {
    var renderDevice: MTLDevice? {
        get { metalLayer.device }
        set { metalLayer.device = newValue }
    }

    var renderPixelFormat: MTLPixelFormat { metalLayer.pixelFormat }

    var renderDrawableSize: CGSize {
        get { metalLayer.drawableSize }
        set {
            // Assigning an unchanged size still invalidates the drawable pool,
            // so guard it: this is touched every frame.
            guard newValue.width > 0, newValue.height > 0 else {
                publishGeometry()
                return
            }
            if metalLayer.drawableSize != newValue {
                metalLayer.drawableSize = newValue
            }
            publishGeometry()
        }
    }

    var renderBounds: CGRect { bounds }

    var renderContentsScale: CGFloat {
        get { metalLayer.contentsScale }
        set {
            guard newValue > 0, metalLayer.contentsScale != newValue else { return }
            metalLayer.contentsScale = newValue
            updateDrawableSize()
        }
    }

    var renderGeometry: MetalSurfaceGeometry {
        MetalSurfaceGeometry(bounds: bounds,
                             drawableSize: metalLayer.drawableSize,
                             contentsScale: metalLayer.contentsScale)
    }

    var detachedRenderSurface: (any MetalRenderSurface)? {
        renderSurfaceStorage
    }

    func acquireDrawableFrame() -> MetalDrawableFrame? {
        renderSurfaceStorage.acquireDrawableFrame()
    }

    /// Nothing calls back into us the way AppKit calls an MTKView delegate,
    /// so the host must drive `render()` directly.
    var needsExternalDrawCall: Bool { true }

    func requestDisplay() {
        onNeedsDisplay?()
    }

    /// The layer frees the drawables of its old size once nothing holds them,
    /// so shrinking it to a pixel gives the pool back. The frame on show stays:
    /// setting a CAMetalLayer's `contents` stops it showing drawables at all.
    func releaseDrawables() {
        metalLayer.drawableSize = CGSize(width: 1, height: 1)
        publishGeometry()
    }

    func restoreDrawables() {
        updateDrawableSize()
    }
}
#endif

#endif // !SWIFTTERM_EMBEDDED
