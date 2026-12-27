import SwiftUI
import AppKit

struct ThumbnailImageView: View {
    let photo: PhotoItem
    let maxPixelSize: Int
    @State private var cgImage: CGImage?

    var body: some View {
        Group {
            if let cgImage {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .overlay(
                        Image(systemName: "photo")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.18))
                    )
            }
        }
        .task(id: photo.id) {
            if let hit = ImageCacheManager.shared.cachedThumbnail(for: photo) {
                cgImage = hit
                return
            }
            let loaded = await ImageCacheManager.shared.loadThumbnail(for: photo, maxPixelSize: maxPixelSize)
            if !Task.isCancelled {
                cgImage = loaded
            }
        }
    }
}

struct FilmstripView: View {
    @ObservedObject var store: PhotoStore

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(Array(store.filteredPhotos.enumerated()), id: \.element.id) { index, photo in
                        let isActive = index == store.currentIndex
                        FilmstripCell(photo: photo, isActive: isActive)
                            .id(photo.id)
                            .onTapGesture {
                                store.currentIndex = index
                                store.isZoomed = false
                            }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .frame(height: 82)
            .background(.ultraThinMaterial)
            .overlay(alignment: .top) {
                Divider().opacity(0.35)
            }
            .onChange(of: store.currentIndex) { _, newIdx in
                if store.filteredPhotos.indices.contains(newIdx) {
                    let targetID = store.filteredPhotos[newIdx].id
                    withAnimation(.easeOut(duration: 0.14)) {
                        proxy.scrollTo(targetID, anchor: .center)
                    }
                }
            }
            .onAppear {
                if let photo = store.currentPhoto {
                    proxy.scrollTo(photo.id, anchor: .center)
                }
            }
        }
    }
}

private struct FilmstripCell: View {
    let photo: PhotoItem
    let isActive: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            ThumbnailImageView(photo: photo, maxPixelSize: 180)
                .frame(width: 78, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .opacity(photo.tag == .reject ? 0.42 : 1.0)

            // Subtle burst indicator bar
            if photo.isPartOfBurst {
                VStack {
                    HStack {
                        Spacer()
                        Text("\(photo.burstIndex)/\(photo.burstCount)")
                            .font(.system(size: 8, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.black.opacity(0.65), in: Capsule())
                            .padding(3)
                    }
                    Spacer()
                }
            }

            // Bottom tag indicator bar
            if let tag = photo.tag {
                Capsule()
                    .fill(tag.color)
                    .frame(width: 34, height: 3.5)
                    .padding(.bottom, 4)
                    .shadow(color: .black.opacity(0.6), radius: 2)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(
                    isActive ? Color.white : (photo.tag?.color.opacity(0.55) ?? Color.clear),
                    lineWidth: isActive ? 2.2 : 1.0
                )
        )
        .scaleEffect(isActive ? 1.04 : 1.0)
        .animation(.easeOut(duration: 0.12), value: isActive)
    }
}
