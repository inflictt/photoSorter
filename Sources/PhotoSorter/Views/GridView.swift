import SwiftUI
import AppKit

struct GridView: View {
    @ObservedObject var store: PhotoStore

    @State private var collapsedSections: Set<String> = []
    @State private var lastClickedID: String?
    @State private var thumbnailSize: Double = 168

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: thumbnailSize, maximum: thumbnailSize + 60), spacing: 10)]
    }

    var body: some View {
        VStack(spacing: 0) {
            // Grid controls bar
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text("Group by")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("Group by", selection: $store.groupMode) {
                        ForEach(GroupMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                }

                HStack(spacing: 6) {
                    Text("Sort")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("Sort", selection: $store.sortOrder) {
                        ForEach(SortOrder.allCases) { order in
                            Text(order.rawValue).tag(order)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(width: 125)
                }

                Spacer()

                Text("\(store.filteredPhotos.count) photos · \(store.sections.count) \(store.sections.count == 1 ? "group" : "groups")")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)

                if store.sections.count > 1 {
                    Button(collapsedSections.count == store.sections.count ? "Expand All" : "Collapse All") {
                        if collapsedSections.count == store.sections.count {
                            collapsedSections.removeAll()
                        } else {
                            collapsedSections = Set(store.sections.map(\.id))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                HStack(spacing: 4) {
                    Image(systemName: "photo")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                    Slider(value: $thumbnailSize, in: 100...280)
                        .frame(width: 80)
                    Image(systemName: "photo")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)

            Divider().opacity(0.35)

            if store.sections.isEmpty {
                Spacer()
                Text("No photos match the current filter.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18, pinnedViews: [.sectionHeaders]) {
                        ForEach(store.sections) { section in
                            let isCollapsed = collapsedSections.contains(section.id)
                            Section {
                                if !isCollapsed {
                                    LazyVGrid(columns: columns, spacing: 10) {
                                        ForEach(section.photos) { photo in
                                            GridPhotoTile(
                                                photo: photo,
                                                isSelected: store.selectedIDs.contains(photo.id),
                                                isCurrent: store.currentPhoto?.id == photo.id,
                                                eloScore: store.sortOrder == .eloRank ? Int(store.eloRanker.rating(for: photo.id).rounded()) : nil,
                                                tileHeight: thumbnailSize * 0.72
                                            )
                                            .onTapGesture(count: 2) {
                                                store.openInLoupe(photoID: photo.id)
                                            }
                                            .onTapGesture(count: 1) {
                                                handleTap(photo: photo)
                                            }
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                }
                            } header: {
                                sectionHeader(section, isCollapsed: isCollapsed)
                            }
                        }
                    }
                    .padding(.vertical, 12)
                    .padding(.bottom, store.selectedIDs.isEmpty ? 12 : 68)
                }
                .background(Color(red: 0.06, green: 0.06, blue: 0.07))
            }

            // Batch selection action bar
            if !store.selectedIDs.isEmpty {
                batchActionBar
            }
        }
    }

    private func sectionHeader(_ section: PhotoSection, isCollapsed: Bool) -> some View {
        let progress = section.totalCount == 0 ? 0 : Double(section.taggedCount) / Double(section.totalCount)
        return HStack(spacing: 10) {
            Button {
                if isCollapsed {
                    collapsedSections.remove(section.id)
                } else {
                    collapsedSections.insert(section.id)
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)

                    if let accent = section.accentColor {
                        Circle().fill(accent).frame(width: 8, height: 8)
                    } else if store.groupMode == .folder {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }

                    Text(section.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)

                    if let sub = section.subtitle {
                        Text(sub)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer()

            // Mini progress bar
            HStack(spacing: 6) {
                Text("\(section.taggedCount)/\(section.totalCount)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule()
                            .fill(section.accentColor ?? PhotoTag.keep.color)
                            .frame(width: geo.size.width * progress)
                    }
                }
                .frame(width: 56, height: 4)
            }

            if section.photos.count >= 2 && store.groupMode == .burst {
                Button {
                    store.enterCompareMode(explicitIDs: Array(section.photos.prefix(4).map(\.id)))
                } label: {
                    Label("Compare", systemImage: "rectangle.split.2x1")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            Button("Select Group") {
                let ids = section.photos.map(\.id)
                if Set(ids).isSubset(of: store.selectedIDs) {
                    store.selectedIDs.subtract(ids)
                } else {
                    store.selectedIDs.formUnion(ids)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)

            if store.groupMode == .folder {
                Button("Focus") {
                    if let first = section.photos.first {
                        store.folderFilter = first.relativeFolder
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(red: 0.10, green: 0.10, blue: 0.115).opacity(0.95))
        .overlay(alignment: .bottom) {
            Divider().opacity(0.28)
        }
    }

    private var batchActionBar: some View {
        HStack(spacing: 10) {
            Text("\(store.selectedIDs.count) selected")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)

            Divider().frame(height: 18)

            ForEach([PhotoTag.keep, .shortlist, .hero, .maybe, .reject], id: \.self) { tag in
                Button {
                    store.tagSelectedInGrid(with: tag)
                } label: {
                    HStack(spacing: 4) {
                        Circle().fill(tag.color).frame(width: 7, height: 7)
                        Text(tag.displayName)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Button("Clear Tags") {
                store.tagSelectedInGrid(with: nil)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if store.selectedIDs.count >= 2 && store.selectedIDs.count <= 4 {
                Button {
                    store.enterCompareMode()
                } label: {
                    Label("Compare (\(store.selectedIDs.count))", systemImage: "rectangle.split.2x1")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Spacer()

            Button("Deselect") {
                store.selectedIDs.removeAll()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Divider().opacity(0.4)
        }
    }

    private func handleTap(photo: PhotoItem) {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        if flags.contains(.shift), let lastID = lastClickedID,
           let a = store.filteredPhotos.firstIndex(where: { $0.id == lastID }),
           let b = store.filteredPhotos.firstIndex(where: { $0.id == photo.id }) {
            let range = min(a, b)...max(a, b)
            for idx in range {
                store.selectedIDs.insert(store.filteredPhotos[idx].id)
            }
        } else if flags.contains(.command) {
            if store.selectedIDs.contains(photo.id) {
                store.selectedIDs.remove(photo.id)
            } else {
                store.selectedIDs.insert(photo.id)
            }
        } else {
            store.selectedIDs = [photo.id]
            store.jumpTo(photoID: photo.id)
        }
        lastClickedID = photo.id
    }
}

private struct GridPhotoTile: View {
    let photo: PhotoItem
    let isSelected: Bool
    let isCurrent: Bool
    let eloScore: Int?
    let tileHeight: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topTrailing) {
                ThumbnailImageView(photo: photo, maxPixelSize: 360)
                    .frame(height: tileHeight)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .opacity(photo.tag == .reject ? 0.42 : 1.0)

                // Tag badge top-right
                if let tag = photo.tag {
                    Image(systemName: tag.systemImage)
                        .font(.system(size: 13))
                        .foregroundStyle(tag.color)
                        .background(Circle().fill(Color.black.opacity(0.7)).padding(-2))
                        .padding(6)
                }

                // Bottom overlays: Burst / RAW+JPG / Elo
                VStack {
                    Spacer()
                    HStack(spacing: 4) {
                        if photo.isPartOfBurst {
                            Text("\(photo.burstIndex)/\(photo.burstCount)")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.88), in: Capsule())
                        }
                        if let eloScore {
                            Text("Elo \(eloScore)")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.purple.opacity(0.85), in: Capsule())
                        }
                        Spacer()
                        if photo.isPaired {
                            Text("R+J")
                                .font(.system(size: 8, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
                        }
                    }
                    .padding(5)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(
                        isSelected ? Color.accentColor : (isCurrent ? Color.white.opacity(0.8) : (photo.tag?.color.opacity(0.45) ?? Color.white.opacity(0.08))),
                        lineWidth: isSelected ? 2.8 : (isCurrent ? 1.8 : 0.8)
                    )
            )

            HStack(spacing: 4) {
                Text(photo.displayName)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
        }
        .padding(4)
        .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    }
}
