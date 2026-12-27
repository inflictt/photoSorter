import SwiftUI
import AppKit

/// Shared viewport state so all 2–4 panes in Compare Mode pan & zoom in perfect sync.
final class CompareViewportModel: ObservableObject {
    @Published var zoomScale: CGFloat = 1.0
    @Published var normalizedCenter: CGPoint = CGPoint(x: 0.5, y: 0.5)

    func reset() {
        zoomScale = 1.0
        normalizedCenter = CGPoint(x: 0.5, y: 0.5)
    }

    func toggle100(at point: CGPoint?) {
        if zoomScale > 1.05 {
            reset()
        } else {
            zoomScale = 3.0
            if let point {
                normalizedCenter = point
            }
        }
    }

    func panBy(normalizedDelta: CGPoint) {
        let nx = min(max(normalizedCenter.x - normalizedDelta.x, 0), 1)
        let ny = min(max(normalizedCenter.y - normalizedDelta.y, 0), 1)
        normalizedCenter = CGPoint(x: nx, y: ny)
    }

    func adjustZoom(factor: CGFloat, anchor: CGPoint?) {
        let next = min(max(zoomScale * factor, 1.0), 8.0)
        zoomScale = next
        if next <= 1.01 {
            normalizedCenter = CGPoint(x: 0.5, y: 0.5)
        } else if let anchor {
            normalizedCenter = CGPoint(
                x: min(max(anchor.x, 0), 1),
                y: min(max(anchor.y, 0), 1)
            )
        }
    }
}

final class SyncedPaneNSView: NSView {
    var image: CGImage? {
        didSet { if oldValue !== image { needsDisplay = true } }
    }
    var zoomScale: CGFloat = 1.0 {
        didSet { if oldValue != zoomScale { needsDisplay = true } }
    }
    var normalizedCenter: CGPoint = CGPoint(x: 0.5, y: 0.5) {
        didSet { if oldValue != normalizedCenter { needsDisplay = true } }
    }

    var onPan: ((CGPoint) -> Void)?
    var onZoomToggle: ((CGPoint?) -> Void)?
    var onMagnify: ((CGFloat, CGPoint?) -> Void)?

    private var isDragging = false
    private var lastPoint: CGPoint = .zero

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.05, green: 0.05, blue: 0.06, alpha: 1).cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func drawRect(for image: CGImage) -> CGRect {
        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        guard imgW > 0, imgH > 0, bounds.width > 0, bounds.height > 0 else { return .zero }

        let fitScale = min(bounds.width / imgW, bounds.height / imgH)
        let scale = fitScale * zoomScale
        let w = imgW * scale
        let h = imgH * scale
        if zoomScale <= 1.01 {
            return CGRect(x: (bounds.width - w) * 0.5, y: (bounds.height - h) * 0.5, width: w, height: h)
        }
        return CGRect(
            x: bounds.width * 0.5 - normalizedCenter.x * w,
            y: bounds.height * 0.5 - normalizedCenter.y * h,
            width: w,
            height: h
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor(srgbRed: 0.05, green: 0.05, blue: 0.06, alpha: 1).cgColor)
        ctx.fill(bounds)
        guard let image else { return }

        let rect = drawRect(for: image)
        ctx.interpolationQuality = zoomScale > 1.5 ? .medium : .high
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        ctx.restoreGState()
    }

    private func normalizedPoint(_ p: CGPoint) -> CGPoint? {
        guard let image else { return nil }
        let rect = drawRect(for: image)
        guard rect.width > 0, rect.height > 0 else { return nil }
        return CGPoint(
            x: min(max((p.x - rect.minX) / rect.width, 0), 1),
            y: min(max((p.y - rect.minY) / rect.height, 0), 1)
        )
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            onZoomToggle?(normalizedPoint(local))
            return
        }
        if zoomScale > 1.01 {
            isDragging = true
            lastPoint = local
            NSCursor.closedHand.push()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, let image else { return }
        let local = convert(event.locationInWindow, from: nil)
        let dx = local.x - lastPoint.x
        let dy = local.y - lastPoint.y
        lastPoint = local
        let rect = drawRect(for: image)
        guard rect.width > 0, rect.height > 0 else { return }
        onPan?(CGPoint(x: dx / rect.width, y: dy / rect.height))
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            NSCursor.pop()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard zoomScale > 1.01, let image else { return }
        let rect = drawRect(for: image)
        guard rect.width > 0, rect.height > 0 else { return }
        onPan?(CGPoint(x: event.scrollingDeltaX * 1.4 / rect.width, y: event.scrollingDeltaY * 1.4 / rect.height))
    }

    override func magnify(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        onMagnify?(1.0 + event.magnification, normalizedPoint(local))
    }
}

private struct SyncedPaneRepresentable: NSViewRepresentable {
    let image: CGImage?
    @ObservedObject var viewport: CompareViewportModel

    func makeNSView(context: Context) -> SyncedPaneNSView {
        let v = SyncedPaneNSView()
        v.onPan = { delta in viewport.panBy(normalizedDelta: delta) }
        v.onZoomToggle = { pt in viewport.toggle100(at: pt) }
        v.onMagnify = { factor, pt in viewport.adjustZoom(factor: factor, anchor: pt) }
        return v
    }

