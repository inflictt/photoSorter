import AppKit
import SwiftUI

/// High-speed AppKit canvas for single-photo Loupe display with 0ms cache lookup,
/// instant 100% (1:1 physical pixel) zoom centered on cursor or detected face, and smooth dragging.
final class LoupeNSView: NSView {
    var image: CGImage? {
        didSet {
            if oldValue !== image {
                needsDisplay = true
            }
        }
    }

    var isZoomed: Bool = false {
        didSet {
            if oldValue != isZoomed {
                needsDisplay = true
            }
        }
    }

    /// Normalized center in image coordinates (0...1, origin TOP-LEFT).
    var normalizedCenter: CGPoint = CGPoint(x: 0.5, y: 0.5) {
        didSet {
            clampCenter()
            needsDisplay = true
        }
    }

    /// Face rects in normalized image coordinates (origin TOP-LEFT) for subtle indicator when zooming.
    var detectedFaces: [CGRect] = [] {
        didSet {
            needsDisplay = true
        }
    }

    var activeFaceIndex: Int = 0 {
        didSet {
            needsDisplay = true
        }
    }

    var onToggleZoom: ((CGPoint?) -> Void)?
    var onDoubleClick: (() -> Void)?

    private var isDragging = false
    private var lastDragPoint: CGPoint = .zero
    private(set) var lastMouseNormalizedPoint: CGPoint?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.055, green: 0.055, blue: 0.065, alpha: 1.0).cgColor
        let tracking = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(tracking)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        let tracking = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(tracking)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor(srgbRed: 0.055, green: 0.055, blue: 0.065, alpha: 1.0).cgColor)
        ctx.fill(bounds)

        guard let image else { return }
        let drawRect = imageDrawRect(for: image)

        ctx.interpolationQuality = isZoomed ? .medium : .high
        // Flip context back for CGImage drawing inside flipped NSView.
        ctx.saveGState()
        ctx.translateBy(x: drawRect.minX, y: drawRect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: drawRect.width, height: drawRect.height))
        ctx.restoreGState()

        // Draw subtle face box on the currently focused face when zoomed with Vision faces.
        if isZoomed && !detectedFaces.isEmpty {
            let idx = activeFaceIndex % detectedFaces.count
            let face = detectedFaces[idx]
            let box = CGRect(
                x: drawRect.minX + face.origin.x * drawRect.width,
                y: drawRect.minY + face.origin.y * drawRect.height,
                width: face.width * drawRect.width,
                height: face.height * drawRect.height
            )
            ctx.saveGState()
            ctx.setStrokeColor(NSColor(white: 1.0, alpha: 0.28).cgColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(box)
            ctx.restoreGState()
        }
    }

    private func imageDrawRect(for image: CGImage) -> CGRect {
        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        guard imgW > 0, imgH > 0, bounds.width > 0, bounds.height > 0 else { return .zero }

        let fitScale = min(bounds.width / imgW, bounds.height / imgH)
        let scale: CGFloat
        if isZoomed {
            // True 1:1 physical pixel zoom (Retina-aware).
            let backing = window?.backingScaleFactor ?? 2.0
            let oneToOnePoints = 1.0 / backing
            scale = max(fitScale * 1.35, oneToOnePoints)
        } else {
            scale = fitScale
        }

        let drawW = imgW * scale
        let drawH = imgH * scale

        if !isZoomed {
            return CGRect(
                x: (bounds.width - drawW) * 0.5,
                y: (bounds.height - drawH) * 0.5,
                width: drawW,
                height: drawH
            )
        }

        let originX = bounds.width * 0.5 - normalizedCenter.x * drawW
        let originY = bounds.height * 0.5 - normalizedCenter.y * drawH
        return CGRect(x: originX, y: originY, width: drawW, height: drawH)
    }

    private func clampCenter() {
        normalizedCenter.x = min(max(normalizedCenter.x, 0.0), 1.0)
        normalizedCenter.y = min(max(normalizedCenter.y, 0.0), 1.0)
    }

    func normalizedPoint(forViewPoint p: CGPoint) -> CGPoint? {
        guard let image else { return nil }
        let rect = imageDrawRect(for: image)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let nx = (p.x - rect.minX) / rect.width
        let ny = (p.y - rect.minY) / rect.height
        guard nx >= 0, nx <= 1, ny >= 0, ny <= 1 else { return nil }
        return CGPoint(x: nx, y: ny)
    }

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        lastMouseNormalizedPoint = normalizedPoint(forViewPoint: local)
    }

    override func mouseExited(with event: NSEvent) {
        lastMouseNormalizedPoint = nil
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            let norm = normalizedPoint(forViewPoint: local)
            onToggleZoom?(norm)
            return
        }
        if isZoomed {
            isDragging = true
            lastDragPoint = local
            NSCursor.closedHand.push()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isZoomed, isDragging, let image else { return }
        let local = convert(event.locationInWindow, from: nil)
        let dx = local.x - lastDragPoint.x
        let dy = local.y - lastDragPoint.y
        lastDragPoint = local

        let rect = imageDrawRect(for: image)
        guard rect.width > 0, rect.height > 0 else { return }
        normalizedCenter = CGPoint(
            x: normalizedCenter.x - dx / rect.width,
            y: normalizedCenter.y - dy / rect.height
        )
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            NSCursor.pop()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard isZoomed, let image else {
            super.scrollWheel(with: event)
            return
        }
        let rect = imageDrawRect(for: image)
        guard rect.width > 0, rect.height > 0 else { return }
        normalizedCenter = CGPoint(
            x: normalizedCenter.x - event.scrollingDeltaX * 1.4 / rect.width,
            y: normalizedCenter.y - event.scrollingDeltaY * 1.4 / rect.height
        )
    }
}

struct LoupeCanvasRepresentable: NSViewRepresentable {
    let image: CGImage?
    let isZoomed: Bool
    let detectedFaces: [CGRect]
    let activeFaceIndex: Int
    let zoomCenterOverride: CGPoint?
    let onToggleZoom: (CGPoint?) -> Void

    func makeNSView(context: Context) -> LoupeNSView {
        let view = LoupeNSView()
        view.onToggleZoom = onToggleZoom
        return view
    }

    func updateNSView(_ nsView: LoupeNSView, context: Context) {
        nsView.image = image
        nsView.detectedFaces = detectedFaces
        nsView.activeFaceIndex = activeFaceIndex
        nsView.onToggleZoom = onToggleZoom

        let wasZoomed = nsView.isZoomed
        if nsView.isZoomed != isZoomed {
            nsView.isZoomed = isZoomed
            if isZoomed {
                if let override = zoomCenterOverride {
                    nsView.normalizedCenter = override
                } else if !detectedFaces.isEmpty {
                    let face = detectedFaces[activeFaceIndex % detectedFaces.count]
                    nsView.normalizedCenter = CGPoint(x: face.midX, y: face.midY)
                } else if let cursor = nsView.lastMouseNormalizedPoint {
                    nsView.normalizedCenter = cursor
                } else {
                    nsView.normalizedCenter = CGPoint(x: 0.5, y: 0.5)
                }
            }
        } else if isZoomed && wasZoomed && !detectedFaces.isEmpty && context.coordinator.lastFaceIndex != activeFaceIndex {
            let face = detectedFaces[activeFaceIndex % detectedFaces.count]
            nsView.normalizedCenter = CGPoint(x: face.midX, y: face.midY)
        }
        context.coordinator.lastFaceIndex = activeFaceIndex
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var lastFaceIndex: Int = 0
    }
}
