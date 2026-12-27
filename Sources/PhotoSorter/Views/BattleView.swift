import SwiftUI
import CoreGraphics

struct BattleView: View {
    @ObservedObject var store: PhotoStore
    @State private var promoteCount: Int = 50
    @State private var promoteTarget: PhotoTag = .shortlist
    @State private var showPromotePopover: Bool = false

    var body: some View {
        let totalCandidates = store.filteredPhotos.count
        let rankedPreview = store.rankedPhotos(matching: store.filter, limit: 8)

        VStack(spacing: 0) {
            // Battle Header
            HStack(spacing: 12) {
                Label("Battle Mode", systemImage: "trophy.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PhotoTag.hero.color)

                Text("Pick your favorite: ← Left · → Right · = Tie · ↓ Demote Both")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Spacer()

                Text("\(store.eloRanker.totalBattles) battles · \(totalCandidates) in pool")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)

                Button("Undo Battle") {
                    store.undoLastBattle()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    showPromotePopover = true
                } label: {
                    Label("Promote Top N…", systemImage: "arrow.up.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(totalCandidates == 0)
                .popover(isPresented: $showPromotePopover) {
                    promotePopover(maxCount: totalCandidates)
                }

                Button("Exit (B)") {
                    store.viewMode = .loupe
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)

            Divider().opacity(0.35)

            if let pair = store.battlePair,
               let left = store.photo(withID: pair.left),
               let right = store.photo(withID: pair.right) {
                HStack(spacing: 12) {
                    BattleCard(
                        photo: left,
                        sideLabel: "← LEFT",
                        rating: Int(store.eloRanker.rating(for: left.id).rounded()),
                        battles: store.eloRanker.comparisonCount(for: left.id)
                    ) {
                        store.recordBattle(outcome: .leftWins)
                    }

                    BattleCard(
                        photo: right,
                        sideLabel: "RIGHT →",
                        rating: Int(store.eloRanker.rating(for: right.id).rounded()),
                        battles: store.eloRanker.comparisonCount(for: right.id)
                    ) {
                        store.recordBattle(outcome: .rightWins)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.045, green: 0.045, blue: 0.055))

                // Quick action row
                HStack(spacing: 14) {
                    Button {
                        store.recordBattle(outcome: .leftWins)
                    } label: {
                        Label("Left Wins  ←", systemImage: "arrow.left.circle.fill")
                            .frame(minWidth: 140)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(PhotoTag.keep.color)

                    Button {
                        store.recordBattle(outcome: .tie)
                    } label: {
                        Text("Tie  (=)")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        store.demoteBothInBattle()
                    } label: {
                        Label("Demote Both  ↓", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        store.recordBattle(outcome: .rightWins)
                    } label: {
                        Label("Right Wins  →", systemImage: "arrow.right.circle.fill")
                            .frame(minWidth: 140)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(PhotoTag.keep.color)
                }
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(.ultraThinMaterial)
            } else {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "trophy")
                        .font(.system(size: 38))
                        .foregroundStyle(.secondary)
                    Text("Need at least 2 photos in the active filter to start battles.")
                        .font(.headline)
                    Text("Tip: Switch filter to Keep+ to narrow your kept photos down to Shortlist or Hero.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            // Live Top-Ranked Strip
            if !rankedPreview.isEmpty {
                Divider().opacity(0.3)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("CURRENT TOP RANKED (\(store.filter.rawValue))")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Sort Grid by Battle Rank") {
                            store.sortOrder = .eloRank
                            store.viewMode = .grid
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(rankedPreview.enumerated()), id: \.element.id) { idx, item in
                                HStack(spacing: 6) {
                                    Text("#\(idx + 1)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundStyle(idx < 3 ? PhotoTag.hero.color : .secondary)
                                    ThumbnailImageView(photo: item, maxPixelSize: 120)
                                        .frame(width: 44, height: 34)
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("\(Int(store.eloRanker.rating(for: item.id).rounded()))")
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        Text("\(store.eloRanker.comparisonCount(for: item.id))b")
                                            .font(.system(size: 9, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(4)
                                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                .onTapGesture {
                                    store.openInLoupe(photoID: item.id)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(red: 0.08, green: 0.08, blue: 0.09))
            }
        }
        .onAppear {
            if store.battlePair == nil {
                store.prepareNextBattlePair()
            }
            if totalCandidates > 0 {
                promoteCount = min(50, max(1, totalCandidates / 3))
            }
        }
    }

    private func promotePopover(maxCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Promote Top Ranked")
                .font(.headline)

            Text("Promote the highest Elo-ranked photos in the current filter (\(store.filter.rawValue)) to a higher Finder-tagged layer.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text("Top count:")
                TextField("Count", value: $promoteCount, format: .number)
                    .frame(width: 64)
                    .textFieldStyle(.roundedBorder)
                Text("/ \(maxCount)")
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }

            Picker("Move to:", selection: $promoteTarget) {
                Text("Shortlist (Blue)").tag(PhotoTag.shortlist)
                Text("Hero (Purple)").tag(PhotoTag.hero)
                Text("Keep (Green)").tag(PhotoTag.keep)
            }
            .pickerStyle(.segmented)

            HStack {
                Button("Reset Rankings", role: .destructive) {
                    store.resetEloRatings()
                    showPromotePopover = false
                }
                .controlSize(.small)

                Spacer()

                Button("Promote") {
                    let clamped = min(max(1, promoteCount), maxCount)
                    store.promoteTopByElo(count: clamped, to: promoteTarget)
                    showPromotePopover = false
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(16)
        .frame(width: 310)
    }
}

private struct BattleCard: View {
    let photo: PhotoItem
    let sideLabel: String
    let rating: Int
    let battles: Int
    let onSelect: () -> Void

    @State private var image: CGImage?
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: onSelect) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(red: 0.08, green: 0.08, blue: 0.09))

                if let image {
                    Image(decorative: image, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(6)
                } else {
                    ProgressView().tint(.white)
                }

                VStack {
                    HStack {
                        Text(sideLabel)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.65), in: Capsule())

                        Spacer()

                        Text("Elo \(rating)  ·  \(battles) battles")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.65), in: Capsule())
                    }
                    .padding(10)

                    Spacer()

                    HStack {
                        if let tag = photo.tag {
                            Text(tag.displayName)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(tag.color.opacity(0.9), in: Capsule())
                        }
                        Text(photo.displayName)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.6), in: Capsule())
                        Spacer()
                    }
                    .padding(10)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isHovered ? PhotoTag.keep.color : Color.white.opacity(0.14), lineWidth: isHovered ? 2.8 : 1.0)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .task(id: photo.id) {
            if let hit = ImageCacheManager.shared.cachedDisplayImage(for: photo) {
                image = hit
                return
            }
            let loaded = await ImageCacheManager.shared.loadDisplayImage(for: photo, maxPixelSize: 1600)
            if !Task.isCancelled {
                image = loaded
            }
        }
    }
}