    func updateNSView(_ nsView: SyncedPaneNSView, context: Context) {
        nsView.image = image
        nsView.zoomScale = viewport.zoomScale
        nsView.normalizedCenter = viewport.normalizedCenter
        nsView.onPan = { delta in viewport.panBy(normalizedDelta: delta) }
        nsView.onZoomToggle = { pt in viewport.toggle100(at: pt) }
        nsView.onMagnify = { factor, pt in viewport.adjustZoom(factor: factor, anchor: pt) }
    }
}

struct CompareView: View {
    @ObservedObject var store: PhotoStore
    @StateObject private var viewport = CompareViewportModel()

    var body: some View {
        let photos = store.comparePhotos()

        VStack(spacing: 0) {
            // Compare header bar
            HStack(spacing: 12) {
                Label("Synced Compare (\(photos.count) shots)", systemImage: "rectangle.split.2x1")
                    .font(.system(size: 13, weight: .semibold))

                Text("Double-click or pinch to zoom · Drag to pan all frames together")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Spacer()

                HStack(spacing: 6) {
                    Button {
                        viewport.reset()
                    } label: {
                        Text("Fit")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        viewport.zoomScale = 3.0
                    } label: {
                        Text("3×")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        viewport.zoomScale = 5.0
                    } label: {
                        Text("5×")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button("Exit (C / Esc)") {
                    store.viewMode = .loupe
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)

            Divider().opacity(0.35)

            if photos.count >= 2 {
                let columns = photos.count <= 2
                    ? [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]
                    : [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]

                if photos.count == 2 {
                    HStack(spacing: 6) {
                        ForEach(photos) { photo in
                            ComparePaneCard(photo: photo, allComparePhotos: photos, store: store, viewport: viewport)
                        }
                    }
                    .padding(8)
                    .background(Color(red: 0.04, green: 0.04, blue: 0.05))
                } else {
                    GeometryReader { geo in
                        let rows = photos.count > 2 ? 2 : 1
                        let cellHeight = max(180, (geo.size.height - 22) / CGFloat(rows))
                        LazyVGrid(columns: columns, spacing: 6) {
                            ForEach(photos) { photo in
                                ComparePaneCard(photo: photo, allComparePhotos: photos, store: store, viewport: viewport)
                                    .frame(height: cellHeight)
                            }
                        }
                        .padding(8)
                    }
                    .background(Color(red: 0.04, green: 0.04, blue: 0.05))
                }
            } else {
                Spacer()
                Text("Select 2–4 photos in Grid view or press C on a burst in Loupe view.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .onChange(of: store.isZoomed) { _, zoomed in
            if zoomed {
                viewport.toggle100(at: nil)
            } else {
                viewport.reset()
            }
        }
    }
}

private struct ComparePaneCard: View {
    let photo: PhotoItem
    let allComparePhotos: [PhotoItem]
    @ObservedObject var store: PhotoStore
    @ObservedObject var viewport: CompareViewportModel
    @State private var image: CGImage?

    var body: some View {
        ZStack(alignment: .topLeading) {
            SyncedPaneRepresentable(image: image, viewport: viewport)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(photo.tag?.color ?? Color.white.opacity(0.14), lineWidth: photo.tag != nil ? 2.2 : 0.8)
                )

            // Top filename & tag badge
            HStack(spacing: 6) {
                if let tag = photo.tag {
                    Circle().fill(tag.color).frame(width: 8, height: 8)
                }
                Text(photo.displayName)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                if !photo.metadata.exifSummary.isEmpty {
                    Text(photo.metadata.exifSummary)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.62), in: Capsule())
            .padding(8)

            // Bottom quick action pills
            VStack {
                Spacer()
                HStack(spacing: 5) {
                    quickTagButton(.keep, label: "Keep")
                    quickTagButton(.shortlist, label: "Shortlist")
                    quickTagButton(.hero, label: "Hero")
                    quickTagButton(.reject, label: "Reject")
                    Spacer()
                    Button {
                        let others = allComparePhotos.filter { $0.id != photo.id }.map(\.id)
                        store.tagPhotos(ids: [photo.id], with: .keep, label: "Winner")
                        store.tagPhotos(ids: others, with: .reject, label: "Reject others")
                        store.showToast("Kept \(photo.displayName), rejected \(others.count) others")
                    } label: {
                        Text("Pick Winner")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(PhotoTag.keep.color, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
            }
        }
        .task(id: photo.id) {
            if let full = store.imageCache.cachedFullResImage(for: photo) {
                image = full
                return
            }
            if let disp = store.imageCache.cachedDisplayImage(for: photo) {
                image = disp
            }
            let loaded = await store.imageCache.loadFullResImage(for: photo)
            if !Task.isCancelled, let loaded {
                image = loaded
            }
        }
    }

    private func quickTagButton(_ tag: PhotoTag, label: String) -> some View {
        let active = photo.tag == tag
        return Button {
            store.tagPhotos(ids: [photo.id], with: active ? nil : tag)
        } label: {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(active ? .black : .white)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(active ? tag.color : Color.black.opacity(0.62), in: Capsule())
                .overlay(Capsule().stroke(tag.color.opacity(0.65), lineWidth: 0.7))
        }
        .buttonStyle(.plain)
    }
}
