import SwiftUI
import CoreGraphics

struct LoupeContainerView: View {
    @ObservedObject var store: PhotoStore

    @State private var displayImage: CGImage?
    @State private var detectedFaces: [CGRect] = []
    @State private var zoomCenterOverride: CGPoint?
    @State private var isLoadingFullRes: Bool = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .medium
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color(red: 0.055, green: 0.055, blue: 0.065)

                if let photo = store.currentPhoto {
                    LoupeCanvasRepresentable(
                        image: displayImage,
                        isZoomed: store.isZoomed,
                        detectedFaces: detectedFaces,
                        activeFaceIndex: store.currentFaceIndex,
                        zoomCenterOverride: zoomCenterOverride,
                        onToggleZoom: { normPoint in
                            zoomCenterOverride = normPoint
                            store.isZoomed.toggle()
                        }
                    )
                    .ignoresSafeArea(edges: [])

                    if store.preferences.showHUD {
                        hudOverlay(for: photo)
                    }

                    // Bottom quick-triage floating dock when zoomed or hovered? Keep minimal & clean.
                    VStack {
                        Spacer()
                        HStack(spacing: 10) {
                            if store.isZoomed {
                                zoomBadge
                            }
                            Spacer()
                            if photo.isPartOfBurst {
                                Button {
                                    store.enterCompareMode()
                                } label: {
                                    Label("Compare Burst (\(photo.burstCount))  ·  C", systemImage: "rectangle.split.2x1")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Color.orange.opacity(0.85), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                    }
                } else if !store.isScanning {
                    emptyFilteredState
                } else {
                    ProgressView("Scanning folder…")
                        .controlSize(.regular)
                        .tint(.white)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if store.preferences.showFilmstrip && !store.filteredPhotos.isEmpty {
                FilmstripView(store: store)
            }
        }
        .onChange(of: store.currentPhoto?.id) { _, _ in
            zoomCenterOverride = nil
            loadActivePhoto()
        }
        .onChange(of: store.isZoomed) { _, zoomed in
            if zoomed {
                upgradeToFullResIfNeeded()
            }
        }
        .onAppear {
            loadActivePhoto()
        }
    }

    private var zoomBadge: some View {
        HStack(spacing: 6) {
            if isLoadingFullRes {
                ProgressView().controlSize(.mini).tint(.white)
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10, weight: .semibold))
            }
            Text("100% 1:1")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
            if detectedFaces.count > 1 {
                Text("·  Face \(store.currentFaceIndex % detectedFaces.count + 1)/\(detectedFaces.count) (Tab)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.black.opacity(0.65), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.7))
    }

    @ViewBuilder
    private func hudOverlay(for photo: PhotoItem) -> some View {
        VStack {
            HStack(alignment: .top, spacing: 12) {
                // Top-left: current layer badge + filename + EXIF
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        layerPill(for: photo.tag)

                        Text(photo.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)

                        Text(photo.fileExtensionBadge)
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))

                        if store.hasSubfolders {
                            Label(photo.folderLabel, systemImage: "folder")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }

                    HStack(spacing: 10) {
                        Text(Self.dateFormatter.string(from: photo.effectiveDate))
                        if !photo.metadata.exifSummary.isEmpty {
                            Text("·")
                            Text(photo.metadata.exifSummary)
                        }
                        if let dims = photo.metadata.dimensionsString {
                            Text("·")
                            Text(dims)
                        }
                    }
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.72))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(.white.opacity(0.12), lineWidth: 0.7)
                )

                Spacer()

                // Top-right: progress counter + live tallies
                VStack(alignment: .trailing, spacing: 5) {
                    let pos = store.filteredPhotos.isEmpty ? 0 : store.currentIndex + 1
                    Text("\(pos.formatted()) / \(store.filteredPhotos.count.formatted())  ·  \(store.tallies.progressPercent)% culled")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)

                    HStack(spacing: 10) {
                        tallyDot(color: PhotoTag.hero.color, count: store.tallies.hero, label: "H")
                        tallyDot(color: PhotoTag.shortlist.color, count: store.tallies.shortlist, label: "SL")
                        tallyDot(color: PhotoTag.keep.color, count: store.tallies.keep, label: "K")
                        tallyDot(color: PhotoTag.maybe.color, count: store.tallies.maybe, label: "M")
                        tallyDot(color: PhotoTag.reject.color, count: store.tallies.reject, label: "R")
                    }

                    // Thin progress bar
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.15))
                            Capsule()
                                .fill(Color(red: 0.24, green: 0.80, blue: 0.44))
                                .frame(width: geo.size.width * store.tallies.progress)
                        }
                    }
                    .frame(width: 180, height: 4)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(.white.opacity(0.12), lineWidth: 0.7)
                )
            }
            .padding(14)

            Spacer()
        }
        .allowsHitTesting(false)
    }

    private func layerPill(for tag: PhotoTag?) -> some View {
        HStack(spacing: 4) {
            Image(systemName: tag?.systemImage ?? "circle.dashed")
                .font(.system(size: 10, weight: .bold))
            Text(tag?.displayName.uppercased() ?? "UNTAGGED")
                .font(.system(size: 10, weight: .bold))
        }
        .foregroundStyle(tag == nil ? .white.opacity(0.7) : .white)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background((tag?.color ?? Color.white.opacity(0.14)).opacity(tag == nil ? 1.0 : 0.9), in: Capsule())
    }

    private func tallyDot(color: Color, count: Int, label: String) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text("\(label) \(count)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.82))
        }
    }

    private var emptyFilteredState: some View {
        VStack(spacing: 12) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("No photos match the current filter")
                .font(.headline)
            Text("Try switching back to All or choosing another folder.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("Show All Photos") {
                store.filter = .all
                store.folderFilter = nil
            }
            .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - Loading

    private func loadActivePhoto() {
        guard let photo = store.currentPhoto else {
            displayImage = nil
            detectedFaces = []
            return
        }

        isLoadingFullRes = false
        detectedFaces = []

        // Synchronous 0ms cache hit if prefetched!
        if let hit = store.imageCache.cachedDisplayImage(for: photo) {
            displayImage = hit
            runFaceDetection(photoID: photo.id, image: hit)
            if store.isZoomed {
                upgradeToFullResIfNeeded()
            }
            return
        }

        let targetID = photo.id
        let maxPx = store.currentDisplayPixelSize
        Task {
            let loaded = await store.imageCache.loadDisplayImage(for: photo, maxPixelSize: maxPx)
            await MainActor.run {
                guard store.currentPhoto?.id == targetID else { return }
                displayImage = loaded
                if let loaded {
                    runFaceDetection(photoID: targetID, image: loaded)
                }
                if store.isZoomed {
                    upgradeToFullResIfNeeded()
                }
            }
        }
    }

    private func upgradeToFullResIfNeeded() {
        guard let photo = store.currentPhoto else { return }
        if let full = store.imageCache.cachedFullResImage(for: photo) {
            displayImage = full
            return
        }
        let targetID = photo.id
        isLoadingFullRes = true
        Task {
            let full = await store.imageCache.loadFullResImage(for: photo)
            await MainActor.run {
                guard store.currentPhoto?.id == targetID else { return }
                isLoadingFullRes = false
                if let full {
                    displayImage = full
                }
            }
        }
    }

    private func runFaceDetection(photoID: String, image: CGImage) {
        Task {
            let faces = await FaceDetector.shared.detectFaces(for: photoID, in: image)
            await MainActor.run {
                guard store.currentPhoto?.id == photoID else { return }
                detectedFaces = faces
            }
        }
    }
}
